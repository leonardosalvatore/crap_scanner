# Feeds a simulated scan through the real viewer and saves pictures of every mode.
# ./godot --path src -s tests/shots.gd -- /output/folder
extends SceneTree


func _initialize() -> void:
	_run()


func _shot(dir: String, name: String) -> void:
	for i in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png(dir.path_join(name + ".png"))


func _run() -> void:
	var dir := OS.get_cmdline_user_args()[0]
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	var sim = load("res://tests/sim.gd").new()
	sim.objects = [
		{"type": "box", "center": Vector3(-0.8, -0.9, -1.4), "size": Vector3(0.5, 0.6, 0.4), "yaw": 0.5},
		{"type": "sphere", "center": Vector3(0.3, -0.9, -1.5), "r": 0.3},
		{"type": "cylinder", "center": Vector3(1.3, -0.8, -1.2), "r": 0.2, "h": 0.8},
	]
	sim.scan(1800, -2.0, 2.0)
	m.cloud.configure(50)
	m.cloud.set_render_mode(2)
	# Arrives in small pieces, as from the scanner, and everything goes through the frame format.
	var worst := 0
	var n: int = sim.pos.size()
	var at := 0
	while at < n:
		var c := mini(64, n - at)
		var b := PackedByteArray()
		b.resize(c * 8)
		for i in c:
			var p: Vector3 = sim.pos[at + i] * 1000
			b.encode_s16(i * 8, int(p.x)); b.encode_s16(i * 8 + 2, int(-p.z)); b.encode_s16(i * 8 + 4, int(p.y))
			var q: Vector3 = sim.nrm[at + i]
			b[i * 8 + 6] = sim.encode(Vector3(q.x, -q.z, q.y))
			b[i * 8 + 7] = sim.refl[at + i]
		var t := Time.get_ticks_usec()
		m.cloud.add_points(b, c, Vector3.ZERO)
		worst = maxi(worst, Time.get_ticks_usec() - t)
		at += c
		if (at / 64) % 8 == 0:
			await process_frame
	var t := Time.get_ticks_msec()
	while m.cloud.is_building():
		await process_frame
	print("%d points, worst add_points %d us, surface caught up %d ms later" % [n, worst, Time.get_ticks_msec() - t])
	m.camera.target = Vector3(0.2, -0.8, -1.2); m.camera.yaw = 12; m.camera.pitch = -22; m.camera.distance = 2.9
	m.camera._place()
	for i in 3:
		m.cloud.set_colour_mode(i)
		await _shot(dir, "surface_%d" % i)
	m.cloud.set_colour_mode(0)
	m._on_find_pressed()
	while m.find_button.disabled:
		await process_frame
	print(m.shape_list.text)
	await _shot(dir, "shapes")
	m.cloud.set_render_mode(1)
	m.hide_button.button_pressed = true
	await _shot(dir, "voxels")
	m.cloud.set_render_mode(0)
	await _shot(dir, "dots")
	# Back to Surface with a full cloud: everything is rebuilt after a reset.
	while m.cloud.count < m.cloud.MAX_POINTS:
		var i: int = m.cloud.count
		m.cloud._pos[i] = sim.pos[i % n]; m.cloud._nrm[i] = sim.nrm[i % n]; m.cloud._range[i] = 1.0
		m.cloud.count += 1
	m.cloud.configure(50)
	t = Time.get_ticks_msec()
	m.cloud.set_render_mode(2)
	var slow := 0
	var last := Time.get_ticks_msec()
	while m.cloud.is_building():
		await process_frame
		slow = maxi(slow, Time.get_ticks_msec() - last)
		last = Time.get_ticks_msec()
	print("400k points rebuilt in %d ms, slowest frame %d ms" % [Time.get_ticks_msec() - t, slow])
	m._on_clear_pressed()
	await process_frame
	await process_frame
	print("after clear: %d points, %d surface pieces" % [m.cloud.count, m.cloud._surface.get_child_count()])
	m.queue_free()
	await process_frame
	quit()
