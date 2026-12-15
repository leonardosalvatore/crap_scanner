# Boxes at every angle: the shape most easily mistaken for something else.
# ./godot --headless --path src -s tests/test_boxes.gd
extends SceneTree


func _initialize() -> void:
	var right := 0
	var wrong := 0
	var missed := 0
	for i in 72:
		var sim = load("res://tests/sim.gd").new(i + 1)
		var size := Vector3([0.3, 0.5, 0.7][i % 3], [0.3, 0.6, 0.9][(i / 3) % 3], 0.4)
		var yaw := deg_to_rad(i * 5.0)
		var o := {"type": "box", "size": size, "yaw": yaw, "center": Vector3(-0.8, -1.2 + size.y / 2, -1.4)}
		sim.objects = [o]
		sim.scan(1800, -2.0, 2.0)
		var f := ShapeFinder.new()
		var found := f.find(sim.pos, sim.nrm, 0.05)
		var text := "nothing"
		if found.is_empty():
			missed += 1
		else:
			var s: Dictionary = found[0]
			text = "%s %s cost %.2f match %.2f" % [s.type, (s.size * 100).round(), s.cost, s.match]
			if s.type == "box": right += 1
			else: wrong += 1
		if found.is_empty() or found[0].type != "box":
			print("yaw %3d size %s: %s" % [i * 5, (size * 100).round(), text])
			for g in f._groups():
				var p := PackedVector3Array()
				var n := PackedVector3Array()
				for j in g:
					p.append(f._p[j])
					n.append(f._n[j])
				print("     %d points, box fit: %s" % [p.size(), f._fit_box(p, n)])
	print("boxes: right %d, wrong %d, not recognised %d" % [right, wrong, missed])
	quit()
