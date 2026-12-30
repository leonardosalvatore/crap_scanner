# Connects to the SR18 as the Connect button does, shows it in each of the views and prints how well
# the phone keeps up. Stays open and connected after that. ./android.sh --live
extends RefCounted

const WAIT_S := 60.0  # for Android's question, and for the motor
const EACH_S := 12.0


static func say(text: String) -> void:
	print("BENCH " + text)


static func run(tree: SceneTree, m: Node) -> void:
	DisplayServer.screen_set_keep_on(true)
	m.select_sensor(Sensors.SR18)
	m.refresh_ports()
	if m._ports.is_empty():
		say("no SR18 adapter found")
		say("done")
		return
	m._on_connect_pressed()
	var began := Time.get_ticks_msec()
	var told := ""
	while m.cloud.turns < 3 and Time.get_ticks_msec() - began < WAIT_S * 1000 and m._port.is_open():
		await tree.process_frame
		if m._message != told:
			told = m._message
			say("helper: " + told)
	if m.cloud.turns < 3:
		say("no picture after %d s. %s" % [(Time.get_ticks_msec() - began) / 1000, m.status.get_parsed_text().replace("\n", " | ")])
		say("done")
		return
	say("first turns after %.1f s" % ((Time.get_ticks_msec() - began) / 1000.0))
	for mode in 3:
		m._on_render_selected(mode)
		await tree.create_timer(1.0).timeout
		var frames := 0
		var slow := 0
		var worst := 0.0
		var turns: int = m.cloud.turns
		var start := Time.get_ticks_usec()
		var last := start
		while last - start < EACH_S * 1e6:
			await tree.process_frame
			var now := Time.get_ticks_usec()
			var ms := (now - last) / 1000.0
			last = now
			frames += 1
			slow += int(ms > 25.0)
			worst = maxf(worst, ms)
		var s := (last - start) / 1e6
		say("%-8s %.1f fps, %d of %d frames late, worst %.0f ms, %.2f turns/s of %d points" % [["dots", "voxels", "surface"][mode],
			frames / s, slow, frames, worst, (m.cloud.turns - turns) / s, m.cloud.count])
		say("         motor %s rpm, %.2f%% lost, fault 0x%04X %s, own angles %s, %d bad frames, %d stray bytes" % [m._state.get("rpm", 0),
			m._state.get("lost", 0.0), m._state.get("fault", 0), m._state.get("fault_name", ""), m._state.get("own_angles", false),
			m._proto.bad_crc, m._proto.skipped])
	m._on_render_selected(1)
	await try_camera(tree, m)
	say("done")


# Asks for the camera the first time. Prints numbers about its pictures, never the pictures.
static func try_camera(tree: SceneTree, m: Node) -> void:
	if not m._phone_camera.exists():
		say("no camera")
		return
	say("cameras: %s" % m._phone_camera.plugin.cameras())
	m._on_colour_selected(m.cloud.Colour.CAMERA)
	await measure_camera(tree, m, "main")
	if m._phone_camera.has_wide():
		m.get_node("%WideButton").button_pressed = true
		await measure_camera(tree, m, "wide")
	m.get_node("%SensorViewButton").button_pressed = true
	await measure_camera(tree, m, "+ view")


static func measure_camera(tree: SceneTree, m: Node, name: String) -> void:
	m._phone_camera.pictures = 0
	var began := Time.get_ticks_msec()
	while m._phone_camera.pictures == 0 and Time.get_ticks_msec() - began < WAIT_S * 1000:
		await tree.process_frame
	if m._phone_camera.pictures == 0:
		say("%s: no pictures. %s" % [name, m._phone_camera.message])
		return
	say("first picture after %.1f s" % ((Time.get_ticks_msec() - began) / 1000.0))
	await tree.create_timer(2.0).timeout
	var pictures: int = m._phone_camera.pictures
	var turns: int = m.cloud.turns
	var frames := 0
	var slow := 0
	var worst := 0.0
	var ages := 0
	var start := Time.get_ticks_usec()
	var last := start
	while last - start < EACH_S * 1e6:
		await tree.process_frame
		var now := Time.get_ticks_usec()
		var ms := (now - last) / 1000.0
		last = now
		frames += 1
		slow += int(ms > 25.0)
		worst = maxf(worst, ms)
		ages += m._phone_camera.age_ms
	var s := (last - start) / 1e6
	say("%-8s %.1f fps, %d of %d frames late, worst %.0f ms, %.2f turns/s, %.1f pictures/s, %d ms old on arrival" % [
		name, frames / s, slow, frames, worst, (m.cloud.turns - turns) / s, (m._phone_camera.pictures - pictures) / s, ages / frames])
	var view: CameraView = m._phone_camera.view
	var seen := 0
	for i in m.cloud.count:
		var at: Vector3 = view.to_picture() * m.cloud.point(i)
		seen += int(at.z > 0.05 and Rect2(0, 0, 1, 1).has_point(Vector2(at.x, at.y) / at.z))
	say("         focal %.0f px, middle %s, %.0f%% of the points in view, %.2f%% lost, %d bad frames" % [view.focal, view.middle.round(),
		100.0 * seen / maxi(m.cloud.count, 1), m._state.get("lost", 0.0), m._proto.bad_crc])
