# Ties the serial port, the frame decoder and the cloud together, and drives the control panel.
extends Node

const POLL_HINT := "Pick a port, then Connect."
# Explicit start and stop rather than the firmware's 's' toggle, so a stream left running by a
# viewer that crashed cannot put the button and the scanner out of step.
const CMD_START := "S"
const CMD_STOP := "X"
const ALIVE_CHECK_MS := 500

@onready var cloud: Node = %Cloud
@onready var sensor: Node3D = %Sensor
@onready var camera: Camera3D = %Camera
@onready var port_list: OptionButton = %PortList
@onready var connect_button: Button = %ConnectButton
@onready var stream_button: Button = %StreamButton
@onready var render_list: OptionButton = %RenderList
@onready var colour_list: OptionButton = %ColourList
@onready var shapes: Node3D = %Shapes
@onready var find_button: Button = %FindButton
@onready var hide_button: Button = %HideButton
@onready var shape_list: RichTextLabel = %ShapeList
@onready var status: RichTextLabel = %Status

var _port := SerialPort.new()
var _proto := NovaProtocol.new()
var _ports: Array[Dictionary] = []
var _streaming := false
var _lost := false  # the port went away by itself, rather than through Disconnect
var _alive_at := 0
var _sensor_pos := Vector3.ZERO
var _scan_hz := 0.0
var _flags := 0
var _last_frame_ms := 0
var _rate := 0.0
var _rate_count := 0
var _rate_at := 0


func _ready() -> void:
	render_list.item_selected.connect(_on_render_selected)
	colour_list.item_selected.connect(_on_colour_selected)
	connect_button.pressed.connect(_on_connect_pressed)
	stream_button.pressed.connect(_on_stream_pressed)
	%RefreshButton.pressed.connect(refresh_ports)
	%ClearButton.pressed.connect(_on_clear_pressed)
	%ResetViewButton.pressed.connect(camera.reset)
	find_button.pressed.connect(_on_find_pressed)
	hide_button.toggled.connect(_on_hide_toggled)
	shapes.finished.connect(_on_shapes_found)
	_clear_shapes()
	refresh_ports()
	_update_buttons()


func _exit_tree() -> void:
	_disconnect()


func _disconnect() -> void:
	if _streaming and _port.is_open():
		_port.send(CMD_STOP)
	_streaming = false
	_port.close()


func refresh_ports() -> void:
	var was := ""
	if port_list.selected >= 0 and port_list.selected < _ports.size():
		was = _ports[port_list.selected]["path"]
	_ports = SerialPort.list()
	port_list.clear()
	for p in _ports:
		port_list.add_item(p["label"])
	# The scanner announces itself as an Espressif USB JTAG device, so preselect it.
	var pick := 0
	for i in _ports.size():
		if _ports[i]["path"] == was:
			pick = i
			break
		if "Espressif" in _ports[i]["label"]:
			pick = i
	if not _ports.is_empty():
		port_list.select(pick)
	_update_buttons()


func _on_connect_pressed() -> void:
	if _port.is_open():
		_disconnect()
		_update_buttons()
		return
	if port_list.selected < 0 or port_list.selected >= _ports.size():
		return
	var err := _port.open(_ports[port_list.selected]["path"])
	if err != "":
		status.text = "[color=#ff8080]%s[/color]" % err
		return
	_proto = NovaProtocol.new()
	_lost = false
	_update_buttons()


# The firmware only speaks binary once it has been told to, and it then silences the
# human-readable log so the port carries nothing but frames.
func _on_stream_pressed() -> void:
	if not _port.is_open():
		return
	_port.send(CMD_STOP if _streaming else CMD_START)
	_streaming = not _streaming
	_update_buttons()


func _clear_shapes() -> void:
	shapes.clear()
	shape_list.text = ""
	shape_list.hide()
	find_button.text = "Find shapes"
	find_button.disabled = false
	hide_button.disabled = true


func _on_find_pressed() -> void:
	find_button.text = "Looking..."
	find_button.disabled = true
	shapes.find(cloud.points(), cloud.normals(), cloud.voxel_size())


func _on_shapes_found(lines: PackedStringArray) -> void:
	find_button.text = "Find shapes"
	find_button.disabled = false
	hide_button.disabled = lines.is_empty()
	hide_button.button_pressed = false
	shape_list.text = "\n".join(lines) if not lines.is_empty() else "[color=#909090]no shapes recognised[/color]"
	shape_list.show()


func _on_hide_toggled(hidden: bool) -> void:
	shapes.visible = not hidden
	hide_button.text = "Show shapes" if hidden else "Hide shapes"


func _on_clear_pressed() -> void:
	cloud.clear()
	_clear_shapes()
	if _port.is_open():
		_port.send("c")


func _on_render_selected(index: int) -> void:
	cloud.set_render_mode(index as int)


func _on_colour_selected(index: int) -> void:
	cloud.set_colour_mode(index as int)


func _update_buttons() -> void:
	var open := _port.is_open()
	connect_button.text = "Disconnect" if open else "Connect"
	stream_button.text = "Stop stream" if _streaming else "Start stream"
	stream_button.disabled = not open
	port_list.disabled = open
	%RefreshButton.disabled = open


func _process(_delta: float) -> void:
	if _port.is_open():
		_proto.feed(_port.take())
		while true:
			var pkt := _proto.next()
			if pkt.is_empty():
				break
			_handle(pkt)
		_check_alive()
	_update_status()


# Unplugging the scanner ends the serial reader. Drop the port when that happens, keeping the cloud.
func _check_alive() -> void:
	var now := Time.get_ticks_msec()
	if now - _alive_at < ALIVE_CHECK_MS:
		return
	_alive_at = now
	if _port.is_alive():
		return
	_lost = true
	_streaming = false
	_port.close()
	refresh_ports()


func _handle(pkt: Dictionary) -> void:
	match pkt["type"]:
		NovaProtocol.HELLO:
			cloud.configure(pkt["voxel_mm"])
		NovaProtocol.CLEAR:
			cloud.clear()
			_clear_shapes()
		NovaProtocol.POSE:
			_sensor_pos = NovaProtocol.to_godot(pkt["pos"])
			_scan_hz = pkt["scan_hz"]
			_flags = pkt["flags"]
			sensor.global_position = _sensor_pos
			var fwd: Vector3 = NovaProtocol.dir_to_godot(pkt["forward"])
			var up: Vector3 = NovaProtocol.dir_to_godot(pkt["up"])
			# The sensor marker's own -Z is the beam, matching how look_at orients a Node3D.
			if fwd.length() > 0.5:
				sensor.look_at(_sensor_pos + fwd, up if up.length() > 0.5 else Vector3.UP)
		NovaProtocol.POINTS:
			var n: int = pkt["count"]
			var expected: int = cloud.count + cloud.dropped
			if pkt["first"] > expected:
				cloud.dropped += pkt["first"] - expected
			cloud.add_points(pkt["data"], n, _sensor_pos)
			_rate_count += n
			_last_frame_ms = Time.get_ticks_msec()


func _update_status() -> void:
	var now := Time.get_ticks_msec()
	if now - _rate_at >= 500:
		_rate = _rate_count * 1000.0 / maxf(now - _rate_at, 1)
		_rate_count = 0
		_rate_at = now

	var lines: Array[String] = []
	if not _port.is_open():
		if _lost:
			lines.append("[color=#ff8080]scanner disconnected[/color]")
		else:
			lines.append("[color=#909090]not connected[/color]")
		lines.append("[color=#707070]%s[/color]" % POLL_HINT)
	elif not _streaming:
		lines.append("[color=#ffc040]connected, not streaming[/color]")
		lines.append("[color=#707070]press Start stream[/color]")
	else:
		var live := now - _last_frame_ms < 3000
		lines.append("[color=#60d080]streaming[/color]" if live else "[color=#ffc040]no points yet[/color]")
		lines.append("points  %s" % _grouped(cloud.count))
		lines.append("rate    %.0f /s      scan %.1f Hz" % [_rate, _scan_hz])
		var state: Array[String] = []
		if _flags & NovaProtocol.FLAG_RECORDING == 0:
			state.append("paused")
		if _flags & NovaProtocol.FLAG_DEDUP:
			state.append("dedup")
		if _flags & NovaProtocol.FLAG_TRACKING:
			state.append("tracking")
		if _flags & NovaProtocol.FLAG_STILL:
			state.append("still")
		if not state.is_empty():
			lines.append("[color=#909090]%s[/color]" % " ".join(state))
		if cloud.is_building():
			lines.append("[color=#909090]building surface[/color]")
		if cloud.dropped > 0:
			lines.append("[color=#ffc040]%s points missed[/color]" % _grouped(cloud.dropped))
		if cloud.is_full():
			lines.append("[color=#ff8080]viewer full[/color]")
		if _proto.bad_crc > 0:
			lines.append("[color=#ffc040]%d bad frames[/color]" % _proto.bad_crc)
	status.text = "\n".join(lines)


static func _grouped(n: int) -> String:
	var s := str(n)
	var out := ""
	for i in s.length():
		if i > 0 and (s.length() - i) % 3 == 0:
			out += " "
		out += s[i]
	return out
