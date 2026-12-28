# Ties the serial port, the frame decoder and the cloud together, and drives the control panel.
extends Node

const POLL_HINT := "Pick a port, then Connect."
# Connecting starts the stream and disconnecting stops it. The firmware only speaks binary once it
# has been told to, and then silences its readable log. Explicit commands rather than its 's'
# toggle, so a stream left running by a viewer that crashed is not switched off by connecting.
const CMD_START := "S"
const CMD_STOP := "X"
const ALIVE_CHECK_MS := 500
const START_RETRY_MS := 1500  # ask again if the scanner has not answered, e.g. still booting

@onready var cloud: Node = %Cloud
@onready var sensor: Node3D = %Sensor
@onready var auto_camera: Camera3D = %AutoCamera
@onready var sensor_camera: Camera3D = %SensorCamera
@onready var port_list: OptionButton = %PortList
@onready var connect_button: Button = %ConnectButton
@onready var render_buttons: Array[Node] = %RenderRow.get_children()  # one per Cloud.Render mode
@onready var colour_buttons: Array[Node] = %ColourGrid.get_children()  # one per Cloud.Colour mode
@onready var status: RichTextLabel = %Status

var _port := SerialPort.new()
var _proto := NovaProtocol.new()
var _ports: Array[Dictionary] = []
var _streaming := false  # the scanner has answered the start command
var _asked_at := 0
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
	for i in render_buttons.size():
		(render_buttons[i] as Button).pressed.connect(_on_render_selected.bind(i))
	for i in colour_buttons.size():
		(colour_buttons[i] as Button).pressed.connect(_on_colour_selected.bind(i))
	%NetButton.toggled.connect(cloud.show_net)
	%RaysButton.toggled.connect(%Aim.show_rays)
	%SpotsButton.toggled.connect(%Aim.show_spots)
	%RangeButton.toggled.connect(%RangeRings.set_visible)
	connect_button.pressed.connect(_on_connect_pressed)
	%RefreshButton.pressed.connect(refresh_ports)
	%ClearButton.pressed.connect(_on_clear_pressed)
	%ResetViewButton.pressed.connect(_on_reset_view_pressed)
	%CameraButton.toggled.connect(func(on: bool): auto_camera.animate = on)
	auto_camera.taken_over.connect(%CameraButton.set_pressed_no_signal.bind(false))
	auto_camera.sensor = sensor
	auto_camera.cloud = cloud
	sensor_camera.sensor = sensor
	%Aim.camera = sensor_camera
	%Aim.cloud = cloud
	%RangeRings.sensor = sensor
	%RangeRings.cloud = cloud
	# Both views look into the same world, and the window itself has nothing to draw in 3D.
	var world := get_viewport().find_world_3d()
	for view: SubViewport in [auto_camera.get_parent(), sensor_camera.get_parent()]:
		view.world_3d = world
	get_viewport().disable_3d = true
	# The arrow keys belong to the camera. A focused button would take them to move the focus.
	for b: Node in %Panel.find_children("*", "BaseButton", true, false):
		b.focus_mode = Control.FOCUS_NONE
	refresh_ports()
	_update_buttons()


func _exit_tree() -> void:
	_disconnect()


func _disconnect() -> void:
	if _port.is_open():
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
	_start()
	_update_buttons()


func _start() -> void:
	_asked_at = Time.get_ticks_msec()
	_port.send(CMD_START)


func _on_clear_pressed() -> void:
	cloud.clear()
	if _port.is_open():
		_port.send("c")


func _on_render_selected(index: int) -> void:
	cloud.set_render_mode(index as int)
	# The buttons are a group, so lighting one up puts the others out. R comes through here too.
	(render_buttons[index] as Button).button_pressed = true


func _on_colour_selected(index: int) -> void:
	cloud.set_colour_mode(index as int)
	(colour_buttons[index] as Button).button_pressed = true


# R goes through the render modes and C through the colours, as picking the next one along.
func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo or event.get_modifiers_mask() != 0:
		return
	match event.keycode:
		KEY_R:
			_on_render_selected((cloud.render_mode + 1) % render_buttons.size())
		KEY_C:
			_on_colour_selected((cloud.colour_mode + 1) % colour_buttons.size())


func _on_reset_view_pressed() -> void:
	%CameraButton.button_pressed = true
	sensor_camera.zoom = 1.0


func _update_buttons() -> void:
	var open := _port.is_open()
	connect_button.text = "Disconnect" if open else "Connect"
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
		if not _streaming and Time.get_ticks_msec() - _asked_at > START_RETRY_MS:
			_start()
		_check_alive()
	_update_status()
	_update_legend()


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
			_streaming = true
			cloud.configure(pkt["voxel_mm"], pkt["voxel_near_mm"], pkt["voxel_levels"])
		NovaProtocol.CLEAR:
			cloud.clear()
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


func _update_legend() -> void:
	var ends: PackedStringArray = cloud.legend()
	%LegendLow.text = ends[0]
	%LegendHigh.text = ends[1] if ends.size() > 1 else ""
	%LegendStrip.visible = ends.size() > 1
	%LegendStrip.material.set_shader_parameter("mode", cloud.colour_mode)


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
		lines.append("[color=#ffc040]connected, waiting for the scanner[/color]")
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
