# Checks the use of the phone's camera with a pretend plugin in place of android/usb_serial.
# ./godot --headless --path src -s tests/test_phone_camera.gd      needs ../sr18/build.sh
extends SceneTree

var failed := false


class Pretend:
	var there := true
	var allowed := false
	var asking := false
	var asked := 0
	var opened := ""
	var broken := ""
	var next := {}
	func cameras() -> Dictionary: return {"0": {"widest": "3"}, "2": {}} if there else {}
	func isCameraAllowed() -> bool: return allowed
	func isAskingForCamera() -> bool: return asking
	func askForCamera() -> void:
		asked += 1
		asking = true
	func openCamera(id: String, part: String) -> String:
		opened = id + part
		return ""
	func isCameraOpen() -> bool: return opened != ""
	func cameraError() -> String: return broken
	func closeCamera() -> void:
		opened = ""
		broken = ""
	func takePicture() -> Dictionary:
		var out := next
		next = {}
		return out


func check(ok: bool, what: String) -> void:
	print("  %s    %s" % ["ok" if ok else "FAIL", what])
	failed = failed or not ok


# Red in its top left corner, blue elsewhere
func picture() -> Dictionary:
	var image := Image.create_empty(640, 480, false, Image.FORMAT_RGBA8)
	image.fill(Color.BLUE)
	image.fill_rect(Rect2i(0, 0, 100, 100), Color.RED)
	return {"rgba": image.get_data(), "width": 640, "height": 480, "focal": 500.0, "middle_x": 310.0, "middle_y": 250.0, "age_ms": 40}


func _initialize() -> void:
	_run()


# process_frame comes before the nodes have their turn, so it takes two to see what they did.
func frames() -> void:
	await process_frame
	await process_frame


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await frames()
	var button: Control = m.colour_buttons[m.cloud.Colour.CAMERA]
	m.select_sensor(Sensors.SR18)
	check(not button.visible, "without a camera, the SR18 does not offer its colours")
	m.select_sensor(Sensors.NOVA20)
	var plugin := Pretend.new()
	var camera: PhoneCamera = m._phone_camera
	camera.plugin = plugin
	m.select_sensor(Sensors.SR18)
	check(button.visible, "with one it does")
	m._on_colour_selected(m.cloud.Colour.CAMERA)
	await frames()
	check(plugin.asked == 0 and not camera.is_on(), "but it stays off without the sensor")

	# A simulated SR18 in place of the real one
	var file := "user://demo_hall.ranges"
	FileAccess.open(file, FileAccess.WRITE).store_buffer(FileAccess.get_file_as_bytes("res://demo/hall.ranges"))
	check(m._port.launch(["--sim", ProjectSettings.globalize_path(file)]) == "", "a sensor connects")
	m._begin()
	await frames()
	check(plugin.asked == 1 and camera.is_waiting() and plugin.opened == "", "the user is asked, once")
	plugin.asking = false
	await frames()
	check(not camera.is_waiting() and "not allow" in camera.message, "a no is said in the panel")
	plugin.allowed = true
	await frames()
	check(plugin.opened == "0", "with a yes the first camera opens")
	plugin.next = picture()
	await frames()
	var began := Time.get_ticks_msec()
	while m.cloud._picture == null and Time.get_ticks_msec() - began < 5000:
		await process_frame
	check(m.cloud._picture != null and camera.pictures == 1 and camera.view.focal == 500.0, "a picture gets to the cloud, with how it was seen")
	var wide: Button = m.get_node("%WideButton")
	check(wide.visible, "the wide-angle camera is offered")
	wide.button_pressed = true
	await frames()
	check(plugin.opened == "03", "and takes over at once")
	wide.button_pressed = false
	await frames()
	check(plugin.opened == "0", "as does the main one")
	plugin.broken = "gone"
	await frames()
	check(camera.message == "gone" and plugin.opened == "", "a camera that fails says so")
	await create_timer(PhoneCamera.RETRY_MS / 1000.0 + 0.2).timeout
	check(plugin.opened == "0", "and is tried again")
	m._on_colour_selected(m.cloud.Colour.HEIGHT)
	await frames()
	check(plugin.opened == "" and not camera.is_on() and not wide.visible, "other colours switch it off")
	m._on_colour_selected(m.cloud.Colour.CAMERA)
	await frames()
	check(plugin.opened == "0", "and back on")
	m._disconnect()
	await frames()
	check(plugin.opened == "", "so does disconnecting")

	# Upside down
	plugin.opened = ""
	camera.run(true)
	plugin.next = picture()
	camera.run(true)
	var pkt := {"type": NovaProtocol.TURN}
	var make := camera.maker(true)
	make.call(pkt)
	var again := {"type": NovaProtocol.TURN}
	make.call(again)
	check(camera.view.middle == Vector2(330, 230) and pkt["picture"].get_pixel(600, 460).r > 0.9 and pkt["picture"].has_mipmaps(), "upside down, the picture is turned")
	check(not again.has("picture"), "each picture is prepared once")
	print("FAILED" if failed else "PASSED")
	quit(int(failed))
