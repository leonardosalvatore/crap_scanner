# Checks the colours from the camera's picture against what the demo's hall is painted with. The
# lookup is the one of camera_colour in colour.gdshaderinc, done over here.
# ./godot --headless --path src -s tests/test_picture.gd      needs ../sr18/build.sh
extends SceneTree

const Demo := preload("res://tests/demo.gd")
const ALIKE := 0.12  # of the way from black to white, for each of red, green and blue

var failed := false
var sim = load("res://tests/sim.gd").new()


func check(ok: bool, what: String) -> void:
	print("  %s    %s" % ["ok" if ok else "FAIL", what])
	failed = failed or not ok


func _initialize() -> void:
	_run()


# Mean over the pixels something this wide covers, or alpha 0 where the camera does not look.
func look(image: Image, to_picture: Transform3D, p: Vector3, width: float) -> Color:
	var at := to_picture * p
	var uv := Vector2(at.x, at.y) / at.z
	if at.z < 0.05 or uv != uv.clamp(Vector2.ZERO, Vector2.ONE):
		return Color(0, 0, 0, 0)
	var middle := uv * Vector2(image.get_size())
	var half := width / at.z * CameraView.FOCAL_PX / 2
	var sum := Vector3.ZERO
	var n := 0
	for y in range(maxi(int(middle.y - half), 0), mini(int(middle.y + half), image.get_height() - 1) + 1):
		for x in range(maxi(int(middle.x - half), 0), mini(int(middle.x + half), image.get_width() - 1) + 1):
			var c := image.get_pixel(x, y)
			sum += Vector3(c.r, c.g, c.b)
			n += 1
	return Color(sum.x / n, sum.y / n, sum.z / n)


static func alike(a: Color, b: Color) -> bool:
	return maxf(absf(a.r - b.r), maxf(absf(a.g - b.g), absf(a.b - b.b))) < ALIKE


func _run() -> void:
	sim.room = Demo.ROOM
	sim.objects = Demo.scenery()
	var view := CameraView.new()
	var pixel := Vector2(100, 400)
	var there := view.pose.origin + view.ray(pixel) * 3.0
	var seen := view.to_picture() * there
	check((Vector2(seen.x, seen.y) / seen.z * Vector2(CameraView.SIZE)).distance_to(pixel) < 0.01, "a pixel's direction leads back to that pixel")
	var ahead := view.to_picture() * Vector3(0, 0.9, 3)
	var right := view.to_picture() * Vector3(-0.5, 0.9, 3)
	var above := view.to_picture() * Vector3(0, 1.4, 3)
	check(ahead.z > 0 and right.x / right.z > ahead.x / ahead.z and above.y / above.z < ahead.y / ahead.z,
		"it looks away from the cable, with -x on the right and up on top")
	check((view.to_picture(true) * (there * Vector3(-1, -1, 1))).is_equal_approx(seen), "and the same upside down")

	# Turns through the real helper and the whole viewer
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	check(not m.colour_buttons[m.cloud.Colour.CAMERA].visible, "a sensor without a camera does not offer its colours")
	m.select_sensor(Sensors.DEMO)
	m._on_connect_pressed()
	check(m.cloud.colour_mode == m.cloud.Colour.CAMERA and m.cloud.render_mode == m.cloud.Render.VOXELS, "the demo starts with coloured voxels")
	var right_ones := 0
	var in_view := 0
	var ball_ones := 0
	var ball_right := 0
	var ball_turns := 0
	var pos := PackedVector3Array()  # of a turn with the ball on this side
	var began := Time.get_ticks_msec()
	var done := 0
	while done < 12 and Time.get_ticks_msec() - began < 40000:
		await process_frame
		if m.cloud.turns <= done * 4:  # looking at every fourth covers most of the ball's round
			continue
		done += 1
		var image: Image = m.cloud._picture.get_image() if DisplayServer.get_name() != "headless" else null
		if image == null:  # headless keeps no textures, so make the same one again
			image = m._demo_camera.picture(m.cloud._pos)
		var angle := DemoCamera.find_ball(m.cloud._pos)
		var ball := Vector3.INF
		if not is_nan(angle):
			ball = Vector3(sin(angle), 0, -cos(angle)) * DemoCamera.PATH_M + Vector3.UP * DemoCamera.HEIGHT_M
			pos = m.cloud._pos
		var here := 0
		for i in m.cloud.count:
			var p: Vector3 = m.cloud.point(i)
			var c := look(image, view.to_picture(), p, p.length() * TAU / 600 * 0.9)
			if c.a == 0.0:
				continue
			var off := p.distance_to(ball) - DemoCamera.BALL_M
			if absf(off) < 0.08:
				here += 1
				ball_ones += 1
				ball_right += int(c.r > c.b + 0.2 or alike(c, Color(0.8, 0.78, 0.74)))
			elif i % 5 == 0:
				in_view += 1
				right_ones += int(alike(c, Demo.paint(sim, p)))
		ball_turns += int(here > 0)
	check(done == 12, "turns arrive")
	print("        %.1f%% of a turn is in the camera's view" % (in_view * 500.0 / done / maxi(m.cloud.count, 1)))
	check(in_view > 1000 and right_ones > in_view * 0.9, "the hall: %.1f%% have the right colour" % (100.0 * right_ones / maxi(in_view, 1)))
	check(ball_turns >= 1 and ball_right > ball_ones * 0.85, "the ball, seen in %d turns: %.1f%% do" % [ball_turns, 100.0 * ball_right / maxi(ball_ones, 1)])
	var other := PackedVector3Array()
	for p in pos:
		other.append(p * Vector3(-1, -1, 1))
	check(is_equal_approx(DemoCamera.find_ball(pos), DemoCamera.find_ball(other, true)), "and is found upside down too")
	var t := Time.get_ticks_usec()
	for i in 20:
		m._demo_camera.picture(pos)
	print("        a picture takes %.1f ms, on the decoder's thread" % ((Time.get_ticks_usec() - t) / 20000.0))
	m.select_sensor(Sensors.SR18)
	check(m.cloud.colour_mode == m.cloud.Colour.HEIGHT and not m.colour_buttons[m.cloud.Colour.CAMERA].visible, "the real SR18 goes back to height")
	print("FAILED" if failed else "PASSED")
	quit(int(failed))
