# Shows where the scanner points: a spot where each of its laser beams lands, in both views, and
# the beams themselves as see-through rays in the main view only, where green means the beam found
# something and red that it met nothing known. The main view also gets what the sensor window sees,
# as a see-through pyramid. Rides on the sensor node, whose -Z is the fan's middle.
extends Node3D

# The surface takes a moment to grow over new points. Until then a beam that meets nothing is as
# long as what it last measured, for this long.
const MEASURED_MS := 1000
const BESIDE_DEG := 1.5  # a beam that slips through a crack or past the rim looks this far around
const MAX_NEW := 200  # points looked at per frame
const SPOT_PER_M := 0.012  # the spot widens with the distance, as a real beam's does
const SPOT_MIN_M := 0.01  # however near or far it lands, its radius stays between these
const SPOT_MAX_M := 0.05
const RAY_RADIUS := 0.003
const RAY_ALPHA := 0.35  # the rays are see-through, so that they do not hide the scan behind them
const HIT_COLOUR := Color(0.2, 0.9, 0.35)  # the beam found something, and left a spot there
const MISS_COLOUR := Color(1.0, 0.15, 0.1)  # it met nothing known, and runs its full reach into the open
const SPOT_ALPHA := 0.9
const FRUSTUM_M := 1.2  # how far out the pyramid is drawn
const UNSHOWN := Vector2(16, 9)  # the pyramid's shape until the sensor window is first shown
const SIDE_COLOUR := Color(0.3, 0.75, 1.0, 0.1)
const EDGE_COLOUR := Color(0.3, 0.75, 1.0, 0.7)
const LAYER := 2  # the sensor view does not draw this layer; it would look along the rays from end on

var camera: Camera3D
var cloud: Node
var fan_upright := false  # the fan lies across the sensor, unless it is mounted on its side
var lengths := PackedFloat32Array()  # of the beams, metres
var beams := 0
var reach := 0.0  # the length of a beam that meets nothing known, metres

var _fan := Node3D.new()  # turned with the laser fan, so that the rays and spots follow it
var _rays := MultiMeshInstance3D.new()
var _spots := MultiMeshInstance3D.new()
var _frustum := MeshInstance3D.new()
var _sides := _material(SIDE_COLOUR)
var _edges := _material(EDGE_COLOUR)
var _drawn := Vector2.ZERO
var _view_open := false
var _angles := PackedFloat32Array()  # of the beams within the fan, see Sensors.beams
var _seen := 0  # points of the cloud looked at so far
var _measured := PackedFloat32Array()  # per beam, metres
var _measured_at := PackedInt64Array()


func _ready() -> void:
	# A ball of unit radius, scaled to the spot's size where it lands. Both views draw the spots.
	var ball := SphereMesh.new()
	ball.radius = 1.0
	ball.height = 2.0
	ball.radial_segments = 10
	ball.rings = 5
	ball.material = _material(Color(HIT_COLOUR, SPOT_ALPHA))
	_spots.multimesh = _multimesh(ball, false)
	_spots.multimesh.visible_instance_count = 0  # only the beams that land get one, see _fit_beams
	# A rod 1 m long around its middle, laid along the beam. Each one is tinted green or red, which
	# takes a material that lets the instance's own colour through.
	var rod := CylinderMesh.new()
	rod.top_radius = RAY_RADIUS
	rod.bottom_radius = RAY_RADIUS
	rod.height = 1.0
	rod.radial_segments = 6
	rod.rings = 0
	var rod_paint := _material(Color.WHITE)
	rod_paint.vertex_color_use_as_albedo = true
	rod.material = rod_paint
	_rays.multimesh = _multimesh(rod, true)
	_rays.layers = LAYER
	set_sensor(Sensors.NOVA20)
	_frustum.mesh = ArrayMesh.new()
	_frustum.layers = LAYER
	add_child(_fan)
	_fan.add_child(_rays)
	_fan.add_child(_spots)
	add_child(_frustum)


func set_sensor(sensor: int) -> void:
	_angles = Sensors.beams(sensor)
	beams = _angles.size()
	reach = Sensors.ALL[sensor]["reach"]
	_fan.visible = beams > 0
	_frustum.rotation.y = deg_to_rad(Sensors.ALL[sensor]["view_yaw"])
	_show_frustum()
	fan_upright = false
	lengths.resize(beams)
	_measured.resize(beams)
	_measured_at.resize(beams)
	_measured_at.fill(-MEASURED_MS)
	for mm: MultiMesh in [_rays.multimesh, _spots.multimesh]:
		mm.instance_count = beams
		# Turning the fan upright or moving what hangs off it must not get the lot culled.
		mm.custom_aabb = AABB(Vector3.ONE * -reach, Vector3.ONE * reach * 2)


# With beams the pyramid is always there. Without, only while the sensor window is open.
func show_view(open: bool) -> void:
	_view_open = open
	_show_frustum()


func _show_frustum() -> void:
	_frustum.visible = beams > 0 or _view_open


func show_rays(on: bool) -> void:
	_rays.visible = on


func show_spots(on: bool) -> void:
	_spots.visible = on


static func _multimesh(mesh: Mesh, coloured: bool) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = coloured  # the buffer's shape, so it comes before the instances
	mm.mesh = mesh
	return mm


func _process(_delta: float) -> void:
	_fan.rotation.z = PI / 2 if fan_upright else 0.0
	if cloud != null and beams > 0:
		_measure()
		_fit_beams()
	if camera == null:
		return
	# Follows the wheel zoom and the shape of the sensor window.
	var size := Vector2(camera.get_viewport().size)
	if size.x < 16 or size.y < 16:
		size = UNSHOWN  # a window that was never shown has no size yet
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
	var to_fan := _fan.global_transform.affine_inverse()
	for k in range(maxi(_seen, count - MAX_NEW), count):
		var p: Vector3 = to_fan * cloud.point(k)
		var i := roundi((rad_to_deg(atan2(p.x, -p.z)) / Sensors.NOVA20_FAN_DEG + 0.5) * (beams - 1))
		if i >= 0 and i < beams:
			_measured[i] = p.length()
			_measured_at[i] = Time.get_ticks_msec()
	_seen = count


# Ends every ray on the surface and lands its spot there. A beam that meets nothing known runs its
# full length in red and gets no spot: the spots that are drawn are packed into the front of their
# multimesh, in beam order.
func _fit_beams() -> void:
	var dirs := PackedVector3Array()
	for i in beams:
		dirs.append((_fan.global_basis * _turn(i) * Vector3.FORWARD).normalized())
	var found: PackedFloat32Array = cloud.hits(global_position, dirs, reach)
	_look_beside(dirs, found)
	var now := Time.get_ticks_msec()
	var shown := 0
	for i in beams:
		var length := found[i]
		var landed := length != INF or now - _measured_at[i] < MEASURED_MS
		if length == INF:
			length = _measured[i] if landed else reach
		lengths[i] = maxf(length, 0.01)
		_rays.multimesh.set_instance_transform(i, _ray(i, lengths[i]))
		_rays.multimesh.set_instance_color(i, Color(HIT_COLOUR if landed else MISS_COLOUR, RAY_ALPHA))
		if landed:
			_spots.multimesh.set_instance_transform(shown, _spot(i, lengths[i]))
			shown += 1
	_spots.multimesh.visible_instance_count = shown


func _look_beside(dirs: PackedVector3Array, found: PackedFloat32Array) -> void:
	var missed := PackedInt32Array()
	var around := PackedVector3Array()
	var off := tan(deg_to_rad(BESIDE_DEG))
	for i in beams:
		if found[i] != INF:
			continue
		missed.append(i)
		var b := _fan.global_basis.orthonormalized() * _turn(i)
		for side: Vector3 in [b.x, -b.x, b.y, -b.y]:
			around.append((dirs[i] + side * off).normalized())
	if missed.is_empty():
		return
	var near: PackedFloat32Array = cloud.hits(global_position, around, reach)
	for k in missed.size():
		for side in 4:
			found[missed[k]] = minf(found[missed[k]], near[k * 4 + side])


func _turn(i: int) -> Basis:
	return Basis(Vector3.UP, -deg_to_rad(_angles[i]))


# The spot where beam i lands, this far out.
func _spot(i: int, length: float) -> Transform3D:
	var radius := clampf(length * SPOT_PER_M, SPOT_MIN_M, SPOT_MAX_M)
	return Transform3D(Basis.from_scale(Vector3.ONE * radius), _turn(i) * Vector3.FORWARD * length)


# The rod for beam i: the unit one lies along Y around its middle, so lay it along the beam from the
# sensor out to where it ends.
func _ray(i: int, length: float) -> Transform3D:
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
