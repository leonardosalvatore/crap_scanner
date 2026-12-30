# Where the Android app starts, see android.sh. The viewer is the same one.
extends Node

const BENCH := "user://bench"  # put there by ./android.sh --bench, along with what it plays
const SIM := "user://sim"  # put there by ./android.sh --sim
const USB_TEST := "user://usb-test"  # and this by ./android.sh --usb-test
const LIVE := "user://live"  # and this by ./android.sh --live
const DP_PER_PX := 0.8  # the panel was made for a monitor, so somewhat smaller than Android's own units


func _ready() -> void:
	if OS.has_feature("android"):
		get_window().content_scale_factor = maxf(DisplayServer.screen_get_dpi() / 160.0 * DP_PER_PX, 1.0)
	if DirAccess.dir_exists_absolute(BENCH):
		await load("res://tests/bench.gd").run(self, BENCH)
		return
	if FileAccess.file_exists(USB_TEST):
		await load("res://tests/usb_test.gd").run(self)
		return
	var m = load("res://scenes/main.tscn").instantiate()
	add_child(m)
	add_child(load("res://scripts/phone.gd").new(m))
	if Engine.has_singleton("UsbSerial"):
		print("USB serial devices: ", Engine.get_singleton("UsbSerial").list())
	else:
		push_error("the USB plugin is missing")
	if FileAccess.file_exists(LIVE):
		await get_tree().process_frame
		await load("res://tests/live_test.gd").run(get_tree(), m)
		return
	if not FileAccess.file_exists(SIM):
		return
	await get_tree().process_frame
	var demo = load("res://tests/demo.gd")
	if FileAccess.get_file_as_string(SIM).strip_edges() == "sr18":
		await demo.play_sr18(get_tree(), m)
	else:
		await demo.play(get_tree(), m)
