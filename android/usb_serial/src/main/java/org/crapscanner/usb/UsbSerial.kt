// USB serial ports for the viewer. An Android app cannot open /dev/tty*, but it may talk to a USB
// device that the user has allowed it to. In Godot this is Engine.get_singleton("UsbSerial"), and
// godot/src/scripts/usb_port.gd is what uses it.
//
// A device can have several ports, like the SR18's adapter. Each one opened gets a number of its own.
package org.crapscanner.usb

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraMetadata
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.util.Log
import com.hoho.android.usbserial.driver.UsbSerialDriver
import com.hoho.android.usbserial.driver.UsbSerialPort
import com.hoho.android.usbserial.driver.UsbSerialProber
import com.hoho.android.usbserial.util.SerialInputOutputManager
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import org.godotengine.godot.Dictionary
import org.godotengine.godot.Godot
import org.godotengine.godot.plugin.GodotPlugin
import org.godotengine.godot.plugin.UsedByGodot

private const val TAG = "UsbSerial"
private const val CAMERA = android.Manifest.permission.CAMERA
private const val CAMERA_QUESTION = 4711
private const val WRITE_MS = 500
// The SR18 sends 300 kB per second. Reads are queued ahead, so that none has to wait for this app.
private const val READS = 8
private const val READ_BYTES = 16 * 1024
private const val MAX_WAITING = 8 shl 20  // bytes kept for a viewer that does not fetch them

// What the viewer talks to by number: a port, or the SR18's helper.
interface Link {
    val alive: Boolean
    val lost: Long
    fun take(): ByteArray
    fun send(bytes: ByteArray): Boolean
    fun close()
}

class Port(private val port: UsbSerialPort) : Link, SerialInputOutputManager.Listener {
    private val manager = SerialInputOutputManager(port, this)
    private val inbox = ByteArrayOutputStream()
    private var onward: OutputStream? = null
    @Volatile override var alive = true
    @Volatile override var lost = 0L

    fun start() {
        manager.readBufferSize = READ_BYTES
        manager.setReadQueue(READS)
        manager.start()
    }

    // Everything goes there from here on, instead of waiting for take(). Closed when the port ends.
    fun forward(to: OutputStream) = synchronized(inbox) { onward = to }

    override fun onNewData(data: ByteArray) {
        synchronized(inbox) {
            val to = onward
            if (to != null) {
                try { to.write(data) } catch (e: Exception) { lost += data.size }
            } else if (inbox.size() + data.size > MAX_WAITING) lost += data.size
            else inbox.write(data)
        }
    }

    // Unplugging ends up here.
    override fun onRunError(e: Exception) {
        Log.i(TAG, "port ended: $e")
        alive = false
        endOnward()
    }

    private fun endOnward() = try { onward?.close() } catch (_: Exception) {}

    override fun take(): ByteArray = synchronized(inbox) { inbox.toByteArray().also { inbox.reset() } }

    override fun send(bytes: ByteArray): Boolean = try { port.write(bytes, WRITE_MS); true } catch (e: Exception) {
        Log.w(TAG, "cannot write", e)
        false
    }

    override fun close() {
        manager.listener = null
        manager.stop()
        endOnward()
        try { port.close() } catch (_: Exception) {}
    }
}

class UsbSerial(godot: Godot) : GodotPlugin(godot) {
    private val ports = ConcurrentHashMap<Int, Link>()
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
    fun open(name: String, index: Int, baud: Int): Int = numbered {
        openPort(name, index, baud).also { it.start() }
    }

    // The same for the SR18's helper with these arguments, on the adapter of that name, or on none for
    // a simulation. It logs to a file.
    @UsedByGodot
    fun openSr18(name: String, args: Array<String>, log: String): Int = numbered {
        if (name == "") Sr18(args, null, null, log)
        else {
            val data = openPort(name, 1, 3125000)
            val commands = try { openPort(name, 0, 9600) } catch (e: Exception) { data.close(); throw e }
            Sr18(args, data, commands, log).also { data.start() }
        }
    }

    private fun numbered(open: () -> Link): Int = try {
        val link = open()
        error = ""
        next.getAndIncrement().also { ports[it] = link }
    } catch (e: Exception) {
        Log.w(TAG, "cannot open", e)
        error = e.message ?: e.toString()
        0
    }

    private fun openPort(name: String, index: Int, baud: Int): Port {
        val device = usb().deviceList[name] ?: throw Exception("the device is not plugged in")
        val port = driver(device)?.ports?.getOrNull(index) ?: throw Exception("the device has no such port")
        val connection = usb().openDevice(device) ?: throw Exception("Android does not allow it")
        try {
            port.open(connection)
            port.setParameters(baud, 8, UsbSerialPort.STOPBITS_1, UsbSerialPort.PARITY_NONE)
            // As Linux does when it opens a port. Some adapters send nothing without. DTR goes first:
            // RTS on its own would reset an ESP32.
            try { port.dtr = true; port.rts = true } catch (e: Exception) { Log.w(TAG, "no DTR or RTS: $e") }
        } catch (e: Exception) {
            try { port.close() } catch (_: Exception) { connection.close() }
            throw e
        }
        return Port(port)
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
    fun send(id: Int, data: ByteArray): Boolean = ports[id]?.send(data) ?: false

    @UsedByGodot
    fun close(id: Int) {
        ports.remove(id)?.close()
    }

    // An SR18 is still being told to stop, or live.
    @UsedByGodot
    fun isStopping(): Boolean = Sr18.running

    // ---- the phone's camera, see PhoneCamera
    @Volatile private var camera: PhoneCamera? = null
    @Volatile private var asking = false

    // The cameras on the back: id -> {focal, wide (degrees), widest (the part of it that sees
    // clearly more, or ""), widest_wide}
    @UsedByGodot
    fun cameras(): Dictionary {
        val out = Dictionary()
        try {
            val manager = PhoneCamera.manager(context!!)
            for (id in manager.cameraIdList) {
                val it = manager.getCameraCharacteristics(id)
                if (it.get(CameraCharacteristics.LENS_FACING) != CameraMetadata.LENS_FACING_BACK) continue
                val about = describe(it)
                val parts = if (android.os.Build.VERSION.SDK_INT >= 28) it.physicalCameraIds else emptySet()
                val widest = parts.associateWith { part -> describe(manager.getCameraCharacteristics(part))["wide"] as Int }
                    .filterValues { wide -> wide > about["wide"] as Int + 10 }.maxByOrNull { part -> part.value }
                about["widest"] = widest?.key ?: ""
                about["widest_wide"] = widest?.value ?: 0
                out[id] = about
            }
        } catch (e: Exception) { Log.w(TAG, "cannot list the cameras", e) }
        return out
    }

    private fun describe(about: CameraCharacteristics): Dictionary {
        val lens = PhoneCamera.lens(about)
        val out = Dictionary()
        out["focal"] = lens.focal
        out["wide"] = Math.toDegrees(2 * Math.atan(WIDTH / 2 / lens.focal)).toInt()
        return out
    }

    @UsedByGodot
    fun isCameraAllowed(): Boolean = context!!.checkSelfPermission(CAMERA) == PackageManager.PERMISSION_GRANTED

    // Android's question is on the screen.
    @UsedByGodot
    fun isAskingForCamera(): Boolean = asking

    @UsedByGodot
    fun askForCamera() {
        asking = true
        runOnUiThread { activity!!.requestPermissions(arrayOf(CAMERA), CAMERA_QUESTION) }
    }

    override fun onMainRequestPermissionsResult(code: Int, permissions: Array<out String>?, results: IntArray?) {
        if (code == CAMERA_QUESTION) asking = false
    }

    // Returns "" or what is wrong. Later on cameraError() tells.
    @UsedByGodot
    fun openCamera(id: String, part: String): String = try {
        closeCamera()
        PhoneCamera(context!!, id, part, ::displayDegrees).also { camera = it }.start()
        ""
    } catch (e: Exception) {
        Log.w(TAG, "cannot open the camera", e)
        camera?.neverOpened()
        closeCamera()
        e.message ?: e.toString()
    }

    @Suppress("DEPRECATION")
    private fun displayDegrees(): Int = (activity?.windowManager?.defaultDisplay?.rotation ?: 0) * 90

    @UsedByGodot
    fun isCameraOpen(): Boolean = camera != null

    @UsedByGodot
    fun cameraError(): String = camera?.error ?: ""

    // The newest picture, or nothing if there is none since the last call.
    @UsedByGodot
    fun takePicture(): Dictionary {
        val out = Dictionary()
        val picture = camera?.take() ?: return out
        out["rgba"] = picture.rgba
        out["width"] = WIDTH
        out["height"] = HEIGHT
        out["focal"] = picture.lens.focal
        out["middle_x"] = picture.lens.middleX
        out["middle_y"] = picture.lens.middleY
        out["age_ms"] = PhoneCamera.ageMs(picture)
        return out
    }

    @UsedByGodot
    fun closeCamera() {
        camera?.close()
        camera = null
    }

    // Android does not let an app look on from the background.
    override fun onMainPause() = closeCamera()

    override fun onMainDestroy() {
        closeCamera()
        ports.keys.toList().forEach { close(it) }
    }
}
