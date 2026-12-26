# Checks that the beams end on the scanned surface, against the simulated room.
# ./godot --headless --path src -s tests/test_aim.gd
extends SceneTree

const NEAR_ENOUGH := 0.08  # metres


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	var aim = m.get_node("%Aim")
	aim.fan_upright = true
	var sim = load("res://tests/sim.gd").new()
	sim.objects = [{"type": "sphere", "center": Vector3(0.3, -0.9, -1.5), "r": 0.3}]
	m.cloud.configure(sim.VOXEL_MM, sim.NEAR_MM, sim.LEVELS)
	m.cloud.set_render_mode(0)  # the beams have to end there in every mode
	sim.scan(1800, -2.0, 2.0, 1.0 / 300)
	var demo = load("res://tests/demo.gd")
	var ok := true

	# Nothing has had time to become a surface yet: the points themselves give the lengths.
	m.sensor.look_at(sim.aims[0])
	m.cloud.add_points(demo.pack(sim, 0, sim.ends[1]), sim.ends[1], Vector3.ZERO)
	aim._process(0.0)
	ok = _check("first scan, no surface yet", aim, sim, 18) and ok

	var at: int = sim.ends[1]
	while at < sim.pos.size():
		var c := mini(64, sim.pos.size() - at)
		m.cloud.add_points(demo.pack(sim, at, c), c, Vector3.ZERO)
		at += c
	while m.cloud._surface.is_busy():
		await process_frame
	aim._measured_at.fill(-100000)  # only the surface counts from here
	var slowest := 0
	var total := 0
	for s in range(0, 1800, 10):
		m.sensor.look_at(sim.aims[s])
		var t := Time.get_ticks_usec()
		aim._fit_beams()
		t = Time.get_ticks_usec() - t
		slowest = maxi(slowest, t)
		total += t
		if s % 300 == 0:
			ok = _check("aim %d" % s, aim, sim, 18) and ok
	print("        beams fitted in %d us on average, %d us at worst" % [total / 180, slowest])
	ok = _check_spots("during the scan", aim, 18) and ok
	ok = _check_spot_place(aim) and ok
	ok = _check_rays(aim) and ok
	m._on_clear_pressed()
	aim._process(0.0)
	var length: float = aim.lengths[0]
	ok = absf(length - aim.BEAM_M) < 0.01 and ok
	print("        after clear %.2f m" % length)
	# Nothing is known any more, so no beam lands anywhere and no spot is drawn.
	ok = _check_spots("after clear", aim, 0) and ok and aim._spots.multimesh.visible_instance_count == 0
	print("PASSED" if ok else "FAILED")
	m.queue_free()
	await process_frame
	quit(0 if ok else 1)


# Only the beams that land get a spot. Where those spots sit is checked by _check_spot_place: the
# transforms themselves cannot be read back from the dummy renderer this test runs on.
func _check_spots(what: String, aim, need: int) -> bool:
	var shown: int = aim._spots.multimesh.visible_instance_count
	var good: bool = shown >= need and shown <= aim.BEAMS
	print("  %s  %s: %d of %d spots drawn" % ["ok  " if good else "FAIL", what, shown, aim.BEAMS])
	return good


# A spot sits at the end of its own beam, and grows with the distance within its limits.
func _check_spot_place(aim) -> bool:
	var ok := true
	for length: float in [0.1, 1.0, 2.5, 8.0]:
		for i in aim.BEAMS:
			var t: Transform3D = aim._spot(i, length)
			var dir: Vector3 = (aim._turn(i) * Vector3.FORWARD).normalized()
			var r: float = t.basis.get_scale().x
			ok = ok and t.origin.distance_to(dir * length) < 1e-5
			ok = ok and absf(r - clampf(length * aim.SPOT_PER_M, aim.SPOT_MIN_M, aim.SPOT_MAX_M)) < 1e-6
	print("  %s  spots sit on their beam, %.0f to %.0f mm across" % ["ok  " if ok else "FAIL",
		aim.SPOT_MIN_M * 2000, aim.SPOT_MAX_M * 2000])
	return ok


# A ray runs from the sensor to the end of its beam, and the panel's checkboxes hide both lots.
func _check_rays(aim) -> bool:
	var ok := true
	for length: float in [0.1, 2.5, 8.0]:
		for i in aim.BEAMS:
			var t: Transform3D = aim._ray(i, length)
			var dir: Vector3 = (aim._turn(i) * Vector3.FORWARD).normalized()
			ok = ok and t.origin.distance_to(dir * length / 2) < 1e-5
			ok = ok and absf(t.basis.get_scale().y - length) < 1e-5
	aim.show_rays(false)
	aim.show_spots(false)
	ok = ok and not aim._rays.visible and not aim._spots.visible
	aim.show_rays(true)
	aim.show_spots(true)
	ok = ok and aim._rays.visible and aim._spots.visible
	print("  %s  rays run the length of their beam, and both lots can be switched off" % [
		"ok  " if ok else "FAIL"])
	return ok


func _check(what: String, aim, sim, need: int) -> bool:
	var good := 0
	var worst := 0.0
	for i in aim.BEAMS:
		var dir: Vector3 = (aim._fan.global_basis * aim._turn(i) * Vector3.FORWARD).normalized()
		var length: float = aim.lengths[i]
		var off := absf(length - sim.cast(dir))
		worst = maxf(worst, off)
		good += int(off < NEAR_ENOUGH)
	print("  %s  %s: %d of %d beams end on the surface, worst %.3f m off" % [
		"ok  " if good >= need else "FAIL", what, good, aim.BEAMS, worst])
	return good >= need
