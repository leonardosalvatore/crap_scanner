# The range drawing: three see-through planes that cross at the scanner, one level and two upright,
# with circles to read distances off. The circles are 10 cm apart while everything found is close by
# and 1 m apart otherwise, and reach just past the furthest point. The planes follow the scanner but
# do not turn with it.
extends Node3D

const FINE_M := 0.1
const COARSE_M := 1.0
const FINE_UP_TO_M := 2.0  # the furthest point has to be within this for the fine circles
const MIN_RADIUS_M := 1.0
const SEGMENTS := 128  # per circle
const MAJOR := 5  # every so many circles one is brighter
const LABELS := 15  # up to this many circles 1 m apart are all labelled
const LAYER := 2  # not in the sensor view, which would look along the planes from their middle
const LINE_ALPHA := 0.3
const MAJOR_ALPHA := 0.75
const PLANE_ALPHA := 0.04
# The two directions each plane lies along, and its colour
const PLANES := [
	[Vector3.RIGHT, Vector3.FORWARD, Color(0.35, 0.85, 1.0)],
	[Vector3.RIGHT, Vector3.UP, Color(1.0, 0.75, 0.35)],
	[Vector3.FORWARD, Vector3.UP, Color(0.75, 0.6, 1.0)],
]

var sensor: Node3D
var cloud: Node
var step := 0.0  # metres between circles
var circles := 0

var _drawing := MeshInstance3D.new()
var _labels := Node3D.new()
var _paint := StandardMaterial3D.new()


func _ready() -> void:
	_paint.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_paint.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_paint.cull_mode = BaseMaterial3D.CULL_DISABLED
	_paint.vertex_color_use_as_albedo = true
	_drawing.layers = LAYER
	_drawing.material_override = _paint
	add_child(_drawing)
	add_child(_labels)


func _process(_delta: float) -> void:
	if not visible or cloud == null:
		return
	global_position = sensor.global_position
	var furthest: float = cloud.furthest()
	var want := FINE_M if furthest <= FINE_UP_TO_M else COARSE_M
	var count := ceili(maxf(furthest, MIN_RADIUS_M) / want - 0.001)
	if want != step or count != circles:
		step = want
		circles = count
		_draw()


func _draw() -> void:
	var lines := PackedVector3Array()
	var line_colours := PackedColorArray()
	var discs := PackedVector3Array()
	var disc_colours := PackedColorArray()
	var edge := step * circles
	for plane: Array in PLANES:
		var a: Vector3 = plane[0]
		var b: Vector3 = plane[1]
		var colour: Color = plane[2]
		for k in SEGMENTS:
			var from := a * cos(TAU * k / SEGMENTS) + b * sin(TAU * k / SEGMENTS)
			var to := a * cos(TAU * (k + 1) / SEGMENTS) + b * sin(TAU * (k + 1) / SEGMENTS)
			for i in range(1, circles + 1):
				var tint := Color(colour, MAJOR_ALPHA if i % MAJOR == 0 else LINE_ALPHA)
				lines.append_array([from * step * i, to * step * i])
				line_colours.append_array([tint, tint])
			var fill := Color(colour, PLANE_ALPHA)
			discs.append_array([Vector3.ZERO, from * edge, to * edge])
			disc_colours.append_array([fill, fill, fill])
	var mesh := ArrayMesh.new()
	_add(mesh, Mesh.PRIMITIVE_TRIANGLES, discs, disc_colours)
	_add(mesh, Mesh.PRIMITIVE_LINES, lines, line_colours)
	_drawing.mesh = mesh

	for old in _labels.get_children():
		_labels.remove_child(old)
		old.queue_free()
	# Along the lines where the planes meet. Neither the fine circles nor a great many get one each.
	for i in range(1, circles + 1):
		if (step == COARSE_M and circles <= LABELS) or i % MAJOR == 0:
			for along: Vector3 in [Vector3.RIGHT, Vector3.UP, Vector3.FORWARD]:
				_labels.add_child(_label(along * step * i, step * i))


static func _add(mesh: ArrayMesh, type: Mesh.PrimitiveType, points: PackedVector3Array,
		colours: PackedColorArray) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_COLOR] = colours
	mesh.add_surface_from_arrays(type, arrays)


func _label(at: Vector3, metres: float) -> Label3D:
	var l := Label3D.new()
	l.text = "%d m" % roundi(metres) if step == COARSE_M else "%d cm" % roundi(metres * 100)
	l.position = at
	l.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	l.fixed_size = true  # the same size on screen from anywhere
	l.pixel_size = 0.0008
	l.layers = LAYER
	return l
