# Shows a SurfaceGrid as meshes, one per chunk, and keeps it growing while points arrive.
#
# The grid belongs to a worker thread. This side only queues points and turns finished arrays into
# meshes, so a large cloud never holds up a frame.
extends Node3D

const SLICE := 1000  # points added between looks at the queue
const LIVE_MS := 200  # how often changed chunks are redrawn while keeping up with the scanner
const BACKLOG_MS := 1500  # ... and while working through a backlog, where redrawing costs more
const MESHES_PER_FRAME := 24

const SHADER := preload("res://scripts/surface.gdshader")

var _thread := Thread.new()
var _wake := Semaphore.new()
var _mutex := Mutex.new()
# Shared with the worker, under _mutex
var _jobs: Array[Array] = []  # [epoch, pos, nrm, range, refl]
var _done: Array[Array] = []  # [epoch, chunk key, mesh arrays]
var _epoch := 0  # goes up on every reset, so work for a dropped cloud is ignored
var _voxel := 0.05
var _quit := false
var _busy := false

var _meshes := {}  # chunk key -> MeshInstance3D
var _mat := ShaderMaterial.new()


func _ready() -> void:
	_mat.shader = SHADER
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
		refl: PackedByteArray) -> void:
	_mutex.lock()
	_jobs.append([_epoch, pos, nrm, dist, refl])
	_busy = true
	_mutex.unlock()
	_wake.post()


func is_busy() -> bool:
	_mutex.lock()
	var b := _busy or not _done.is_empty()
	_mutex.unlock()
	return b


func set_colour(mode: int, range_m: float, refl_lo: int, refl_hi: int) -> void:
	_mat.set_shader_parameter("mode", mode)
	_mat.set_shader_parameter("range_m", range_m)
	_mat.set_shader_parameter("refl_lo", refl_lo / 255.0)
	_mat.set_shader_parameter("refl_hi", maxi(refl_hi, refl_lo + 1) / 255.0)


func _process(_delta: float) -> void:
	_mutex.lock()
	var ready := _done.slice(0, MESHES_PER_FRAME)
	_done = _done.slice(MESHES_PER_FRAME)
	var epoch := _epoch
	_mutex.unlock()
	for r in ready:
		if r[0] != epoch:
			continue
		var node: MeshInstance3D = _meshes.get(r[1])
		if r[2].is_empty():
			if node != null:
				node.mesh = null
			continue
		if node == null:
			node = MeshInstance3D.new()
			node.material_override = _mat
			add_child(node)
			_meshes[r[1]] = node
		var mesh := ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, r[2])
		node.mesh = mesh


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
				grid.add_point(pos[i], job[2][i], job[3][i], job[4][i])
			at = to
			if at >= pos.size():
				job = []
		elif grid.dirty.is_empty():
			_wake.wait()
			continue

		var since := Time.get_ticks_msec() - drawn
		if since >= (BACKLOG_MS if backlog else LIVE_MS):
			var out: Array[Array] = []
			for key: Vector3i in grid.dirty:
				out.append([epoch, key, grid.build(key)])
			grid.dirty.clear()
			_mutex.lock()
			if _epoch == epoch:
				_done.append_array(out)
			_mutex.unlock()
			drawn = Time.get_ticks_msec()
		elif idle:
			OS.delay_msec(10)  # nothing to add, only waiting to redraw
