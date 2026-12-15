# The accumulated point cloud, drawn as one MultiMesh or, in Surface mode, by surface.gd.
#
# The scanner only keeps a rolling window of points, so everything that has ever arrived is kept
# here instead: the device forgets, the viewer remembers. Instances are written as points arrive
# and visible_instance_count is walked forward, so a normal frame touches only the new points.
# Switching colour mode is the one operation that rewrites every instance.
extends MultiMeshInstance3D

const MAX_POINTS := 400000

enum Render { DOTS, VOXELS, SURFACE }
enum Colour { DISTANCE, SURFACE, REFLECTIVITY }

# Matches COLOR_RANGE_MM in the firmware: red at the sensor, violet at 2 m and beyond.
const COLOUR_RANGE_M := 2.0
const DOT_SIZE_PX := 3.0

var render_mode := Render.VOXELS
var colour_mode := Colour.DISTANCE
var count := 0
var dropped := 0  # points the scanner deleted before it managed to send them

var _voxel_m := 0.05
var _pos := PackedVector3Array()
var _nrm := PackedVector3Array()
var _range := PackedFloat32Array()  # distance from the sensor when captured, metres
var _refl := PackedByteArray()
var _refl_lo := 255
var _refl_hi := 0
var _mm: MultiMesh
var _surface := preload("res://scripts/surface.gd").new()
var _surfaced := 0  # points handed to the surface so far; it is only fed while it is shown


func _ready() -> void:
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	_mm.instance_count = MAX_POINTS
	_mm.visible_instance_count = 0
	# A fixed, generous bound: recomputing it from 400k instances every frame would cost more
	# than drawing them.
	_mm.custom_aabb = AABB(Vector3(-64, -64, -64), Vector3(128, 128, 128))
	multimesh = _mm
	_pos.resize(MAX_POINTS)
	_nrm.resize(MAX_POINTS)
	_range.resize(MAX_POINTS)
	_refl.resize(MAX_POINTS)
	add_child(_surface)
	_surface.reset(_voxel_m)
	_update_surface_colour()
	_apply_render_mode()


func configure(voxel_mm: int) -> void:
	if voxel_mm > 0:
		_voxel_m = voxel_mm * 0.001
		_surface.reset(_voxel_m)
		_surfaced = 0
		_feed_surface()
		_apply_render_mode()


func clear() -> void:
	count = 0
	dropped = 0
	_refl_lo = 255
	_refl_hi = 0
	_mm.visible_instance_count = 0
	_surface.reset(_voxel_m)
	_surfaced = 0


func is_full() -> bool:
	return count >= MAX_POINTS


# One POINTS frame. sensor_pos is where the LiDAR was, in Godot metres, used for the distance
# colouring: the firmware recolours the whole cloud as the sensor moves, which is far too much
# work per frame here, so each point keeps the range it was captured at.
func add_points(data: PackedByteArray, n: int, sensor_pos: Vector3) -> void:
	var rescale := false
	for i in n:
		if count >= MAX_POINTS:
			break
		var at := i * NovaProtocol.POINT_SIZE
		var p := NovaProtocol.to_godot(
			Vector3(data.decode_s16(at), data.decode_s16(at + 2), data.decode_s16(at + 4))
		)
		var nb := data[at + 6]
		var rf := data[at + 7]
		var idx := count
		_pos[idx] = p
		_nrm[idx] = NovaProtocol.dir_to_godot(NovaProtocol.decode_normal(nb))
		_range[idx] = p.distance_to(sensor_pos)
		_refl[idx] = rf
		if rf < _refl_lo:
			_refl_lo = rf
			rescale = true
		if rf > _refl_hi:
			_refl_hi = rf
			rescale = true
		count += 1
		_mm.set_instance_transform(idx, Transform3D(Basis(), p))
		_mm.set_instance_color(idx, _instance_colour(idx))
	_mm.visible_instance_count = 0 if render_mode == Render.SURFACE else count
	_feed_surface()
	if rescale:
		_update_surface_colour()
	# The grey ramp is stretched over the reflectivity actually seen, so a new extreme restates
	# every colour. Only matters in that one mode.
	if rescale and colour_mode == Colour.REFLECTIVITY:
		_recolour()


func set_render_mode(mode: Render) -> void:
	if mode == render_mode:
		return
	render_mode = mode
	_apply_render_mode()
	_feed_surface()


func set_colour_mode(mode: Colour) -> void:
	if mode == colour_mode:
		return
	colour_mode = mode
	_update_surface_colour()
	_recolour()


func _recolour() -> void:
	for i in count:
		_mm.set_instance_color(i, _instance_colour(i))


func _instance_colour(i: int) -> Color:
	match colour_mode:
		Colour.SURFACE:
			return _surface_colour(_nrm[i])
		Colour.REFLECTIVITY:
			var hi := maxi(_refl_hi, _refl_lo + 1)
			var t := clampf(float(_refl[i] - _refl_lo) / float(hi - _refl_lo), 0.0, 1.0)
			var g := 0.2 + t * 0.8
			return Color(g, g, g)
		_:
			var t := clampf(_range[i] / COLOUR_RANGE_M, 0.0, 1.0)
			return Color.from_hsv(t * 270.0 / 360.0, 0.9, 1.0)


# Same reading as the device's SURF mode: floors white, ceilings grey, walls coloured by the
# compass direction they face.
static func _surface_colour(n: Vector3) -> Color:
	var horiz := Vector2(n.x, n.z).length()
	var hue := rad_to_deg(atan2(-n.z, n.x))
	if hue < 0.0:
		hue += 360.0
	var value := 1.0 + 0.5 * n.y if n.y < 0.0 else 1.0
	return Color.from_hsv(hue / 360.0, clampf((horiz - 0.15) * 1.5, 0.0, 1.0), value)


func _feed_surface() -> void:
	if render_mode != Render.SURFACE or _surfaced == count:
		return
	_surface.add(_pos.slice(_surfaced, count), _nrm.slice(_surfaced, count),
		_range.slice(_surfaced, count), _refl.slice(_surfaced, count))
	_surfaced = count


func _update_surface_colour() -> void:
	_surface.set_colour(colour_mode, COLOUR_RANGE_M, _refl_lo, _refl_hi)


# The cloud so far, for the shape finder.
func points() -> PackedVector3Array:
	return _pos.slice(0, count)


func normals() -> PackedVector3Array:
	return _nrm.slice(0, count)


func voxel_size() -> float:
	return _voxel_m


func is_building() -> bool:
	return render_mode == Render.SURFACE and _surface.is_busy()


func _apply_render_mode() -> void:
	_surface.visible = render_mode == Render.SURFACE
	_mm.visible_instance_count = 0 if render_mode == Render.SURFACE else count
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	match render_mode:
		Render.DOTS:
			# PointMesh draws one screen-space point per instance, sized in pixels.
			_mm.mesh = PointMesh.new()
			mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
			mat.use_point_size = true
			mat.point_size = DOT_SIZE_PX
		Render.VOXELS:
			var box := BoxMesh.new()
			box.size = Vector3.ONE * _voxel_m
			_mm.mesh = box
	material_override = mat
