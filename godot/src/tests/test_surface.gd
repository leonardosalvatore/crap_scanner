# ./godot --headless --path src -s tests/test_surface.gd
extends SceneTree

var fails := 0


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	var sim = load("res://tests/sim.gd").new()
	sim.objects = [
		{"type": "box", "center": Vector3(-0.8, -0.9, -1.4), "size": Vector3(0.5, 0.6, 0.4), "yaw": 0.5},
		{"type": "sphere", "center": Vector3(0.3, -0.9, -1.5), "r": 0.3},
		{"type": "cylinder", "center": Vector3(1.3, -0.8, -1.2), "r": 0.2, "h": 0.8},
	]
	sim.scan(1800, -2.0, 2.0)
	print("%d points" % sim.pos.size())
	var grid := SurfaceGrid.new(0.05)
	var t := Time.get_ticks_usec()
	for i in sim.pos.size():
		grid.add_point(sim.pos[i], sim.nrm[i], sim.pos[i].length(), sim.refl[i])
	print("add: %.1f us/point" % (float(Time.get_ticks_usec() - t) / sim.pos.size()))
	t = Time.get_ticks_usec()
	var tris := 0
	var err := PackedFloat32Array()
	var facing := 0
	var winding := 0
	var edges := {}
	var lost := 0
	for k in grid.dirty:
		var a := grid.build(k)
		if a.is_empty():
			continue
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var nr: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
		var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		tris += ix.size() / 3
		for i in range(0, ix.size(), 3):
			var p := v[ix[i]]; var q := v[ix[i + 1]]; var r := v[ix[i + 2]]
			err.append(absf(sim.sdf((p + q + r) / 3)))
			var n := nr[ix[i]]
			if n.dot(-p) > 0: facing += 1
			if (r - p).cross(q - p).dot(n) > 0: winding += 1
			if p.length() > 2.4 and false: lost += 1
			for e in [[p, q], [q, r], [r, p]]:
				var x := Vector3i((e[0] * 1e5).round()); var y := Vector3i((e[1] * 1e5).round())
				var id = [x, y] if x < y else [y, x]
				edges[id] = edges.get(id, 0) + 1
	print("build+check: %d chunks, %d ms, %d triangles" % [grid.dirty.size(), (Time.get_ticks_usec() - t) / 1000, tris])
	t = Time.get_ticks_usec()
	for k in grid.dirty: grid.build(k)
	print("build only: %.1f ms/chunk" % ((Time.get_ticks_usec() - t) / 1000.0 / grid.dirty.size()))
	var sorted := Array(err); sorted.sort()
	print("error mm: median %.1f  p90 %.1f  p95 %.1f  max %.1f" % [sorted[sorted.size() / 2] * 1e3, sorted[sorted.size() * 9 / 10] * 1e3, sorted[sorted.size() * 95 / 100] * 1e3, sorted[-1] * 1e3])
	var open := 0; var multi := 0
	for e in edges.values():
		if e == 1: open += 1
		elif e > 2: multi += 1
	print("edges %d: open %d (%.1f%%), shared by 3+ %d; facing sensor %.1f%%, winding %.1f%%" % [edges.size(), open, 100.0 * open / edges.size(), multi, 100.0 * facing / tris, 100.0 * winding / tris])
	check(sorted[sorted.size() * 95 / 100] < 0.025, "95% of triangles within half a voxel of the truth")
	check(open < 0.12 * edges.size(), "triangles are connected")
	check(winding > 0.98 * tris, "winding agrees with the normals")
	check(facing > 0.95 * tris, "surface faces the scanner")
	# Nothing was scanned behind the scanner: no triangles there.
	var behind := 0
	for k in grid.dirty:
		var a := grid.build(k)
		if not a.is_empty():
			for p in a[Mesh.ARRAY_VERTEX]:
				if p.z > 1.0 and absf(p.x) < 1.0: behind += 1
	check(behind == 0, "unscanned area stays open")
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
