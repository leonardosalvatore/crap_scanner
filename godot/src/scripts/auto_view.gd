# Picks a good place to watch the scan from: behind and above the scanner, looking over it at
# whatever is being scanned, and swaying slowly so that the depth shows.
#
# A scanned room hides everything from a camera outside it, so this one stays inside: it remembers
# how far the walls are in every direction, and how high the ceiling is.
extends RefCounted

const FOCUS_POINTS := 400.0  # how many points it takes for the focus to move to a new place
# The larger, the calmer. The camera turns towards something new faster than it travels.
const TURN_S := 2.0
const MOVE_S := 4.0
const SWAY_DEG := 30.0
const SWAY_PERIOD_S := 40.0
const ELEVATION_DEG := 24.0  # above the focus
const DIST_MIN := 1.5
const DIST_MAX := 7.0
const SECTORS := 24
const WALL_SHARE := 0.75  # how much of the way to a wall or ceiling the camera may go
const MAX_SAMPLES := 1000  # per frame, for when a large cloud is already there

var eye := Vector3(0, 1, 2)
var target := Vector3.ZERO
var zoom := 1.0

# Set by hand, on top of what is picked here
var _turned := Vector2.ZERO  # degrees right and up
var _slid := Vector3.ZERO

var _seen := 0
var _focus := Vector3.ZERO
var _spread := 1.0
var _walls := PackedFloat32Array()
var _ceiling := INF  # height above the scanner
var _time := 0.0


func _init() -> void:
	_forget()


func _forget() -> void:
	_seen = 0
	_walls.resize(SECTORS)
	_walls.fill(INF)
	_ceiling = INF


func reset() -> void:
	zoom = 1.0
	_turned = Vector2.ZERO
	_slid = Vector3.ZERO


# By hand there is no easing: the view moves at once, and the picked place moves along.
func turn(degrees: Vector2) -> void:
	var up := clampf(_turned.y + degrees.y, -80.0 - ELEVATION_DEG, 75.0 - ELEVATION_DEG)
	var arm := eye - target
	var flat := Vector2(arm.x, arm.z).length()
	var now := atan2(arm.y, flat)
	var then := clampf(now + deg_to_rad(up - _turned.y), deg_to_rad(-80), deg_to_rad(75))
	arm = Vector3(arm.x, 0, arm.z).normalized().rotated(Vector3.UP, deg_to_rad(degrees.x)) * arm.length()
	eye = target + arm * cos(then) + Vector3.UP * arm.length() * sin(then)
	_turned = Vector2(_turned.x + degrees.x, up)


func slide(by: Vector3) -> void:
	eye += by
	target += by
	_slid += by


func update(delta: float, cloud: Node, sensor: Vector3) -> void:
	_learn(cloud, sensor)
	_time += delta
	var to_eye := sensor - _focus
	to_eye.y = 0
	# Scanning straight up or down leaves no behind; stay on the side the camera is on.
	if to_eye.length() < 0.3:
		to_eye = (eye - target).rotated(Vector3.UP, -deg_to_rad(_turned.x))
		to_eye.y = 0
	to_eye = to_eye.normalized() if to_eye.length() > 0.01 else Vector3.BACK
	to_eye = to_eye.rotated(Vector3.UP,
		deg_to_rad(SWAY_DEG * sin(_time * TAU / SWAY_PERIOD_S) + _turned.x))

	var flat := Vector2(_focus.x - sensor.x, _focus.z - sensor.z).length()
	var dist := clampf(maxf(_spread * 2.0, flat + 0.8), DIST_MIN, DIST_MAX) * zoom
	var up := deg_to_rad(ELEVATION_DEG + _turned.y)
	var want := _focus + (to_eye * cos(up) + Vector3.UP * sin(up)) * dist
	if _turned.y >= 0.0:
		want.y = maxf(want.y, sensor.y + 0.3)
	want = _inside(want, sensor) + _slid

	eye = eye.lerp(want, 1.0 - exp(-delta / MOVE_S))
	target = target.lerp(_focus + _slid, 1.0 - exp(-delta / TURN_S))
	if eye.distance_to(target) < 0.3 or absf((eye - target).normalized().y) > 0.98:
		eye += to_eye * 0.3  # never right on top of what it looks at


func _inside(p: Vector3, sensor: Vector3) -> Vector3:
	var h := Vector2(p.x - sensor.x, p.z - sensor.z)
	# The neighbouring directions count too, or the camera could clip a wall beside it.
	var s := _sector(h)
	var wall := minf(_walls[s], minf(_walls[posmod(s - 1, SECTORS)], _walls[(s + 1) % SECTORS]))
	h = h.limit_length(wall * WALL_SHARE)
	return Vector3(sensor.x + h.x, minf(p.y, sensor.y + _ceiling * WALL_SHARE), sensor.z + h.y)


static func _sector(h: Vector2) -> int:
	return posmod(floori(h.angle() / TAU * SECTORS), SECTORS)


func _learn(cloud: Node, sensor: Vector3) -> void:
	var count: int = cloud.count
	if count < _seen:
		_forget()
	var step := maxi(1, ceili((count - _seen) / float(MAX_SAMPLES)))
	for i in range(_seen, count, step):
		var p: Vector3 = cloud.point(i)
		var n: Vector3 = cloud.normal(i)
		if i == 0:
			_focus = p
		_focus = _focus.lerp(p, 1.0 / minf(i / step + 1.0, FOCUS_POINTS))
		_spread = lerpf(_spread, p.distance_to(_focus), 1.0 / FOCUS_POINTS)
		var d := p - sensor
		if n.y < -0.8 and d.y > 0.2:
			_ceiling = _nearer(_ceiling, d.y)
		elif absf(n.y) < 0.5 and d.y > -0.3:  # upright, and tall enough to be in the way
			var h := Vector2(d.x, d.z)
			var s := _sector(h)
			_walls[s] = _nearer(_walls[s], h.length())
	_seen = count


# Follows the near end of what it is given, without jumping at a single stray point.
static func _nearer(known: float, d: float) -> float:
	return d if known == INF else known + (d - known) * (0.1 if d < known else 0.01)
