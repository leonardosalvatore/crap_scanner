# Checks the three-sided cubes that voxels are drawn as, with the maths of cube.gdshaderinc.
# ./godot --headless --path src -s tests/test_voxels.gd
extends SceneTree


func _initialize() -> void:
	var arrays: Array = load("res://scripts/cloud.gd").cube()
	var index: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var sides := 0
	var bad := 0
	var rng := RandomNumberGenerator.new()
	for attempt in 500:
		var eye := Vector3(rng.randf_range(-3, 3), rng.randf_range(-3, 3), rng.randf_range(-3, 3))
		if maxf(absf(eye.x), maxf(absf(eye.y), absf(eye.z))) < 0.6:
			continue  # inside the cube
		var seen := {}
		for t in range(0, index.size(), 3):
			var p: Array[Vector3] = []
			var n: Vector3
			for k in 3:
				p.append(arrays[Mesh.ARRAY_VERTEX][index[t + k]])
				n = arrays[Mesh.ARRAY_NORMAL][index[t + k]]
				if eye.dot(n) < 0.0:
					var axis := Vector3(n.y, n.z, n.x)
					p[k] = 2.0 * p[k].dot(axis) * axis - p[k]
					n = -n
				bad += int(not is_equal_approx(p[k].dot(n), 0.5))  # on that side of the cube
			bad += int((p[2] - p[0]).cross(p[1] - p[0]).dot(n) <= 0.0)  # clockwise from outside
			seen[n] = seen.get(n, 0.0) + (p[2] - p[0]).cross(p[1] - p[0]).length() / 2
		for n: Vector3 in [Vector3.LEFT, Vector3.RIGHT, Vector3.UP, Vector3.DOWN, Vector3.FORWARD, Vector3.BACK]:
			if eye.dot(n) > 0.5:  # the camera sees this side
				sides += 1
				bad += int(not is_equal_approx(seen.get(n, 0.0), 1.0))
	print("  %d vertices, %d triangles, %d sides seen, %d wrong" % [arrays[Mesh.ARRAY_VERTEX].size(),
		index.size() / 3, sides, bad])
	print("PASSED" if bad == 0 and sides > 500 and index.size() == 18 else "FAILED")
	quit(0 if bad == 0 and sides > 500 and index.size() == 18 else 1)
