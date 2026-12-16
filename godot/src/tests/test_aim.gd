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
	m._on_clear_pressed()
	aim._process(0.0)
	var length: float = aim.lengths[0]
	ok = absf(length - aim.BEAM_M) < 0.01 and ok
	print("        after clear %.2f m" % length)
	print("PASSED" if ok else "FAILED")
	m.queue_free()
	await process_frame
	quit(0 if ok else 1)


func _check(what: String, aim, sim, need: int) -> bool:
	var good := 0
	var worst := 0.0
	for i in aim.BEAMS:
		var dir: Vector3 = (aim._beams.global_basis * aim._turn(i) * Vector3.FORWARD).normalized()
		var length: float = aim.lengths[i]
		var off := absf(length - sim.cast(dir))
		worst = maxf(worst, off)
		good += int(off < NEAR_ENOUGH)
	print("  %s  %s: %d of %d beams end on the surface, worst %.3f m off" % [
		"ok  " if good >= need else "FAIL", what, good, aim.BEAMS, worst])
	return good >= need
