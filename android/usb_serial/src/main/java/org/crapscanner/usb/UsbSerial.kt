// USB serial ports for the viewer. An Android app cannot open /dev/tty*, but it may talk to a USB
// device that the user has allowed it to. In Godot this is Engine.get_singleton("UsbSerial"), and
// godot/src/scripts/usb_port.gd is what uses it.
//
// A device can have several ports, like the SR18's adapter. Each one opened gets a number of its own.
package org.crapscanner.usb

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.util.Log
import com.hoho.android.usbserial.driver.UsbSerialDriver
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import com.hoho.android.usbserial.util.SerialInputOutputManager
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import org.godotengine.godot.Dictionary
import org.godotengine.godot.Godot
import org.godotengine.godot.plugin.GodotPlugin
import org.godotengine.godot.plugin.UsedByGodot

private const val TAG = "UsbSerial"
private const val WRITE_MS = 500
// The SR18 sends 300 kB per second. Reads are queued ahead, so that none has to wait for this app.
private const val READS = 8
private const val READ_BYTES = 16 * 1024
private const val MAX_WAITING = 8 shl 20  // bytes kept for a viewer that does not fetch them

class UsbSerial(godot: Godot) : GodotPlugin(godot) {
    private class Open(val port: UsbSerialPort) : SerialInputOutputManager.Listener {
        val manager = SerialInputOutputManager(port, this)
        private val inbox = ByteArrayOutputStream()
        @Volatile var alive = true
        @Volatile var lost = 0L

        override fun onNewData(data: ByteArray) {
            synchronized(inbox) {
                if (inbox.size() + data.size > MAX_WAITING) lost += data.size else inbox.write(data)
            }
        }

        // Unplugging ends up here.
        override fun onRunError(e: Exception) {
            Log.i(TAG, "port ended: $e")
            alive = false
        }

        fun take(): ByteArray = synchronized(inbox) { inbox.toByteArray().also { inbox.reset() } }
    }

    private val ports = ConcurrentHashMap<Int, Open>()
    private val next = AtomicInteger(1)
    @Volatile private var error = ""

    override fun getPluginName() = "UsbSerial"

    private fun usb() = context!!.getSystemService(Context.USB_SERVICE) as UsbManager

    private fun driver(device: UsbDevice): UsbSerialDriver? =
        try { UsbSerialProber.getDefaultProber().probeDevice(device) } catch (e: Exception) { null }

    // The serial devices plugged in: name -> {label, id ("1a86:55de"), ports, allowed}
    @UsedByGodot
    fun list(): Dictionary {
        val out = Dictionary()
        for (device in usb().deviceList.values) {
            val driver = driver(device) ?: continue
            val about = Dictionary()
            about["label"] = listOfNotNull(device.manufacturerName, device.productName).joinToString(" ").ifBlank { device.deviceName }
            about["id"] = "%04x:%04x".format(device.vendorId, device.productId)
            about["ports"] = driver.ports.size
            about["allowed"] = usb().hasPermission(device)
            out[device.deviceName] = about
        }
        return out
    }

    @UsedByGodot
    fun isPlugged(name: String): Boolean = usb().deviceList.containsKey(name)

    @UsedByGodot
    fun isAllowed(name: String): Boolean = usb().deviceList[name]?.let { usb().hasPermission(it) } ?: false

    // Android asks the user. isAllowed tells the answer.
    @UsedByGodot
    fun ask(name: String) {
        val device = usb().deviceList[name] ?: return
        val app = context!!
        // Android fills in the answer, so it has to be mutable, and then it has to name this app.
        val answer = Intent("org.crapscanner.usb.ANSWER").setPackage(app.packageName)
        val flags = if (android.os.Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
        usb().requestPermission(device, PendingIntent.getBroadcast(app, 0, answer, flags))
    }

    // Returns the number to use for the port from here on, or 0. Then error() says why.
    @UsedByGodot
    fun open(name: String, index: Int, baud: Int): Int {
        var port: UsbSerialPort? = null
        try {
            val device = usb().deviceList[name] ?: throw Exception("the device is not plugged in")
            port = driver(device)?.ports?.getOrNull(index) ?: throw Exception("the device has no such port")
            val connection = usb().openDevice(device) ?: throw Exception("Android does not allow it")
            try { port.open(connection) } catch (e: Exception) { connection.close(); throw e }
            port.setParameters(baud, 8, UsbSerialPort.STOPBITS_1, UsbSerialPort.PARITY_NONE)
            // As Linux does when it opens a port. Some adapters send nothing without. DTR goes first:
            // RTS on its own would reset an ESP32.
            try { port.dtr = true; port.rts = true } catch (e: Exception) { Log.w(TAG, "no DTR or RTS: $e") }
            val open = Open(port)
            open.manager.readBufferSize = READ_BYTES
            open.manager.setReadQueue(READS)
            open.manager.start()
            val id = next.getAndIncrement()
            ports[id] = open
            error = ""
            return id
        } catch (e: Exception) {
            Log.w(TAG, "cannot open $name port $index at $baud", e)
            error = e.message ?: e.toString()
            try { port?.close() } catch (_: Exception) {}
            return 0
        }
    }

    @UsedByGodot
    fun error(): String = error

    @UsedByGodot
    fun isAlive(id: Int): Boolean = ports[id]?.alive ?: false

    // Everything received since the last call.
    @UsedByGodot
    fun take(id: Int): ByteArray = ports[id]?.take() ?: ByteArray(0)

    // Bytes thrown away because nobody took them.
    @UsedByGodot
    fun lost(id: Int): Long = ports[id]?.lost ?: 0

    @UsedByGodot
    fun send(id: Int, data: ByteArray): Boolean {
        val open = ports[id] ?: return false
        return try { open.port.write(data, WRITE_MS); true } catch (e: Exception) {
            Log.w(TAG, "cannot write", e)
            false
        }
    }

    @UsedByGodot
    fun close(id: Int) {
        val open = ports.remove(id) ?: return
        open.manager.listener = null
        open.manager.stop()
        try { open.port.close() } catch (_: Exception) {}
    }

    override fun onMainDestroy() {
        ports.keys.toList().forEach { close(it) }
    }
}
