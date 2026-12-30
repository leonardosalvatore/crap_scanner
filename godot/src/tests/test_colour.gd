# ./godot --headless --path src -s tests/test_colour.gd
extends SceneTree

const VOXEL := 0.05

var fails := 0


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func _run() -> void:
	for name in ["surface", "net", "dots", "voxels", "fill", "legend"]:
		var uniforms: Array = load("res://scripts/%s.gdshader" % name).get_shader_uniform_list()
		check(not uniforms.is_empty(), name + " shader compiles")
	var cloud = load("res://scripts/cloud.gd").new()
	root.add_child(cloud)
	await process_frame
	cloud.configure(50)

	# A wall running away from the scanner, 0.7 to 5 m, half of it painted lighter. The signal drops
	# by 20 for every doubling of the distance.
	var rng := RandomNumberGenerator.new()
	rng.seed = 1
	var data := PackedByteArray()
	var n := 4000
	data.resize(n * 8)
	for i in n:
		var d := rng.randf_range(0.7, 5.0)
		var h := rng.randf_range(-1.2, 1.3)
		data.encode_s16(i * 8, 500)
		data.encode_s16(i * 8 + 2, int(d * 1000))
		data.encode_s16(i * 8 + 4, int(h * 1000))
		data[i * 8 + 6] = 0x77
		data[i * 8 + 7] = clampi(int(150 + (30 if rng.randf() < 0.5 else 0) - 20 * log(Vector3(0.5, d, h).length()) / log(2.0) + rng.randfn(0, 3)), 0, 255)
	cloud.add_points(data, n, Vector3.ZERO)
	var t := Time.get_ticks_usec()
	cloud._fit_scales()
	print("  fitting the scales takes %.1f ms" % ((Time.get_ticks_usec() - t) / 1000.0))
	check(absf(cloud._refl_per_octave + 20) < 3, "fading with distance is found: %.1f per doubling, really -20" % cloud._refl_per_octave)
	var scale: Vector2 = cloud._scales[cloud.Colour.REFLECTIVITY]
	check(absf(scale.y - scale.x - 38) < 8, "which leaves the two paints: scale is %.0f wide" % (scale.y - scale.x))
	scale = cloud._scales[cloud.Colour.HEIGHT]
	check(absf(scale.x + 1.2) < 0.1 and absf(scale.y - 1.3) < 0.1, "height runs from floor to ceiling")
	scale = cloud._scales[cloud.Colour.DISTANCE]
	var near := INF
	var far := 0.0
	for i in n:
		near = minf(near, cloud.point(i).length())
		far = maxf(far, cloud.point(i).length())
	check(absf(scale.x - near) < 0.001 and absf(scale.y - far) < 0.001,
		"distance runs from the closest point to the furthest: %.2f to %.2f m" % [scale.x, scale.y])
	var further := PackedByteArray()
	further.resize(8)
	further.encode_s16(2, 9000)
	cloud.add_points(further, 1, Vector3.ZERO)
	scale = cloud._scales[cloud.Colour.DISTANCE]
	check(absf(scale.x - near) < 0.001 and absf(scale.y - 9) < 0.001, "and its far end follows a point further out")
	for mode in cloud.Colour.values():
		cloud.set_colour_mode(mode)
		print("  legend: ", cloud.legend())
	while cloud._surface.is_busy():
		await process_frame
	cloud.set_colour_mode(cloud.Colour.NONE)
	var net: Node = cloud._surface._meshes.values()[0].get_child(0)
	cloud.show_net(false)
	check(net.visible, "without colours the net shows even when it is switched off")
	cloud.set_colour_mode(cloud.Colour.HEIGHT)
	check(not net.visible, "and with colours it is off again")
	cloud.show_net(true)
	check(net.visible, "until it is switched on")

	# A wall scanned once, twice, ... with one point per voxel each time.
	for size: float in [0.025, 0.05, 0.1, 0.2]:
		var seen := []
		for passes in [1, 3]:
			var grid := SurfaceGrid.new(VOXEL)
			for k in passes:
				for x in int(2.4 / size):
					for y in int(2.4 / size):
						var p := Vector3((x + rng.randf()) * size, (y + rng.randf()) * size, 0.013)
						grid.add_point(p, Vector3.BACK, 2.0, 100, size)
			var sum := 0.0
			var num := 0
			for key in grid.refresh():
				var piece := grid.build(key)
				if not piece.is_empty():
					for i in piece[0][Mesh.ARRAY_VERTEX].size():
						var v: Vector3 = piece[0][Mesh.ARRAY_VERTEX][i]
						if v.x > 0.5 and v.x < 1.9 and v.y > 0.5 and v.y < 1.9:  # away from the edges
							sum += piece[0][Mesh.ARRAY_TEX_UV2][i].y
							num += 1
			seen.append(sum / num)
		check(absf(seen[0] - 1) < 0.4 and absf(seen[1] - 3) < 1.0,
			"coverage with %3.0f mm voxels: %.1f after one pass, %.1f after three" % [size * 1000, seen[0], seen[1]])
	cloud.queue_free()
	await process_frame
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
