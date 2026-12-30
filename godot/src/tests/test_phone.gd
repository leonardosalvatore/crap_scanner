# Checks what phone.gd adds to the viewer, with a pretend port.
# ./godot --headless --path src -s tests/test_phone.gd
extends SceneTree

var failed := false


class Pretend:
	extends RefCounted
	var opened := true
	var waiting := false
	var log := ""
	func is_open() -> bool: return opened
	func is_alive() -> bool: return opened
	func is_waiting() -> bool: return waiting
	func take() -> PackedByteArray: return PackedByteArray()
	func send(text: String) -> void: log += text
	func set_option(_n: String, _v: int) -> void: pass
	func close() -> void: opened = false
	func reopen() -> String:
		opened = true
		log += "again "
		return ""


func check(ok: bool, what: String) -> void:
	print("  %s    %s" % ["ok" if ok else "FAIL", what])
	failed = failed or not ok


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	root.size = Vector2i(1140, 513)  # a Pixel 6a on its side, in the units of the layout
	await process_frame
	var phone = load("res://scripts/phone.gd").new(m)
	root.add_child(phone)
	await process_frame
	var panel: Control = m.get_node("%Panel")
	var low := 0
	for b: BaseButton in panel.find_children("*", "BaseButton", true, false):
		low += int(b.is_visible_in_tree() and b.size.y < 40)
	check(low == 0, "everything can be hit with a finger")
	var picture: Control = m.auto_camera.get_parent().get_parent()
	var narrow := picture.size.x
	phone.fold.pressed.emit()
	await process_frame
	await process_frame
	check(not panel.visible and picture.size.x > narrow + 250 and phone.fold.position.x < 50, "the panel folds away and leaves its place to the picture")
	phone.fold.pressed.emit()
	await process_frame
	await process_frame
	check(panel.visible and is_equal_approx(picture.size.x, narrow), "and comes back")

	var port := Pretend.new()
	m._port = port
	port.waiting = true
	phone.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(port.opened, "Android's question does not disconnect")
	port.waiting = false
	phone.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	check(not port.opened and port.log.ends_with("X"), "leaving the app stops the sensor")
	phone.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	check(port.opened and port.log.ends_with("again S"), "coming back starts it again")
	m._disconnect()
	port.log = ""
	phone.notification(Node.NOTIFICATION_APPLICATION_PAUSED)
	phone.notification(Node.NOTIFICATION_APPLICATION_RESUMED)
	check(not port.opened and port.log == "", "but not if it was not connected")

	# decoder.gd
	var decoder := Decoder.new()
	var frame := func(first: int) -> PackedByteArray:
		var b := PackedByteArray([0xA5, 0x5A, 2, 10, 0])
		b.resize(15)
		b.encode_u32(9, first)
		var crc := 0
		for i in range(2, 15):
			crc ^= b[i]
		b.append(crc)
		return b
	var old := NovaProtocol.new()
	decoder.feed(old, frame.call(99))
	var proto := NovaProtocol.new()
	for i in 20:
		var b: PackedByteArray = frame.call(i)
		decoder.feed(proto, b.slice(0, 7))
		decoder.feed(proto, b.slice(7))
	while decoder._is_busy():
		OS.delay_msec(1)
	var got := decoder.take(proto)
	check(got.size() == 8, "points are handed out bit by bit: %d frames" % got.size())
	got.append_array(decoder.take(proto, true))
	var order := got.map(func(g): return g[0]["first"])
	check(order == range(20) and got[3][1] == frame.call(3), "all of them in order, without those of the connection before")
	decoder.stop()
	print("FAILED" if failed else "PASSED")
	quit(int(failed))
