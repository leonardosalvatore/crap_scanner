# A pretend scanner: 20 rays over 40 degrees turned about one spot in a room, with the firmware's
# duplicate removal over a 10 s window, range noise and one-byte normals.
extends RefCounted

const FAN := 20
const PITCH := deg_to_rad(40.0 / 19.0)
# The firmware's VOXEL_MIN_MM, VOXEL_NEAR_MM and VOXEL_LEVELS
const VOXEL_MM := 25
const NEAR_MM := 960
const LEVELS := 5
const ORIGIN := Vector3(0, 0, 0)  # the floor is at y = -1.2

var rng := RandomNumberGenerator.new()
var noise := 0.01
var normal_noise := 0.12
var room := AABB(Vector3(-2.5, -1.2, -3.0), Vector3(5, 2.5, 6))
var max_range := INF  # metres. A ray that meets nothing nearer gives no point
var objects := []  # {type, center, size (box) | r (sphere) | r, h (cylinder), yaw, lying}
var pos := PackedVector3Array()
var nrm := PackedVector3Array()
var refl := PackedByteArray()
var ends := PackedInt32Array()  # points there were before each scan
var aims := PackedVector3Array()  # where the scanner pointed, one per scan


func _init(seed_value := 1) -> void:
	rng.seed = seed_value


static func voxel(distance: float) -> float:
	return NovaProtocol.voxel_at(distance, VOXEL_MM * 0.001, NEAR_MM * 0.001, LEVELS)


static func basis_of(o: Dictionary) -> Basis:
	var b := Basis(Vector3.UP, o.get("yaw", 0.0))
	return b * Basis(Vector3.BACK, PI / 2) if o.get("lying", false) else b


# Signed distance, for checking results against the truth.
func sdf(p: Vector3) -> float:
	var q := (p - room.get_center()).abs() - room.size / 2
	var d := -maxf(q.x, maxf(q.y, q.z))
	for o in objects:
		# Anything whose bounding ball is further than what was found already cannot be nearer.
		if p.distance_to(o.center) - ball(o) < d:
			d = minf(d, obj_sdf(o, p))
	return d


static func ball(o: Dictionary) -> float:
	match o.type:
		"sphere":
			return o.r
		"cylinder":
			return Vector2(o.r, o.h / 2).length()
	return o.size.length() / 2


static func obj_sdf(o: Dictionary, p: Vector3) -> float:
	var l: Vector3 = basis_of(o).inverse() * (p - o.center)
	match o.type:
		"sphere":
			return l.length() - o.r
		"cylinder":
			var c := Vector2(Vector2(l.x, l.z).length() - o.r, absf(l.y) - o.h / 2)
			return minf(maxf(c.x, c.y), 0) + Vector2(maxf(c.x, 0), maxf(c.y, 0)).length()
		_:
			var b: Vector3 = l.abs() - o.size / 2
			return minf(maxf(b.x, maxf(b.y, b.z)), 0) + b.max(Vector3.ZERO).length()


func cast(dir: Vector3, from := ORIGIN) -> float:
	var t := 0.0
	for i in 200:
		var d := sdf(from + dir * t)
		if d < 0.0005:
			return t
		t += d
		if t > max_range:
			return INF
	return t


func grad(p: Vector3) -> Vector3:
	const E := 0.002
	return Vector3(
		sdf(p + Vector3(E, 0, 0)) - sdf(p - Vector3(E, 0, 0)),
		sdf(p + Vector3(0, E, 0)) - sdf(p - Vector3(0, E, 0)),
		sdf(p + Vector3(0, 0, E)) - sdf(p - Vector3(0, 0, E))).normalized()


static func encode(n: Vector3) -> int:
	n /= absf(n.x) + absf(n.y) + absf(n.z)
	var u := n.x
	var v := n.y
	if n.z < 0:
		u = (1 - absf(n.y)) * (1 if n.x >= 0 else -1)
		v = (1 - absf(n.x)) * (1 if n.y >= 0 else -1)
	return clampi(roundi((u + 1) * 7.5), 0, 15) | clampi(roundi((v + 1) * 7.5), 0, 15) << 4


# scans at 10 Hz. The fan stands upright and is turned back and forth at wandering heights.
func scan(scans: int, yaw_from := -PI, yaw_to := PI, sweeps_per_scan := 0.045) -> void:
	var seen := {}
	for s in scans:
		var sweep := pingpong(s * sweeps_per_scan, 1.0)
		var yaw := lerpf(yaw_from, yaw_to, sweep)
		var tilt := -0.35 + 0.45 * sin(s * 0.011) + rng.randfn(0, 0.02)
		aims.append(Vector3(sin(yaw) * cos(tilt), sin(tilt), -cos(yaw) * cos(tilt)))
		ends.append(pos.size())
		for c in FAN:
			var el := tilt + (c - 9.5) * PITCH
			var dir := Vector3(sin(yaw) * cos(el), sin(el), -cos(yaw) * cos(el))
			var t := cast(dir)
			if t > max_range:
				continue
			var hit := ORIGIN + dir * t
			var measured := t + rng.randfn(0, noise)
			var p := ORIGIN + dir * measured
			var size := voxel(measured)
			var at := Vector3i((p / size).floor())
			var cell := Vector4i(at.x, at.y, at.z, roundi(size * 1000))
			if seen.has(cell) and s - seen[cell] < 100:
				continue
			seen[cell] = s
			var n := grad(hit)
			n = (n + Vector3(rng.randfn(), rng.randfn(), rng.randfn()) * normal_noise).normalized()
			if n.dot(dir) > 0:
				n = -n
			pos.append(p)
			nrm.append(NovaProtocol.decode_normal(encode(n)))
			refl.append(120 + rng.randi() % 20)


# How far each of an SR18's beams gets in one turn, channel by channel, as sr18/bridge.cpp reads it.
func ranges_around(up_deg: Array[float], right_deg: Array[float], columns: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	for ch in up_deg.size():
		var el := deg_to_rad(up_deg[ch])
		for col in columns:
			var az := deg_to_rad(col * 360.0 / columns + right_deg[ch])
			out.append(cast(Vector3(sin(az) * cos(el), sin(el), -cos(az) * cos(el))))
	return out
