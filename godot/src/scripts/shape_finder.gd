# Finds boxes, spheres and cylinders in the cloud.
#
# Large flat areas (floor, walls, ceiling) are taken out first, what is left falls apart into
# separate objects, and each object is compared with the three shapes. The closest one is reported
# only if it really explains the points; anything else is left unlabelled.
#
# Objects are assumed to rest on something: a box has one face level, and a cylinder stands upright
# or lies on its side. The scanner only sees the near side, so a size that depends on the hidden
# side is flagged as approximate.
#
# Plain data with no nodes, because shapes.gd runs it on a worker thread.
class_name ShapeFinder
extends RefCounted

const PLANE_TOL := 0.03
const PLANE_MIN_AREA := 1.2  # m2; anything flat and smaller may be the side of an object
const PLANE_CELL := 0.2
const MAX_PLANES := 12
const LINK := 0.15  # points closer than this belong to the same object
const MIN_POINTS := 25
const MIN_SIZE := 0.2
const MAX_SIZE := 2.0
const TOL := 0.025  # distance and facing at which a point stops counting as a match
const FACING := 0.75
const MIN_MATCH := 0.72
const STAND_GAP := 0.12  # an object ending this close above a floor or table stands on it
# From the front, a round object shows nearly its whole width. A fit much wider than the points is
# a gentle curve laid over something angular, such as the corner of a box.
const MIN_WIDTH_SEEN := 0.75
const MAX_FLAT_END := 0.6  # more of a cylinder than this on its flat end says nothing about a curve
const FIT_POINTS := 400  # points used while searching; the final score uses all of them

var planes := 0
var objects := 0  # separate things looked at, recognised or not
var _rng := RandomNumberGenerator.new()
var _p := PackedVector3Array()
var _n := PackedVector3Array()
var _level: Array[Plane] = []  # upward-facing areas that were taken out


# Array of {type, center, basis, size, match, approx}. size is the bounding size in the shape's
# own axes; a cylinder's axis is its Y.
func find(pos: PackedVector3Array, nrm: PackedVector3Array, voxel: float) -> Array[Dictionary]:
	_rng.seed = 1  # same cloud, same answer
	_merge(pos, nrm, voxel)
	_remove_planes()
	var found: Array[Dictionary] = []
	for group in _groups():
		objects += 1
		var s := _recognise(group)
		if not s.is_empty():
			found.append(s)
	return found


# One averaged point per voxel: rescanned places would otherwise outvote the rest.
func _merge(pos: PackedVector3Array, nrm: PackedVector3Array, voxel: float) -> void:
	var slot := {}
	var num := PackedInt32Array()
	for i in pos.size():
		var k := Vector3i((pos[i] / voxel).floor())
		var s: int = slot.get(k, -1)
		if s < 0:
			slot[k] = num.size()
			num.append(1)
			_p.append(pos[i])
			_n.append(nrm[i])
		else:
			num[s] += 1
			_p[s] += pos[i]
			_n[s] += nrm[i]
	for i in num.size():
		_p[i] /= num[i]
		_n[i] = _n[i].normalized()


# ------------------------------------------------------------------ large flat areas

func _remove_planes() -> void:
	for round in MAX_PLANES:
		if _p.size() < 100:
			return
		var best := Plane()
		var best_score := 0
		var step := maxi(_p.size() / 600, 1)
		for attempt in 150:
			var i := _rng.randi() % _p.size()
			var n := _n[i]
			# The normals are coarse. Two more points nearby give a better direction.
			var a := _near(i)
			var b := _near(i)
			var c := (_p[a] - _p[i]).cross(_p[b] - _p[i])
			if c.length() < 0.01:
				continue
			c = c.normalized()
			if absf(c.dot(n)) < 0.85:
				continue
			var pl := Plane(c if c.dot(n) > 0 else -c, _p[i])
			var score := 0
			for j in range(0, _p.size(), step):
				if absf(pl.distance_to(_p[j])) < PLANE_TOL and pl.normal.dot(_n[j]) > 0.8:
					score += 1
			if score > best_score:
				best_score = score
				best = pl
		if best_score == 0:
			return
		for k in 3:
			best = _refit(best)
		if not _take(best):
			return
		planes += 1
		if best.normal.y > 0.95:
			_level.append(best)


func _near(i: int) -> int:
	for k in 12:
		var j := _rng.randi() % _p.size()
		var d := _p[i].distance_to(_p[j])
		if d > 0.15 and d < 1.5 and absf(_n[i].dot(_p[j] - _p[i])) < 0.2 * d:
			return j
	return i


# Least squares along the plane's own normal: small corrections to its tilt and offset.
func _refit(pl: Plane) -> Plane:
	var u := _side(pl.normal)
	var v := pl.normal.cross(u)
	var o := pl.normal * pl.d
	var sx := 0.0; var sy := 0.0; var sz := 0.0; var num := 0
	var sxx := 0.0; var sxy := 0.0; var syy := 0.0; var sxz := 0.0; var syz := 0.0
	for j in _p.size():
		var z := pl.distance_to(_p[j])
		if absf(z) > PLANE_TOL or pl.normal.dot(_n[j]) < 0.8:
			continue
		var x := u.dot(_p[j] - o)
		var y := v.dot(_p[j] - o)
		sx += x; sy += y; sz += z; num += 1
		sxx += x * x; sxy += x * y; syy += y * y; sxz += x * z; syz += y * z
	if num < 10:
		return pl
	sxx -= sx * sx / num; sxy -= sx * sy / num; syy -= sy * sy / num
	sxz -= sx * sz / num; syz -= sy * sz / num
	var det := sxx * syy - sxy * sxy
	if det < 1e-6:
		return pl
	var a := (sxz * syy - syz * sxy) / det
	var b := (syz * sxx - sxz * sxy) / det
	var n := (pl.normal - u * a - v * b).normalized()
	return Plane(n, o + (u * sx + v * sy + pl.normal * sz) / num)


# Takes the plane's largest connected area out of the cloud, if it is large enough.
func _take(pl: Plane) -> bool:
	var u := _side(pl.normal)
	var v := pl.normal.cross(u)
	var area := {}
	for j in _p.size():
		if absf(pl.distance_to(_p[j])) < PLANE_TOL and pl.normal.dot(_n[j]) > 0.8:
			area[Vector2i((Vector2(u.dot(_p[j]), v.dot(_p[j])) / PLANE_CELL).floor())] = true
	var largest := {}
	while not area.is_empty():
		var part := {}
		var todo: Array[Vector2i] = [area.keys()[0]]
		area.erase(todo[0])
		while not todo.is_empty():
			var c: Vector2i = todo.pop_back()
			part[c] = true
			for d: Vector2i in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
				if area.erase(c + d):
					todo.append(c + d)
		if part.size() > largest.size():
			largest = part
	if largest.size() * PLANE_CELL * PLANE_CELL < PLANE_MIN_AREA:
		return false
	# Within the area everything close goes, whichever way it faces, so that an object no longer
	# touches the floor it stands on.
	var p := PackedVector3Array()
	var n := PackedVector3Array()
	for j in _p.size():
		var c := Vector2i((Vector2(u.dot(_p[j]), v.dot(_p[j])) / PLANE_CELL).floor())
		if absf(pl.distance_to(_p[j])) < PLANE_TOL * 1.5:
			var hit := false
			for d: Vector2i in [Vector2i.ZERO, Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
				hit = hit or largest.has(c + d)
			if hit:
				continue
		p.append(_p[j])
		n.append(_n[j])
	_p = p
	_n = n
	return true


static func _side(n: Vector3) -> Vector3:
	return n.cross(Vector3.UP if absf(n.y) < 0.9 else Vector3.RIGHT).normalized()


# ------------------------------------------------------------------ separate objects

func _groups() -> Array[PackedInt32Array]:
	var cells := {}
	for i in _p.size():
		var k := Vector3i((_p[i] / LINK).floor())
		if not cells.has(k):
			cells[k] = PackedInt32Array()
		cells[k].append(i)
	var used := PackedByteArray()
	used.resize(_p.size())
	var out: Array[PackedInt32Array] = []
	for start in _p.size():
		if used[start]:
			continue
		used[start] = 1
		var group := PackedInt32Array([start])
		var at := 0
		while at < group.size():
			var p := _p[group[at]]
			at += 1
			var k := Vector3i((p / LINK).floor())
			for z in range(-1, 2):
				for y in range(-1, 2):
					for x in range(-1, 2):
						var near = cells.get(k + Vector3i(x, y, z))
						if near == null:
							continue
						for j: int in near:
							if not used[j] and p.distance_squared_to(_p[j]) < LINK * LINK:
								used[j] = 1
								group.append(j)
		if group.size() >= MIN_POINTS:
			out.append(group)
	return out


# ------------------------------------------------------------------ shapes

func _recognise(group: PackedInt32Array) -> Dictionary:
	var p := PackedVector3Array()
	var n := PackedVector3Array()
	for i in group:
		p.append(_p[i])
		n.append(_n[i])
	var best := {}
	for s: Dictionary in [_fit_sphere(p, n), _fit_cylinder(p, n, false), _fit_cylinder(p, n, true), _fit_box(p, n)]:
		if s.is_empty() or s.match < MIN_MATCH:
			continue
		var size: Vector3 = s.size
		if minf(size.x, minf(size.y, size.z)) < MIN_SIZE or maxf(size.x, maxf(size.y, size.z)) > MAX_SIZE:
			continue
		if best.is_empty() or s.cost < best.cost:
			best = s
	if not best.is_empty():
		_stand(best)
	return best


# Taking out the floor also takes the bottom edge of whatever stands on it. Put that back.
func _stand(s: Dictionary) -> void:
	if s.type == "sphere" or absf(s.basis.y.y) < 0.99:
		return
	var bottom: Vector3 = s.center - Vector3.UP * s.size.y / 2
	for pl in _level:
		var gap := pl.distance_to(bottom)
		if gap > 0.0 and gap < STAND_GAP:
			s.size.y += gap
			s.center.y -= gap / 2
			return


# x = average cost over the points, from their distance to the shape and how far their normals
# disagree with it; y = share of points that match. One rule for all shapes, so costs compare.
static func _score(type: String, c: Vector3, b: Basis, half: Vector3, p: PackedVector3Array,
		n: PackedVector3Array, step := 1) -> Vector2:
	var inv := b.transposed()
	var cost := 0.0
	var hits := 0
	var num := 0
	for i in range(0, p.size(), step):
		var l := inv * (p[i] - c)
		var m := inv * n[i]
		var d := 0.0
		var f := 0.0
		match type:
			"sphere":
				var r := l.length()
				d = r - half.x
				f = m.dot(l) / maxf(r, 1e-6)
			"cylinder":
				var r := Vector2(l.x, l.z).length()
				var side := r - half.x
				var cap := absf(l.y) - half.y
				if cap > side:
					d = cap if side < 0 else maxf(cap, side)
					f = m.y * signf(l.y)
				else:
					d = side
					f = (m.x * l.x + m.z * l.z) / maxf(r, 1e-6)
			_:
				var q := l.abs() - half
				if q.x > q.y and q.x > q.z:
					d = q.x
					f = m.x * signf(l.x)
				elif q.y > q.z:
					d = q.y
					f = m.y * signf(l.y)
				else:
					d = q.z
					f = m.z * signf(l.z)
		num += 1
		var e := (d / TOL) * (d / TOL) + (1.0 - f) / (1.0 - FACING)
		cost += minf(e, 4.0)
		if absf(d) < TOL and f > FACING:
			hits += 1
	return Vector2(cost / num, float(hits) / num)


func _result(type: String, c: Vector3, b: Basis, half: Vector3, p: PackedVector3Array,
		n: PackedVector3Array, approx: bool) -> Dictionary:
	var s := _score(type, c, b, half, p, n)
	return {"type": type, "center": c, "basis": b, "size": half * 2, "cost": s.x, "match": s.y, "approx": approx}


func _fit_sphere(p: PackedVector3Array, n: PackedVector3Array) -> Dictionary:
	var step := maxi(p.size() / FIT_POINTS, 1)
	var best := INF
	var c := Vector3.ZERO
	var r := 0.0
	var r_max := _width(Vector3.RIGHT, Vector3.BACK, p, step) / (2 * MIN_WIDTH_SEEN)
	for attempt in 150:
		var i := _rng.randi() % p.size()
		var j := _rng.randi() % p.size()
		var dn := n[i] - n[j]
		if dn.length_squared() < 0.1:
			continue
		# p = c + r n for both points
		var rr := (p[i] - p[j]).dot(dn) / dn.length_squared()
		if rr < MIN_SIZE / 2 or rr > minf(MAX_SIZE / 2, r_max):
			continue
		var cc := (p[i] + p[j] - (n[i] + n[j]) * rr) / 2
		var s := _score("sphere", cc, Basis(), Vector3.ONE * rr, p, n, step).x
		if s < best:
			best = s
			c = cc
			r = rr
	if best == INF:
		return {}
	var v := _polish(PackedFloat64Array([c.x, c.y, c.z, r]), func(q: PackedFloat64Array) -> float:
		if q[3] > r_max:
			return INF
		return _score("sphere", Vector3(q[0], q[1], q[2]), Basis(), Vector3.ONE * q[3], p, n, step).x)
	return _result("sphere", Vector3(v[0], v[1], v[2]), Basis(), Vector3.ONE * v[3], p, n, false)


func _fit_cylinder(p: PackedVector3Array, n: PackedVector3Array, lying: bool) -> Dictionary:
	var step := maxi(p.size() / FIT_POINTS, 1)
	var best := INF
	var v := PackedFloat64Array()
	for attempt in 200:
		var i := _rng.randi() % p.size()
		var j := _rng.randi() % p.size()
		var yaw := 0.0
		if lying:
			var axis := n[i].cross(n[j])
			if axis.length() < 0.3 or absf(axis.normalized().y) > 0.3:
				continue
			yaw = atan2(-axis.z, axis.x)
		var b := _axis(lying, yaw)
		var pi := b.transposed() * p[i]
		var pj := b.transposed() * p[j]
		var ni := b.transposed() * n[i]
		var nj := b.transposed() * n[j]
		if absf(ni.y) > 0.4 or absf(nj.y) > 0.4:
			continue  # a point on the flat end
		var ni2 := Vector2(ni.x, ni.z).normalized()
		var nj2 := Vector2(nj.x, nj.z).normalized()
		var dn := ni2 - nj2
		if dn.length_squared() < 0.1:
			continue
		var pi2 := Vector2(pi.x, pi.z)
		var pj2 := Vector2(pj.x, pj.z)
		var r := (pi2 - pj2).dot(dn) / dn.length_squared()
		if r < MIN_SIZE / 2 or r > MAX_SIZE / 2:
			continue
		var c := (pi2 + pj2 - (ni2 + nj2) * r) / 2
		var q := PackedFloat64Array([c.x, c.y, r, yaw])
		var s := _cylinder_cost(q, lying, p, n, step)
		if s < best:
			best = s
			v = q
	if best == INF:
		return {}
	v = _polish(v, _cylinder_cost.bind(lying, p, n, step))
	var b := _axis(lying, v[3])
	var ends := _ends(b.y, p, n)
	var c := b * Vector3(v[0], (ends.x + ends.y) / 2, v[1])
	return _result("cylinder", c, b, Vector3(v[2], (ends.y - ends.x) / 2, v[2]), p, n, false)


func _cylinder_cost(q: PackedFloat64Array, lying: bool, p: PackedVector3Array, n: PackedVector3Array, step: int) -> float:
	var b := _axis(lying, q[3])
	if _width(b.x, b.z, p, step) < q[2] * 2 * MIN_WIDTH_SEEN:
		return INF
	var flat := 0
	for m in n:
		flat += int(absf(m.dot(b.y)) > 0.8)
	if flat > n.size() * MAX_FLAT_END:
		return INF
	var ends := _ends(b.y, p, n)
	return _score("cylinder", b * Vector3(q[0], (ends.x + ends.y) / 2, q[1]), b,
		Vector3(q[2], (ends.y - ends.x) / 2, q[2]), p, n, step).x


# The widest the points are in any direction between u and v.
static func _width(u: Vector3, v: Vector3, p: PackedVector3Array, step: int) -> float:
	var widest := 0.0
	for k in 6:
		var d := u * cos(k * PI / 6) + v * sin(k * PI / 6)
		var lo := INF
		var hi := -INF
		for i in range(0, p.size(), step):
			var x := d.dot(p[i])
			lo = minf(lo, x)
			hi = maxf(hi, x)
		widest = maxf(widest, hi - lo)
	return widest


static func _axis(lying: bool, yaw: float) -> Basis:
	var b := Basis(Vector3.UP, yaw)
	return Basis(b.y, b.x, -b.z) if lying else Basis()


func _fit_box(p: PackedVector3Array, n: PackedVector3Array) -> Dictionary:
	var step := maxi(p.size() / FIT_POINTS, 1)
	var best := INF
	var yaw := 0.0
	for deg in range(0, 90, 3):
		var s := _box_cost(PackedFloat64Array([deg_to_rad(deg)]), p, n, step)
		if s < best:
			best = s
			yaw = deg_to_rad(deg)
	yaw = _polish(PackedFloat64Array([yaw]), _box_cost.bind(p, n, step))[0]
	var b := Basis(Vector3.UP, yaw)
	var x := _ends(b.x, p, n)
	var y := _ends(b.y, p, n)
	var z := _ends(b.z, p, n)
	# A lone flat patch is not a box: two sides at an angle have to be there.
	var seen := [0, 0, 0]
	for m in n:
		for a in 3:
			if absf(m.dot(b[a])) > 0.8:
				seen[a] += 1
	var sides := 0
	for a in 3:
		if seen[a] > maxi(p.size() / 10, 6):
			sides += 1
	if sides < 2:
		return {}
	var c := b * Vector3(x.x + x.y, y.x + y.y, z.x + z.y) / 2
	return _result("box", c, b, Vector3(x.y - x.x, y.y - y.x, z.y - z.x) / 2, p, n, sides < 3)


func _box_cost(q: PackedFloat64Array, p: PackedVector3Array, n: PackedVector3Array, step: int) -> float:
	var b := Basis(Vector3.UP, q[0])
	var x := _ends(b.x, p, n)
	var y := _ends(b.y, p, n)
	var z := _ends(b.z, p, n)
	return _score("box", b * Vector3(x.x + x.y, y.x + y.y, z.x + z.y) / 2, b,
		Vector3(x.y - x.x, y.y - y.x, z.y - z.x) / 2, p, n, step).x


# Where a shape starts and stops along an axis. An end that was seen face-on is the middle of the
# points on it; otherwise it is as far as the points go, short of a few strays.
static func _ends(axis: Vector3, p: PackedVector3Array, n: PackedVector3Array) -> Vector2:
	var all := PackedFloat32Array()
	for q in p:
		all.append(axis.dot(q))
	var sorted := all.duplicate()
	sorted.sort()
	var lo := sorted[int(sorted.size() * 0.02)]
	var hi := sorted[int((sorted.size() - 1) * 0.98)]
	var face_lo := PackedFloat32Array()
	var face_hi := PackedFloat32Array()
	for i in p.size():
		var f := axis.dot(n[i])
		if f > 0.85 and all[i] > hi - 0.08:
			face_hi.append(all[i])
		elif f < -0.85 and all[i] < lo + 0.08:
			face_lo.append(all[i])
	var need := maxi(p.size() / 20, 5)
	if face_lo.size() >= need:
		face_lo.sort()
		lo = face_lo[face_lo.size() / 2]
	if face_hi.size() >= need:
		face_hi.sort()
		hi = face_hi[face_hi.size() / 2]
	return Vector2(lo, hi)


# Nudges each value up and down, keeping what helps, with ever smaller steps.
static func _polish(v: PackedFloat64Array, cost: Callable) -> PackedFloat64Array:
	var best: float = cost.call(v)
	var step := 0.04
	while step > 0.001:
		var better := false
		for i in v.size():
			for s: float in [step, -step]:
				var t := v.duplicate()
				t[i] += s
				var c: float = cost.call(t)
				if c < best:
					best = c
					v = t
					better = true
					break
		if not better:
			step /= 2
	return v
