# Turns oriented points into one connected triangle surface.
#
# Space is a grid of corners one voxel apart, stored in chunks that exist only where points landed.
# Every point knows which way its surface faces, so it can tell each corner nearby how far that
# corner is in front of (+) or behind (-) the surface. A corner keeps the weighted average of what
# it was told, which is also what irons out the sensor noise. The surface is where that average
# crosses zero, and surface nets draws it: one vertex per cell the crossing passes through, joined
# to its neighbours, so adjacent triangles always share their edges.
#
# Plain data with no nodes, because surface.gd runs it on a worker thread.
class_name SurfaceGrid
extends RefCounted

const N := 16  # corners per chunk side
const STRIDE := 4  # per corner: sum of w*distance, w, w*range, w*reflectivity
const REACH := 2.0  # how far a point's influence goes, in voxels
# A corner with less support than this is unknown, and cells touching it are left open. Raising it
# trims the surface back towards the points; lowering it bridges wider gaps.
const MIN_WEIGHT := 0.03

const PAD := N + 2  # a chunk is meshed with one extra corner on every side
const PAD2 := PAD * PAD
const CELLS := N + 1  # cells -1 .. N-1
const CELLS2 := CELLS * CELLS

var voxel := 0.05
var chunks := {}  # Vector3i -> PackedFloat32Array
var dirty := {}  # Vector3i -> true


func _init(voxel_m: float) -> void:
	voxel = voxel_m


func add_point(p: Vector3, n: Vector3, dist: float, refl: float) -> void:
	var g := p / voxel
	var lo := Vector3i((g - Vector3.ONE * REACH).ceil())
	var hi := Vector3i((g + Vector3.ONE * REACH).floor())
	var key := Vector3i(1 << 30, 0, 0)
	var data: PackedFloat32Array
	for z in range(lo.z, hi.z + 1):
		var dz := z - g.z
		for y in range(lo.y, hi.y + 1):
			var dy := y - g.y
			var dyz := dy * dy + dz * dz
			if dyz >= REACH * REACH:
				continue
			var nyz := dy * n.y + dz * n.z
			for x in range(lo.x, hi.x + 1):
				var dx := x - g.x
				var w := 1.0 - (dx * dx + dyz) / (REACH * REACH)
				if w <= 0.0:
					continue
				w *= w
				# Arithmetic shift and mask are floor division and modulo, negatives included.
				var k := Vector3i(x >> 4, y >> 4, z >> 4)
				if k != key:
					key = k
					data = _chunk(k)
				var at := ((x & 15) + (y & 15) * N + (z & 15) * N * N) * STRIDE
				data[at] += w * (dx * n.x + nyz)
				data[at + 1] += w
				data[at + 2] += w * dist
				data[at + 3] += w * refl
	# A chunk's mesh also reads one corner beyond each of its sides.
	var a := lo - Vector3i.ONE
	var b := hi + Vector3i.ONE
	for cz in range(a.z >> 4, (b.z >> 4) + 1):
		for cy in range(a.y >> 4, (b.y >> 4) + 1):
			for cx in range(a.x >> 4, (b.x >> 4) + 1):
				dirty[Vector3i(cx, cy, cz)] = true


func _chunk(k: Vector3i) -> PackedFloat32Array:
	if chunks.has(k):
		return chunks[k]
	var fresh := PackedFloat32Array()
	fresh.resize(N * N * N * STRIDE)
	chunks[k] = fresh
	return chunks[k]


# Mesh arrays for one chunk, or an empty array if no surface passes through it. UV carries the
# average capture distance (metres) and reflectivity (0..1) for the shader to colour by.
func build(key: Vector3i) -> Array:
	var val := PackedFloat32Array()
	var wgt := PackedFloat32Array()
	var rng := PackedFloat32Array()
	var ref := PackedFloat32Array()
	for a: PackedFloat32Array in [val, wgt, rng, ref]:
		a.resize(PAD * PAD2)
	if not _gather(key, val, wgt, rng, ref):
		return []

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var index := PackedInt32Array()
	var cell := PackedInt32Array()
	cell.resize(CELLS * CELLS2)
	cell.fill(-1)
	var base := Vector3(key * N - Vector3i.ONE)

	for z in CELLS:
		for y in CELLS:
			var row := y * PAD + z * PAD2
			for x in CELLS:
				var i := x + row
				if wgt[i] < MIN_WEIGHT or wgt[i + 1] < MIN_WEIGHT:
					continue
				if wgt[i + PAD] < MIN_WEIGHT or wgt[i + PAD + 1] < MIN_WEIGHT:
					continue
				var j := i + PAD2
				if wgt[j] < MIN_WEIGHT or wgt[j + 1] < MIN_WEIGHT:
					continue
				if wgt[j + PAD] < MIN_WEIGHT or wgt[j + PAD + 1] < MIN_WEIGHT:
					continue
				var a := val[i]
				var b := val[i + 1]
				var c := val[i + PAD]
				var d := val[i + PAD + 1]
				var e := val[j]
				var f := val[j + 1]
				var g := val[j + PAD]
				var h := val[j + PAD + 1]
				var inside := int(a < 0) + int(b < 0) + int(c < 0) + int(d < 0)
				inside += int(e < 0) + int(f < 0) + int(g < 0) + int(h < 0)
				if inside == 0 or inside == 8:
					continue
				# Average of the points where the cell's edges cross zero.
				var s := Vector3.ZERO
				var k := 0
				if (a < 0) != (b < 0): s += Vector3(a / (a - b), 0, 0); k += 1
				if (c < 0) != (d < 0): s += Vector3(c / (c - d), 1, 0); k += 1
				if (e < 0) != (f < 0): s += Vector3(e / (e - f), 0, 1); k += 1
				if (g < 0) != (h < 0): s += Vector3(g / (g - h), 1, 1); k += 1
				if (a < 0) != (c < 0): s += Vector3(0, a / (a - c), 0); k += 1
				if (b < 0) != (d < 0): s += Vector3(1, b / (b - d), 0); k += 1
				if (e < 0) != (g < 0): s += Vector3(0, e / (e - g), 1); k += 1
				if (f < 0) != (h < 0): s += Vector3(1, f / (f - h), 1); k += 1
				if (a < 0) != (e < 0): s += Vector3(0, 0, a / (a - e)); k += 1
				if (b < 0) != (f < 0): s += Vector3(1, 0, b / (b - f)); k += 1
				if (c < 0) != (g < 0): s += Vector3(0, 1, c / (c - g)); k += 1
				if (d < 0) != (h < 0): s += Vector3(1, 1, d / (d - h)); k += 1
				s /= k
				# The field grows towards the sensor, so its slope is the outward normal.
				var grad := Vector3(
					b - a + d - c + f - e + h - g,
					c - a + d - b + g - e + h - f,
					e - a + f - b + g - c + h - d
				)
				cell[x + y * CELLS + z * CELLS2] = verts.size()
				verts.append((base + Vector3(x, y, z) + s) * voxel)
				norms.append(grad.normalized() if grad.length_squared() > 1e-12 else Vector3.UP)
				uvs.append(Vector2(
					(rng[i] + rng[i + 1] + rng[i + PAD] + rng[i + PAD + 1]
						+ rng[j] + rng[j + 1] + rng[j + PAD] + rng[j + PAD + 1]) * 0.125,
					(ref[i] + ref[i + 1] + ref[i + PAD] + ref[i + PAD + 1]
						+ ref[j] + ref[j + 1] + ref[j + PAD] + ref[j + PAD + 1]) * 0.125 / 255.0
				))
	if verts.is_empty():
		return []

	# Every grid edge the surface crosses joins the four cells around it. Edges start at this
	# chunk's own corners only, so each quad belongs to exactly one chunk.
	for z in range(1, CELLS):
		for y in range(1, CELLS):
			for x in range(1, CELLS):
				var v := cell[x + y * CELLS + z * CELLS2]
				if v < 0:  # this cell touches all three edges below
					continue
				var i := x + y * PAD + z * PAD2
				var c := x + y * CELLS + z * CELLS2
				var neg := val[i] < 0
				if neg != (val[i + 1] < 0):
					_quad(index, v, cell[c - CELLS], cell[c - CELLS - CELLS2], cell[c - CELLS2], neg)
				if neg != (val[i + PAD] < 0):
					_quad(index, v, cell[c - CELLS2], cell[c - CELLS2 - 1], cell[c - 1], neg)
				if neg != (val[i + PAD2] < 0):
					_quad(index, v, cell[c - 1], cell[c - 1 - CELLS], cell[c - CELLS], neg)
	if index.is_empty():
		return []
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	out[Mesh.ARRAY_NORMAL] = norms
	out[Mesh.ARRAY_TEX_UV] = uvs
	out[Mesh.ARRAY_INDEX] = index
	return out


# a, b, c, d go round the edge. Godot's front faces are clockwise.
static func _quad(index: PackedInt32Array, a: int, b: int, c: int, d: int, flip: bool) -> void:
	if b < 0 or c < 0 or d < 0:
		return
	if flip:
		index.append_array(PackedInt32Array([a, d, c, a, c, b]))
	else:
		index.append_array(PackedInt32Array([a, b, c, a, c, d]))


# Averages for the chunk's corners plus a border of one, taken from up to 27 chunks.
func _gather(key: Vector3i, val: PackedFloat32Array, wgt: PackedFloat32Array,
		rng: PackedFloat32Array, ref: PackedFloat32Array) -> bool:
	var any := false
	for oz in range(-1, 2):
		for oy in range(-1, 2):
			for ox in range(-1, 2):
				var k := key + Vector3i(ox, oy, oz)
				if not chunks.has(k):
					continue
				var data: PackedFloat32Array = chunks[k]
				var xs := _span(ox)
				var ys := _span(oy)
				var zs := _span(oz)
				for z in range(zs.x, zs.y):
					for y in range(ys.x, ys.y):
						var src := (y * N + z * N * N) * STRIDE
						var dst := (ox * N + 1) + (y + oy * N + 1) * PAD + (z + oz * N + 1) * PAD2
						for x in range(xs.x, xs.y):
							var at := src + x * STRIDE
							var w := data[at + 1]
							if w < MIN_WEIGHT:
								continue
							any = true
							var to := dst + x
							wgt[to] = w
							val[to] = data[at] / w
							rng[to] = data[at + 2] / w
							ref[to] = data[at + 3] / w
	return any


static func _span(o: int) -> Vector2i:
	return Vector2i(0, N) if o == 0 else (Vector2i(N - 1, N) if o < 0 else Vector2i(0, 1))
