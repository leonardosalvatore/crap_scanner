// The SR18 helper of sr18/bridge.cpp, running on a thread of the app. Four pipes connect it: the
// sensor's two ports, the viewer's commands and the frames for the viewer.
package org.crapscanner.usb

import android.os.ParcelFileDescriptor
import android.system.Os
import android.util.Log
import com.hoho.android.usbserial.driver.UsbSerialPort
import java.io.ByteArrayOutputStream
import java.io.FileInputStream
import java.io.FileOutputStream
import kotlin.concurrent.thread

private const val TAG = "Sr18"
private const val PIPE_BYTES = 1 shl 20  // of the data port: over three seconds of it
private const val MAX_WAITING = 8 shl 20  // frames kept for a viewer that is busy, before the helper has to wait
private const val F_SETPIPE_SZ = 1031

// data and commands are the sensor's ports, already open, or null for a simulation.
class Sr18(args: Array<String>, private val data: Port?, private val commands: Port?, log: String) : Link {
    private external fun run(args: Array<String>, input: Int, output: Int, rx: Int, tx: Int, log: String): Int

    companion object {
        init { System.loadLibrary("sr18") }
        private var last: Thread? = null  // it goes on after close(), until the sensor has stopped
        val running get() = last?.isAlive ?: false
    }

    private val inbox = ByteArrayOutputStream()
    private val lock = Object()
    @Volatile private var closed = false
    @Volatile override var alive = true
    override val lost get() = data?.lost ?: 0L
    private val toHelper: FileOutputStream

    init {
        val (inRead, inWrite) = ParcelFileDescriptor.createPipe()
        val (outRead, outWrite) = ParcelFileDescriptor.createPipe()
        toHelper = ParcelFileDescriptor.AutoCloseOutputStream(inWrite)
        var rx = -1
        var tx = -1
        if (data != null && commands != null) {
            val (rxRead, rxWrite) = ParcelFileDescriptor.createPipe()
            val (txRead, txWrite) = ParcelFileDescriptor.createPipe()
            try { Os.fcntlInt(rxWrite.fileDescriptor, F_SETPIPE_SZ, PIPE_BYTES) } catch (e: Exception) { Log.w(TAG, "small pipe: $e") }
            rx = rxRead.detachFd()
            tx = txWrite.detachFd()
            data.forward(ParcelFileDescriptor.AutoCloseOutputStream(rxWrite))
            thread(name = "sr18 commands") { sendCommands(ParcelFileDescriptor.AutoCloseInputStream(txRead)) }
        }
        val input = inRead.detachFd()
        val output = outWrite.detachFd()
        thread(name = "sr18 frames") { readFrames(ParcelFileDescriptor.AutoCloseInputStream(outRead)) }
        val before = last
        last = thread(name = "sr18") {
            before?.join()
            val result = try { run(args, input, output, rx, tx, log) } finally {
                data?.close()
                commands?.close()
            }
            Log.i(TAG, "ended with $result")
        }
    }

    private fun sendCommands(from: FileInputStream) = from.use {
        val buffer = ByteArray(4096)
        try {
            while (true) {
                val n = it.read(buffer)
                if (n <= 0) break
                commands!!.send(buffer.copyOf(n))
            }
        } catch (e: Exception) { Log.i(TAG, "no more commands: $e") }
    }

    private fun readFrames(from: FileInputStream) = from.use {
        val buffer = ByteArray(1 shl 16)
        try {
            while (true) {
                val n = it.read(buffer)
                if (n <= 0) break
                synchronized(lock) {
                    while (inbox.size() > MAX_WAITING && !closed) lock.wait()
                    if (!closed) inbox.write(buffer, 0, n)
                }
            }
        } catch (e: Exception) { Log.i(TAG, "no more frames: $e") }
        alive = false
    }

    override fun take(): ByteArray = synchronized(lock) {
        inbox.toByteArray().also { inbox.reset(); lock.notifyAll() }
    }

    override fun send(bytes: ByteArray): Boolean =
        try { toHelper.write(bytes); true } catch (e: Exception) { false }

    // The helper stops the sensor after this, by itself.
    override fun close() {
        send("X\n".toByteArray())
        synchronized(lock) { closed = true; inbox.reset(); lock.notifyAll() }
        try { toHelper.close() } catch (_: Exception) {}
    }
}
