# Plays a simulated scan into the real viewer and leaves it open to explore, no scanner needed.
# ./run.sh --sim         Clear plays it again.
# ./run.sh --sim sr18    the same hall seen by an SR18, live: a ball goes round it. Runs through the
#                        real helper, which adds the noise and the ball.
extends SceneTree

const SECONDS := 30.0  # the whole scan, sped up from three minutes. A full turn takes 5 s of it
# A hall so large that its walls are all out of the scanner's reach.
const ROOM := AABB(Vector3(-18, -1.2, -20), Vector3(38, 8, 38))


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	if OS.get_cmdline_user_args().has("sr18"):
		await play_sr18(self, m)
		return
	await play(self, m)


# Scans the hall over and over, into a viewer that is already open. The Android app starts here too.
static func play(tree: SceneTree, m: Node) -> void:
	m.get_node("%Aim").fan_upright = true  # as the simulated one is
	var sim = load("res://tests/sim.gd").new()
	sim.room = ROOM
	sim.objects = scenery()
	sim.max_range = m.get_node("%Aim").reach  # red beams are the ones that got no answer
	m.cloud.configure(sim.VOXEL_MM, sim.NEAR_MM, sim.LEVELS)
	# Working out the scan takes a while, so do it aside and keep the window responsive.
	tree.root.title = "Simulated scan (preparing...)"
	var t := Time.get_ticks_msec()
	var worker := Thread.new()
	worker.start(sim.scan.bind(1800, -PI, PI, 1.0 / 300))
	while worker.is_alive():
		await tree.process_frame
	worker.wait_to_finish()
	tree.root.title = "Simulated scan"
	print("scan prepared in %.1f s" % ((Time.get_ticks_msec() - t) / 1000.0))
	var n: int = sim.pos.size()
	while true:
		var at := 0
		var started := Time.get_ticks_msec()
		while at < n:
			await tree.process_frame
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
			await tree.process_frame


static func play_sr18(tree: SceneTree, m: Node) -> void:
	m.select_sensor(Sensors.SR18)
	tree.root.title = "Simulated SR18 (preparing...)"
	var file := await write_ranges(tree)
	tree.root.title = "Simulated SR18"
	m._proto.pipe = true
	var err: String = m._port.launch(["--sim", file])
	if err:
		print(err)
	m._start()
	m._update_buttons()


# The hall as the helper wants it. Worked out aside, to keep the window responsive.
static func write_ranges(tree: SceneTree) -> String:
	var sim = load("res://tests/sim.gd").new()
	sim.room = ROOM
	sim.objects = scenery()
	var worker := Thread.new()
	worker.start(sim.ranges_around.bind(Sensors.SR18_UP, Sensors.SR18_RIGHT, 600))
	while worker.is_alive():
		await tree.process_frame
	var path := OS.get_user_data_dir().path_join("simulated_sr18.bin")
	var out := FileAccess.open(path, FileAccess.WRITE)
	out.store_buffer(worker.wait_to_finish().to_byte_array())
	out.close()
	return path


# Things all around the scanner, from 1 m away to well past what it can reach. The floor is at -1.2.
static func scenery() -> Array:
	return [
		# Close by
		{"type": "box", "center": Vector3(-0.8, -0.9, -1.4), "size": Vector3(0.5, 0.6, 0.4), "yaw": 0.5},
		{"type": "sphere", "center": Vector3(0.6, -0.8, -1.8), "r": 0.4},
		{"type": "cylinder", "center": Vector3(1.6, -0.6, 0.6), "r": 0.2, "h": 1.2},
		{"type": "box", "center": Vector3(-0.6, -0.8, 2.0), "size": Vector3(0.9, 0.8, 0.5), "yaw": -0.3},
		# Halfway
		{"type": "cylinder", "center": Vector3(-3.2, 0.3, -1.2), "r": 0.3, "h": 3.0},
		{"type": "box", "center": Vector3(1.2, -0.2, -4.6), "size": Vector3(1.6, 2.0, 0.8), "yaw": 0.4},
		{"type": "sphere", "center": Vector3(-2.6, -0.4, 3.6), "r": 0.8},
		{"type": "box", "center": Vector3(2.4, -0.4, 3.8), "size": Vector3(1.2, 1.6, 1.2), "yaw": 0.8},
		# At the end of its reach
		{"type": "box", "center": Vector3(-3.5, 0.3, -6.2), "size": Vector3(3.0, 3.0, 0.6), "yaw": 0.4},
		{"type": "cylinder", "center": Vector3(-6.6, 0.8, 1.6), "r": 0.5, "h": 4.0},
		{"type": "box", "center": Vector3(0.5, 0.3, 7.2), "size": Vector3(3.0, 3.0, 0.6)},
		# A long wall that starts nearby and runs out of reach
		{"type": "box", "center": Vector3(9.0, 0.3, -3.5), "size": Vector3(14.0, 3.0, 0.3), "yaw": 0.3},
		# Out of reach
		{"type": "box", "center": Vector3(-11, 1.3, -9), "size": Vector3(4, 5, 4), "yaw": 0.6},
		{"type": "cylinder", "center": Vector3(5, 1.8, -13), "r": 1.2, "h": 6.0},
		{"type": "sphere", "center": Vector3(-9, 0.8, 11), "r": 2.0},
		{"type": "box", "center": Vector3(12, 1.3, 9), "size": Vector3(4, 5, 3), "yaw": -0.5},
	]


# The colour of the hall at a point on one of its surfaces, light included. Large patterns, as the
# SR18's rows are 14 cm apart at 3 m already. sim holds the hall.
static func paint(sim, p: Vector3) -> Color:
	const COLOURS: Array[Color] = [Color(0.85, 0.2, 0.15), Color(0.15, 0.45, 0.85), Color(0.95, 0.75, 0.1),
		Color(0.2, 0.65, 0.3), Color(0.6, 0.3, 0.75), Color(0.1, 0.65, 0.7)]
	const WHITE := Color(0.92, 0.9, 0.85)
	var which := -1
	var nearest: float = 0.03
	for i in sim.objects.size():
		var d := absf(sim.obj_sdf(sim.objects[i], p))
		if d < nearest:
			nearest = d
			which = i
	var out: Color
	if which < 0:
		if p.y < sim.room.position.y + 0.1:
			out = Color(0.62, 0.45, 0.3) if (floori(p.x / 1.5) + floori(p.z / 1.5)) % 2 == 0 else Color(0.45, 0.31, 0.2)
		elif p.y > sim.room.end.y - 0.1:
			out = Color(0.75, 0.8, 0.85)
		else:  # walls: blue below, light above, with a door now and then
			var along := p.x + p.z
			out = Color(0.35, 0.5, 0.62) if p.y < 1.0 else Color(0.85, 0.8, 0.68)
			if p.y < 3.0 and fposmod(along, 9.0) < 2.5:
				out = Color(0.5, 0.2, 0.15)
	else:
		var o: Dictionary = sim.objects[which]
		var l: Vector3 = sim.basis_of(o).inverse() * (p - o.center)
		var c := COLOURS[which % COLOURS.size()]
		match o.type:
			"sphere":  # a beach ball
				out = c if int((atan2(l.x, l.z) / TAU + 0.5) * 6) % 2 == 0 else WHITE
			"cylinder":  # bands
				out = c if posmod(floori(l.y / 0.5), 2) == 0 else WHITE
			_:  # a different half on each side of the middle, and a white top quarter
				out = WHITE if l.y > o.size.y * 0.25 else (c if l.x < 0 else COLOURS[(which + 2) % COLOURS.size()])
	var light: float = 0.8 + 0.2 * sim.grad(p).dot(Vector3(-0.4, 0.8, -0.45))
	return Color(out.r * light, out.g * light, out.b * light)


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
