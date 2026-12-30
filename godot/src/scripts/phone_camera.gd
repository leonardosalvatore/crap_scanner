# The phone's back camera, for the colours of what the SR18 measures. Only on Android, through
# PhoneCamera.kt in android/usb_serial.
#
# Call run() for as long as it is needed: it asks the user, opens the camera and fetches pictures.
class_name PhoneCamera
extends RefCounted

const RETRY_MS := 2000

var plugin: Object = UsbPort.plugin_or_null()  # tests put their own here
var view := CameraView.new(0.0)  # level with the sensor, until there is a setup for it
var message := ""  # what is wrong, fit to show in the UI
var pictures := 0  # that have arrived
var age_ms := 0  # of the last one when it did

var wide := false:  # use the wide-angle one
	set(on):
		if on == wide:
			return
		wide = on
		if _on:
			plugin.closeCamera()  # run() opens the other one
			_tried_at = Time.get_ticks_msec() - RETRY_MS

var _on := false
var _asked := false
var _tried_at := -RETRY_MS
var _latest := {}


func exists() -> bool:
	return plugin != null and not plugin.cameras().is_empty()


func has_wide() -> bool:
	return exists() and plugin.cameras().values()[0].get("widest", "") != ""


func is_on() -> bool:
	return _on


# Android's question is on the screen, which also pauses the app.
func is_waiting() -> bool:
	return _on and plugin.isAskingForCamera()


# Flipped as in CameraView.
func run(flipped := false) -> void:
	if not _on:
		if not exists():
			return
		_on = true
		_asked = false
		_tried_at = Time.get_ticks_msec() - RETRY_MS
		message = ""
	if not plugin.isCameraAllowed():
		if not _asked:
			_asked = true
			plugin.askForCamera()
		message = "waiting for the camera" if plugin.isAskingForCamera() else "Android does not allow the camera"
		return
	var error: String = plugin.cameraError()
	if error != "":
		plugin.closeCamera()
		message = error
	if not plugin.isCameraOpen():
		if Time.get_ticks_msec() - _tried_at >= RETRY_MS:
			_tried_at = Time.get_ticks_msec()
			var cameras: Dictionary = plugin.cameras()
			var id: String = cameras.keys()[0]  # the main one comes first
			error = plugin.openCamera(id, cameras[id].get("widest", "") if wide else "")
			if error != "":
				message = error
		return
	var got: Dictionary = plugin.takePicture()
	if got.is_empty():
		return
	message = ""
	pictures += 1
	age_ms = got["age_ms"]
	view.focal = got["focal"]
	view.middle = Vector2(got["middle_x"], got["middle_y"])
	if flipped:
		view.middle = Vector2(CameraView.SIZE) - view.middle  # as maker() turns the picture
	_latest = got


func stop() -> void:
	if _on:
		plugin.closeCamera()
	_on = false
	_latest = {}


# What adds the newest picture to the next packet with points, once. Safe on any thread.
#
# The phone turns its picture upright. With camera and sensor hanging upside down together, it has to
# be as the camera sees it, see CameraView.to_picture.
func maker(flipped: bool) -> Callable:
	var from := _latest
	return func(pkt: Dictionary):
		if from.is_empty() or from.has("used") or not pkt["type"] in [NovaProtocol.TURN, NovaProtocol.POINTS]:
			return
		from["used"] = true
		var image := Image.create_from_data(from["width"], from["height"], false, Image.FORMAT_RGBA8, from["rgba"])
		if flipped:
			image.rotate_180()
		image.generate_mipmaps()
		pkt["picture"] = image
