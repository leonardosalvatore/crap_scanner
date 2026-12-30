# Can this phone keep up with the SR18? Reads its data port for a while and counts what is missing.
# Only listens: nothing is sent to the sensor. ./android.sh --usb-test runs it and prints the result.
extends RefCounted

const ADAPTER := "1a86:55de"
const DATA_PORT := 1
const BAUD := 3125000
const SECONDS := 20.0
const WAIT_S := 90.0  # for plugging in, and for the answer to Android's question
const RAW := "user://sr18_raw.bin"  # what was read, kept for tests on the laptop
const LENGTHS := {0x00: 87, 0x01: 34, 0x0B: 532, 0x0C: 20}  # by packet type, as in the SDK's sr18_protocol.h


static func say(text: String) -> void:
	print("BENCH " + text)


static func run(parent: Node) -> void:
	var tree := parent.get_tree()
	var label := Label.new()
	parent.add_child(label)
	var tell := func(text: String):
		label.text = text
		say(text)
	DisplayServer.screen_set_keep_on(true)
	await _read(tree, tell)
	say("done")


static func _read(tree: SceneTree, tell: Callable) -> void:
	var usb: Object = UsbPort.plugin_or_null()
	if usb == null:
		tell.call("the USB plugin is missing")
		return
	tell.call("waiting for the SR18's adapter")
	var name := ""
	var asked_at := 0
	var focused := 0  # looks in a row that found this app in front, and so not the question
	var began := Time.get_ticks_msec()
	while true:
		if Time.get_ticks_msec() - began > WAIT_S * 1000:
			tell.call("gave up. Plugged in: %s" % usb.list())
			return
		await tree.create_timer(0.25).timeout
		var devices: Dictionary = usb.list()
		name = ""
		for d: String in devices:
			if devices[d]["id"] == ADAPTER:
				name = d
		if name == "":
			asked_at = 0
		elif usb.isAllowed(name):
			break
		else:
			focused = focused + 1 if DisplayServer.window_is_focused() else 0
			if asked_at == 0 or (focused > 12 and Time.get_ticks_msec() - asked_at > 5000):
				asked_at = Time.get_ticks_msec()
				focused = 0
				tell.call("found it. Allow the app to use it")
				usb.ask(name)
	var id: int = usb.open(name, DATA_PORT, BAUD)
	if id == 0:
		tell.call("cannot open the data port: " + usb.error())
		return
	tell.call("listening for %d seconds" % SECONDS)
	var raw := PackedByteArray()
	began = Time.get_ticks_msec()
	while Time.get_ticks_msec() - began < SECONDS * 1000 and usb.isAlive(id):
		await tree.process_frame
		raw.append_array(usb.take(id))
	var seconds := (Time.get_ticks_msec() - began) / 1000.0
	var thrown: int = usb.lost(id)
	usb.close(id)
	var file := FileAccess.open(RAW, FileAccess.WRITE)
	file.store_buffer(raw)
	file.close()
	tell.call("read %d bytes in %.1f s, %.0f kB/s, %d thrown away by the app" % [raw.size(), seconds, raw.size() / seconds / 1000, thrown])
	if raw.is_empty():
		tell.call("nothing arrived: is the sensor powered, and does it spin?")
		return
	var c := count(raw)
	tell.call("%d packets with points, %d others. Missing: %d packets (%.3f%%), %d stray bytes" % [c["points"], c["others"],
		c["missing"], 100.0 * c["missing"] / maxi(c["points"] + c["missing"], 1), c["stray"]])


# What is in a stretch of the sensor's data. missing goes by the numbers in the packets with points.
static func count(b: PackedByteArray) -> Dictionary:
	var out := {"points": 0, "others": 0, "missing": 0, "stray": 0}
	var at := 0
	var last := -1
	while at + 6 <= b.size():
		var length: int = LENGTHS.get(b[at + 5], 0) if b[at] == 0xEE and b[at + 1] == 0xFF else 0
		if length > 0 and at + length > b.size():
			break  # cut off at the end
		# A packet is one if another follows, or a text or fault message.
		var next := at + length
		if length == 0 or (next < b.size() and b[next] != 0xEE and b[next] != 0x24):
			out["stray"] += 1
			at += 1
			continue
		if b[at + 5] == 0:
			var number := b.decode_u16(at + length - 6)
			if last >= 0:
				out["missing"] += posmod(number - last - 1, 65536)
			last = number
			out["points"] += 1
		else:
			out["others"] += 1
		at = next
	return out
