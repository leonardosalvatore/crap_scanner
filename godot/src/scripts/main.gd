# Ties the sensor's port, the frame decoder and the cloud together, and drives the control panel.
extends Node

const POLL_HINT := "Pick a port, then Connect."
# Connecting starts the stream and disconnecting stops it. The firmware only speaks binary once it
# has been told to, and then silences its readable log. Explicit commands rather than its 's'
# toggle, so a stream left running by a viewer that crashed is not switched off by connecting.
const CMD_START := "S"
const CMD_STOP := "X"
const ALIVE_CHECK_MS := 500
const START_RETRY_MS := 1500  # ask again if the scanner has not answered, e.g. still booting
const SETTINGS := "user://settings.cfg"
# What the SR18's lists offer.
const RANGES_M: Array[int] = [5, 10, 20, 30, 50]
const VOXELS_MM: Array[int] = [25, 50, 100, 200]
const SR18_DEFAULTS := {"range": 50, "voxel": 50, "flip": 0, "dirty": 1, "latest": 1}  # as in sr18/bridge.cpp
const FAULT_LEVELS := {1: "warning", 2: "SHUT DOWN", 3: "standby"}

@onready var cloud: Node = %Cloud
@onready var sensor: Node3D = %Sensor
@onready var auto_camera: Camera3D = %AutoCamera
@onready var sensor_camera: Camera3D = %SensorCamera
@onready var port_list: OptionButton = %PortList
@onready var connect_button: Button = %ConnectButton
@onready var render_buttons: Array[Node] = %RenderRow.get_children()  # one per Cloud.Render mode
@onready var colour_buttons: Array[Node] = %ColourGrid.get_children()  # one per Cloud.Colour mode
@onready var status: RichTextLabel = %Status

var _port = SerialPort.new()  # or a Sr18Port, which has the same methods
var _sensor := Sensors.NOVA20
var _options := SR18_DEFAULTS.duplicate()  # of the SR18
var _state := {}  # the last STATE frame of the SR18
var _message := ""  # what the SR18's helper last said
var _failed := false  # and whether it gave up with that
# Tests start the scene themselves, and must neither depend on what was chosen last nor change it.
var _remember := false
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
	%SensorViewButton.toggled.connect(%SensorWindow.set_visible)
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
	_remember = get_tree().get_script() == null
	_set_up_sensors()
	refresh_ports()
	_update_buttons()


func _set_up_sensors() -> void:
	for s in Sensors.ALL:
		%SensorList.add_item(s["name"])
	for m in RANGES_M:
		%RangeList.add_item("%d m" % m)
	for mm in VOXELS_MM:
		%VoxelList.add_item("%d mm" % mm)
	var saved := ConfigFile.new()
	if _remember and saved.load(SETTINGS) == OK:
		for name: String in _options:
			_options[name] = int(saved.get_value("sr18", name, _options[name]))
	# A value that is no longer on offer falls back to the default.
	if not RANGES_M.has(_options["range"]):
		_options["range"] = SR18_DEFAULTS["range"]
	if not VOXELS_MM.has(_options["voxel"]):
		_options["voxel"] = SR18_DEFAULTS["voxel"]
	%RangeList.select(RANGES_M.find(_options["range"]))
	%VoxelList.select(VOXELS_MM.find(_options["voxel"]))
	%FlipButton.button_pressed = _options["flip"] != 0
	%HideDirtyButton.button_pressed = _options["dirty"] == 0
	%SensorList.item_selected.connect(select_sensor)
	%RangeList.item_selected.connect(func(i: int): _set_option("range", RANGES_M[i]))
	%VoxelList.item_selected.connect(func(i: int): _set_option("voxel", VOXELS_MM[i]))
	%FlipButton.toggled.connect(func(on: bool): _set_option("flip", int(on)))
	%HideDirtyButton.toggled.connect(func(on: bool): _set_option("dirty", int(not on)))
	%LatestButton.toggled.connect(func(on: bool): _set_option("latest", int(on)))
	%VoxelSizeSlider.value_changed.connect(func(factor: float):
		cloud.set_voxel_factor(factor)
		%VoxelSizeValue.text = "%.1fx" % factor)
	%VoxelSizeSlider.drag_ended.connect(func(_changed: bool): _save())
	%VoxelSizeSlider.value = float(saved.get_value("view", "voxel_factor", 1.0))
	var last := Sensors.find(saved.get_value("sensor", "id", "nova20"))
	if last != _sensor:
		select_sensor(last)


# Changes to another sensor: drops the connection and the cloud, which is the other one's.
func select_sensor(sensor: int) -> void:
	%SensorList.select(sensor)
	if sensor == _sensor:
		return
	_disconnect()
	cloud.clear()
	_sensor = sensor
	_port = Sr18Port.new() if sensor == Sensors.SR18 else SerialPort.new()
	if sensor == Sensors.SR18:
		_port.options = _options
	_lost = false
	_state = {}
	_message = ""
	_failed = false
	_scan_hz = 0.0
	_flags = 0
	_sensor_pos = Vector3.ZERO
	%Sensor.transform = Transform3D.IDENTITY
	%Aim.set_sensor(sensor)
	%Title.text = Sensors.ALL[sensor]["title"]
	%Sr18Options.visible = sensor == Sensors.SR18
	# The NOVA 20 has beams to show, but no turns: nothing tells when a point has had its time.
	%RaysButton.visible = %Aim.beams > 0
	%SpotsButton.visible = %Aim.beams > 0
	# Nor does the SR18 look in one direction that a view could follow.
	%SensorViewButton.visible = %Aim.beams > 0
	if %Aim.beams == 0:
		%SensorViewButton.button_pressed = false
	%VoxelList.disabled = _options["latest"] != 0
	%LatestButton.disabled = sensor != Sensors.SR18
	%LatestButton.set_pressed_no_signal(sensor == Sensors.SR18 and _options["latest"] != 0)
	_on_render_selected(Sensors.ALL[sensor]["render"])
	refresh_ports()
	_save()


func _set_option(name: String, value: int) -> void:
	if _options[name] == value:
		return
	_options[name] = value
	# A grid thins out what adds up. A single turn is shown whole, each cube as wide as its distance asks.
	%VoxelList.disabled = _options["latest"] != 0
	if _sensor == Sensors.SR18:
		_port.set_option(name, value)
	_save()


func _save() -> void:
	if not _remember:
		return
	var file := ConfigFile.new()
	file.set_value("sensor", "id", Sensors.ALL[_sensor]["id"])
	for name: String in _options:
		file.set_value("sr18", name, _options[name])
	file.set_value("view", "voxel_factor", %VoxelSizeSlider.value)
	file.save(SETTINGS)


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
	_ports = Sr18Port.list() if _sensor == Sensors.SR18 else SerialPort.list()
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
	var err: String = _port.open(_ports[port_list.selected]["path"])
	if err != "":
		status.text = "[color=#ff8080]%s[/color]" % err
		return
	_proto = NovaProtocol.new()
	_proto.pipe = _sensor == Sensors.SR18
	_lost = false
	_message = ""
	_failed = false
	_state = {}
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
	%VoxelSizeRow.visible = cloud.render_mode == cloud.Render.VOXELS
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
	var open: bool = _port.is_open()
	connect_button.text = "Disconnect" if open else "Connect"
	port_list.disabled = open
	%RefreshButton.disabled = open


func _process(_delta: float) -> void:
	if _port.is_open():
		_read_frames()
		if not _streaming and Time.get_ticks_msec() - _asked_at > START_RETRY_MS:
			_start()
		_check_alive()
	_update_status()
	_update_legend()


func _read_frames() -> void:
	_proto.feed(_port.take())
	while true:
		var pkt := _proto.next()
		if pkt.is_empty():
			break
		_handle(pkt)


# Unplugging the scanner ends the serial reader. Drop the port when that happens, keeping the cloud.
func _check_alive() -> void:
	var now := Time.get_ticks_msec()
	if now - _alive_at < ALIVE_CHECK_MS:
		return
	_alive_at = now
	if _port.is_alive():
		return
	# Whatever it said last is still waiting to be read, such as why it stopped.
	_read_frames()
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
			cloud.add_points(pkt["data"], n, _sensor_pos, pkt["unit_mm"])
			_rate_count += n
			_last_frame_ms = Time.get_ticks_msec()
		NovaProtocol.TURN:
			cloud.show_turn(pkt)
			_rate_count += pkt["count"]
			_last_frame_ms = Time.get_ticks_msec()
		NovaProtocol.STATE:
			_state = pkt
			_scan_hz = pkt["rpm"] / 60.0
			# It sends no points once it has seen everything, so these are not what tells it is alive.
			if pkt["hits"] > 0:
				_last_frame_ms = Time.get_ticks_msec()
		NovaProtocol.TEXT:
			_message = pkt["text"]
			_failed = pkt["error"]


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
			lines.append("[color=#ff8080]%s[/color]" % (_message if _failed else "scanner disconnected"))
		else:
			lines.append("[color=#909090]not connected[/color]")
		if _sensor == Sensors.SR18 and not Sr18Port.is_built():
			lines.append("[color=#ffc040]The SR18 helper is not built. Close the viewer and run ./run.sh.[/color]")
		elif _sensor == Sensors.SR18 and _ports.is_empty():
			lines.append("[color=#707070]No SR18 adapter found. Plug it in, then Refresh.[/color]")
		else:
			lines.append("[color=#707070]%s[/color]" % POLL_HINT)
	elif not _streaming:
		lines.append("[color=#ffc040]%s[/color]" % (_message if _message else "connected, waiting for the scanner"))
	else:
		var live := now - _last_frame_ms < 3000
		lines.append("[color=#60d080]streaming[/color]" if live else "[color=#ffc040]no points yet[/color]")
		lines.append("points  %s" % _grouped(cloud.count))
		lines.append("rate    %.0f /s      scan %.1f Hz" % [_rate, _scan_hz])
		if not _state.is_empty():
			lines.append_array(_sr18_lines(live))
		var state: Array[String] = []
		if _sensor == Sensors.NOVA20 and _flags & NovaProtocol.FLAG_RECORDING == 0:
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


# How the SR18 is doing. A fault does not stop the points, so it has to be said.
func _sr18_lines(live: bool) -> Array[String]:
	var lines: Array[String] = []
	if _state["fault"] != 0:
		lines.append("[color=#ff5050]FAULT 0x%04X %s (%s)[/color]" % [_state["fault"], _state["fault_name"],
			FAULT_LEVELS.get(_state["level"], "normal")])
	if not live and _message:
		lines.append("[color=#ffc040]%s[/color]" % _message)
	lines.append("motor   %d rpm" % _state["rpm"])
	if _state["lost"] > 0.0:
		lines.append("[color=#ffc040]%.1f%% of the data lost[/color]" % _state["lost"])
	if _state["dirty"] > 0:
		lines.append("[color=#ffc040]window dirty for %d%% of the points[/color]" % _state["dirty"])
	if not _state["own_angles"]:
		lines.append("[color=#ffc040]standard angles, not the sensor's own[/color]")
	return lines


static func _grouped(n: int) -> String:
	var s := str(n)
	var out := ""
	for i in s.length():
		if i > 0 and (s.length() - i) % 3 == 0:
			out += " "
		out += s[i]
	return out
