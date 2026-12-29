# Rec, Stop and Play: the files, the limit, and both sensors through the viewer.
# No sensor needed.   ./godot --headless --path src -s tests/test_recording.gd
extends SceneTree

const DIR := "user://test_recordings"

var fails := 0
var m: Node


func check(ok: bool, what: String) -> void:
	print("  ok    " if ok else "  FAIL  ", what)
	if not ok:
		fails += 1


func _initialize() -> void:
	_run()


func wait_for(what: Callable, tries := 1000) -> bool:
	for i in tries:
		if what.call():
			return true
		await create_timer(0.01).timeout
	return false


func frame(type: int, payload: PackedByteArray) -> PackedByteArray:
	var b := PackedByteArray([0xA5, 0x5A, type, payload.size() & 255, payload.size() >> 8])
	b.append_array(payload)
	var crc := 0
	for i in range(2, b.size()):
		crc ^= b[i]
	b.append(crc)
	return b


func hello() -> PackedByteArray:
	return frame(1, PackedByteArray([2, 20, 25, 0, 0, 0, 0, 0, 0, 0, 0xDC, 5, 4]))


func pose(x: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(25)
	b.encode_s16(4, x)
	b.encode_s16(12, 32767)
	b.encode_s16(20, 32767)
	return frame(3, b)


func points(first: int, n: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(10 + n * 8)
	b.encode_u32(4, first)
	b.encode_u16(8, n)
	for i in n:
		b.encode_s16(10 + i * 8, first + i)
		b.encode_s16(12 + i * 8, 1000)
	return frame(2, b)


# As the SR18's turns come: in pieces, with no crc
func piece(i: int, of: int, bytes: int) -> PackedByteArray:
	var b := PackedByteArray([0xA5, 0x5A, 8, (bytes + 4) & 255, (bytes + 4) >> 8, i, 0, of, 0])
	b.resize(b.size() + bytes + 1)
	return b


func size_of(dir: String) -> int:
	var sum := 0
	for path in Recording.files(dir):
		sum += FileAccess.get_file_as_bytes(path).size()
	return sum


func play_all(dir: String) -> PackedByteArray:
	var player := Player.new()
	var out := PackedByteArray()
	if player.open(dir):
		while player.is_playing():
			out.append_array(player.take(0.1))
	return out


func wipe() -> void:
	for i in range(0, Recording.SLOTS + 1):
		var dir := DIR.path_join(str(i))
		Recording.erase(dir)
		DirAccess.remove_absolute(dir)
	DirAccess.remove_absolute(DIR)


func _files() -> void:
	var dir := DIR.path_join("0")
	var rec := Recorder.new()
	check(rec.start(dir, "nova20", 80000, hello(), pose(5)) == "", "recording starts")
	var most := 0
	for i in 400:
		rec.add(points(i * 64, 64))
		rec.commit()
		if i % 10 == 0:
			await create_timer(0.005).timeout
			most = maxi(most, size_of(dir))
	rec.stop()
	most = maxi(most, size_of(dir))
	check(rec.error == "" and most <= 80000 and most > 60000, "214 kB in at most 80 kB: %d" % most)
	check(Recording.files(dir).size() >= Recording.FILES, "in %d files" % Recording.files(dir).size())
	check(rec.progress()["bytes"] == size_of(dir), "and it knows how much")
	var info := Recording.info(dir)
	check(info["sensor"] == "nova20" and info["start"] > 0 and info["end"] >= info["start"], "the oldest is gone")
	var proto := NovaProtocol.new()
	proto.feed(play_all(dir))
	var types := []
	var next := -1
	var gaps := 0
	while true:
		var pkt := proto.next()
		if pkt.is_empty():
			break
		types.append(pkt["type"])
		if pkt["type"] == NovaProtocol.POINTS:
			gaps += int(next >= 0 and pkt["first"] != next)
			next = pkt["first"] + pkt["count"]
	check(types.slice(0, 3) == [1, 3, 2], "what is left starts with HELLO and POSE")
	check(gaps == 0 and next == 400 * 64, "and runs to the end without a gap")
	check(proto.bad_crc == 0 and proto.skipped == 0 and types.count(1) == 1, "ungarbled, with a single HELLO")

	# Cut off in the middle of a record, as if the power went
	var last := Recording.files(dir)[-1]
	var bytes := FileAccess.get_file_as_bytes(last)
	var file := FileAccess.open(last, FileAccess.WRITE)
	file.store_buffer(bytes.slice(0, bytes.size() - 100))
	file.close()
	info = Recording.info(dir)
	proto = NovaProtocol.new()
	proto.feed(play_all(dir))
	var n := 0
	while not proto.next().is_empty():
		n += 1
	check(n == types.size() - 1 and proto.skipped == 0, "a cut-off file loses only its last record")
	check(info["end"] >= info["start"], "and still tells its length")
	file = FileAccess.open(last, FileAccess.WRITE)
	file.store_buffer("junk".to_ascii_buffer())
	file.close()
	check(not play_all(dir).is_empty(), "a file of junk is passed over")

	# Turns stay whole
	rec.start(dir, "sr18", 80000, hello(), PackedByteArray())
	rec.add(piece(1, 3, 1000))
	rec.add(piece(2, 3, 1000))
	for i in 40:
		for k in 3:
			rec.add(piece(k, 3, 1000))
			rec.commit()
	rec.add(piece(0, 3, 1000))
	rec.stop()
	var got := play_all(dir).slice(hello().size())
	var turn := piece(0, 3, 1000).size() * 3
	check(got.size() > turn * 10 and got.size() % turn == 0 and got[5] == 0, "turns are kept whole: %d" % (got.size() / turn))
	check(size_of(dir) <= 80000, "within the limit too")

	rec.start(dir, "sr18", 3000, hello(), PackedByteArray())
	for k in 3:
		rec.add(piece(k, 3, 1000))
	rec.stop()
	check(rec.error != "" and not rec.is_recording(), "one that does not fit is refused: %s" % rec.error)


func press(button: String) -> void:
	m._update_recording()
	var b: Button = m.get_node(button)
	check(not b.disabled, "%s can be pressed" % button)
	b.pressed.emit()


func _nova20() -> void:
	m._handle(m._proto._decode(1, hello().slice(5, -1)))
	m._hello_raw = hello()
	m._proto.feed(pose(1000) + points(0, 50))
	m._handle_frames()
	press("%RecButton")
	for i in 10:
		m._proto.feed(points(50 + i * 20, 20))
		m._handle_frames()
		m._recorder.commit()
		await create_timer(0.05).timeout
	m._update_recording()
	check("recording" in m.get_node("%RecordingInfo").text, m.get_node("%RecordingInfo").text)
	check(m.get_node("%PlayButton").disabled and m.get_node("%LimitList").disabled, "nothing else goes meanwhile")
	press("%StopButton")
	m._update_recording()
	check(m.cloud.count == 250 and "NOVA 20" in m.get_node("%RecordingInfo").text, m.get_node("%RecordingInfo").text)
	var began := Time.get_ticks_msec()
	press("%PlayButton")
	check(m.cloud.count == 0, "playing starts from an empty cloud")
	check(await wait_for(func(): return not m._player.is_playing()), "and ends by itself")
	var took := Time.get_ticks_msec() - began
	check(took > 350 and took < 1500, "at the speed it was made: %d ms" % took)
	check(m.cloud.count == 200 and m.cloud.dropped == 0, "with what came after Rec, and nothing missed: %d" % m.cloud.count)
	check(m.cloud.point(0).is_equal_approx(Vector3(0.05, 0, -1)), "in its place: %s" % m.cloud.point(0))
	check(is_equal_approx(m.sensor.position.x, 1.0), "and the scanner where it was")
	press("%PlayButton")
	press("%StopButton")
	check(not m._player.is_playing() and not m._streaming, "Stop ends playing")


# The corners of the turn drawn as a surface
func surface_points() -> PackedVector3Array:
	var node: MeshInstance3D = m.cloud._surface._meshes.get(m.cloud._surface.TURN)
	if node == null or node.mesh == null:
		return PackedVector3Array()
	return node.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]


func _sr18() -> void:
	var before := FileAccess.get_file_as_bytes(Recording.files(DIR.path_join("1"))[0])
	m.select_sensor(Sensors.SR18)
	var file: String = await load("res://tests/demo.gd").write_ranges(self)
	m._proto = NovaProtocol.new()
	m._proto.pipe = true
	m._port.launch(["--sim", file])
	m._start()
	check(await wait_for(func(): return m.cloud.turns >= 2), "SR18 turns arrive")
	(m.slot_buttons[1] as Button).button_pressed = true
	(m.slot_buttons[1] as Button).pressed.emit()
	press("%RecButton")
	var worst := 0
	var most := 0
	began_at = Time.get_ticks_msec()
	while Time.get_ticks_msec() - began_at < 6000:
		var at := Time.get_ticks_usec()
		await process_frame
		worst = maxi(worst, Time.get_ticks_usec() - at)
		most = maxi(most, m._recorder.progress()["bytes"])
	m._update_recording()
	print("  ", m.get_node("%RecordingInfo").text)
	print("  longest frame while recording %.0f ms, one turn %.2f MB" % [worst / 1000.0, m._proto._turn.size() / 1e6])
	m._disconnect()
	check(m._recording_error == "" and not m._recorder.is_recording(), "disconnecting ends it. %s" % m._recording_error)
	var dir := DIR.path_join("2")
	var info := Recording.info(dir)
	check(most <= 20000000 and size_of(dir) <= 20000000 and info["bytes"] > 17000000, "%.1f MB of 20" % (info["bytes"] / 1e6))
	check(info["start"] > 1000, "of 6 s, the last %.1f are left" % ((info["end"] - info["start"]) / 1000.0))
	check(before == FileAccess.get_file_as_bytes(Recording.files(DIR.path_join("1"))[0]), "the other slot is as it was")
	var last: PackedVector3Array = m.cloud._pos.duplicate()

	m.select_sensor(Sensors.NOVA20)
	press("%PlayButton")
	check(m._sensor == Sensors.SR18 and m._player.is_playing(), "playing goes back to the SR18 by itself")
	check(await wait_for(func(): return not m._player.is_playing()), "and plays to the end")
	check(m.cloud.turns >= 5, "%d turns" % m.cloud.turns)
	check(m.cloud._pos == last, "ending with the very same one")
	check(m._proto.bad_crc == 0 and m._proto.skipped == 0, "and nothing garbled")

	m._on_render_selected(2)
	check(surface_points() == last, "the surface can still be picked after the end")
	press("%PlayButton")
	check(await wait_for(func(): return not m._player.is_playing()), "playing again, as a surface")
	check(m.cloud._surface.visible and surface_points() == last, "ends with the same one too")
	m._on_clear_pressed()
	m._on_render_selected(0)
	m._on_render_selected(2)
	check(surface_points().is_empty(), "and Clear takes it away")

	(m.slot_buttons[0] as Button).pressed.emit()
	press("%PlayButton")
	check(await wait_for(func(): return not m._player.is_playing()) and m._sensor == Sensors.NOVA20
		and m.cloud.count == 200, "and the first slot still plays")

	# Rec over a slot that was just played, which had disconnected the sensor
	m.select_sensor(Sensors.SR18)
	m._port.launch(["--sim", file])
	m._begin()
	check(await wait_for(func(): return m.cloud.turns >= 1), "live again")
	press("%PlayButton")
	check(not m._port.is_open() and m._sensor == Sensors.NOVA20, "Play disconnects")
	check(await wait_for(func(): return not m._player.is_playing()), "and ends")
	m._ports.clear()
	press("%RecButton")
	check(await wait_for(func(): return m._recorder.is_recording() and m.cloud.turns >= 3), "Rec connects again by itself")
	press("%StopButton")
	check(m._sensor == Sensors.SR18 and m._port.is_open() and m._recording_error == "", "to the SR18, which stays connected")
	check(m._streaming, "and streaming")
	for i in 2:
		press("%RecButton")
		check(m._recorder.is_recording(), "Rec goes over it again at once")
		await create_timer(0.6).timeout
		press("%StopButton")
	info = Recording.info(DIR.path_join("1"))
	check(info["sensor"] == "sr18" and info["bytes"] > 2000000, "and the slot is recorded over")
	press("%PlayButton")
	press("%StopButton")
	press("%RecButton")
	press("%StopButton")
	check(not m._rec_waiting and not m._recorder.is_recording(), "Stop also ends the waiting")
	check(not Recording.info(DIR.path_join("1")).is_empty(), "which leaves the slot as it was")
	m._disconnect()


var began_at := 0


func _run() -> void:
	wipe()
	await _files()
	m = load("res://scenes/main.tscn").instantiate()
	m.recordings = DIR
	root.add_child(m)
	await process_frame
	check(m.get_node("%LimitList").text == "20 MB" and m.slot_buttons.size() == 5, "five slots of 20 MB")
	m._ports.clear()  # whatever is plugged into this computer
	m._update_recording()
	check(m.get_node("%RecButton").disabled and m.get_node("%PlayButton").disabled and m.get_node("%StopButton").disabled,
		"with nothing to record or play yet")
	await _nova20()
	if Sr18Port.is_built():
		await _sr18()
	else:
		print("  --    SR18 not tested: run sr18/build.sh first")
	m.queue_free()
	await process_frame
	wipe()
	print("FAILED %d" % fails if fails else "PASSED")
	quit(fails)
