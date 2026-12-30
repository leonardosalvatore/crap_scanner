# A serial port on Android, through the plugin in android/usb_serial. Same methods as SerialPort, so
# main.gd treats both alike.
#
# Android asks the user before an app may use a USB device, and the answer takes as long as it takes.
# So open() succeeds at once, and the port itself opens as soon as the user has agreed.
class_name UsbPort
extends RefCounted

const BAUD := 115200
const ANSWER_MS := 60000  # longest wait for the user

var path := ""  # the device's name and the number of the port on it: /dev/bus/usb/001/002#0
var last_path := ""
var plugin: Object = plugin_or_null()  # tests put their own here

var _id := 0  # the plugin's number for the port, 0 until it is open
var _asked_at := 0
var _failed := false
var _unsent := PackedByteArray()  # commands given while waiting for the user


static func plugin_or_null() -> Object:
	return Engine.get_singleton("UsbSerial") if Engine.has_singleton("UsbSerial") else null


static func list(from: Object = plugin_or_null()) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if from == null:
		return out
	var devices: Dictionary = from.list()
	for name: String in devices:
		var about: Dictionary = devices[name]
		for i in int(about["ports"]):
			var label: String = about["label"]
			out.append({"path": "%s#%d" % [name, i], "label": label if about["ports"] == 1 else "%s, port %d" % [label, i + 1]})
	out.sort_custom(func(a, b): return a["label"] < b["label"])
	return out


func is_open() -> bool:
	return path != ""


# Android has yet to ask the user, or the user to answer.
func is_waiting() -> bool:
	return path != "" and _id == 0 and not _failed


# False once the device is unplugged, or the user said no.
func is_alive() -> bool:
	if path == "" or _failed:
		return false
	_try()
	if _id != 0:
		return plugin.isAlive(_id)
	return not _failed


func open(port_path: String) -> String:
	close()
	if plugin == null:
		return "the app was built without its USB plugin"
	if not plugin.isPlugged(_device(port_path)):
		return "the device is not plugged in"
	path = port_path
	last_path = port_path
	_failed = false
	_unsent = PackedByteArray()
	_asked_at = Time.get_ticks_msec()
	if plugin.isAllowed(_device(path)):
		_try()
		if _failed:
			path = ""
			return plugin.error()
	else:
		plugin.ask(_device(path))
	return ""


func reopen() -> String:
	return open(last_path)


func close() -> void:
	if _id != 0:
		plugin.close(_id)
	_id = 0
	path = ""


func take() -> PackedByteArray:
	if path != "":
		_try()
	return plugin.take(_id) if _id != 0 else PackedByteArray()


func send(text: String) -> void:
	if path == "":
		return
	if _id == 0:
		_unsent = text.to_ascii_buffer()  # only the last one: the viewer repeats itself
	else:
		plugin.send(_id, text.to_ascii_buffer())


static func _device(port_path: String) -> String:
	return port_path.get_slice("#", 0)


func _open() -> int:
	return plugin.open(_device(path), int(path.get_slice("#", 1)), BAUD)


# Opens the port if the user has agreed by now.
func _try() -> void:
	if _id != 0 or _failed:
		return
	if not plugin.isAllowed(_device(path)):
		_failed = not plugin.isPlugged(_device(path)) or Time.get_ticks_msec() - _asked_at > ANSWER_MS
		return
	_id = _open()
	_failed = _id == 0
	if _id != 0 and not _unsent.is_empty():
		plugin.send(_id, _unsent)
		_unsent = PackedByteArray()
