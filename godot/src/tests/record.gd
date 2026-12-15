# Records what the scanner sends, for replay.gd. Close the viewer first: the port takes one reader.
# ./godot --headless --path src -s tests/record.gd -- /path/scan.bin 60
extends SceneTree


func _initialize() -> void:
	_run()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	var seconds := float(args[1]) if args.size() > 1 else 60.0
	var path := ""
	for p in SerialPort.list():
		if "Espressif" in p["label"]:
			path = p["path"]
	var out := FileAccess.open(args[0], FileAccess.WRITE)
	var port := SerialPort.new()
	var err := "no scanner found" if path == "" else port.open(path)
	if out == null:
		err = "cannot write " + args[0]
	if err != "":
		print(err)
		port.close()
		quit(1)
		return
	port.send("cS")  # start from an empty cloud, or places scanned just before are left out
	var proto := NovaProtocol.new()
	var points := 0
	var told := 0
	var start := Time.get_ticks_msec()
	while Time.get_ticks_msec() - start < seconds * 1000 and port.is_alive():
		await create_timer(0.05).timeout
		var got := port.take()
		out.store_buffer(got)
		proto.feed(got)
		while true:
			var pkt := proto.next()
			if pkt.is_empty():
				break
			if pkt["type"] == NovaProtocol.POINTS:
				points += pkt["count"]
		if Time.get_ticks_msec() - told > 5000:
			told = Time.get_ticks_msec()
			print("%3d s left, %d points" % [seconds - (told - start) / 1000, points])
	port.send("X")
	port.close()
	print("saved %d points, %d bad frames" % [points, proto.bad_crc])
	quit()
