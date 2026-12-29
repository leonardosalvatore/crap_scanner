# ./godot --headless --path src -s tests/test_camera.gd
extends SceneTree

var fails := 0
var m: Node
var cam: Camera3D
var button: BaseButton


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func frames(n: int) -> void:
	for i in n:
		await process_frame


func mouse(index: MouseButton, pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = index
	e.pressed = pressed
	cam._unhandled_input(e)


func move(by: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.relative = by
	cam._unhandled_input(e)


func press(key: Key, pressed: bool) -> void:
	var e := InputEventKey.new()
	e.physical_keycode = key
	e.keycode = key
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func touch(index: int, at: Vector2, pressed: bool) -> void:
	var e := InputEventScreenTouch.new()
	e.index = index
	e.position = at
	e.pressed = pressed
	cam._unhandled_input(e)


func drag(index: int, at: Vector2) -> void:
	var e := InputEventScreenDrag.new()
	e.index = index
	e.position = at
	cam._unhandled_input(e)


# Whether the user's move switched the animation off. Switches it on again for the next one.
func took_over(what: String) -> void:
	check(not cam.animate and not button.button_pressed, what + " switches the animation off")
	button.button_pressed = true
	check(cam.animate, "  and the checkbox switches it on")


func points(at: Vector3) -> void:
	var b := PackedByteArray()
	b.resize(8 * 500)
	for i in 500:
		b.encode_s16(i * 8, int(at.x * 1000) + i % 20)
		b.encode_s16(i * 8 + 2, int(-at.z * 1000))
		b.encode_s16(i * 8 + 4, int(at.y * 1000))
	m.cloud.add_points(b, 500, Vector3.ZERO)


func _run() -> void:
	m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	cam = m.auto_camera
	button = m.get_node("%CameraButton")
	check(cam.animate and button.button_pressed, "the animation starts switched on")
	points(Vector3(0, 0, -2))
	var was := cam.global_position
	await frames(30)
	check(not cam.global_position.is_equal_approx(was), "and moves the camera")

	mouse(MOUSE_BUTTON_LEFT, true)
	mouse(MOUSE_BUTTON_LEFT, false)
	move(Vector2(50, 0))
	check(cam.animate, "a click or moving the pointer alone does not switch it off")
	mouse(MOUSE_BUTTON_LEFT, true)
	move(Vector2(50, 20))
	mouse(MOUSE_BUTTON_LEFT, false)
	await frames(2)
	was = cam.global_position
	points(Vector3(3, 0, 1))
	await frames(30)
	check(cam.global_position.is_equal_approx(was), "after a drag the camera stays where it was put")
	took_over("dragging")
	await frames(30)
	check(not cam.global_position.is_equal_approx(was), "and it follows the scan again")

	mouse(MOUSE_BUTTON_RIGHT, true)
	move(Vector2(10, 0))
	mouse(MOUSE_BUTTON_RIGHT, false)
	took_over("sliding")
	mouse(MOUSE_BUTTON_WHEEL_UP, true)
	took_over("the wheel")
	cam._turn(Vector2(1, 0))
	took_over("an arrow key")
	for key: Key in [KEY_Q, KEY_E]:
		var before: Vector3 = cam.view.eye - cam.view.target
		press(key, true)
		await frames(5)
		press(key, false)
		var after: Vector3 = cam.view.eye - cam.view.target
		var turned := Vector2(before.x, before.z).angle_to(Vector2(after.x, after.z))
		check(turned > 0.0 if key == KEY_Q else turned < 0.0, "%s turns the camera %s: %.4f" % [
			OS.get_keycode_string(key), "left" if key == KEY_Q else "right", turned])
		took_over("  which")

	touch(0, Vector2(100, 100), true)
	touch(1, Vector2(200, 100), true)
	var far: float = cam.view.eye.distance_to(cam.view.target)
	drag(1, Vector2(300, 100))
	var ratio: float = cam.view.eye.distance_to(cam.view.target) / far
	check(absf(ratio - 0.5) < 0.01, "spreading two fingers to twice the gap halves the distance: %.2f" % ratio)
	touch(0, Vector2.ZERO, false)
	touch(1, Vector2.ZERO, false)
	took_over("a pinch")

	cam._turn(Vector2(0, 500))
	var arm: Vector3 = cam.view.eye - cam.view.target
	check(absf(rad_to_deg(asin(arm.normalized().y)) - 75) < 0.1, "turning stops short of straight above")
	m._on_reset_view_pressed()
	check(cam.animate and button.button_pressed, "Reset view switches the animation on")
	m.queue_free()
	await process_frame
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
