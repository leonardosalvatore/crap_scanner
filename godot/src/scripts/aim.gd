# Shows where the scanner points, for the left half: its 20 laser beams, and what the right half
# sees as a see-through pyramid. Rides on the sensor node, whose -Z is the middle of the fan.
extends Node3D

const BEAMS := 20
const FAN_DEG := 40.0  # first to last beam: onLidarFrame in the firmware
const BEAM_M := 8.0  # the length of a beam that meets nothing known
# The surface takes a moment to grow over new points. Until then a beam that meets nothing is as
# long as what it last measured, for this long.
const MEASURED_MS := 1000
const BESIDE_DEG := 1.5  # a beam that slips through a crack or past the rim looks this far around
const MAX_NEW := 200  # points looked at per frame
const BEAM_RADIUS := 0.003
const BEAM_COLOUR := Color(1.0, 0.15, 0.1, 0.6)
const FRUSTUM_M := 1.2  # how far out the pyramid is drawn
const SIDE_COLOUR := Color(0.3, 0.75, 1.0, 0.1)
const EDGE_COLOUR := Color(0.3, 0.75, 1.0, 0.7)
const LAYER := 2  # the right half does not draw this layer; it would look at them from the inside

var camera: Camera3D
var cloud: Node
var fan_upright := false  # the fan lies across the sensor, unless it is mounted on its side
var lengths := PackedFloat32Array()  # of the beams, metres

var _beams := MultiMeshInstance3D.new()
var _frustum := MeshInstance3D.new()
var _sides := _material(SIDE_COLOUR)
var _edges := _material(EDGE_COLOUR)
var _drawn := Vector2.ZERO
var _seen := 0  # points of the cloud looked at so far
var _measured := PackedFloat32Array()  # per beam, metres
var _measured_at := PackedInt64Array()


func _ready() -> void:
	var rod := CylinderMesh.new()
	rod.top_radius = BEAM_RADIUS
	rod.bottom_radius = BEAM_RADIUS
	rod.height = 1.0
	rod.radial_segments = 6
	rod.rings = 0
	rod.material = _material(BEAM_COLOUR)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = rod
	mm.instance_count = BEAMS
	for i in BEAMS:
		mm.set_instance_transform(i, _beam(i, BEAM_M))
	# Turning the fan upright or changing lengths must not get it culled.
	mm.custom_aabb = AABB(Vector3.ONE * -BEAM_M, Vector3.ONE * BEAM_M * 2)
	lengths.resize(BEAMS)
	_measured.resize(BEAMS)
	_measured_at.resize(BEAMS)
	_measured_at.fill(-MEASURED_MS)
	_beams.multimesh = mm
	_beams.layers = LAYER
	_frustum.mesh = ArrayMesh.new()
	_frustum.layers = LAYER
	add_child(_beams)
	add_child(_frustum)


func _process(_delta: float) -> void:
	_beams.rotation.z = PI / 2 if fan_upright else 0.0
	if cloud != null:
		_measure()
		_fit_beams()
	if camera == null:
		return
	# Follows the wheel zoom and the shape of the right half.
	var size := Vector2(camera.get_viewport().size)
	if size.x < 1 or size.y < 1:
		return
	var half := tan(deg_to_rad(camera.fov) / 2) * FRUSTUM_M
	var corner := Vector2(half, half * size.y / size.x)
	if not corner.is_equal_approx(_drawn):
		_drawn = corner
		_draw_frustum(corner)


# Points arrive without saying which beam they are from, but their direction tells.
func _measure() -> void:
	var count: int = cloud.count
	if count < _seen:  # cleared
		_seen = 0
		_measured_at.fill(-MEASURED_MS)
	var to_fan := _beams.global_transform.affine_inverse()
	for k in range(maxi(_seen, count - MAX_NEW), count):
		var p: Vector3 = to_fan * cloud.point(k)
		var i := roundi((rad_to_deg(atan2(p.x, -p.z)) / FAN_DEG + 0.5) * (BEAMS - 1))
		if i >= 0 and i < BEAMS:
			_measured[i] = p.length()
			_measured_at[i] = Time.get_ticks_msec()
	_seen = count


# Ends every beam on the surface.
func _fit_beams() -> void:
	var dirs := PackedVector3Array()
	for i in BEAMS:
		dirs.append((_beams.global_basis * _turn(i) * Vector3.FORWARD).normalized())
	var found: PackedFloat32Array = cloud.hits(global_position, dirs, BEAM_M)
	_look_beside(dirs, found)
	var now := Time.get_ticks_msec()
	for i in BEAMS:
		var length := found[i]
		if length == INF:
			length = _measured[i] if now - _measured_at[i] < MEASURED_MS else BEAM_M
		lengths[i] = maxf(length, 0.01)
		_beams.multimesh.set_instance_transform(i, _beam(i, lengths[i]))


func _look_beside(dirs: PackedVector3Array, found: PackedFloat32Array) -> void:
	var missed := PackedInt32Array()
	var around := PackedVector3Array()
	var off := tan(deg_to_rad(BESIDE_DEG))
	for i in BEAMS:
		if found[i] != INF:
			continue
		missed.append(i)
		var b := _beams.global_basis.orthonormalized() * _turn(i)
		for side: Vector3 in [b.x, -b.x, b.y, -b.y]:
			around.append((dirs[i] + side * off).normalized())
	if missed.is_empty():
		return
	var near: PackedFloat32Array = cloud.hits(global_position, around, BEAM_M)
	for k in missed.size():
		for side in 4:
			found[missed[k]] = minf(found[missed[k]], near[k * 4 + side])


static func _turn(i: int) -> Basis:
	return Basis(Vector3.UP, -deg_to_rad((float(i) / (BEAMS - 1) - 0.5) * FAN_DEG))


# A rod is 1 m along Y, around its middle. Lay it along the beam, starting at the sensor.
static func _beam(i: int, length: float) -> Transform3D:
	var turn := _turn(i)
	var lie := Basis(Vector3.RIGHT, -PI / 2) * Basis.from_scale(Vector3(1, length, 1))
	return Transform3D(turn * lie, turn * Vector3.FORWARD * length / 2)


func _draw_frustum(c: Vector2) -> void:
	var far: Array[Vector3] = [Vector3(-c.x, -c.y, -FRUSTUM_M), Vector3(c.x, -c.y, -FRUSTUM_M),
		Vector3(c.x, c.y, -FRUSTUM_M), Vector3(-c.x, c.y, -FRUSTUM_M)]
	var sides := PackedVector3Array()
	var edges := PackedVector3Array()
	for i in 4:
		var next := far[(i + 1) % 4]
		sides.append_array([Vector3.ZERO, far[i], next])
		edges.append_array([Vector3.ZERO, far[i], far[i], next])
	var mesh: ArrayMesh = _frustum.mesh
	mesh.clear_surfaces()
	_add(mesh, Mesh.PRIMITIVE_TRIANGLES, sides, _sides)
	_add(mesh, Mesh.PRIMITIVE_LINES, edges, _edges)


static func _add(mesh: ArrayMesh, type: Mesh.PrimitiveType, points: PackedVector3Array,
		material: Material) -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	mesh.add_surface_from_arrays(type, arrays)
	mesh.surface_set_material(mesh.get_surface_count() - 1, material)


static func _material(colour: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.albedo_color = colour
	return m
