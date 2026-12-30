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
const DEMO_HALL := "res://demo/hall.ranges"  # made by tests/make_demo.gd
const DEMO_COPY := "user://demo_hall.ranges"  # the helper cannot read what is packed into the app
const DEMO_PORT := "demo"
const SETTINGS := "user://settings.cfg"
# What the SR18's lists offer.
const RANGES_M: Array[int] = [5, 10, 20, 30, 50]
const VOXELS_MM: Array[int] = [25, 50, 100, 200]
const SR18_DEFAULTS := {"range": 50, "voxel": 50, "flip": 0, "dirty": 1, "latest": 1, "fill": 1}  # as in sr18/bridge.cpp
# How strong these are when switched on
const DEPTH_SHADING := 2.0
const GLOW := 2.0
const FAULT_LEVELS := {1: "warning", 2: "SHUT DOWN", 3: "standby"}

@onready var cloud: Node = %Cloud
@onready var sensor: Node3D = %Sensor
@onready var auto_camera: Camera3D = %AutoCamera
@onready var sensor_camera: Camera3D = %SensorCamera
@onready var port_list: OptionButton = %PortList
@onready var connect_button: Button = %ConnectButton
@onready var render_buttons: Array[Node] = %RenderRow.get_children()  # one per Cloud.Render mode
@onready var colour_buttons: Array[Node] = %ColourGrid.get_children()  # one per Cloud.Colour mode
@onready var slot_buttons: Array[Node] = %SlotRow.get_children()
@onready var status: RichTextLabel = %Status

var _port = _new_port(Sensors.NOVA20)
var _sensor := Sensors.NOVA20
var _demo := false  # the SR18 is the simulated one
var _demo_camera: DemoCamera = null
var _phone_camera := PhoneCamera.new()
var _options := SR18_DEFAULTS.duplicate()  # of the SR18
var _state := {}  # the last STATE frame of the SR18
var _message := ""  # what the SR18's helper last said
var _failed := false  # and whether it gave up with that
# Tests start the scene themselves, and must neither depend on what was chosen last nor change it.
var _remember := false
var _proto := NovaProtocol.new()
var _decoder := Decoder.new()  # for the SR18 while it is live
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
var recordings := Recording.ROOT  # tests use a folder of their own
var _recorder := Recorder.new()
var _player := Player.new()
var _slot := 0
var _limit_mb := Recording.LIMITS_MB[0]
var _slots: Array[Dictionary] = []  # what each holds, see Recording.info
var _recording_error := ""
var _rec_waiting := false  # Rec was pressed, and starts as soon as the sensor streams
var _live_port = null  # the one that Play disconnected, for Rec to go back to
var _live_sensor := Sensors.NOVA20
var _hello_raw := PackedByteArray()  # the last such frames, for a recording to start with
var _pose_raw := PackedByteArray()
var _first := 0  # index of the first point of what is being played
var _first_known := true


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
	%SensorList.add_item("Demo")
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
	%FillButton.button_pressed = _options["fill"] != 0
	cloud.set_filling(_options["fill"] != 0)
	%SensorList.item_selected.connect(func(i: int):
		select_sensor(i)
		if i == Sensors.DEMO and not _port.is_open():
			_on_connect_pressed())  # there is nothing to plug in or to choose first
	%RangeList.item_selected.connect(func(i: int): _set_option("range", RANGES_M[i]))
	%VoxelList.item_selected.connect(func(i: int): _set_option("voxel", VOXELS_MM[i]))
	%FlipButton.toggled.connect(func(on: bool): _set_option("flip", int(on)))
	%HideDirtyButton.toggled.connect(func(on: bool): _set_option("dirty", int(not on)))
	%FillButton.toggled.connect(func(on: bool):
		cloud.set_filling(on)
		_set_option("fill", int(on)))
	%LatestButton.toggled.connect(func(on: bool): _set_option("latest", int(on)))
	%WideButton.button_pressed = bool(saved.get_value("view", "wide_camera", false))
	_phone_camera.wide = %WideButton.button_pressed
	%WideButton.toggled.connect(func(on: bool):
		_phone_camera.wide = on
		_save())
	_set_up_recordings(saved)
	%VoxelSizeSlider.value_changed.connect(func(factor: float):
		cloud.set_voxel_factor(factor)
		%VoxelSizeValue.text = "%.1fx" % factor)
	%VoxelSizeSlider.drag_ended.connect(func(_changed: bool): _save())
	%VoxelSizeSlider.value = float(saved.get_value("view", "voxel_factor", 1.0))
	# Older versions saved these as numbers, 0 being off.
	%DepthButton.button_pressed = bool(saved.get_value("view", "depth_shading", true))
	%GlowButton.button_pressed = bool(saved.get_value("view", "glow", true))
	for b: Button in [%DepthButton, %GlowButton]:
		b.toggled.connect(func(_on: bool):
			_update_look()
			_save())
	_update_look()
	var id: String = saved.get_value("sensor", "id", "nova20")
	var last := Sensors.DEMO if id == DEMO_PORT else Sensors.find(id)
	if last != _choice():
		select_sensor(last)


# Depth shading and glow are for voxels and the surface. Dots stay plain points.
func _update_look() -> void:
	var on: bool = cloud.render_mode != cloud.Render.DOTS
	%DepthButton.visible = on
	%GlowButton.visible = on
	%DepthShading.visible = on and %DepthButton.button_pressed
	%DepthShading.get_surface_override_material(0).set_shader_parameter("strength", DEPTH_SHADING)
	var environment: Environment = %WorldEnvironment.environment
	environment.glow_enabled = on and %GlowButton.button_pressed
	environment.glow_intensity = GLOW


func _set_up_recordings(saved: ConfigFile) -> void:
	_slot = clampi(int(saved.get_value("recording", "slot", 0)), 0, Recording.SLOTS - 1)
	_limit_mb = int(saved.get_value("recording", "limit_mb", _limit_mb))
	if not Recording.LIMITS_MB.has(_limit_mb):
		_limit_mb = Recording.LIMITS_MB[0]
	for mb in Recording.LIMITS_MB:
		%LimitList.add_item("%d MB" % mb)
	%LimitList.select(Recording.LIMITS_MB.find(_limit_mb))
	%LimitList.item_selected.connect(func(i: int):
		_limit_mb = Recording.LIMITS_MB[i]
		_save())
	for i in slot_buttons.size():
		_slots.append(Recording.info(_slot_dir(i)))
		(slot_buttons[i] as Button).pressed.connect(func():
			_slot = i
			_recording_error = ""
			_save())
	(slot_buttons[_slot] as Button).button_pressed = true
	%RecButton.pressed.connect(_on_rec_pressed)
	%StopButton.pressed.connect(_on_stop_pressed)
	%PlayButton.pressed.connect(_on_play_pressed)


# All of these have the same methods.
static func _new_port(sensor: int) -> RefCounted:
	if OS.has_feature("android"):
		return Sr18UsbPort.new() if sensor == Sensors.SR18 else UsbPort.new()
	return Sr18Port.new() if sensor == Sensors.SR18 else SerialPort.new()


static func _list_ports(sensor: int) -> Array[Dictionary]:
	if OS.has_feature("android"):
		return Sr18UsbPort.list() if sensor == Sensors.SR18 else UsbPort.list()
	return Sr18Port.list() if sensor == Sensors.SR18 else SerialPort.list()


# What is picked in the list of sensors.
func _choice() -> int:
	return Sensors.DEMO if _demo else _sensor


# Changes to another sensor: drops the connection and the cloud, which is the other one's.
func select_sensor(choice: int) -> void:
	%SensorList.select(choice)
	if choice == _choice():
		return
	var sensor := Sensors.SR18 if choice == Sensors.DEMO else choice
	_demo = choice == Sensors.DEMO
	_disconnect()
	_live_port = null
	cloud.clear()
	_sensor = sensor
	_port = _new_port(sensor)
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
	cloud.beams = %Aim.beams > 0
	%Title.text = "Demo: simulated SR18" if _demo else Sensors.ALL[sensor]["title"]
	%Sr18Options.visible = sensor == Sensors.SR18
	%FillButton.visible = sensor == Sensors.SR18
	%HideDirtyButton.visible = sensor == Sensors.SR18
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
	_on_render_selected(cloud.Render.VOXELS if _demo else Sensors.ALL[sensor]["render"])
	colour_buttons[cloud.Colour.CAMERA].visible = _demo or sensor == Sensors.SR18 and _phone_camera.exists()
	if _demo:
		if _demo_camera == null:
			_demo_camera = DemoCamera.new()
		cloud.show_picture(_demo_camera.picture([]), _demo_camera.view, _options["flip"] != 0)
		_on_colour_selected(cloud.Colour.CAMERA)
	else:
		cloud.hide_picture()
		if cloud.colour_mode == cloud.Colour.CAMERA:
			_on_colour_selected(cloud.Colour.HEIGHT)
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
	file.set_value("sensor", "id", DEMO_PORT if _demo else Sensors.ALL[_sensor]["id"])
	for name: String in _options:
		file.set_value("sr18", name, _options[name])
	file.set_value("recording", "slot", _slot)
	file.set_value("recording", "limit_mb", _limit_mb)
	file.set_value("view", "voxel_factor", %VoxelSizeSlider.value)
	file.set_value("view", "depth_shading", %DepthButton.button_pressed)
	file.set_value("view", "glow", %GlowButton.button_pressed)
	file.set_value("view", "wide_camera", %WideButton.button_pressed)
	file.save(SETTINGS)


func _exit_tree() -> void:
	_disconnect()
	_phone_camera.stop()
	_decoder.stop()


func _disconnect() -> void:
	_stop_recording()
	_stop_playing()
	if _port.is_open():
		_port.send(CMD_STOP)
	_streaming = false
	_port.close()


func refresh_ports() -> void:
	var was := ""
	if port_list.selected >= 0 and port_list.selected < _ports.size():
		was = _ports[port_list.selected]["path"]
	_ports = _list_ports(_sensor)
	if _demo:
		_ports = [{"path": DEMO_PORT, "label": "no sensor needed"}]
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
	var err := _open_port(_ports[port_list.selected]["path"])
	if err != "":
		status.text = "[color=#ff8080]%s[/color]" % err
		return
	_begin()


# Returns "" on success.
func _open_port(path: String) -> String:
	if path != DEMO_PORT:
		return _port.open(path)
	if not OS.has_feature("android") and not Sr18Port.is_built():
		return "The SR18 helper is not built. Close the viewer and run ./run.sh, which builds it."
	var copy := FileAccess.open(DEMO_COPY, FileAccess.WRITE)
	if copy == null:
		return "cannot write the demo's scene"
	copy.store_buffer(FileAccess.get_file_as_bytes(DEMO_HALL))
	copy.close()
	return _port.launch(["--sim", ProjectSettings.globalize_path(DEMO_COPY)])


# The port has just been opened.
func _begin() -> void:
	_stop_playing()
	_live_port = null
	_hello_raw = PackedByteArray()
	_pose_raw = PackedByteArray()
	_proto = NovaProtocol.new()
	_proto.pipe = _sensor == Sensors.SR18
	_lost = false
	_message = ""
	_failed = false
	_state = {}
	_start()
	_update_buttons()


# Goes back to the port that was open last. Used on Android, see phone.gd.
func reconnect() -> void:
	var err: String = _port.reopen()
	if err == "":
		_begin()
	else:
		_lost = true
		_message = err
		_failed = true
		refresh_ports()


func _start() -> void:
	_asked_at = Time.get_ticks_msec()
	_port.send(CMD_START)


func _slot_dir(slot: int) -> String:
	return recordings.path_join(str(slot + 1))


func _on_rec_pressed() -> void:
	if _recorder.is_recording() or _player.is_playing():
		return
	_recording_error = ""
	if _streaming:
		_start_recording()
		return
	if not _port.is_open():
		_recording_error = _go_live()
	_rec_waiting = _recording_error == ""


func _can_go_live() -> bool:
	return _port.is_open() or _live_port != null or not _ports.is_empty()


# Connects to the sensor that Play disconnected, or else to the port that is picked. Returns "" on success.
func _go_live() -> String:
	var err := "no sensor to connect to"
	if _live_port != null:
		var port = _live_port
		select_sensor(_live_sensor)
		_port = port
		_live_port = port  # for another try, should this one fail
		err = port.reopen()
	elif port_list.selected >= 0 and port_list.selected < _ports.size():
		err = _open_port(_ports[port_list.selected]["path"])
	if err == "":
		_begin()
	return err


func _start_recording() -> void:
	_rec_waiting = false
	_recording_error = _recorder.start(_slot_dir(_slot), Sensors.ALL[_sensor]["id"], _limit_mb * 1000000,
		_hello_raw, _pose_raw)
	_slots[_slot] = Recording.info(_slot_dir(_slot))


func _on_stop_pressed() -> void:
	_stop_recording()
	if _player.is_playing():  # or else a connected sensor would be taken for one that is not streaming
		_stop_playing()


func _stop_recording() -> void:
	_rec_waiting = false
	if not _recorder.is_recording():
		return
	_recorder.stop()
	_recording_ended()


func _recording_ended() -> void:
	_recording_error = _recorder.error
	_slots[_slot] = Recording.info(_slot_dir(_slot))


# Plays through the same decoder as what comes from a sensor, which has to go for it.
func _on_play_pressed() -> void:
	var live = _port if _port.is_open() else _live_port
	var live_sensor := _choice() if _port.is_open() else _live_sensor
	_disconnect()
	_recording_error = ""
	_slots[_slot] = Recording.info(_slot_dir(_slot))
	if not _slots[_slot].is_empty():
		select_sensor(Sensors.find(_slots[_slot]["sensor"]))  # which closes whatever is open
	_live_port = live
	_live_sensor = live_sensor
	if not _player.open(_slot_dir(_slot)):
		_recording_error = "nothing to play"
		_update_buttons()
		return
	cloud.clear()
	if cloud.colour_mode == cloud.Colour.CAMERA:
		_on_colour_selected(cloud.Colour.HEIGHT)  # recordings hold no pictures yet
	_proto = NovaProtocol.new()
	_proto.pipe = _sensor == Sensors.SR18
	_lost = false
	_state = {}
	_flags = 0
	_first = 0
	_first_known = false
	_update_buttons()


# What was played stays on show.
func _stop_playing() -> void:
	_player.close()
	_streaming = false
	_first = 0
	_first_known = true


func _on_clear_pressed() -> void:
	cloud.clear()
	if _player.is_playing():
		_first_known = false
	if _port.is_open():
		_port.send("c")


func _on_render_selected(index: int) -> void:
	cloud.set_render_mode(index as int)
	%VoxelSizeRow.visible = cloud.render_mode == cloud.Render.VOXELS
	_update_look()
	# The buttons are a group, so lighting one up puts the others out. R comes through here too.
	(render_buttons[index] as Button).button_pressed = true


func _on_colour_selected(index: int) -> void:
	cloud.set_colour_mode(index as int)
	%WideButton.visible = index == cloud.Colour.CAMERA and not _demo and _phone_camera.has_wide()
	(colour_buttons[index] as Button).button_pressed = true


# R goes through the render modes and C through the colours, as picking the next one along.
func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo or event.get_modifiers_mask() != 0:
		return
	match event.keycode:
		KEY_R:
			_on_render_selected((cloud.render_mode + 1) % render_buttons.size())
		KEY_C:
			var next: int = (cloud.colour_mode + 1) % colour_buttons.size()
			_on_colour_selected(next if colour_buttons[next].visible else 0)


func _on_reset_view_pressed() -> void:
	%CameraButton.button_pressed = true
	sensor_camera.zoom = 1.0


func _update_buttons() -> void:
	var open: bool = _port.is_open()
	connect_button.text = "Disconnect" if open else "Connect"
	port_list.disabled = open
	%RefreshButton.disabled = open


func _process(delta: float) -> void:
	_run_camera()
	if _player.is_playing():
		_proto.feed(_player.take(delta))
		_handle_frames()
		if not _player.is_playing():
			_stop_playing()
	elif _port.is_open():
		_read_frames()
		if not _streaming and Time.get_ticks_msec() - _asked_at > START_RETRY_MS:
			_start()
		_check_alive()
	_update_status()
	_update_recording()
	_update_legend()


func _read_frames(last := false) -> void:
	if _proto.pipe:
		_decoder.feed(_proto, _port.take(), _picture_maker())
		for frame in _decoder.take(_proto, last):
			_handle_frame(frame[0], frame[1])
	else:
		_proto.feed(_port.take())
		_handle_frames()
	if _recorder.is_recording():
		_recorder.commit()
		if not _recorder.is_recording():  # it gave up
			_recording_ended()


# What adds the camera's picture to a turn, on the decoder's thread.
func _picture_maker() -> Callable:
	var flipped: bool = _options["flip"] != 0
	if _demo:
		return func(pkt: Dictionary):
			if pkt["type"] == NovaProtocol.TURN:
				pkt["picture"] = _demo_camera.picture(pkt["pos"], flipped)
	return _phone_camera.maker(flipped) if _phone_camera.is_on() else Callable()


# The phone's camera is only on while its colours are to be seen.
func _run_camera() -> void:
	var wanted: bool = _port.is_open() and _sensor == Sensors.SR18 and not _demo and cloud.colour_mode == cloud.Colour.CAMERA
	if wanted:
		_phone_camera.run(_options["flip"] != 0)
	elif _phone_camera.is_on():
		_phone_camera.stop()
		cloud.hide_picture()


func _handle_frames() -> void:
	while true:
		var pkt := _proto.next()
		if pkt.is_empty():
			break
		_handle_frame(pkt, _proto.raw)


func _handle_frame(pkt: Dictionary, raw: PackedByteArray) -> void:
	if _recorder.is_recording():
		_recorder.add(raw)
		if not _recorder.is_recording():
			_recording_ended()
	match raw[2]:
		NovaProtocol.HELLO:
			_hello_raw = raw
		NovaProtocol.POSE:
			_pose_raw = raw
	_handle(pkt)
	if _rec_waiting and _streaming:
		_start_recording()


# Unplugging the scanner ends the serial reader. Drop the port when that happens, keeping the cloud.
func _check_alive() -> void:
	var now := Time.get_ticks_msec()
	if now - _alive_at < ALIVE_CHECK_MS:
		return
	_alive_at = now
	if _port.is_alive():
		return
	# Whatever it said last is still waiting to be read, such as why it stopped.
	_read_frames(true)
	_stop_recording()
	_lost = true
	_streaming = false
	_port.close()
	refresh_ports()


func _handle(pkt: Dictionary) -> void:
	if pkt.has("picture"):
		cloud.show_picture(pkt["picture"], _demo_camera.view if _demo else _phone_camera.view, _options["flip"] != 0)
	match pkt["type"]:
		NovaProtocol.HELLO:
			_streaming = true
			cloud.configure(pkt["voxel_mm"], pkt["voxel_near_mm"], pkt["voxel_levels"])
		NovaProtocol.CLEAR:
			cloud.clear()
			_first = 0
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
			# A recording can start anywhere in a scan. What came before it is not missing.
			if not _first_known:
				_first_known = true
				_first = pkt["first"]
			var expected: int = _first + cloud.count + cloud.dropped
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
	if _player.is_playing():
		lines.append("[color=#60d080]playing slot %d[/color]" % (_slot + 1))
		lines.append("points  %s" % _grouped(cloud.count))
		if not _state.is_empty():
			lines.append_array(_sr18_lines(true))
		if cloud.is_building():
			lines.append("[color=#909090]building surface[/color]")
	elif not _port.is_open():
		if _lost:
			lines.append("[color=#ff8080]%s[/color]" % (_message if _failed else "scanner disconnected"))
		else:
			lines.append("[color=#909090]not connected[/color]")
		if _sensor == Sensors.SR18 and not OS.has_feature("android") and not Sr18Port.is_built():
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
		if _phone_camera.is_on() and _phone_camera.message:
			lines.append("[color=#ffc040]%s[/color]" % _phone_camera.message)
		if cloud.is_building():
			lines.append("[color=#909090]building surface[/color]")
		if cloud.dropped > 0:
			lines.append("[color=#ffc040]%s points missed[/color]" % _grouped(cloud.dropped))
		if cloud.is_full():
			lines.append("[color=#ff8080]viewer full[/color]")
		if _proto.bad_crc > 0:
			lines.append("[color=#ffc040]%d bad frames[/color]" % _proto.bad_crc)
	status.text = "\n".join(lines)


func _update_recording() -> void:
	var recording := _recorder.is_recording()
	var playing := _player.is_playing()
	var busy := recording or playing or _rec_waiting
	%RecButton.disabled = busy or not (_streaming or _can_go_live())
	%StopButton.disabled = not busy
	%PlayButton.disabled = busy or _slots[_slot].is_empty()
	%LimitList.disabled = busy
	for i in slot_buttons.size():
		var button: Button = slot_buttons[i]
		button.disabled = busy and i != _slot
		button.mouse_filter = Control.MOUSE_FILTER_IGNORE if busy else Control.MOUSE_FILTER_STOP
		button.modulate.a = 0.5 if _slots[i].is_empty() and not (recording and i == _slot) else 1.0
	var held := _slots[_slot]
	var text := "Slot %d: " % (_slot + 1)
	if recording:
		var now := _recorder.progress()
		text += "recording, last %s kept, %.1f MB" % [_clock(now["seconds"]), now["bytes"] / 1e6]
	elif _rec_waiting:
		text += "waiting for the sensor"
	elif playing:
		text += "playing %s of %s" % [_clock(_player.position), _clock(_player.length)]
	elif held.is_empty():
		text += "empty"
	else:
		text += "%s, %s, %.1f MB" % [Sensors.ALL[Sensors.find(held["sensor"])]["name"],
			_clock((held["end"] - held["start"]) / 1000.0), held["bytes"] / 1e6]
	if _recording_error != "":
		text += "\n" + _recording_error
	%RecordingInfo.text = text
	%RecordingInfo.modulate = Color(1, 0.5, 0.5) if recording or _recording_error != "" else Color.WHITE


static func _clock(seconds: float) -> String:
	return "%d:%04.1f" % [int(seconds / 60), fmod(seconds, 60)]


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
