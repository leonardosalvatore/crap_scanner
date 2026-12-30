# The SR18 on Android. As Sr18Port, but the helper runs inside the app, see android/usb_serial.
class_name Sr18UsbPort
extends UsbPort

const ADAPTER := "1a86:55de"

var options := {}  # name -> value, the helper's own names
var last_args := []  # as Sr18Port.launch was given, for a simulation


static func list(from: Object = plugin_or_null()) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if from == null:
		return out
	var devices: Dictionary = from.list()
	for name: String in devices:
		if devices[name]["id"] == ADAPTER:
			out.append({"path": name, "label": devices[name]["label"]})
	return out


func open(port_path: String) -> String:
	last_args = []
	return super(port_path)


# Starts the helper without a sensor.
func launch(args: Array) -> String:
	close()
	if plugin == null:
		return "the app was built without its USB plugin"
	path = "simulation"
	last_path = path
	last_args = args.duplicate()
	_failed = false
	_id = _start("", args)
	if _id == 0:
		path = ""
		return plugin.error()
	return ""


func reopen() -> String:
	return launch(last_args) if not last_args.is_empty() else super()


func send(text: String) -> void:
	if _id != 0:
		plugin.send(_id, (text + "\n").to_ascii_buffer())


func set_option(name: String, value: int) -> void:
	options[name] = value  # which is also what it starts with, should it not be open yet
	send("%s %d" % [name, value])


func _open() -> int:
	return _start(path, [])


func _start(device: String, args: Array) -> int:
	var all := PackedStringArray(args)
	for name: String in options:
		all.append_array(["--" + name, str(options[name])])
	return plugin.openSr18(device, all, ProjectSettings.globalize_path(Sr18Port.LOG))
