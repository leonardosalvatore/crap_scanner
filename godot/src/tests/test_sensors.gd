# The choice of sensor, and the SR18's way into the viewer. With a stand-in for its helper, so no
# sensor is needed.   ./godot --headless --path src -s tests/test_sensors.gd
extends SceneTree

var fails := 0
var m: Node


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func frame(type: int, payload: PackedByteArray) -> PackedByteArray:
	var b := PackedByteArray([0xA5, 0x5A, type, payload.size() & 255, payload.size() >> 8])
	b.append_array(payload)
	var crc := 0
	for i in range(2, b.size()):
		crc ^= b[i]
	b.append(crc)
	return b


func state(fault: int, dirty: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(17)
	b.encode_u16(4, 300)
	b[8] = dirty
	b[9] = 1
	b.encode_u32(10, 10000)
	b[14] = 2 if fault else 0
	b.encode_u16(15, fault)
	b.append_array("input voltage abnormal".to_ascii_buffer() if fault else PackedByteArray())
	return frame(6, b)


func text(error: bool, what: String) -> PackedByteArray:
	return frame(7, PackedByteArray([int(error)]) + what.to_utf8_buffer())


func stream() -> PackedByteArray:
	var hello := PackedByteArray([2, 18, 50, 0, 0, 0, 0, 0, 0, 0, 0xDC, 5, 4])
	var points := PackedByteArray()
	points.resize(11 + 8)
	points.encode_u16(8, 1)
	points[10] = 2
	points.encode_s16(11, 1000)
	points.encode_s16(13, 24000)  # 48 m ahead, which millimetres could not say
	return text(false, "Starting") + frame(1, hello) + frame(5, points) + state(0x0116, 26)


func wait_for(what: Callable) -> bool:
	for i in 300:
		if what.call():
			return true
		await create_timer(0.01).timeout
	return false


# What fill.gdshader does, on the same bytes that it gets.
func _fill_maths(cloud) -> void:
	var img: Image = cloud._fill_mat.get_shader_parameter("ends").get_image()
	var pts: Image = cloud._fill_mat.get_shader_parameter("points").get_image()
	var lines: PackedInt32Array = cloud._turn["lines"]
	var wrong := 0
	var late := 0
	var down: Array[Array] = []
	for i in lines.size() / 2:
		var p: Array[Vector3] = []
		var size: Array[float] = []
		for e in 2:
			var c := img.get_pixel((i * 2 + e) % img.get_width(), (i * 2 + e) / img.get_width())
			var at := c.r8 + c.g8 * 256 + c.b8 * 65536
			wrong += int(at != lines[i * 2 + e])
			var x := at % 200 * 5
			p.append(Vector3(pts.get_pixel(x, at / 200).a, pts.get_pixel(x + 1, at / 200).a, pts.get_pixel(x + 2, at / 200).a))
			size.append(pts.get_pixel(x + 1, at / 200).g)
			wrong += int(not p[-1].is_equal_approx(cloud.point(at)))
		var turned := absf(Vector2(p[0].x, p[0].z).angle_to(Vector2(p[1].x, p[1].z)))
		if turned < 0.55 * size[0] / Vector2(p[0].x, p[0].z).length():
			late += int(i >= cloud._turn["down"])
			down.append([p[0], p[1], size[0], size[1]])
	check(wrong == 0, "the shader gets the right points")
	check(late == 0, "and every line that goes down, as those come first")
	check(down.size() > 0.3 * lines.size() / 2 and down.size() < 0.37 * lines.size() / 2, "a third of the lines go down: %d" % down.size())
	var made := []
	for grow: float in [0.5, 1.0, 2.0, 5.0]:
		var cubes := 0
		var overlaps := 0
		var open := 0
		var numbers := {}
		for l in down:
			var a: Vector3 = l[0]
			var b: Vector3 = l[1]
			var along := b - a
			var away := Vector2(a.x + b.x, a.z + b.z).normalized()
			var side := maxf(absf(along.y), absf(Vector2(along.x, along.z).dot(away)))  # gap * straight
			var cube := maxf(l[2], l[3]) * grow
			var space := side - cube
			var count := clampf(roundf(space / cube), 0, 12)
			var columns := roundf(TAU / (l[2] / Vector2(a.x, a.z).length()) * 0.9)
			var number := floorf((atan2(a.x, -a.z) / TAU + 0.5) * columns)
			if fmod(number, maxf(ceilf(grow * 0.9 - 0.01), 1)) >= 0.5:
				continue
			numbers[number] = true
			if count == 0:
				continue
			cubes += int(count)
			var room := space / count
			open += int(room > cube * 1.5)
			var before: float = 0.0
			var before_size: float = l[2] * grow
			for k in int(count) + 1:
				var t := (cube * 0.5 + (k + 0.5) * room) / side if k < count else 1.0
				var size := minf(lerpf(l[2], l[3], t) * grow, room) if k < count else float(l[3]) * grow
				overlaps += int((t - before) * side < (size + before_size) * 0.499)
				before = t
				before_size = size
		made.append(cubes)
		print("  size %.1fx: %d cubes in %d columns, %d lines with gaps left" % [grow, cubes, numbers.size(), open])
		check(overlaps == 0, "none reaches into another")
	check(made[1] > 2 * cloud.count and made[0] > made[1] and made[1] > made[2] and made[2] > made[3], "the bigger, the fewer")


# The simulated SR18 through the real helper
func _whole_turns() -> void:
	var bare := PackedByteArray()  # no points, three lines
	bare.resize(20 + 3 * 8)
	bare.encode_u32(8, 6)
	check(NovaProtocol.turn_of(bare)["down"] == 3, "a turn recorded before lines were sorted uses them all")
	check(NovaProtocol.turn_of(bare + PackedByteArray([1, 0, 0, 0]))["down"] == 1, "and a new one those that go down")
	m.select_sensor(Sensors.SR18)
	m.get_node("%RangeList").item_selected.emit(4)
	var file: String = await load("res://tests/demo.gd").write_ranges(self)
	m._proto.pipe = true
	m._port.launch(["--sim", file])
	m._start()
	var cloud = m.cloud
	check(await wait_for(func(): return cloud.turns >= 3), "whole turns arrive")
	check(cloud.count > 10000 and cloud.count <= 10800, "each in place of the last: %d points" % cloud.count)
	var up := 0
	var floor_points := 0
	for i in cloud.count:
		if absf(cloud.point(i).y + 1.2) < 0.08:
			floor_points += 1
			up += int(cloud.normal(i).y > 0.8)
	print("  %d of %d floor points face up" % [up, floor_points])
	check(up > 100, "with a floor at -1.2 m that faces up: %d points" % up)
	check(m._proto.bad_crc == 0 and m._proto.skipped == 0, "and nothing garbled")
	for mode in 3:
		var was: int = cloud.turns
		m._on_render_selected(mode)
		await wait_for(func(): return cloud.turns > was + 1)
		var node = cloud._surface._meshes.get(cloud._surface.TURN)
		var shown: int = cloud.multimesh.visible_instance_count
		check((shown == 0 and node != null and node.mesh != null) if mode == 2 else shown == cloud.count,
			["dots", "voxels", "and the surface are live"][mode])
	m._on_render_selected(1)
	check(cloud._fill.visible and cloud._fill.multimesh.visible_instance_count == cloud._turn["down"],
		"voxels fill the gaps between the rows: %d lines" % cloud._fill.multimesh.visible_instance_count)
	_fill_maths(cloud)
	m._on_render_selected(0)
	check(not cloud._fill.visible, "dots do not")
	var turn: Dictionary = cloud._turn.duplicate()
	var uv2: PackedVector2Array = turn["uv2"].duplicate()
	for i in 7:
		uv2[uv2.size() - 1 - i].y = 0
	turn["uv2"] = uv2
	cloud.show_turn(turn)
	check(cloud.multimesh.visible_instance_count == cloud.count - 7, "and leave out points that only close holes")
	m._on_render_selected(1)
	m.get_node("%FillButton").button_pressed = false
	check(not cloud._fill.visible, "nor do voxels with Fill the gaps off")
	m.get_node("%FillButton").button_pressed = true
	await wait_for(func(): return cloud.turns > 1)
	check(cloud._fill.visible, "and on again")
	var before: int = cloud.turns
	var began := Time.get_ticks_msec()
	var worst := 0
	while Time.get_ticks_msec() - began < 3000:
		var frame := Time.get_ticks_usec()
		await process_frame
		worst = maxi(worst, Time.get_ticks_usec() - frame)
	check(absi(cloud.turns - before - 15) <= 2, "%d turns in 3 s, longest frame %.0f ms" % [cloud.turns - before, worst / 1000.0])

	m.get_node("%LatestButton").button_pressed = false
	check(await wait_for(func(): return cloud.turns == 0 and cloud.count > 0), "without deleting, points add up")
	check(not m.get_node("%VoxelList").disabled, "in voxels of a size to choose")
	var some: int = cloud.count
	check(await wait_for(func(): return cloud.count > some + 3000), "to more and more: %d" % cloud.count)
	m.get_node("%LatestButton").button_pressed = true
	check(await wait_for(func(): return cloud.turns > 1 and cloud.count <= 10800), "and back")
	check(m.get_node("%VoxelList").disabled, "where the distance sets the size")
	m._disconnect()
	check(cloud.count > 0, "disconnecting leaves the last turn")
	m.select_sensor(Sensors.NOVA20)
	check(cloud.count == 0 and cloud.turns == 0 and cloud._pos.size() == cloud.room, "which the NOVA 20 clears away")


func _run() -> void:
	m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	var aim = m.get_node("%Aim")
	check(m._sensor == Sensors.NOVA20 and aim.beams == 20 and aim.reach == 8.0, "starts with the NOVA 20")
	check(not m._remember, "and tests leave the settings alone")
	check(not m.get_node("%Sr18Options").visible, "whose options are its own")
	check(not m.get_node("%FillButton").visible and not m.get_node("%HideDirtyButton").visible, "wherever they are")
	check(m.get_node("%LatestButton").disabled and not m.get_node("%LatestButton").button_pressed, "and which keeps every point")
	m.get_node("%SensorViewButton").button_pressed = true
	m.select_sensor(Sensors.SR18)
	await process_frame
	check(m.get_node("%SensorWindow").visible, "the sensor view stays open for the SR18")
	check((-m.sensor_camera.global_basis.z).is_equal_approx(Vector3.BACK) and m.sensor_camera.global_basis.y.is_equal_approx(Vector3.UP)
		and is_equal_approx(m.sensor_camera.fov, 90.0), "and looks away from its cable, level")
	check(aim._frustum.is_visible_in_tree() and (-aim._frustum.global_basis.z).is_equal_approx(Vector3.BACK), "as the pyramid shows")
	m.get_node("%SensorViewButton").button_pressed = false
	check(aim.beams == 0 and not aim._fan.visible and not aim._frustum.visible, "the SR18 shows no beams, nor the view's pyramid")
	check(not m.get_node("%RaysButton").visible and not m.get_node("%SpotsButton").visible, "nor their checkboxes")
	check(m.get_node("%LatestButton").button_pressed and not m.get_node("%LatestButton").disabled, "old points are deleted")
	check(m.get_node("%FillButton").visible and m.get_node("%HideDirtyButton").visible, "it can fill gaps and hide dirt")
	check(m.get_node("%Sr18Options").visible and m.cloud.render_mode == 0, "and shows its options, and dots")

	var found := Sr18Port.pairs(PackedStringArray(["usb-a-if00", "usb-b-if00", "usb-b-if02", "usb-c-if02"]))
	check(found.size() == 1 and found[0]["path"] == "/dev/serial/by-id/usb-b", "an adapter is a pair of ports")

	# The stand-in sends its frames, writes down what it is told, and ends when told to quit.
	var dir := OS.get_user_data_dir()
	var data := dir.path_join("test_stream.bin")
	var told := dir.path_join("test_told.txt")
	var file := FileAccess.open(data, FileAccess.WRITE)
	file.store_buffer(stream())
	file.close()
	var stand_in := 'cat "$0"; while read -r l; do echo "$l" >> "$1"; [ "$l" = X ] && exit; done'
	DirAccess.remove_absolute(told)
	check(m._port.start("sh", ["-c", stand_in, data, told]) == "", "the helper starts")
	m._start()
	check(await wait_for(func(): return not m._state.is_empty()), "and its frames arrive")
	check(m._streaming and m.cloud.count == 1, "with a point")
	check(m.cloud.point(0).is_equal_approx(Vector3(2, 0, -48)), "48 m away: %s" % m.cloud.point(0))
	m._update_status()
	check("0x0116 input voltage abnormal (SHUT DOWN)" in m.status.text, "a fault is shown, though points arrive")
	check("dirty for 26%" in m.status.text and "300 rpm" in m.status.text, "and so are the window and the motor")
	m.get_node("%RangeList").item_selected.emit(1)
	m.get_node("%HideDirtyButton").button_pressed = true
	m._on_clear_pressed()
	var began := Time.get_ticks_msec()
	m._disconnect()
	check(Time.get_ticks_msec() - began < 1000 and not m._port.is_open(), "it quits when told to")
	var lines := FileAccess.get_file_as_string(told).split("\n", false)
	check(Array(lines) == ["S", "range 10", "dirty 0", "c", "X"], "and was told the options: %s" % ", ".join(lines))
	check(m._port.options["range"] == 10, "which it will also get the next time")

	# One that gives up
	file = FileAccess.open(data, FileAccess.WRITE)
	file.store_buffer(text(true, "The SR18 does not answer."))
	file.close()
	m._port.start("sh", ["-c", 'cat "$0"', data])
	check(await wait_for(func(): return not m._port.is_open()), "a helper that gives up is noticed")
	m._update_status()
	check("The SR18 does not answer." in m.status.text, "and why is shown")
	DirAccess.remove_absolute(data)
	DirAccess.remove_absolute(told)

	var slider: Slider = m.get_node("%VoxelSizeSlider")
	var row: Control = m.get_node("%VoxelSizeRow")
	m._on_render_selected(2)
	check(not row.visible and slider.value == 1.0 and slider.max_value == 5.0, "voxels start at their own size")
	m._on_render_selected(1)
	slider.value = 5.0
	check(row.visible and m.cloud._voxels_mat.get_shader_parameter("grow") == 5.0
		and m.get_node("%VoxelSizeValue").text == "5.0x", "and a slider makes them up to 5 times as big")
	slider.value = 1.0
	m._on_render_selected(2)
	var depth: Button = m.get_node("%DepthButton")
	var glow: Button = m.get_node("%GlowButton")
	var shading: MeshInstance3D = m.get_node("%DepthShading")
	var env: Environment = m.get_node("%WorldEnvironment").environment
	check(shading.visible and shading.get_surface_override_material(0).get_shader_parameter("strength") == 2.0
		and env.glow_enabled and env.glow_intensity == 2.0, "depth shading and glow are on, at 2")
	depth.button_pressed = false
	check(not shading.visible and env.glow_enabled, "depth shading can be switched off")
	depth.button_pressed = true
	glow.button_pressed = false
	check(shading.visible and not env.glow_enabled, "and so can the glow")
	glow.button_pressed = true
	m._on_render_selected(0)
	check(not shading.visible and not env.glow_enabled and not m.get_node("%DepthButton").visible
		and not m.get_node("%GlowButton").visible, "dots have neither")
	for mode in [1, 2]:
		m._on_render_selected(mode)
		check(shading.visible and env.glow_enabled and m.get_node("%DepthButton").visible
			and m.get_node("%GlowButton").visible, "%s both" % ["", "voxels have", "the surface has"][mode])

	m.select_sensor(Sensors.NOVA20)
	await process_frame
	check(m._port is SerialPort and aim.beams == 20 and aim._fan.visible and m.cloud.count == 0
		and m.cloud.render_mode == 2, "and back to the NOVA 20")
	check(m.get_node("%SensorViewButton").visible and not m.get_node("%SensorWindow").visible, "with its sensor view, closed")
	check((-m.sensor_camera.global_basis.z).is_equal_approx(Vector3.FORWARD) and is_equal_approx(m.sensor_camera.fov, 70.0), "that looks along its beam again")
	check(m.get_node("%RaysButton").visible and m.get_node("%LatestButton").disabled, "with its beams, and no turns")

	if Sr18Port.is_built():
		await _whole_turns()
	else:
		print("  --    whole turns not tested: run sr18/build.sh first")
	m.queue_free()
	await process_frame
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
