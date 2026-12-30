# Checks the demo in the list of sensors: the simulated SR18 without anything prepared.
# ./godot --headless --path src -s tests/test_demo.gd      needs ../sr18/build.sh
extends SceneTree

var failed := false
var m: Node


func check(ok: bool, what: String) -> void:
	print("  %s    %s" % ["ok" if ok else "FAIL", what])
	failed = failed or not ok


func wait_for(what: Callable) -> bool:
	for i in 1000:
		if what.call():
			return true
		await create_timer(0.01).timeout
	return false


func pick(i: int) -> void:
	m.get_node("%SensorList").select(i)
	m.get_node("%SensorList").item_selected.emit(i)


func _initialize() -> void:
	_run()


func _run() -> void:
	m = load("res://scenes/main.tscn").instantiate()
	m.recordings = "user://test_demo"
	root.add_child(m)
	await process_frame
	check(m.get_node("%SensorList").get_item_text(Sensors.DEMO) == "Demo", "is in the list")
	pick(Sensors.DEMO)
	check(m._port.is_open() and m._sensor == Sensors.SR18, "picking it is enough to start")
	check(await wait_for(func(): return m.cloud.turns >= 3), "turns arrive: %d points" % m.cloud.count)
	check(m.get_node("%SensorList").selected == Sensors.DEMO and "Demo" in m.get_node("%Title").text, "and it says that it is the demo")
	m._on_rec_pressed()
	await create_timer(1.0).timeout
	m._on_stop_pressed()
	m._on_play_pressed()
	check(m._player.is_playing() and not m._port.is_open() and not m._demo, "a recording of it plays like any other")
	m._on_stop_pressed()
	m._on_rec_pressed()
	check(m._demo and await wait_for(func(): return m._streaming), "and Rec goes back to the demo")
	m._on_stop_pressed()
	pick(Sensors.SR18)
	check(not m._port.is_open() and not m._demo and m.cloud.count == 0, "the real SR18 starts afresh")
	check(m._ports.all(func(p): return p["path"] != "demo"), "without the demo's port")
	pick(Sensors.DEMO)
	pick(Sensors.NOVA20)
	check(not m._port.is_open() and m._sensor == Sensors.NOVA20, "and so does the NOVA 20")
	for slot in 5:
		Recording.erase("user://test_demo/%d" % (slot + 1))
	print("FAILED" if failed else "PASSED")
	quit(int(failed))
