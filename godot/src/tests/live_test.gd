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
	say("done")
