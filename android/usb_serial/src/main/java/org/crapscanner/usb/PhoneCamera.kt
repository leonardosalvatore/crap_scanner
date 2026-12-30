// Small pictures from the phone's back camera, for the colours of the SR18's points. UsbSerial hands
// them to the viewer, where godot/src/scripts/phone_camera.gd uses them.
//
// Everything but take() happens on a thread of its own.
package org.crapscanner.usb

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.params.OutputConfiguration
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Log

private const val TAG = "PhoneCamera"
const val WIDTH = 640
const val HEIGHT = 480
private const val APART_MS = 95  // between two pictures: the SR18 makes five turns a second

// How a camera sees, in pixels of a picture of WIDTH x HEIGHT.
class Lens(val focal: Double, val middleX: Double, val middleY: Double)

// rgba is upright and time that of the exposure, on the clock of SystemClock.elapsedRealtimeNanos.
class Picture(val rgba: ByteArray, val time: Long, val lens: Lens)

// part is one of the cameras that id is made of, such as the wide-angle one, or "" to leave it to Android.
class PhoneCamera(private val context: Context, private val id: String, private val part: String, private val displayDegrees: () -> Int) {
    private val thread = HandlerThread("camera").apply { start() }
    private val handler = Handler(thread.looper)
    private val about = manager(context).getCameraCharacteristics(part.ifEmpty { id })
    private val lens = lens(about)
    private val sensorDegrees = about.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
    private val reader = ImageReader.newInstance(WIDTH, HEIGHT, ImageFormat.YUV_420_888, 3)
    private var device: CameraDevice? = null
    private var latest: Picture? = null  // that nobody has taken yet
    private var last = 0L
    private var closed = false
    @Volatile private var opening = false  // Android has yet to call back
    @Volatile var error = ""  // why it ended by itself

    @SuppressLint("MissingPermission")  // UsbSerial checks that
    fun start() {
        reader.setOnImageAvailableListener({ onImage() }, handler)
        opening = true
        manager(context).openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(camera: CameraDevice) {
                opening = false
                if (closed) { camera.close(); thread.quitSafely(); return }
                device = camera
                try { stream(camera) } catch (e: Exception) { fail("the camera does not start: ${e.message}") }
            }
            override fun onDisconnected(camera: CameraDevice) { opening = false; camera.close(); fail("another app took the camera"); if (closed) thread.quitSafely() }
            override fun onError(camera: CameraDevice, code: Int) { opening = false; camera.close(); fail("the camera failed, code $code"); if (closed) thread.quitSafely() }
        }, handler)
    }

    @Suppress("DEPRECATION")  // what replaces it needs a newer Android than the app does
    private fun stream(camera: CameraDevice) {
        val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
        request.addTarget(reader.surface)
        val output = OutputConfiguration(reader.surface)
        if (Build.VERSION.SDK_INT >= 28) {
            if (part != "") output.setPhysicalCameraId(part)
            // Straight lines stay straight, which a wide lens would bend
            val modes = about.get(CameraCharacteristics.DISTORTION_CORRECTION_AVAILABLE_MODES) ?: IntArray(0)
            if (CaptureRequest.DISTORTION_CORRECTION_MODE_FAST in modes)
                request.set(CaptureRequest.DISTORTION_CORRECTION_MODE, CaptureRequest.DISTORTION_CORRECTION_MODE_FAST)
        }
        camera.createCaptureSessionByOutputConfigurations(listOf(output), object : CameraCaptureSession.StateCallback() {
            override fun onConfigured(session: CameraCaptureSession) {
                if (closed) return
                try { session.setRepeatingRequest(request.build(), null, handler) } catch (e: Exception) { fail("the camera does not start: ${e.message}") }
            }
            override fun onConfigureFailed(session: CameraCaptureSession) = fail("the camera has no small pictures")
        }, handler)
    }

    private fun fail(why: String) {
        Log.w(TAG, why)
        error = why
    }

    private fun onImage() {
        val image = (try { reader.acquireLatestImage() } catch (e: Exception) { null }) ?: return
        image.use {
            if (it.timestamp - last < APART_MS * 1_000_000L) return
            last = it.timestamp
            // The picture comes as the sensor lies in the phone. Held sideways that is upright or upside down.
            val turned = (sensorDegrees - displayDegrees() + 360) % 360 == 180
            val rgba = toRgba(it, turned)
            val seen = if (turned) Lens(lens.focal, WIDTH - lens.middleX, HEIGHT - lens.middleY) else lens
            synchronized(this) { latest = Picture(rgba, last, seen) }
        }
    }

    // The newest picture, once.
    fun take(): Picture? = synchronized(this) { latest.also { latest = null } }

    fun neverOpened() { opening = false }

    fun close() {
        handler.post {
            closed = true
            try { device?.close() } catch (_: Exception) {}
            reader.close()
            if (!opening) thread.quitSafely()  // or else onOpened has to close what it gets
        }
    }

    companion object {
        fun manager(context: Context) = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager

        // From the calibration at the factory, or else from the size of the sensor.
        fun lens(about: CameraCharacteristics): Lens {
            val area = about.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)!!
            // The picture is as much of the sensor as fits its shape, from the middle
            val scale = maxOf(WIDTH.toDouble() / area.width(), HEIGHT.toDouble() / area.height())
            val left = (area.width() * scale - WIDTH) / 2
            val top = (area.height() * scale - HEIGHT) / 2
            val own = if (Build.VERSION.SDK_INT >= 28) about.get(CameraCharacteristics.LENS_INTRINSIC_CALIBRATION) else null
            if (own != null && own[0] > 0) return Lens(own[0] * scale, own[2] * scale - left, own[3] * scale - top)
            val size = about.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)!!
            val focal = about.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)!![0]
            return Lens(focal / size.width * area.width() * scale, WIDTH / 2.0, HEIGHT / 2.0)
        }

        private fun toRgba(image: Image, turned: Boolean): ByteArray {
            val (y, u, v) = image.planes.map { p -> ByteArray(p.buffer.remaining()).also { p.buffer.get(it) } }
            val yRow = image.planes[0].rowStride
            val uvRow = image.planes[1].rowStride
            val uvStep = image.planes[1].pixelStride
            val out = ByteArray(WIDTH * HEIGHT * 4)
            var at = if (turned) out.size - 4 else 0
            val step = if (turned) -4 else 4
            for (row in 0 until HEIGHT) for (col in 0 until WIDTH) {
                val c = (row shr 1) * uvRow + (col shr 1) * uvStep
                val light = (y[row * yRow + col].toInt() and 255) shl 10
                val blue = (u[c].toInt() and 255) - 128
                val red = (v[c].toInt() and 255) - 128
                out[at] = ((light + 1436 * red) shr 10).coerceIn(0, 255).toByte()
                out[at + 1] = ((light - 352 * blue - 731 * red) shr 10).coerceIn(0, 255).toByte()
                out[at + 2] = ((light + 1815 * blue) shr 10).coerceIn(0, 255).toByte()
                out[at + 3] = -1
                at += step
            }
            return out
        }

        fun ageMs(picture: Picture): Int = ((SystemClock.elapsedRealtimeNanos() - picture.time) / 1_000_000).toInt()
    }
}
