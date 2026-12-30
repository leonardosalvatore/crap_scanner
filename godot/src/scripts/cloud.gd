# The accumulated point cloud, drawn as one MultiMesh or, in Surface mode, by surface.gd.
#
# The scanner only keeps a rolling window of points, so everything that has ever arrived is kept
# here instead: the device forgets, the viewer remembers. Instances are written as points arrive
# and visible_instance_count is walked forward, so a normal frame touches only the new points.
# Colours are worked out by the shaders from what each point carries, so changing the mode or its
# scale rewrites nothing.
extends MultiMeshInstance3D

const MAX_POINTS := 400000
const MAX_POINTS_ANDROID := 200000  # 400,000 voxels crashed the graphics driver of a Pixel 6a

enum Render { DOTS, VOXELS, SURFACE }
enum Colour { HEIGHT, DISTANCE, SURFACE, REFLECTIVITY, COVERAGE, NONE, CAMERA }  # as in palette.gdshaderinc

const FLOATS := 20  # per instance in a MultiMesh: 12 of the transform, 4 of the colour, 4 of ours
const FILL_STEPS := 12  # cubes that fit between two rows of a turn, as in fill.gdshader
const FILL_POINTS := 200  # points per row of the texture that hands them to it
const FILL_ENDS := 1024  # and ends of lines
const FIT_MS := 1000  # how often the colour scales are fitted to the scan
const FIT_SAMPLES := 2000
const FIT_EASE_S := 0.7
const MIN_DISTANCE_SPAN := 0.5  # metres that the distance scale covers at the least
const FULL_PASSES := 3.0  # scanned this many times over counts as fully covered
const PASS_POINTS := 4  # a patch two voxels wide holds about this many after one pass

var render_mode := Render.SURFACE
var colour_mode := Colour.HEIGHT
var room := MAX_POINTS_ANDROID if OS.has_feature("android") else MAX_POINTS  # for points
var count := 0
var turns := 0  # whole turns shown since the last clear, each in place of the one before. See show_turn
var dropped := 0  # points the scanner deleted before it managed to send them

var _voxel_m := 0.05  # the smallest voxel; they grow with distance, see NovaProtocol.voxel_at
var _near_m := 0.0
var _levels := 1
var _pos := PackedVector3Array()
var _nrm := PackedVector3Array()
var _range := PackedFloat32Array()  # distance from the sensor when captured, metres
var _refl := PackedByteArray()
var _patches := {}  # (patch, voxel size) -> the points in it, until it counts as covered
var _scales := {}  # Colour -> Vector2, the values at the ends of its scale
var _shown := {}  # the same on their way there, so that colours glide rather than jump
var _nearest := INF  # the closest and furthest any point was captured at, metres
var _furthest := 0.0
var _refl_per_octave := 0.0
var _fit_at := 0
var _fit_count := -1
var _dots_mat := ShaderMaterial.new()
var _voxels_mat := ShaderMaterial.new()
var _mm: MultiMesh
var _turn := {}  # the one on show
var _turn_mm: MultiMesh  # as _mm, for whole turns
var _measured := 0  # points of the turn before those that only close holes, which dots leave out
var _fill := MultiMeshInstance3D.new()  # the voxels between the rows of a turn
var _fill_mat := ShaderMaterial.new()
var _filling := true
var _surface := preload("res://scripts/surface.gd").new()
var _surfaced := 0  # points handed to the surface so far
var _picture: ImageTexture = null
var beams := true  # the sensor's beams end on the surface, so that it is needed even while hidden


func _ready() -> void:
	_mm = _new_multimesh(room)
	_turn_mm = _new_multimesh(0)
	multimesh = _mm
	_make_room()
	add_child(_surface)
	_surface.reset(voxel_size())
	_dots_mat.shader = preload("res://scripts/dots.gdshader")
	_voxels_mat.shader = preload("res://scripts/voxels.gdshader")
	_fill_mat.shader = preload("res://scripts/fill.gdshader")
	_fill.multimesh = _new_multimesh(0)
	_fill.multimesh.mesh = _stack()
	_fill.material_override = _fill_mat
	_fill.visible = false
	add_child(_fill)
	_reset_scales()
	_apply_render_mode()


# The three sides of a unit cube that cube.gdshaderinc turns to the camera.
static func cube() -> Array:
	var box := BoxMesh.new().get_mesh_arrays()
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var index := PackedInt32Array()
	var to := {}
	for i: int in box[Mesh.ARRAY_INDEX]:
		var n: Vector3 = box[Mesh.ARRAY_NORMAL][i].round()  # which the engine keeps a little off
		if n.x + n.y + n.z < 0.0:
			continue
		if not to.has(i):
			to[i] = vertices.size()
			vertices.append(box[Mesh.ARRAY_VERTEX][i])
			normals.append(n)
		index.append(to[i])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = index
	return arrays


# FILL_STEPS cubes in one mesh, each with its number in UV2.
static func _stack() -> ArrayMesh:
	var box := cube()
	var corners: PackedVector3Array = box[Mesh.ARRAY_VERTEX]
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var numbers := PackedVector2Array()
	var index := PackedInt32Array()
	for k in FILL_STEPS:
		for i: int in box[Mesh.ARRAY_INDEX]:
			index.append(i + vertices.size())
		vertices.append_array(corners)
		normals.append_array(box[Mesh.ARRAY_NORMAL])
		for i in corners.size():
			numbers.append(Vector2(k, 0))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV2] = numbers
	arrays[Mesh.ARRAY_INDEX] = index
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


static func _new_multimesh(size: int) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.instance_count = size
	mm.visible_instance_count = 0
	# A fixed, generous bound: recomputing it from 400k instances every frame would cost more
	# than drawing them.
	mm.custom_aabb = AABB(Vector3(-64, -64, -64), Vector3(128, 128, 128))
	return mm


func _make_room() -> void:
	_pos.resize(room)
	_nrm.resize(room)
	_range.resize(room)
	_refl.resize(room)


func configure(voxel_mm: int, near_mm := 0, levels := 1) -> void:
	if turns > 0:
		clear()
	if voxel_mm > 0:
		_voxel_m = voxel_mm * 0.001
		_near_m = near_mm * 0.001
		_levels = levels
		for i in count:
			_mm.set_instance_transform(i, _instance_xform(i))
		_surface.reset(voxel_size())
		_surfaced = 0
		_feed_surface()
		_apply_render_mode()


func clear() -> void:
	if turns > 0:
		turns = 0
		_turn = {}
		_fill.visible = false
		multimesh = _mm
		_make_room()
	count = 0
	dropped = 0
	_patches.clear()
	_reset_scales()
	_mm.visible_instance_count = 0
	_turn_mm.visible_instance_count = 0
	_surface.reset(voxel_size())
	_surfaced = 0


func is_full() -> bool:
	return count >= room


# One POINTS frame. sensor_pos is where the LiDAR was, in Godot metres, used for the distance
# colouring: the firmware recolours the whole cloud as the sensor moves, which is far too much
# work per frame here, so each point keeps the range it was captured at.
func add_points(data: PackedByteArray, n: int, sensor_pos: Vector3, unit_mm := 1) -> void:
	for i in n:
		if count >= room:
			break
		var at := i * NovaProtocol.POINT_SIZE
		var p := NovaProtocol.to_godot(
			Vector3(data.decode_s16(at), data.decode_s16(at + 2), data.decode_s16(at + 4)) * unit_mm
		)
		var nb := data[at + 6]
		var rf := data[at + 7]
		var idx := count
		_pos[idx] = p
		_nrm[idx] = NovaProtocol.dir_to_godot(NovaProtocol.decode_normal(nb))
		_range[idx] = p.distance_to(sensor_pos)
		_refl[idx] = rf
		_nearest = minf(_nearest, _range[idx])
		_furthest = maxf(_furthest, _range[idx])
		count += 1
		_mm.set_instance_transform(idx, _instance_xform(idx))
		_mm.set_instance_color(idx, _as_colour(_nrm[idx]))
		_cover(idx)
	if count > 0:
		_scales[Colour.DISTANCE] = Vector2(_nearest, maxf(_furthest, _nearest + MIN_DISTANCE_SPAN))
	_mm.visible_instance_count = 0 if render_mode == Render.SURFACE else count
	_feed_surface()


# A whole turn of the sensor, see NovaProtocol.turn_of. It is all there is to see until the next one.
func show_turn(turn: Dictionary) -> void:
	if turns == 0:
		clear()
		multimesh = _turn_mm
	turns += 1
	_turn = turn
	count = turn["count"]
	_pos = turn["pos"]
	_nrm = turn["nrm"]
	_range = turn["range"]
	_refl = turn["refl"]
	if count > 0:
		_nearest = turn["nearest"]
		_furthest = turn["furthest"]
		_scales[Colour.DISTANCE] = Vector2(_nearest, maxf(_furthest, _nearest + MIN_DISTANCE_SPAN))
	var buffer: PackedFloat32Array = turn["instances"]
	if count > _turn_mm.instance_count:
		_turn_mm.instance_count = count + count / 8  # some to spare, as no two turns are the same
	buffer.resize(_turn_mm.instance_count * FLOATS)
	if not buffer.is_empty():
		_turn_mm.buffer = buffer
	_measured = count
	while _measured > 0 and turn["uv2"][_measured - 1].y == 0.0:
		_measured -= 1
	_turn_mm.visible_instance_count = _shown_points()
	if render_mode == Render.SURFACE:
		_show_turn_surface()
	_show_fill()


func _show_turn_surface() -> void:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _pos
	arrays[Mesh.ARRAY_NORMAL] = _nrm
	arrays[Mesh.ARRAY_TEX_UV] = _turn["uv"]
	arrays[Mesh.ARRAY_TEX_UV2] = _turn["uv2"]
	arrays[Mesh.ARRAY_INDEX] = _turn["triangles"]
	_surface.show_turn(arrays, _turn["lines"])


# Fills the space between the rows of a turn with voxels.
func set_filling(on: bool) -> void:
	_filling = on
	_show_fill()


func _shown_points() -> int:
	if render_mode == Render.SURFACE:
		return 0
	return _measured if render_mode == Render.DOTS and turns > 0 else count


func _show_fill() -> void:
	_fill.visible = _filling and render_mode == Render.VOXELS and turns > 0 and not _turn["lines"].is_empty()
	if not _fill.visible:
		return
	var lines: PackedInt32Array = _turn["lines"]
	var n: int = _turn["down"]  # the others get no cubes
	_fill_mat.set_shader_parameter("points", _texture(_turn["instances"].to_byte_array(),
		FILL_POINTS * FLOATS / 4, 16, Image.FORMAT_RGBAF))
	_fill_mat.set_shader_parameter("ends", _texture(lines.to_byte_array(), FILL_ENDS, 4, Image.FORMAT_RGBA8))
	if n > _fill.multimesh.instance_count:
		_fill.multimesh.instance_count = n + n / 8
	_fill.multimesh.visible_instance_count = n


# Bytes as they are, for a shader to look things up in.
static func _texture(bytes: PackedByteArray, width: int, texel: int, format: Image.Format) -> ImageTexture:
	var height := ceili(float(bytes.size()) / (width * texel))
	bytes.resize(width * height * texel)
	return ImageTexture.create_from_image(Image.create_from_data(width, height, false, format, bytes))


# Draws every voxel this many times its size, whatever that is at its distance.
func set_voxel_factor(factor: float) -> void:
	_voxels_mat.set_shader_parameter("grow", factor)
	_fill_mat.set_shader_parameter("grow", factor)


func set_render_mode(mode: Render) -> void:
	if mode == render_mode:
		return
	render_mode = mode
	_apply_render_mode()


func show_net(on: bool) -> void:
	_surface.show_net(on)


func set_colour_mode(mode: Colour) -> void:
	if mode == colour_mode:
		return
	colour_mode = mode
	_surface.show_net_only(mode == Colour.NONE)
	_update_colour()


static func _as_colour(n: Vector3) -> Color:
	return Color(n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5)


func _set_custom(i: int, coverage: float) -> void:
	_mm.set_instance_custom_data(i, Color(_range[i], _refl[i], coverage))


# Counts the point in with the others around it, and tells them all how well covered they are now.
func _cover(i: int) -> void:
	var size := _point_size(i)
	var at := Vector3i((_pos[i] / (size * 2)).floor())
	var id := Vector4i(at.x, at.y, at.z, roundi(size * 1000))
	if not _patches.has(id):
		_patches[id] = PackedInt32Array()
	var patch: PackedInt32Array = _patches[id]
	if patch.size() >= FULL_PASSES * PASS_POINTS:
		_set_custom(i, FULL_PASSES)
		return
	patch.append(i)
	_patches[id] = patch
	for k in patch:
		_set_custom(k, float(patch.size()) / PASS_POINTS)


func _reset_scales() -> void:
	_scales = {
		Colour.HEIGHT: Vector2(-1, 1),
		Colour.DISTANCE: Vector2(0, 3),
		Colour.SURFACE: Vector2(0, 1),
		Colour.REFLECTIVITY: Vector2(0, 255),
		Colour.COVERAGE: Vector2(0, FULL_PASSES),
		Colour.NONE: Vector2(0, 1),
		Colour.CAMERA: Vector2(0, 1),
	}
	_shown = _scales.duplicate()
	_nearest = INF
	_furthest = 0.0
	_refl_per_octave = 0.0
	_fit_count = -1
	_update_colour()


func _process(delta: float) -> void:
	var now := Time.get_ticks_msec()
	if now - _fit_at > FIT_MS and count != _fit_count and count > 100:
		_fit_at = now
		_fit_count = count
		_fit_scales()
	var to: Vector2 = _scales[colour_mode]
	var at: Vector2 = _shown[colour_mode]
	if not at.is_equal_approx(to):
		_shown[colour_mode] = at.lerp(to, 1.0 - exp(-delta / FIT_EASE_S)) if at.distance_to(to) > 0.002 else to
		_update_colour()


# Stretches the scales over what has been scanned, leaving out the odd extreme point. Distance is not
# one of them: it runs from the very closest point to the very furthest, see add_points.
func _fit_scales() -> void:
	var height := PackedFloat32Array()
	var octave := PackedFloat32Array()
	var refl := PackedFloat32Array()
	for i in range(0, count, ceili(float(count) / FIT_SAMPLES)):
		height.append(_pos[i].y)
		octave.append(log(maxf(_range[i], 0.05)) / log(2.0))
		refl.append(_refl[i])
	# Far surfaces return less light. How much less is read off the scan: the slope of the signal
	# over the distance, if the distances differ enough to tell. It can only fall.
	var n := octave.size()
	var mx := 0.0
	var my := 0.0
	for i in n:
		mx += octave[i] / n
		my += refl[i] / n
	var xx := 0.0
	var xy := 0.0
	for i in n:
		xx += (octave[i] - mx) * (octave[i] - mx) / n
		xy += (octave[i] - mx) * (refl[i] - my) / n
	_refl_per_octave = clampf(xy / xx, -40.0, 0.0) if xx > 0.05 else 0.0
	for i in n:
		refl[i] -= _refl_per_octave * octave[i]

	_scales[Colour.HEIGHT] = _ends(height, 0.01, 0.99, 0.3)
	_scales[Colour.REFLECTIVITY] = _ends(refl, 0.02, 0.98, 16.0)
	_update_colour()


# The values that the given shares of the points lie below, at least this far apart.
static func _ends(v: PackedFloat32Array, low: float, high: float, apart: float) -> Vector2:
	v.sort()
	var a := v[int((v.size() - 1) * low)]
	var b := v[int((v.size() - 1) * high)]
	var more := maxf(apart - (b - a), 0.0) / 2
	return Vector2(a - more, b + more)


func _materials() -> Array:
	return [_dots_mat, _voxels_mat, _fill_mat] + _surface.materials()


# What the camera sees from now on. The image needs mipmaps.
func show_picture(image: Image, view: CameraView, flipped: bool) -> void:
	if _picture == null:
		_picture = ImageTexture.create_from_image(image)
	else:
		_picture.update(image)
	for mat: ShaderMaterial in _materials():
		mat.set_shader_parameter("picture", _picture)
		mat.set_shader_parameter("to_picture", view.to_picture(flipped))
		mat.set_shader_parameter("picture_focal_px", view.focal)


# The camera is off, so that everything is out of its sight.
func hide_picture() -> void:
	for mat: ShaderMaterial in _materials():
		mat.set_shader_parameter("picture_focal_px", 0.0)


func _update_colour() -> void:
	var ends: Vector2 = _shown[colour_mode]
	for mat: ShaderMaterial in _materials():
		mat.set_shader_parameter("mode", colour_mode)
		mat.set_shader_parameter("lo", ends.x)
		mat.set_shader_parameter("hi", ends.y)
		mat.set_shader_parameter("refl_per_octave", _refl_per_octave)


# What to write at the two ends of the colour strip, or a single line if the mode has no scale.
func legend() -> PackedStringArray:
	var ends: Vector2 = _shown[colour_mode]
	match colour_mode:
		Colour.HEIGHT:
			return ["floor", "%.1f m" % (ends.y - ends.x)]
		Colour.DISTANCE:
			return ["%.1f m" % ends.x, "%.1f m" % ends.y]
		Colour.REFLECTIVITY:
			return ["dark", "bright"]
		Colour.COVERAGE:
			return ["scan again", "done"]
		Colour.NONE:
			return ["no colours: the surface shows only its net"]
		Colour.CAMERA:
			return ["real colours, grey where the camera does not look"]
	return ["grey floor, darker ceiling, walls by direction"]


func _point_size(i: int) -> float:
	return NovaProtocol.voxel_at(_range[i], _voxel_m, _near_m, _levels)


# The voxel mesh is a unit cube, so the scale is the voxel's size.
func _instance_xform(i: int) -> Transform3D:
	return Transform3D(Basis.from_scale(Vector3.ONE * _point_size(i)), _pos[i])


func _feed_surface() -> void:
	if _surfaced == count or turns > 0 or not (beams or render_mode == Render.SURFACE):
		return
	var sizes := PackedFloat32Array()
	for i in range(_surfaced, count):
		sizes.append(_point_size(i))
	_surface.add(_pos.slice(_surfaced, count), _nrm.slice(_surfaced, count),
		_range.slice(_surfaced, count), _refl.slice(_surfaced, count), sizes)
	_surfaced = count


# The one cell size the surface works at. The smallest voxels are close to the sensor's noise, so
# with several sizes it uses the second and averages the smallest ones.
func voxel_size() -> float:
	return _voxel_m * 2 if _levels > 1 else _voxel_m


# See surface.gd.
func hits(from: Vector3, dirs: PackedVector3Array, limit: float) -> PackedFloat32Array:
	return _surface.hits(from, dirs, limit)


# The furthest any point was from the scanner when captured, metres. 0 without points.
func furthest() -> float:
	return _furthest


func point(i: int) -> Vector3:
	return _pos[i]


func normal(i: int) -> Vector3:
	return _nrm[i]


func is_building() -> bool:
	return render_mode == Render.SURFACE and _surface.is_busy()


func _apply_render_mode() -> void:
	_surface.visible = render_mode == Render.SURFACE
	_feed_surface()
	# The other modes do not draw it, and there may be no next turn: the sensor or a recording may have ended.
	if render_mode == Render.SURFACE and turns > 0:
		_show_turn_surface()
	_show_fill()
	multimesh.visible_instance_count = _shown_points()
	if render_mode == Render.DOTS:
		# PointMesh draws one screen-space point per instance, sized in pixels.
		_mm.mesh = PointMesh.new()
		_turn_mm.mesh = _mm.mesh
		material_override = _dots_mat
	elif render_mode == Render.VOXELS:
		var box := ArrayMesh.new()
		box.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, cube())
		_mm.mesh = box
		_turn_mm.mesh = box
		material_override = _voxels_mat
