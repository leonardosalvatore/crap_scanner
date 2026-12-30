# Checks the Android port with a pretend plugin in place of android/usb_serial.
# ./godot --headless --path src -s tests/test_usb_port.gd
extends SceneTree

const DEV := "/dev/bus/usb/001/002"

var failed := false


class Pretend:
	var plugged := true
	var allowed := false
	var asked := 0
	var works := true
	var inbox := PackedByteArray()
	var sent := ""
	var opened := []
	var closed := 0

	func list() -> Dictionary:
		return {DEV: {"label": "wch.cn adapter", "id": "1a86:55de", "ports": 2, "allowed": allowed},
			"/dev/bus/usb/001/003": {"label": "Espressif", "id": "303a:1001", "ports": 1, "allowed": false}} if plugged else {}
	func isPlugged(_name: String) -> bool: return plugged
	func isAllowed(_name: String) -> bool: return plugged and allowed
	func ask(_name: String) -> void: asked += 1
	func open(name: String, index: int, baud: int) -> int:
		opened = [name, index, baud]
		return 7 if works else 0
	func openSr18(name: String, args: PackedStringArray, _log: String) -> int:
		opened = [name, args]
		return 7 if works else 0
	func error() -> String: return "no luck"
	func isAlive(id: int) -> bool: return id == 7 and plugged
	func take(_id: int) -> PackedByteArray:
		var out := inbox
		inbox = PackedByteArray()
		return out
	func send(_id: int, data: PackedByteArray) -> bool:
		sent += data.get_string_from_ascii()
		return true
	func close(_id: int) -> void: closed += 1


func check(ok: bool, what: String) -> void:
	print("  %s    %s" % ["ok" if ok else "FAIL", what])
	failed = failed or not ok


func _initialize() -> void:
	var usb := Pretend.new()
	var found := UsbPort.list(usb)
	check(found.size() == 3 and found[0]["label"] == "Espressif" and found[2]["path"] == DEV + "#1", "lists every port of every device")
	var port := UsbPort.new()
	check(port.open(DEV + "#1") != "" and not port.is_open(), "says so without the plugin")
	port.plugin = usb
	check(port.open(DEV + "#1") == "" and usb.asked == 1 and usb.opened.is_empty(), "asks the user first")
	port.send("S")
	check(port.is_open() and port.is_alive() and port.take().is_empty() and usb.sent == "", "and waits for the answer")
	usb.allowed = true
	usb.inbox = PackedByteArray([1, 2, 3])
	check(port.take() == PackedByteArray([1, 2, 3]) and usb.opened == [DEV, 1, 115200], "then opens the port")
	check(usb.sent == "S", "and sends the command that waited")
	port.send("c")
	check(usb.sent == "Sc", "later ones go straight out")
	usb.plugged = false
	check(not port.is_alive() and port.is_open(), "notices unplugging")
	port.close()
	check(usb.closed == 1 and not port.is_open() and port.take().is_empty(), "closes")
	check(port.reopen() != "", "cannot reopen what is not there")
	usb.plugged = true
	check(port.reopen() == "" and port.is_alive(), "but can once it is back")
	port.close()
	usb.works = false
	check(port.open(DEV + "#0") == "no luck" and not port.is_open(), "passes on why a port does not open")
	usb.works = true
	usb.sent = ""
	found = Sr18UsbPort.list(usb)
	check(found.size() == 1 and found[0]["path"] == DEV, "finds the SR18's adapter")
	var sr18 := Sr18UsbPort.new()
	sr18.plugin = usb
	sr18.options = {"range": 50}
	usb.allowed = false
	usb.opened = []
	sr18.open(DEV)
	sr18.set_option("range", 20)
	check(usb.opened.is_empty() and sr18.is_open(), "waits for the user as well")
	usb.allowed = true
	sr18.take()
	check(usb.opened == [DEV, PackedStringArray(["--range", "20"])], "then starts with the options chosen by then")
	sr18.set_option("fill", 1)
	check(usb.sent == "fill 1\n", "and passes on changes")
	sr18.close()
	check(sr18.launch(["--sim", "x"]) == "" and usb.opened == ["", PackedStringArray(["--sim", "x", "--range", "20", "--fill", "1"])]
		and sr18.is_alive(), "simulates without a device")
	sr18.close()

	# What usb_test.gd counts: packets 65534, 65535, 0, 3 with another kind in between
	var raw := PackedByteArray([1, 2, 3])
	for number: int in [65534, 65535, -1, 0, 3, 4]:
		var packet := PackedByteArray([0xEE, 0xFF, 0, 0, 0, 0 if number >= 0 else 1])
		packet.resize(87 if number >= 0 else 34)
		if number >= 0:
			packet.encode_u16(81, number)
		raw.append_array(packet)
	raw.resize(raw.size() - 10)  # the last one is cut off
	var c: Dictionary = load("res://tests/usb_test.gd").count(raw)
	check(c == {"points": 4, "others": 1, "missing": 2, "stray": 3}, "counts missing packets: %s" % c)
	print("FAILED" if failed else "PASSED")
	quit(int(failed))
