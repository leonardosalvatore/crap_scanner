# ./godot --headless --path src -s tests/test_range.gd
extends SceneTree

var fails := 0


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	var rings = m.get_node("%RangeRings")
	var button: BaseButton = m.get_node("%RangeButton")
	check(not rings.visible and not button.button_pressed, "starts switched off")
	button.button_pressed = true
	check(rings.visible, "the checkbox shows it")
	m.sensor.position = Vector3(0.5, 0.2, 0)
	# How far the furthest point is, then the circles that should give
	for want: Array in [[0.0, 0.1, 10], [1.42, 0.1, 15], [2.6, 1.0, 3], [7.9, 1.0, 8]]:
		if want[0] > 0:
			var b := PackedByteArray()
			b.resize(8)
			b.encode_s16(2, int(want[0] * 1000))
			m.cloud.add_points(b, 1, Vector3.ZERO)
		await process_frame
		await process_frame
		check(rings.step == want[1] and rings.circles == want[2],
			"furthest point at %.2f m: %d circles %.1f m apart" % [want[0], rings.circles, rings.step])
	check(rings.global_position.is_equal_approx(m.sensor.global_position), "centred on the scanner")
	m.cloud.clear()
	await process_frame
	await process_frame
	check(rings.step == rings.FINE_M, "clearing goes back to the fine circles")
	m.queue_free()
	await process_frame
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
