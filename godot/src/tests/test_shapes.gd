# ./godot --headless --path src -s tests/test_shapes.gd
extends SceneTree

const Sim := preload("res://tests/sim.gd")


func scene(objects: Array, seed_value: int, noise := 0.01) -> Array[Dictionary]:
	var sim := Sim.new(seed_value)
	sim.noise = noise
	sim.objects = objects
	sim.scan(1800, -2.2, 2.2)
	var f := ShapeFinder.new()
	var t := Time.get_ticks_msec()
	var found := f.find(sim.pos, sim.nrm, 0.05)
	print("   %d points, %d planes, %d objects, %d ms" % [sim.pos.size(), f.planes, f.objects, Time.get_ticks_msec() - t])
	return found


func _initialize() -> void:
	var right := 0; var wrong := 0; var missed := 0; var ghosts := 0
	for noise: float in [0.005, 0.01, 0.02]:
		for size: float in [0.3, 0.4, 0.6]:
			for dist: float in [1.0, 1.5, 2.0]:
				var s := int(noise * 1e4 + size * 100 + dist * 7)
				var objs := []
				var floor_y := -1.2
				var i := 0
				for type in ["box", "sphere", "cylinder", "lying"]:
					var a := -1.5 + i * 1.0
					var at: Vector3 = Vector3(sin(a), 0, -cos(a)) * dist
					var o := {"type": type, "yaw": 0.3 + i * 0.4}
					var h: float = size / 2
					if type == "box": o["size"] = Vector3(size, size * 1.2, size * 0.8); h = size * 0.6
					if type == "sphere": o["r"] = size / 2
					if type == "cylinder": o["r"] = size / 2; o["h"] = size * 1.5; h = size * 0.75
					if type == "lying": o["type"] = "cylinder"; o["lying"] = true; o["r"] = size / 2; o["h"] = size * 1.5
					at.y = floor_y + h
					o["center"] = at
					objs.append(o)
					i += 1
				print("noise %.0f mm, size %.1f m, distance %.1f m" % [noise * 1e3, size, dist])
				var found := scene(objs, s, noise)
				for o in objs:
					var near := {}
					for f in found:
						if f.center.distance_to(o.center) < size * 0.7: near = f
					var truth: Vector3 = o.size if o.type == "box" else (Vector3.ONE * o.r * 2 if o.type == "sphere" else Vector3(o.r * 2, o.h, o.r * 2))
					var tag: String = o.type + (" lying" if o.get("lying", false) else "")
					if near.is_empty():
						missed += 1
						print("   %-15s not recognised" % tag)
					else:
						found.erase(near)
						var ts := [truth.x, truth.y, truth.z]; ts.sort()
						var fs := [near.size.x, near.size.y, near.size.z]; fs.sort()
						if near.type == o.type: right += 1
						else: wrong += 1
						print("   %-15s %s %s match %.2f  true %s  found %s  off %.0f mm" % [tag, "ok " if near.type == o.type else "WRONG", near.type, near.match, ts.map(func(x): return roundi(x * 100)), fs.map(func(x): return roundi(x * 100)), near.center.distance_to(o.center) * 1e3])
				ghosts += found.size()
	print("empty room")
	ghosts += scene([], 5).size()
	print("clutter")
	var rng := RandomNumberGenerator.new(); rng.seed = 3
	var p := PackedVector3Array(); var n := PackedVector3Array()
	for i in 3000:
		p.append(Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * 0.3 + Vector3(0, 0, -2)); n.append(Vector3(rng.randfn(), rng.randfn(), rng.randfn()).normalized())
	ghosts += ShapeFinder.new().find(p, n, 0.05).size()
	print("right %d, wrong %d, not recognised %d, invented %d" % [right, wrong, missed, ghosts])
	quit()
