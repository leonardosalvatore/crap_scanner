# Turns oriented points into one connected triangle surface.
#
# Space is a grid of corners one voxel apart, stored in chunks that exist only where points landed.
# Every point knows which way its surface faces, so it can tell each corner nearby how far that
# corner is in front of (+) or behind (-) the surface. A corner keeps the weighted average of what
# it was told, which is also what irons out the sensor noise. The surface is where that average
# crosses zero, and surface nets draws it: one vertex per cell the crossing passes through, joined
# to its neighbours, so adjacent triangles always share their edges.
# Flat areas are then merged into larger triangles, and small holes closed.
#
# Plain data with no nodes, because surface.gd runs it on a worker thread.
class_name SurfaceGrid
extends RefCounted

const N := 16  # corners per chunk side
const STRIDE := 5  # per corner: sum of w*distance, w, w*range, w*reflectivity, coverage
# Corners beside the surface get less than those on it, which get one per pass over the place.
const COVERAGE_SHARE := 0.8
const REACH := 2.0  # how far a point's influence goes, in voxels
# Where points are further apart than the grid's corners, they reach this many times their spacing
# instead. Less leaves holes after a single sweep; more runs on past the edges of things.
const SPREAD := 1.25
const MAX_REACH := 8.0  # in voxels: the work grows with its cube
# A corner with less support than this is unknown, and cells touching it are left open. Raising it
# trims the surface back towards the points; lowering it bridges wider gaps.
const MIN_WEIGHT := 0.03

# A block of cells counts as flat, and becomes a single vertex, if every vertex in it is this close
# to their common plane and faces within about 20 degrees of it. Raise FLAT_MM for fewer, larger
# triangles; lower it to keep more detail.
const FLAT_MM := 8.0
const FLAT_FACING := 0.94
const MAX_MERGE := 6.0  # furthest a vertex may be from the one it becomes, in voxels
const UNFOLD_ROUNDS := 4

# A hole in the surface is closed if it is at most this far across and has at most this many sides.
# Larger ones are places that were not scanned, and stay open.
const GAP_M := 0.25
const GAP_SIDES := 20

const PAD := N + 1  # a chunk's cells also need the next chunk's first corners
const PAD2 := PAD * PAD
# The corners on each face of a cell, as bits: low and high side of x, y and z.
const FACES := [0x55, 0xAA, 0x33, 0xCC, 0x0F, 0xF0]

var voxel := 0.05
var chunks := {}  # Vector3i -> PackedFloat32Array
var dirty := {}  # Vector3i -> true
var skins := {}  # Vector3i -> see _skin
var rims := {}  # Vector3i -> open edges of the chunk's mesh, as pairs of vertex ids, see Piece
var simplify := true


func _init(voxel_m: float) -> void:
	voxel = voxel_m


# size is the spacing of the points around this one. Far points are further apart than the grid's
# corners, so they reach further to still meet, but only along their surface: through it, REACH
# corners are enough for the zero crossing, and more would bleed into whatever is behind.
func add_point(p: Vector3, n: Vector3, dist: float, refl: float, size := 0.0) -> void:
	var g := p / voxel
	var reach := clampf(SPREAD * size / voxel, REACH, MAX_REACH)
	var wide := reach > REACH
	# One pass leaves a point every size metres, and w adds up to this much over a flat surface.
	var dense := voxel / maxf(size, voxel * 0.5)
	var share := 1.0 / (dense * dense * reach * reach * PI / 3.0 * COVERAGE_SHARE)
	var lo := Vector3i((g - Vector3.ONE * reach).ceil())
	var hi := Vector3i((g + Vector3.ONE * reach).floor())
	var key := Vector3i(1 << 30, 0, 0)
	var data: PackedFloat32Array
	for z in range(lo.z, hi.z + 1):
		var dz := z - g.z
		for y in range(lo.y, hi.y + 1):
			var dy := y - g.y
			var dyz := dy * dy + dz * dz
			if dyz >= reach * reach:
				continue
			var nyz := dy * n.y + dz * n.z
			for x in range(lo.x, hi.x + 1):
				var dx := x - g.x
				var w := 1.0 - (dx * dx + dyz) / (reach * reach)
				if w <= 0.0 or (wide and absf(dx * n.x + nyz) > REACH):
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
				data[at + 4] += w * share
	# A chunk also looks up to two corners beyond each of its sides.
	var a := lo - Vector3i.ONE * 2
	var b := hi + Vector3i.ONE * 2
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


# Brings the cells of every chunk that changed up to date, and returns the chunks to build again.
# That includes the ones after them on each axis, whose first quads reach back into these cells.
func refresh() -> Array[Vector3i]:
	var redo := {}
	for key: Vector3i in dirty:
		var skin := _skin(key)
		if skin.is_empty() and not skins.has(key):
			continue
		if skin.is_empty():
			skins.erase(key)
		else:
			skins[key] = skin
		for z in 2:
			for y in 2:
				for x in 2:
					redo[key + Vector3i(x, y, z)] = true
	dirty.clear()
	var out: Array[Vector3i] = []
	out.assign(redo.keys())
	return out


# The vertices of one chunk's own cells, after flat areas have been merged into fewer, or an empty
# array if no surface passes through. [vertex of each cell or -1, cells in use, crossings of the
# three grid edges at each cell's first corner, positions, normals, uv, uv2]
func _skin(key: Vector3i) -> Array:
	var val := PackedFloat32Array()
	var wgt := PackedFloat32Array()
	var rng := PackedFloat32Array()
	var ref := PackedFloat32Array()
	var cov := PackedFloat32Array()
	for a: PackedFloat32Array in [val, wgt, rng, ref, cov]:
		a.resize(PAD * PAD2)
	if not _gather(key, val, wgt, rng, ref, cov):
		return []

	var used := PackedInt32Array()
	var cross := PackedByteArray()
	var sides := PackedByteArray()  # which of the cell's 8 corners are behind the surface
	var pos := PackedVector3Array()
	var nrm := PackedVector3Array()
	var uvs := PackedVector2Array()
	var size := PackedVector2Array()
	var cell := PackedInt32Array()
	cell.resize(N * N * N)
	cell.fill(-1)
	var base := Vector3(key * N)

	for z in N:
		for y in N:
			var row := y * PAD + z * PAD2
			for x in N:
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
				var inside := int(a < 0) | int(b < 0) << 1 | int(c < 0) << 2 | int(d < 0) << 3
				inside |= int(e < 0) << 4 | int(f < 0) << 5 | int(g < 0) << 6 | int(h < 0) << 7
				if inside == 0 or inside == 255:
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
				cell[x + y * N + z * N * N] = pos.size()
				used.append(x | y << 4 | z << 8)
				sides.append(inside)
				cross.append((inside ^ inside >> 1) & 1 | ((inside ^ inside >> 2) & 1) << 1
					| ((inside ^ inside >> 4) & 1) << 2 | (inside & 1) << 3)
				pos.append((base + Vector3(x, y, z) + s) * voxel)
				nrm.append(grad.normalized() if grad.length_squared() > 1e-12 else Vector3.UP)
				uvs.append(Vector2(
					(rng[i] + rng[i + 1] + rng[i + PAD] + rng[i + PAD + 1]
						+ rng[j] + rng[j + 1] + rng[j + PAD] + rng[j + PAD + 1]) * 0.125,
					(ref[i] + ref[i + 1] + ref[i + PAD] + ref[i + PAD + 1]
						+ ref[j] + ref[j + 1] + ref[j + PAD] + ref[j + PAD + 1]) * 0.125 / 255.0
				))
				size.append(Vector2(voxel,
					(cov[i] + cov[i + 1] + cov[i + PAD] + cov[i + PAD + 1]
						+ cov[j] + cov[j + 1] + cov[j + PAD] + cov[j + PAD + 1]) * 0.125))
	if pos.is_empty():
		return []

	if simplify:
		_merge_flat(key, cell, used, sides, cross, pos, nrm, uvs, size)
	return [cell, used, cross, pos, nrm, uvs, size]


# Where the surface is flat, all the vertices in a block of cells become one, which turns the many
# small triangles between them into a few large ones. Blocks are tried from large to small, so
# detail stays where the shape needs it. Triangles only ever look vertices up by cell, so blocks of
# different sizes still meet without gaps.
func _merge_flat(key: Vector3i, cell: PackedInt32Array, used: PackedInt32Array,
		sides: PackedByteArray, cross: PackedByteArray, pos: PackedVector3Array,
		nrm: PackedVector3Array, uvs: PackedVector2Array, size: PackedVector2Array) -> void:
	var open := PackedInt32Array()  # still at full detail
	var beyond := {}
	for i in used.size():
		if not _on_rim(key, cell, used[i], sides[i], beyond):
			open.append(i)
	var to := PackedInt32Array(range(used.size()))  # the vertex each one is merged into
	var groups := {}  # that vertex -> all that were merged into it
	for level: int in [3, 2, 1]:  # blocks of 8, 4 and 2 cells
		var blocks := {}
		for i in open:
			var c := used[i]
			var id := (c & 15) >> level | ((c >> 4 & 15) >> level) << 4 | (c >> 8 >> level) << 8
			if not blocks.has(id):
				blocks[id] = PackedInt32Array()
			blocks[id].append(i)
		var left := PackedInt32Array()
		for group: PackedInt32Array in blocks.values():
			if (group.size() >= 3 and _is_flat(group, pos, nrm)
					and not _straddles(group, 1 << level, used, sides)):
				groups[group[0]] = group
				for i in group:
					to[i] = group[0]
			else:
				left.append_array(group)
		open = left
	if groups.is_empty():
		return

	var p := pos.duplicate()
	var n := nrm.duplicate()
	for r: int in groups:
		_average(groups[r], r, pos, nrm, p, n)
	for attempt in UNFOLD_ROUNDS:
		if not _unfold(groups, to, cell, used, cross, pos, nrm, p, n):
			break

	for r: int in groups:
		var group: PackedInt32Array = groups[r]
		var uv := Vector2.ZERO
		var covered := 0.0
		for i in group:
			uv += uvs[i]
			covered += size[i].y
		uvs[r] = uv / group.size()
		size[r] = Vector2(voxel * sqrt(group.size()), covered / group.size())
	for i in used.size():
		pos[i] = p[i]
		nrm[i] = n[i]
		var c := used[i]
		cell[(c & 15) + (c >> 4 & 15) * N + (c >> 8) * N * N] = to[i]


static func _average(group: PackedInt32Array, r: int, pos: PackedVector3Array,
		nrm: PackedVector3Array, p: PackedVector3Array, n: PackedVector3Array) -> void:
	var ps := Vector3.ZERO
	var ns := Vector3.ZERO
	for i in group:
		ps += pos[i]
		ns += nrm[i]
	p[r] = ps / group.size()
	n[r] = ns.normalized()


func _is_flat(group: PackedInt32Array, pos: PackedVector3Array, nrm: PackedVector3Array) -> bool:
	var p := Vector3.ZERO
	var n := Vector3.ZERO
	for i in group:
		p += pos[i]
		n += nrm[i]
	p /= group.size()
	n = n.normalized()
	var reach := MAX_MERGE * voxel
	for i in group:
		var d := pos[i] - p
		if absf(n.dot(d)) > FLAT_MM * 0.001 or n.dot(nrm[i]) < FLAT_FACING or d.length() > reach:
			return false
	return true


# A surface lying along the side of a chunk wanders back and forth across it, and each chunk would
# merge its own share into vertices that land on top of each other. One that just passes through
# leaves by a single row of cells.
static func _straddles(group: PackedInt32Array, width: int, used: PackedInt32Array,
		sides: PackedByteArray) -> bool:
	var leaves := PackedInt32Array([0, 0, 0, 0, 0, 0])
	for i in group:
		var c := used[i]
		for axis in 3:
			var at := c >> (4 * axis) & 15
			if at != 0 and at != 15:
				continue
			var f := axis * 2 + int(at == 15)
			var m: int = sides[i] & FACES[f]
			if m != 0 and m != FACES[f]:
				leaves[f] += 1
	for k in leaves:
		if k > width + width / 2 + 1:
			return true
	return false


# The same wandering between two blocks inside the chunk shows up as triangles that face the wrong
# way. Their two closest vertices are made one, or if that would not be flat, the smaller block goes
# back to full detail. Returns false once there is nothing left to do.
func _unfold(groups: Dictionary, to: PackedInt32Array, cell: PackedInt32Array,
		used: PackedInt32Array, cross: PackedByteArray, pos: PackedVector3Array,
		nrm: PackedVector3Array, p: PackedVector3Array, n: PackedVector3Array) -> bool:
	var changed := false
	for i in used.size():
		var e := cross[i]
		if e & 7 == 0:
			continue
		var c := used[i]
		var at := (c & 15) + (c >> 4 & 15) * N + (c >> 8) * N * N
		for axis in 3:
			if e & (1 << axis) == 0:
				continue
			# The other two axes, in the order build goes round the edge.
			var s1: int = [N, N * N, 1][axis]
			var s2: int = [N * N, 1, N][axis]
			var c1: int = c >> ([4, 8, 0][axis]) & 15
			var c2: int = c >> ([8, 0, 4][axis]) & 15
			if c1 == 0 or c2 == 0:
				continue  # reaches into the chunk before
			var vb := cell[at - s1]
			var vc := cell[at - s1 - s2]
			var vd := cell[at - s2]
			if vb < 0 or vc < 0 or vd < 0:
				continue
			for half in 2:
				var a := to[i]
				var b := to[vb if half == 0 else vc]
				var d := to[vc if half == 0 else vd]
				if a == b or b == d or d == a:
					continue
				var face := (p[d] - p[a]).cross(p[b] - p[a])
				if e & 8:
					face = -face
				if face.dot(n[a] + n[b] + n[d]) > 0.0:
					continue
				var ab := p[a].distance_squared_to(p[b])
				var bd := p[b].distance_squared_to(p[d])
				var da := p[d].distance_squared_to(p[a])
				var x := a
				var y := b
				if bd < ab and bd < da:
					x = d
				elif da < ab:
					y = d
				if not groups.has(x) and not groups.has(y):
					continue  # full detail already
				changed = true
				var gx: PackedInt32Array = groups.get(x, PackedInt32Array([x]))
				var gy: PackedInt32Array = groups.get(y, PackedInt32Array([y]))
				var both := gx + gy
				if _is_flat(both, pos, nrm):
					groups.erase(y)
					groups[x] = both
					for k in gy:
						to[k] = x
					_average(both, x, pos, nrm, p, n)
					continue
				if not groups.has(x) or (groups.has(y) and gy.size() < gx.size()):
					x = y
				for k: int in groups[x]:
					to[k] = k
					p[k] = pos[k]
					n[k] = nrm[k]
				groups.erase(x)
	return changed


# Is this cell on the edge of what was scanned? Those keep their place, or the surface would shrink
# and its holes grow. It is if any of the quads around its vertex is missing: there is one for each
# of the cell's edges that the surface crosses, and it needs the three other cells at that edge.
func _on_rim(key: Vector3i, cell: PackedInt32Array, c: int, inside: int, beyond: Dictionary) -> bool:
	var at := Vector3i(c & 15, c >> 4 & 15, c >> 8)
	for axis in 3:
		var u := (axis + 1) % 3
		var v := (axis + 2) % 3
		for side in 4:
			var corner := (side & 1) << u | (side >> 1) << v
			if (inside >> corner & 1) == (inside >> (corner | 1 << axis) & 1):
				continue
			var a := at
			a[u] += 1 if side & 1 else -1
			var b := at
			b[v] += 1 if side & 2 else -1
			var ab := a
			ab[v] = b[v]
			if not (_exists(key, cell, a, beyond) and _exists(key, cell, b, beyond)
					and _exists(key, cell, ab, beyond)):
				return true
	return false


# For a cell next to an edge the surface crosses. One outside this chunk has a vertex if all its
# corners are known; beyond remembers the answers.
func _exists(key: Vector3i, cell: PackedInt32Array, o: Vector3i, beyond: Dictionary) -> bool:
	if (o.x | o.y | o.z) & ~15 == 0:
		return cell[o.x + o.y * N + o.z * N * N] >= 0
	if not beyond.has(o):
		beyond[o] = true
		for k in 8:
			if not _known(key * N + o + Vector3i(k & 1, k >> 1 & 1, k >> 2)):
				beyond[o] = false
				break
	return beyond[o]


func _known(p: Vector3i) -> bool:
	var k := Vector3i(p.x >> 4, p.y >> 4, p.z >> 4)
	if not chunks.has(k):
		return false
	return chunks[k][((p.x & 15) + (p.y & 15) * N + (p.z & 15) * N * N) * STRIDE + 1] >= MIN_WEIGHT


# One chunk as [mesh arrays, net line indices], or an empty array. UV carries the average capture
# distance (metres) and reflectivity (0..1) for the shader to colour by, UV2 the size of the block
# a vertex stands for and how many times over the place was scanned. Call refresh first.
#
# Every grid edge the surface crosses joins the four cells around it. Edges start at this chunk's
# own corners only, so each quad belongs to exactly one chunk.
func build(key: Vector3i) -> Array:
	rims.erase(key)
	var own: Array = skins.get(key, [])
	if own.is_empty():
		return []
	# This chunk and the ones before it on each axis, which the first cells' quads reach into.
	var near: Array[Array] = []
	for o in 8:
		near.append(skins.get(key - Vector3i(o & 1, o >> 1 & 1, o >> 2), []))
	var m := Piece.new()
	m.key = key
	m.near = near
	var used: PackedInt32Array = own[1]
	var cross: PackedByteArray = own[2]
	for i in used.size():
		var e := cross[i]
		if e & 7 == 0:
			continue
		var c := used[i]
		var x := c & 15
		var y := c >> 4 & 15
		var z := c >> 8
		var neg := e & 8 != 0
		var v := m.vertex(x, y, z)
		if e & 1:
			m.quad(v, m.vertex(x, y - 1, z), m.vertex(x, y - 1, z - 1), m.vertex(x, y, z - 1), neg)
		if e & 2:
			m.quad(v, m.vertex(x, y, z - 1), m.vertex(x - 1, y, z - 1), m.vertex(x - 1, y, z), neg)
		if e & 4:
			m.quad(v, m.vertex(x - 1, y, z), m.vertex(x - 1, y - 1, z), m.vertex(x, y - 1, z), neg)
	if m.index.is_empty():
		return []
	var rim := m.rim()
	if not rim.is_empty():
		rims[key] = rim
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = m.verts
	out[Mesh.ARRAY_NORMAL] = m.norms
	out[Mesh.ARRAY_TEX_UV] = m.uvs
	out[Mesh.ARRAY_TEX_UV2] = m.uv2s
	out[Mesh.ARRAY_INDEX] = m.index
	return [out, m.lines]


# Patches over all the small holes, in the same form as build. Holes can lie across chunks, so this
# is one mesh for the whole surface. Their coverage is 0: nothing was scanned there. Call it after building every chunk that refresh returned.
func patches() -> Array:
	# Where each open edge leads. An edge that the chunk next door has the other way round is not
	# open after all.
	var leads := {}
	for rim: Array in rims.values():
		for i in range(0, rim.size(), 2):
			var a: Vector4i = rim[i]
			var b: Vector4i = rim[i + 1]
			if leads.has(b) and leads[b].has(a):
				leads[b].erase(a)
			elif leads.has(a):
				leads[a].append(b)
			else:
				leads[a] = [b]

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var index := PackedInt32Array()
	var lines := PackedInt32Array()
	for start: Vector4i in leads:
		for first: Vector4i in leads[start].duplicate():
			if not leads[start].has(first):
				continue  # went into a hole closed a moment ago
			var ring := _ring(start, first, leads)
			if ring.is_empty():
				continue
			var p := Vector3.ZERO
			var n := Vector3.ZERO
			var uv := Vector2.ZERO
			for id in ring:
				p += _corner(id, 3)
				n += _corner(id, 4)
				uv += _corner(id, 5)
			p /= ring.size()
			# Seen from the front, the outline of a loose scrap runs the other way round than that
			# of a hole. Closing it would only give the scrap a back.
			var face := Vector3.ZERO
			var near := true
			for i in ring.size():
				var at: Vector3 = _corner(ring[i], 3)
				near = near and at.distance_to(p) < GAP_M * 0.6
				face += (p - _corner(ring[(i + 1) % ring.size()], 3)).cross(at - p)
			if not near or face.dot(n) <= 0.0:
				continue

			var base := verts.size()
			for id in ring:
				verts.append(_corner(id, 3))
				norms.append(_corner(id, 4))
				uvs.append(_corner(id, 5))
				uv2s.append(Vector2(voxel, 0))
			var sides := ring.size()
			if sides > 3:
				verts.append(p)
				norms.append(n.normalized())
				uvs.append(uv / sides)
				uv2s.append(Vector2(voxel, 0))
			for i in sides:
				var j := (i + 1) % sides
				leads[ring[i]].erase(ring[j])
				if sides > 3:
					index.append_array(PackedInt32Array([base + j, base + i, base + sides]))
					lines.append_array(PackedInt32Array([base + i, base + sides]))
			if sides == 3:
				index.append_array(PackedInt32Array([base + 1, base, base + 2]))
				lines.append_array(PackedInt32Array([base, base + 1]))
	if index.is_empty():
		return []
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = verts
	out[Mesh.ARRAY_NORMAL] = norms
	out[Mesh.ARRAY_TEX_UV] = uvs
	out[Mesh.ARRAY_TEX_UV2] = uv2s
	out[Mesh.ARRAY_INDEX] = index
	return [out, lines]


# The shortest way round along open edges that begins with this one, or an empty array if there is
# none within the size of a gap.
func _ring(start: Vector4i, first: Vector4i, leads: Dictionary) -> Array[Vector4i]:
	var from: Vector3 = _corner(start, 3)
	var todo: Array[Vector4i] = [first]
	var came := {first: start}
	var depth := {first: 2}
	var at := 0
	while at < todo.size():
		var id := todo[at]
		at += 1
		for to: Vector4i in leads.get(id, []):
			if to == start:
				var ring: Array[Vector4i] = []
				while id != start:
					ring.append(id)
					id = came[id]
				ring.append(start)
				ring.reverse()
				if ring.size() >= 3:
					return ring
				break
			if came.has(to) or depth[id] >= GAP_SIDES or from.distance_to(_corner(to, 3)) > GAP_M:
				continue
			came[to] = id
			depth[to] = depth[id] + 1
			todo.append(to)
	return []


# 3 = position, 4 = normal, 5 = uv of a vertex, by the id Piece gave it.
func _corner(id: Vector4i, what: int) -> Variant:
	return skins[Vector3i(id.x, id.y, id.z)][what][id.w]


# The mesh of one chunk while it is being put together.
class Piece:
	var key: Vector3i
	var near: Array[Array]
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var index := PackedInt32Array()
	var lines := PackedInt32Array()
	var _ids := {}
	var _names: Array[Vector4i] = []  # per vertex: the chunk it comes from and its number there
	var _open := {}  # edges with a triangle on one side only
	var _drawn := {}

	# The mesh vertex standing for a cell, -1 if the cell has none. Coordinates go down to -1.
	func vertex(x: int, y: int, z: int) -> int:
		var o := int(x < 0) | int(y < 0) << 1 | int(z < 0) << 2
		var skin := near[o]
		if skin.is_empty():
			return -1
		var v: int = skin[0][(x & 15) + (y & 15) * N + (z & 15) * N * N]
		if v < 0:
			return -1
		var id := o << 16 | v
		if _ids.has(id):
			return _ids[id]
		_ids[id] = verts.size()
		_names.append(Vector4i(key.x - (o & 1), key.y - (o >> 1 & 1), key.z - (o >> 2), v))
		verts.append(skin[3][v])
		norms.append(skin[4][v])
		uvs.append(skin[5][v])
		uv2s.append(skin[6][v])
		return verts.size() - 1

	# a, b, c, d go round the edge. Godot's front faces are clockwise. Corners that were merged
	# into one leave a triangle, or nothing at all.
	func quad(a: int, b: int, c: int, d: int, flip: bool) -> void:
		if a < 0 or b < 0 or c < 0 or d < 0 or a == c or b == d:
			return
		var before := index.size()
		if flip:
			_triangle(a, d, c)
			_triangle(a, c, b)
		else:
			_triangle(a, b, c)
			_triangle(a, c, d)
		if index.size() == before:
			return
		_line(a, b)
		_line(b, c)
		_line(c, d)
		_line(d, a)

	func _triangle(a: int, b: int, c: int) -> void:
		if a == b or b == c or c == a:
			return
		index.append(a)
		index.append(b)
		index.append(c)
		_side(a, b)
		_side(b, c)
		_side(c, a)

	# The triangle on the other side of an edge runs along it the other way.
	func _side(a: int, b: int) -> void:
		if not _open.erase(b << 32 | a):
			_open[a << 32 | b] = true

	func rim() -> Array[Vector4i]:
		var out: Array[Vector4i] = []
		for e: int in _open:
			out.append(_names[e >> 32])
			out.append(_names[e & 0xFFFFFFFF])
		return out

	func _line(a: int, b: int) -> void:
		var id := mini(a, b) << 32 | maxi(a, b)
		if a == b or _drawn.has(id):
			return
		_drawn[id] = true
		lines.append(a)
		lines.append(b)


# Averages for the chunk's corners and the first ones of the chunks after it on each axis.
func _gather(key: Vector3i, val: PackedFloat32Array, wgt: PackedFloat32Array,
		rng: PackedFloat32Array, ref: PackedFloat32Array, cov: PackedFloat32Array) -> bool:
	var any := false
	for o in 8:
		var off := Vector3i(o & 1, o >> 1 & 1, o >> 2)
		if not chunks.has(key + off):
			continue
		var data: PackedFloat32Array = chunks[key + off]
		for z in (1 if off.z else N):
			for y in (1 if off.y else N):
				var src := (y * N + z * N * N) * STRIDE
				var dst := off.x * N + (y + off.y * N) * PAD + (z + off.z * N) * PAD2
				for x in (1 if off.x else N):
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
					cov[to] = data[at + 4]
	return any
