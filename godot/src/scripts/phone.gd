# What the viewer does differently on a phone. android.gd adds it to the viewer, which has no part in it.
#
# Layout: controls a finger can hit, and a button that folds the panel away.
# Everyday use: the screen stays on while there is something live to see, and the sensor stops when
# the app is left and starts again when it is back.
extends Node

const TOUCH_HEIGHT := 40.0  # of everything that can be pressed
const POPUP_GAP := 18  # between the entries of a list
const WINDOW_FRAME := 14  # around the sensor view, to take hold of
const WINDOW_BAR := 30.0
const PANEL_WIDTH := 300.0
const STOP_MS := 3000  # longest wait for the sensor to stop before the app closes
const HINT := "One finger turns the view, two slide and zoom it."

var main: Node
var fold := Button.new()

var _resume := false  # it was connected when the app was left
var _bare := StyleBoxFlat.new()


func _init(viewer: Node) -> void:
	main = viewer


func _ready() -> void:
	get_tree().quit_on_go_back = false
	var panel: Control = main.get_node("%Panel")
	for b: BaseButton in panel.find_children("*", "BaseButton", true, false):
		b.custom_minimum_size.y = TOUCH_HEIGHT
		b.mouse_filter = Control.MOUSE_FILTER_PASS  # so that the panel also scrolls from on top of them
		if b is OptionButton:
			b.get_popup().add_theme_constant_override("v_separation", POPUP_GAP)
	main.get_node("%VoxelSizeSlider").custom_minimum_size.y = TOUCH_HEIGHT
	panel.get_node("Scroll").scroll_deadzone = 12
	panel.get_node("Scroll/Margin/Box/Hint").text = HINT

	var window: Control = main.get_node("%SensorWindow")
	window.edge = WINDOW_FRAME
	for side in ["left", "top", "right", "bottom"]:
		window.get_node("Layout").add_theme_constant_override("margin_" + side, WINDOW_FRAME)
	window.get_node("Layout/Box/Bar").custom_minimum_size.y = WINDOW_BAR
	window.get_node("Layout/Box/Bar").vertical_alignment = VERTICAL_ALIGNMENT_CENTER

	_bare.bg_color = Color(0.1, 0.1, 0.12, 0.6)
	_bare.set_corner_radius_all(6)
	_bare.set_content_margin_all(8)
	for style in ["normal", "hover", "pressed"]:
		fold.add_theme_stylebox_override(style, _bare)
	fold.custom_minimum_size = Vector2(64, 44)
	fold.focus_mode = Control.FOCUS_NONE
	fold.pressed.connect(func(): show_panel(not panel.visible))
	main.get_node("UI").add_child(fold)
	panel.resized.connect(_place)
	get_viewport().size_changed.connect(_place)
	show_panel(true)


func show_panel(on: bool) -> void:
	main.get_node("%Panel").visible = on
	fold.text = "Hide" if on else "Menu"
	_place()


# Keeps the panel and the button clear of the camera's hole in the screen.
func _place() -> void:
	var hole := _hole()
	var panel: Control = main.get_node("%Panel")
	panel.custom_minimum_size.x = PANEL_WIDTH + hole
	panel.get_node("Scroll/Margin").add_theme_constant_override("margin_left", int(10 + hole))
	fold.position = Vector2((panel.size.x if panel.visible else hole) + 10, 10)


func _hole() -> float:
	if not OS.has_feature("android"):
		return 0.0
	return DisplayServer.get_display_safe_area().position.x / get_window().content_scale_factor


func _process(_delta: float) -> void:
	var live: bool = main._port.is_open() or main._player.is_playing()
	if DisplayServer.screen_is_kept_on() != live:
		DisplayServer.screen_set_keep_on(live)


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_APPLICATION_PAUSED:
			# Android's question whether the app may use the sensor, or the camera, also pauses it.
			if main._port.is_open() and not main._port.is_waiting() and not main._phone_camera.is_waiting():
				_resume = true
				main._disconnect()
				main._update_buttons()
		NOTIFICATION_APPLICATION_RESUMED:
			if _resume and not main._port.is_open():
				_resume = false
				main.reconnect()
			_place()
		NOTIFICATION_WM_GO_BACK_REQUEST:
			_leave()


# The sensor gets the time to stop, which it does after the viewer has let go of it.
func _leave() -> void:
	main._disconnect()
	var plugin: Object = UsbPort.plugin_or_null()
	var began := Time.get_ticks_msec()
	while plugin != null and plugin.isStopping() and Time.get_ticks_msec() - began < STOP_MS:
		await get_tree().process_frame
	get_tree().quit()
