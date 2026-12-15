# Runs the shape finder in the background and draws what it found over the cloud.
extends Node3D

signal finished(lines: PackedStringArray)  # one line of BBCode per shape

const COLOURS := {
	"box": Color(1.0, 0.55, 0.1),
	"sphere": Color(0.2, 0.8, 1.0),
	"cylinder": Color(0.75, 0.4, 1.0),
}

var _thread: Thread = null
var _stale := false  # the cloud was cleared while the search was running


func _exit_tree() -> void:
	if _thread != null:
		_thread.wait_to_finish()


func clear() -> void:
	_stale = _thread != null
	for c in get_children():
		c.queue_free()


func find(pos: PackedVector3Array, nrm: PackedVector3Array, voxel: float) -> void:
	if _thread != null:
		_thread.wait_to_finish()
	_stale = false
	_thread = Thread.new()
	_thread.start(func() -> Array[Dictionary]: return ShapeFinder.new().find(pos, nrm, voxel))


func _process(_delta: float) -> void:
	if _thread == null or _thread.is_alive():
		return
	var found: Array[Dictionary] = _thread.wait_to_finish()
	_thread = null
	if _stale:
		return
	clear()
	var lines := PackedStringArray()
	for s in found:
		var text := describe(s)
		_draw(s, text)
		lines.append("[color=#%s]%s[/color]" % [COLOURS[s.type].to_html(false), text])
	finished.emit(lines)


static func describe(s: Dictionary) -> String:
	var cm: Vector3 = s.size * 100
	var text := ""
	match s.type:
		"sphere":
			text = "sphere, %.0f cm across" % cm.x
		"cylinder":
			var upright: bool = absf(s.basis.y.y) > 0.9
			text = "cylinder, %.0f cm wide, %.0f cm %s" % [cm.x, cm.y, "tall" if upright else "long"]
		_:
			text = "box, %.0f x %.0f cm, %.0f cm tall" % [maxf(cm.x, cm.z), minf(cm.x, cm.z), cm.y]
	return text + (" (approx.)" if s.approx else "")


func _draw(s: Dictionary, text: String) -> void:
	var node := MeshInstance3D.new()
	var size: Vector3 = s.size
	match s.type:
		"sphere":
			var m := SphereMesh.new()
			m.radius = size.x / 2
			m.height = size.x
			node.mesh = m
		"cylinder":
			var m := CylinderMesh.new()
			m.top_radius = size.x / 2
			m.bottom_radius = size.x / 2
			m.height = size.y
			node.mesh = m
		_:
			var m := BoxMesh.new()
			m.size = size
			node.mesh = m
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(COLOURS[s.type], 0.45)
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL
	node.material_override = mat
	# A touch larger than measured, so the shape is not lost inside the points it was fitted to.
	node.transform = Transform3D((s.basis as Basis).scaled(Vector3.ONE * 1.03), s.center)
	add_child(node)

	var label := Label3D.new()
	label.text = text
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	label.fixed_size = true
	label.pixel_size = 0.0008
	label.font_size = 28
	label.outline_size = 8
	var top := absf(s.basis.x.y) * size.x + absf(s.basis.y.y) * size.y + absf(s.basis.z.y) * size.z
	label.position = s.center + Vector3.UP * (top / 2 + 0.08)
	add_child(label)
