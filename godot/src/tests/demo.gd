# Plays a simulated scan into the real viewer and leaves it open to explore, no scanner needed.
# ./run.sh --sim      Clear plays it again.
extends SceneTree

const SECONDS := 30.0  # the whole scan, sped up from three minutes. A sweep takes 5 s of it


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	m.get_node("%Aim").fan_upright = true  # as the simulated one is
	var sim = load("res://tests/sim.gd").new()
	sim.objects = [
		{"type": "box", "center": Vector3(-0.8, -0.9, -1.4), "size": Vector3(0.5, 0.6, 0.4), "yaw": 0.5},
		{"type": "sphere", "center": Vector3(0.3, -0.9, -1.5), "r": 0.3},
		{"type": "cylinder", "center": Vector3(1.3, -0.8, -1.2), "r": 0.2, "h": 0.8},
	]
	m.cloud.configure(sim.VOXEL_MM, sim.NEAR_MM, sim.LEVELS)
	# Working out the scan takes a while, so do it aside and keep the window responsive.
	root.title = "Simulated scan (preparing...)"
	var t := Time.get_ticks_msec()
	var worker := Thread.new()
	worker.start(sim.scan.bind(1800, -2.0, 2.0, 1.0 / 300))
	while worker.is_alive():
		await process_frame
	worker.wait_to_finish()
	root.title = "Simulated scan"
	print("scan prepared in %.1f s" % ((Time.get_ticks_msec() - t) / 1000.0))
	var n: int = sim.pos.size()
	while true:
		var at := 0
		var started := Time.get_ticks_msec()
		while at < n:
			await process_frame
			var scan := int(sim.aims.size() * (Time.get_ticks_msec() - started) / (SECONDS * 1000))
			var due := n
			if scan < sim.aims.size():
				due = sim.ends[scan]
				m.sensor.look_at(sim.aims[scan])
			while at < due:
				var c := mini(64, due - at)
				m.cloud.add_points(pack(sim, at, c), c, Vector3.ZERO)
				at += c
		print("scan complete: %d points" % m.cloud.count)
		while m.cloud.count > 0:
			await process_frame


# The scanner's own point format, see protocol.gd.
static func pack(sim, at: int, c: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(c * 8)
	for i in c:
		var p: Vector3 = sim.pos[at + i] * 1000
		b.encode_s16(i * 8, int(p.x))
		b.encode_s16(i * 8 + 2, int(-p.z))
		b.encode_s16(i * 8 + 4, int(p.y))
		var q: Vector3 = sim.nrm[at + i]
		b[i * 8 + 6] = sim.encode(Vector3(q.x, -q.z, q.y))
		b[i * 8 + 7] = sim.refl[at + i]
	return b
