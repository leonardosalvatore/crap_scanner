# Works out the hall that the demo shows, demo/hall.ranges. Run it after changing scenery() in demo.gd.
# ./godot --headless --path src -s tests/make_demo.gd
extends SceneTree


func _initialize() -> void:
	var from: String = await load("res://tests/demo.gd").write_ranges(self)
	var err := DirAccess.copy_absolute(from, "res://demo/hall.ranges")
	print("saved %d bytes" % FileAccess.get_file_as_bytes("res://demo/hall.ranges").size() if err == OK else "failed")
	quit(int(err != OK))
