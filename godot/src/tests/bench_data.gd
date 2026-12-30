# Makes what bench.gd plays: a simulated scan of each sensor, as recordings.
# ./godot --headless --path src -s tests/bench_data.gd -- /path/folder
extends SceneTree

const TURNS := 25


func _initialize() -> void:
	_run()


static func frame(type: int, payload: PackedByteArray) -> PackedByteArray:
	var b := PackedByteArray([0xA5, 0x5A, type, payload.size() & 255, payload.size() >> 8]) + payload
	var crc := 0
	for i in range(2, b.size()):
		crc ^= b[i]
	b.append(crc)
	return b


func _run() -> void:
	var dir := OS.get_cmdline_user_args()[0]
	var demo = load("res://tests/demo.gd")
	var sim = load("res://tests/sim.gd").new()
	sim.room = demo.ROOM
	sim.objects = demo.scenery()
	sim.max_range = Sensors.ALL[Sensors.NOVA20]["reach"]
	sim.scan(1800, -PI, PI, 1.0 / 300)
	var hello := PackedByteArray([2, 20, sim.VOXEL_MM, 0, 0, 0, 0, 0, 10, 0, 0, 0, sim.LEVELS])
	hello.encode_u16(10, sim.NEAR_MM)
	var recorder := Recorder.new()
	print(recorder.start(dir.path_join("nova20"), "nova20", 100000000, frame(NovaProtocol.HELLO, hello), PackedByteArray()))
	for at in range(0, sim.pos.size(), 64):
		var n := mini(64, sim.pos.size() - at)
		var head := PackedByteArray()
		head.resize(10)
		head.encode_u32(4, at)
		head.encode_u16(8, n)
		recorder.add(frame(NovaProtocol.POINTS, head + demo.pack(sim, at, n)))
	recorder.stop()
	print("nova20: %d points %s" % [sim.pos.size(), recorder.error])

	var port := Sr18Port.new()
	port.launch(["--sim", await demo.write_ranges(self)])
	port.send("S")
	var proto := NovaProtocol.new()
	proto.pipe = true
	recorder.start(dir.path_join("sr18"), "sr18", 200000000, PackedByteArray(), PackedByteArray())
	var turns := 0
	while turns < TURNS and port.is_alive():
		await process_frame
		proto.feed(port.take())
		while true:
			var pkt := proto.next()
			if pkt.is_empty():
				break
			recorder.add(proto.raw)
			if pkt["type"] == NovaProtocol.TURN:
				turns += 1
				if turns == 5:
					print("sr18: a turn is %d points, %d triangles, %d lines" % [pkt["count"],
						pkt["triangles"].size() / 3, pkt["lines"].size() / 2])
	recorder.stop()
	port.close()
	print("sr18: %d turns %s" % [turns, recorder.error])
	quit()
