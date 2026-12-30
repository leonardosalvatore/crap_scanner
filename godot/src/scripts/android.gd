# Where the Android app starts, see android.sh. The viewer is the same one; until the app can reach a
# sensor it plays the simulated NOVA 20 scan.
extends Node

const BENCH := "user://bench"  # put there by ./android.sh --bench, along with what it plays
const DP_PER_PX := 0.8  # the panel was made for a monitor, so somewhat smaller than Android's own units


func _ready() -> void:
	if OS.has_feature("android"):
		get_window().content_scale_factor = maxf(DisplayServer.screen_get_dpi() / 160.0 * DP_PER_PX, 1.0)
	if DirAccess.dir_exists_absolute(BENCH):
		await load("res://tests/bench.gd").run(self, BENCH)
		return
	var m = load("res://scenes/main.tscn").instantiate()
	add_child(m)
	await get_tree().process_frame
	await load("res://tests/demo.gd").play(get_tree(), m)
