# Shows a SurfaceGrid as meshes, one per chunk, and keeps it growing while points arrive.
#
# The grid belongs to a worker thread. This side only queues points and turns finished arrays into
# meshes, so a large cloud never holds up a frame.
extends Node3D

const SLICE := 1000  # points added between looks at the queue
const LIVE_MS := 200  # how often changed chunks are redrawn while keeping up with the scanner
const BACKLOG_MS := 1500  # ... and while working through a backlog, where redrawing costs more
const TURN := Vector3i.MIN  # and this one for a whole turn, see show_turn
const PATCHES := Vector3i.MAX  # stands in for a chunk key: the patches are one mesh for everything

const SHADER := preload("res://scripts/surface.gdshader")
const NET_SHADER := preload("res://scripts/net.gdshader")
const DIMMED := 0.5  # the surface's brightness under the net

var _thread := Thread.new()
var _wake := Semaphore.new()
var _mutex := Mutex.new()
# Shared with the worker, under _mutex
var _jobs: Array[Array] = []  # [epoch, pos, nrm, range, refl, voxel size]
# One entry per redraw, each a list of [epoch, chunk key, what SurfaceGrid.build returned]
var _done: Array[Array] = []
var _epoch := 0  # goes up on every reset, so work for a dropped cloud is ignored
var _voxel := 0.05
var _quit := false
var _busy := false

var _meshes := {}  # chunk key -> MeshInstance3D
var _mat := ShaderMaterial.new()
var _net_mat := ShaderMaterial.new()
var _net := true
var _net_only := false  # without colours there is nothing but the net to see


# Before _ready, so that cloud.gd can set the colours up first.
func _init() -> void:
	_mat.shader = SHADER
	_net_mat.shader = NET_SHADER


func _ready() -> void:
	show_net(_net)
	_thread.start(_work)


func _exit_tree() -> void:
	_mutex.lock()
	_quit = true
	_mutex.unlock()
	_wake.post()
	_thread.wait_to_finish()


func reset(voxel_m: float) -> void:
	_mutex.lock()
	_epoch += 1
	_voxel = voxel_m
	_jobs.clear()
	_done.clear()
	_mutex.unlock()
	for m: Node in _meshes.values():
		m.queue_free()
	_meshes.clear()


func add(pos: PackedVector3Array, nrm: PackedVector3Array, dist: PackedFloat32Array,
		refl: PackedByteArray, sizes: PackedFloat32Array) -> void:
	_mutex.lock()
	_jobs.append([_epoch, pos, nrm, dist, refl, sizes])
	_busy = true
	_mutex.unlock()
	_wake.post()


func is_busy() -> bool:
	_mutex.lock()
	var b := _busy or not _done.is_empty()
	_mutex.unlock()
	return b


# How far each ray goes before it meets the surface, or INF. The engine makes a search tree for a
# mesh the first time it is asked, so only the chunks that rays actually reach cost anything.
func hits(from: Vector3, dirs: PackedVector3Array, limit: float) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(dirs.size())
	out.fill(INF)
	for node: MeshInstance3D in _meshes.values():
		if node.mesh == null:
			continue
		var box: AABB = node.mesh.get_aabb().grow(0.001)
		var tree: TriangleMesh = null
		for i in dirs.size():
			if box.intersects_segment(from, from + dirs[i] * minf(limit, out[i])) == null:
				continue
			if tree == null:
				tree = node.mesh.generate_triangle_mesh()
				if tree == null:
					break
			var hit := tree.intersect_ray(from, dirs[i])
			if not hit.is_empty():
				var d := from.distance_to(hit["position"])
				if d <= limit:
					out[i] = minf(out[i], d)
	return out


func materials() -> Array[ShaderMaterial]:
	return [_mat, _net_mat]


# The grid lines over the surface. Each chunk's node carries its lines as a child node.
func show_net(on: bool) -> void:
	_net = on
	_mat.set_shader_parameter("brightness", DIMMED if on else 1.0)
	_update_net()


# Shows the net even if it is switched off.
func show_net_only(on: bool) -> void:
	_net_only = on
	_update_net()


func _update_net() -> void:
	for m: Node in _meshes.values():
		m.get_child(0).visible = _net or _net_only


func _process(_delta: float) -> void:
	_mutex.lock()
	# A redraw is shown all at once. Its pieces only fit each other, so half of one would flicker.
	var ready: Array = [] if _done.is_empty() else _done.pop_front()
	var epoch := _epoch
	_mutex.unlock()
	for r in ready:
		if r[0] != epoch:
			continue
		if r[2].is_empty():
			_draw(r[1], [], PackedInt32Array())
		else:
			_draw(r[1], r[2][0], r[2][1])


# A surface that arrives complete and takes the place of the one before. The grid has no part in it.
func show_turn(arrays: Array, lines: PackedInt32Array) -> void:
	_draw(TURN, arrays if not arrays[Mesh.ARRAY_INDEX].is_empty() else [], lines)


func _draw(key: Vector3i, arrays: Array, lines: PackedInt32Array) -> void:
	var node: MeshInstance3D = _meshes.get(key)
	if arrays.is_empty():
		if node != null:
			node.mesh = null
			node.get_child(0).mesh = null
		return
	if node == null:
		node = MeshInstance3D.new()
		node.material_override = _mat
		var child := MeshInstance3D.new()
		child.material_override = _net_mat
		child.visible = _net or _net_only
		node.add_child(child)
		add_child(node)
		_meshes[key] = node
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	node.mesh = mesh
	arrays[Mesh.ARRAY_INDEX] = lines
	var net := ArrayMesh.new()
	net.add_surface_from_arrays(Mesh.PRIMITIVE_LINES, arrays)
	node.get_child(0).mesh = net


func _work() -> void:
	var grid: SurfaceGrid = null
	var epoch := -1
	var job := []
	var at := 0
	var drawn := 0
	while true:
		_mutex.lock()
		if _epoch != epoch:
			epoch = _epoch
			grid = SurfaceGrid.new(_voxel)
			job = []
		if job.is_empty() and not _jobs.is_empty():
			job = _jobs.pop_front()
			at = 0
		_busy = not job.is_empty() or not grid.dirty.is_empty()
		var backlog: bool = _jobs.size() > 20 or (not job.is_empty() and job[1].size() > SLICE)
		var stop := _quit
		_mutex.unlock()
		if stop:
			return

		var idle := job.is_empty()
		if not idle:
			var pos: PackedVector3Array = job[1]
			var to := mini(at + SLICE, pos.size())
			for i in range(at, to):
				grid.add_point(pos[i], job[2][i], job[3][i], job[4][i], job[5][i])
			at = to
			if at >= pos.size():
				job = []
		elif grid.dirty.is_empty():
			_wake.wait()
			continue

		var since := Time.get_ticks_msec() - drawn
		if since >= (BACKLOG_MS if backlog else LIVE_MS):
			var out: Array[Array] = []
			for key in grid.refresh():
				out.append([epoch, key, grid.build(key)])
			if not out.is_empty():
				out.append([epoch, PATCHES, grid.patches()])
			_mutex.lock()
			if _epoch == epoch and not out.is_empty():
				_done.append(out)
			_mutex.unlock()
			drawn = Time.get_ticks_msec()
		elif idle:
			OS.delay_msec(10)  # nothing to add, only waiting to redraw
