# How long the viewer's work takes on this device. Prints text only: ./android.sh --bench
# Each line of the second half is one thing on screen, with the milliseconds the graphics chip needs
# for a frame and the frames per second that come out of it (never above the screen's own rate).
extends RefCounted

const SETTLE_S := 0.6
const MEASURE_S := 1.5
const POINTS: Array[int] = [50000, 100000, 200000, 300000, 400000]
const MAX_VOXELS := 400000


static func say(text: String) -> void:
	print("BENCH " + text)


static func run(parent: Node, dir: String) -> void:
	var tree := parent.get_tree()
	var m = load("res://scenes/main.tscn").instantiate()
	parent.add_child(m)
	await tree.process_frame
	DisplayServer.screen_set_keep_on(true)
	say("%s, %s, %s" % [OS.get_model_name(), RenderingServer.get_video_adapter_name(),
		RenderingServer.get_current_rendering_method()])
	var view: SubViewport = m.auto_camera.get_parent()
	RenderingServer.viewport_set_measure_render_time(view.get_viewport_rid(), true)
	m.auto_camera.animate = false
	m.get_node("%Aim").hide()
	say("window %s, picture %s" % [tree.root.size, view.size])

	await _nova20(tree, m, dir.path_join("nova20"), view)
	await _sr18(tree, m, dir.path_join("sr18"), view)
	say("done")
	tree.quit()


static func frames_of(dir: String) -> Array[PackedByteArray]:
	var out: Array[PackedByteArray] = []
	for path in Recording.files(dir):
		var file := FileAccess.open(path, FileAccess.READ)
		var head := Recording.read_header(file)
		out.append(head["hello"])
		while true:
			var record := Recording.read_record(file)
			if record.is_empty():
				break
			out.append(file.get_buffer(record["size"]))
	return out


# Without a sensor on, but with the options of the panel that matter here.
static func _look(m: Node, mode: int, depth: bool, glow: bool) -> void:
	m._on_render_selected(mode)
	m.get_node("%DepthButton").button_pressed = depth
	m.get_node("%GlowButton").button_pressed = glow


static func _measure(tree: SceneTree, view: SubViewport, what: String) -> void:
	await tree.create_timer(SETTLE_S).timeout
	var rid := view.get_viewport_rid()
	var gpu := PackedFloat32Array()
	var cpu := 0.0
	var worst := 0.0
	var began := Time.get_ticks_usec()
	var last := began
	while last - began < MEASURE_S * 1e6 or gpu.size() < 5:
		await tree.process_frame
		var now := Time.get_ticks_usec()
		worst = maxf(worst, (now - last) / 1000.0)
		last = now
		gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid))
		cpu += RenderingServer.viewport_get_measured_render_time_cpu(rid)
	var fps := gpu.size() * 1e6 / (last - began)
	cpu /= gpu.size()
	gpu.sort()
	say("%-44s gpu %6.1f ms   cpu %5.1f ms   %5.1f fps   worst frame %6.1f ms" % [what, gpu[gpu.size() / 2],
		cpu, fps, worst])


static func _nova20(tree: SceneTree, m: Node, dir: String, view: SubViewport) -> void:
	var cloud = m.cloud
	var proto := NovaProtocol.new()
	var decoding := 0
	var adding := 0
	for bytes in frames_of(dir):
		var t := Time.get_ticks_usec()
		proto.feed(bytes)
		var pkts: Array[Dictionary] = []
		while true:
			var pkt := proto.next()
			if pkt.is_empty():
				break
			pkts.append(pkt)
		var t2 := Time.get_ticks_usec()
		for pkt in pkts:
			m._handle(pkt)
		decoding += t2 - t
		adding += Time.get_ticks_usec() - t2
	var n: int = cloud.count
	say("nova20: %d points, per 1000: decoding %.2f ms, adding %.2f ms" % [n, decoding / float(n), adding / float(n)])
	var began := Time.get_ticks_msec()
	m._on_render_selected(cloud.Render.SURFACE)
	while cloud.is_building():
		await tree.process_frame
	var ms := Time.get_ticks_msec() - began
	say("nova20: surface built in %.1f s, %.0f points/s" % [ms / 1000.0, n * 1000.0 / ms])
	m.auto_camera.view.eye = Vector3(3.0, 2.0, 5.0)
	m.auto_camera.view.target = Vector3(0, -0.5, -1.0)
	for look: Array in [[false, false], [true, false], [false, true], [true, true]]:
		_look(m, cloud.Render.SURFACE, look[0], look[1])
		await _measure(tree, view, "surface, depth %d glow %d" % [int(look[0]), int(look[1])])
	m.get_node("%NetButton").button_pressed = false
	await _measure(tree, view, "surface, depth 1 glow 1, no net")
	m.get_node("%NetButton").button_pressed = true

	# The same scan over and over, slightly shifted, for as many points as it takes. Straight into
	# the drawing: the surface has no use for these.
	var mm: MultiMesh = cloud._mm
	var buffer := mm.buffer.slice(0, n * cloud.FLOATS)
	var whole := PackedFloat32Array()
	while whole.size() < POINTS[-1] * cloud.FLOATS:
		whole.append_array(buffer)
	whole.resize(POINTS[-1] * cloud.FLOATS)
	for i in range(n, POINTS[-1]):
		whole[i * cloud.FLOATS + 3] += (i / n) * 0.007
	mm.instance_count = POINTS[-1]
	mm.buffer = whole
	for mode: int in [cloud.Render.DOTS, cloud.Render.VOXELS]:
		for count in POINTS:
			if mode == cloud.Render.VOXELS and count > MAX_VOXELS:
				continue
			_look(m, mode, false, false)
			mm.visible_instance_count = count
			await _measure(tree, view, "%s, %d" % ["dots" if mode == cloud.Render.DOTS else "voxels", count])
	for look: Array in [[true, false], [false, true], [true, true]]:
		_look(m, cloud.Render.VOXELS, look[0], look[1])
		mm.visible_instance_count = POINTS[1]
		await _measure(tree, view, "voxels, %d, depth %d glow %d" % [POINTS[1], int(look[0]), int(look[1])])


static func _sr18(tree: SceneTree, m: Node, dir: String, view: SubViewport) -> void:
	var cloud = m.cloud
	m.select_sensor(Sensors.SR18)
	m._proto.pipe = true
	m.auto_camera.view.eye = Vector3(6.0, 6.0, 9.0)
	m.auto_camera.view.target = Vector3(0, 0, 0)
	var records := frames_of(dir)
	for mode: int in [cloud.Render.DOTS, cloud.Render.VOXELS, cloud.Render.SURFACE]:
		_look(m, mode, false, false)
		var worst := 0
		var sum := 0
		var turns := 0
		for bytes in records:
			var t := Time.get_ticks_usec()
			m._proto.feed(bytes)
			var before: int = cloud.turns
			m._handle_frames()
			var took := Time.get_ticks_usec() - t
			worst = maxi(worst, took)
			sum += took
			turns += int(cloud.turns != before)
			await tree.process_frame
		say("sr18: taking in a turn as %s: %.1f ms, worst %.1f ms (%d points)" % [["dots", "voxels", "surface"][mode],
			sum / 1000.0 / maxi(turns, 1), worst / 1000.0, cloud.count])
	for case: Array in [[cloud.Render.DOTS, false, false, false], [cloud.Render.SURFACE, false, false, false],
			[cloud.Render.SURFACE, true, true, false], [cloud.Render.VOXELS, false, false, false],
			[cloud.Render.VOXELS, false, false, true], [cloud.Render.VOXELS, true, false, true],
			[cloud.Render.VOXELS, false, true, true], [cloud.Render.VOXELS, true, true, true]]:
		_look(m, case[0], case[1], case[2])
		cloud.set_filling(case[3])
		await _measure(tree, view, "sr18 %s, depth %d glow %d fill %d" % [["dots", "voxels", "surface"][case[0]],
			int(case[1]), int(case[2]), int(case[3])])
	# The same with a coarser picture, and with one as fine as the screen
	_look(m, cloud.Render.VOXELS, true, true)
	var full := view.scaling_3d_scale
	for scale: float in [0.5, tree.root.content_scale_factor]:
		view.scaling_3d_scale = scale
		await _measure(tree, view, "sr18 voxels, everything on, picture x%.2f" % scale)
	_look(m, cloud.Render.SURFACE, true, true)
	await _measure(tree, view, "sr18 surface, depth 1 glow 1, picture x%.2f" % view.scaling_3d_scale)
	view.scaling_3d_scale = full
