# Works out what the demo shows: the hall as the SR18 sees it, demo/hall.ranges, and as the phone's
# camera does, demo/hall.picture. Run it after changing scenery() or paint() in demo.gd, or CameraView.
# ./godot --headless --path src -s tests/make_demo.gd       takes minutes
extends SceneTree

const Demo := preload("res://tests/demo.gd")

var sim = load("res://tests/sim.gd").new()
var view := CameraView.new()
var rows: Array[PackedByteArray] = []


func _initialize() -> void:
	var from: String = await Demo.write_ranges(self)
	var err := DirAccess.copy_absolute(from, "res://demo/hall.ranges")
	sim.room = Demo.ROOM
	sim.objects = Demo.scenery()
	rows.resize(CameraView.SIZE.y)
	var group := WorkerThreadPool.add_group_task(_row, rows.size())
	WorkerThreadPool.wait_for_group_task_completion(group)
	var all := PackedByteArray()
	for row in rows:
		all.append_array(row)
	var image := Image.create_from_data(CameraView.SIZE.x, CameraView.SIZE.y, false, Image.FORMAT_RGB8, all)
	var out := FileAccess.open("res://demo/hall.picture", FileAccess.WRITE)
	out.store_buffer(image.save_png_to_buffer())
	out.close()
	for name in ["ranges", "picture"]:
		print("saved %s, %d bytes" % [name, FileAccess.get_file_as_bytes("res://demo/hall." + name).size()])
	quit(int(err != OK))


func _row(y: int) -> void:
	var row := PackedByteArray()
	for x in CameraView.SIZE.x:
		var dir := view.ray(Vector2(x + 0.5, y + 0.5))
		var c := Demo.paint(sim, view.pose.origin + dir * sim.cast(dir, view.pose.origin))
		row.append_array([c.r8, c.g8, c.b8])
	rows[y] = row
