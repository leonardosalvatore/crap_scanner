# ./godot --headless --path src -s tests/test_sensor_window.gd
extends SceneTree

var fails := 0


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func _run() -> void:
	await process_frame
	root.size = Vector2i(1440, 900)  # headless starts with a tiny one
	await process_frame
	print("  screen: ", root.get_visible_rect().size)
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	var window: Control = m.get_node("%SensorWindow")
	var button: BaseButton = m.get_node("%SensorViewButton")
	var view: SubViewport = m.sensor_camera.get_parent()
	check(not window.visible and not button.button_pressed, "starts hidden")
	check(view.render_target_update_mode == SubViewport.UPDATE_DISABLED, "and is not drawn while hidden")
	await process_frame
	var shape: Vector2 = m.get_node("%Aim")._drawn
	check(absf(shape.x / shape.y - 16.0 / 9.0) < 0.01, "the pyramid is drawn as a wide window: %s" % shape)
	button.button_pressed = true
	await process_frame
	await process_frame
	check(window.is_visible_in_tree(), "the checkbox shows it")
	var screen := window.get_parent_area_size()
	check(Rect2(Vector2.ZERO, screen).encloses(window.get_rect()), "within the screen: %s" % window.get_rect())
	check(view.size.x > 100 and view.size.y > 100, "with room for the picture: %s" % view.size)
	button.button_pressed = false
	check(not window.visible, "and hides it again")
	m.queue_free()
	await process_frame
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
