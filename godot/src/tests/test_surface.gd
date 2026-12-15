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
	# Real walls rarely line up with the grid, so the same room is also tried at an angle.
	for yaw: float in [0.0, 30.0, 45.0]:
		print("--- room turned by %d degrees" % yaw)
		compare(sim, Basis(Vector3.UP, deg_to_rad(yaw)))
	holes()
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)


# A flat wall with round holes in it, and one loose scrap beside it.
func holes() -> void:
	print("--- holes in a wall")
	var sizes := [0.22, 0.24, 0.26, 0.7]
	var grid := SurfaceGrid.new(0.05)
	var n := Vector3(0.3, 0.1, 1).normalized()
	var turn := Basis(n.cross(Vector3.UP).normalized(), Vector3.UP, n).orthonormalized()
	for x in range(-100, 160):
		for y in range(-40, 41):
			var p := Vector2(x, y) * 0.02
			var solid := absf(p.x) < 2.0
			for i in sizes.size():
				solid = solid and p.distance_to(Vector2(i - 1.5, 0)) > sizes[i] / 2
			if solid or p.distance_to(Vector2(2.6, 0)) < 0.08:
				grid.add_point(turn * Vector3(p.x, p.y, 0), n, 2.0, 100)
	for k in grid.refresh():
		grid.build(k)
	var closed := grid.patches()
	var found := [0.0, 0.0, 0.0, 0.0, 0.0]
	var backwards := 0
	if not closed.is_empty():
		var v: PackedVector3Array = closed[0][Mesh.ARRAY_VERTEX]
		var ix: PackedInt32Array = closed[0][Mesh.ARRAY_INDEX]
		for i in range(0, ix.size(), 3):
			var face := (v[ix[i + 2]] - v[ix[i]]).cross(v[ix[i + 1]] - v[ix[i]])
			backwards += int(face.dot(n) < -1e-9)
			var at := turn.inverse() * (v[ix[i]] + v[ix[i + 1]] + v[ix[i + 2]]) / 3
			found[clampi(roundi(at.x + 1.5), 0, 4)] += face.length() / 2 * 1e4
	print("  cm2 closed in holes of 22, 24, 26 and 70 cm, and on the scrap: ", found.map(func(a): return roundi(a)))
	check(found[0] > 0 and found[1] > 0 and found[2] > 0, "small holes are closed")
	check(found[3] == 0 and found[4] == 0, "a large one stays open, and the scrap gets no back")
	check(backwards == 0, "patches face the same way as the wall")


func compare(sim, turn: Basis) -> void:
	var full := measure(sim, turn, false)
	var merged := measure(sim, turn, true)
	check(full.open < 0.05 * full.edges, "triangles are connected")
	check(merged.open < full.open, "merging opens no gaps, and some are closed")
	check(merged.tris < 0.5 * full.tris, "merging flat areas at least halves the triangles")
	check(absf(merged.area / full.area - 1.0) < 0.03, "merging keeps the surface's area")


func measure(sim, turn: Basis, simplify: bool) -> Dictionary:
	print("flat areas merged:" if simplify else "full detail:")
	var grid := SurfaceGrid.new(0.05)
	grid.simplify = simplify
	var pieces := {}
	# In batches, as it arrives from the scanner: what is rebuilt has to match what is kept.
	var spent := 0
	var rebuilt := 0
	for from in range(0, sim.pos.size(), 2000):
		for i in range(from, mini(from + 2000, sim.pos.size())):
			var d: float = sim.pos[i].length()
			grid.add_point(turn * sim.pos[i], turn * sim.nrm[i], d, sim.refl[i], sim.voxel(d))
		var t := Time.get_ticks_usec()
		for k in grid.refresh():
			pieces[k] = grid.build(k)
			rebuilt += 1
		pieces[Vector3i.MAX] = grid.patches() if simplify else []
		spent += Time.get_ticks_usec() - t
	var err: Array[float] = []
	var area := 0.0
	var wrong_area := 0.0
	var facing := 0.0
	var winding := 0
	var backwards := 0.0
	var bad_lines := 0
	var behind := 0
	var edges := {}
	for key: Vector3i in pieces:
		var piece: Array = pieces[key]
		if piece.is_empty():
			continue
		var was := [err.size(), winding, area]
		var a: Array = piece[0]
		var v: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var nr: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
		var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX]
		var sides := {}
		for i in range(0, ix.size(), 3):
			var p := v[ix[i]]
			var q := v[ix[i + 1]]
			var r := v[ix[i + 2]]
			var off := absf(sim.sdf(turn.inverse() * (p + q + r) / 3))
			var size := (q - p).cross(r - p).length() / 2
			err.append(off)
			area += size
			if off > 0.025:
				wrong_area += size
			var n := nr[ix[i]]
			if n.dot(-p) > 0:
				facing += size
			if (r - p).cross(q - p).dot(n) > 0:
				winding += 1
			else:
				backwards += size
			for e in [[0, 1], [1, 2], [2, 0]]:
				var x: int = ix[i + e[0]]
				var y: int = ix[i + e[1]]
				sides[Vector2i(mini(x, y), maxi(x, y))] = true
				var vx := Vector3i((v[x] * 1e5).round())
				var vy := Vector3i((v[y] * 1e5).round())
				var id = [vx, vy] if vx < vy else [vy, vx]
				edges[id] = edges.get(id, 0) + 1
		if key == Vector3i.MAX:
			print("  patches: %d triangles, %.2f m2, winding %.1f%%" % [err.size() - was[0], area - was[2],
				100.0 * (winding - was[1]) / (err.size() - was[0])])
		var lines: PackedInt32Array = piece[1]
		for i in range(0, lines.size(), 2):
			bad_lines += int(not sides.erase(Vector2i(mini(lines[i], lines[i + 1]), maxi(lines[i], lines[i + 1]))))
		for w in v:
			var p := turn.inverse() * w
			behind += int(p.z > 1.0 and absf(p.x) < 1.0)
	var tris := err.size()
	err.sort()
	var open := 0
	for e in edges.values():
		open += int(e == 1)
	# By area, since after merging most triangles are small ones along edges.
	print("  %d triangles, %.1f m2 (%.1f%% misplaced), error median %.1f p95 %.1f mm" % [tris, area,
		100.0 * wrong_area / area, err[tris / 2] * 1e3, err[tris * 95 / 100] * 1e3])
	print("  open edges %d of %d, winding %.1f%% (%.1f%% of the area), facing %.1f%%, %.1f ms per chunk" % [open, edges.size(),
		100.0 * winding / tris, 100.0 - 100.0 * backwards / area, 100.0 * facing / area, spent / 1000.0 / rebuilt])
	check(wrong_area < 0.05 * area, "95% of the area within half a voxel of the truth")
	check(backwards < 0.02 * area, "winding agrees with the normals")
	check(facing > 0.95 * area, "surface faces the scanner")
	check(bad_lines == 0, "every net line lies on a triangle's edge")
	check(behind == 0, "unscanned area stays open")
	return {"tris": tris, "area": area, "open": open, "edges": edges.size()}
