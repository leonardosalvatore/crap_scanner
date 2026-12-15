# Plays a recording through the real viewer, builds the surface and looks for shapes.
# ./godot --path src -s tests/replay.gd -- /path/scan.bin
extends SceneTree


func _initialize() -> void:
	_run()


func _run() -> void:
	var m = load("res://scenes/main.tscn").instantiate()
	root.add_child(m)
	await process_frame
	m.render_list.select(2)
	m.cloud.set_render_mode(2)
	var bytes := FileAccess.get_file_as_bytes(OS.get_cmdline_user_args()[0])
	for at in range(0, bytes.size(), 4096):
		m._proto.feed(bytes.slice(at, at + 4096))
		while true:
			var pkt: Dictionary = m._proto.next()
			if pkt.is_empty():
				break
			m._handle(pkt)
		await process_frame
	while m.cloud.is_building():
		await process_frame
	m._on_find_pressed()
	while m.find_button.disabled:
		await process_frame
	print("%d points, %d surface pieces" % [m.cloud.count, m.cloud._surface.get_child_count()])
	print(m.shape_list.text)
	if DisplayServer.get_name() == "headless":
		quit()
