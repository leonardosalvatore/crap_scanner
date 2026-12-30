# The camera of the demo: a picture of the simulated hall for each turn, with the ball where it is.
# The hall never changes, so its picture comes with the app. tests/make_demo.gd made it.
class_name DemoCamera
extends RefCounted

const HALL := "res://demo/hall.picture"  # a PNG. By that name Godot leaves it as it is
# The ball, as Simulation in sr18/bridge.cpp has it going round
const BALL_M := 0.35
const PATH_M := 2.6
const HEIGHT_M := 0.3
const NEAR_PATH_M := 0.42  # on the camera's side, nothing else in the hall is this close to the ball's way
const EVERY := 3  # points looked at to find it
const BALL_PX := 128

var view := CameraView.new()
var _hall := Image.new()
var _ball: Image


func _init() -> void:
	if _hall.load_png_from_buffer(FileAccess.get_file_as_bytes(HALL)) != OK:
		push_error("no picture of the demo's hall")
		_hall = Image.create_empty(CameraView.SIZE.x, CameraView.SIZE.y, false, Image.FORMAT_RGBA8)
	_hall.convert(Image.FORMAT_RGBA8)
	_ball = _draw_ball()


# What it saw during this turn. Safe on any thread. Flipped as in CameraView.
func picture(pos: PackedVector3Array, flipped := false) -> Image:
	var out: Image = _hall.duplicate()
	var angle := find_ball(pos, flipped)
	if not is_nan(angle):
		_add_ball(out, Vector3(PATH_M * sin(angle), HEIGHT_M, -PATH_M * cos(angle)))
	out.generate_mipmaps()  # the averages over 2, 4, 8... pixels that the voxels pick from
	return out


# Which way the ball is, or NAN if it is not on the side that the camera looks to.
static func find_ball(pos: PackedVector3Array, flipped := false) -> float:
	var up := -1.0 if flipped else 1.0
	var sum := Vector2.ZERO
	for i in range(0, pos.size(), EVERY):
		var p := pos[i] * Vector3(up, up, 1)
		if p.z > 0.0 and absf(p.y - HEIGHT_M) < NEAR_PATH_M:
			var out := Vector2(p.x, p.z).length()
			if Vector2(out - PATH_M, p.y - HEIGHT_M).length() < NEAR_PATH_M:
				sum += Vector2(p.x, -p.z) / out
	return NAN if sum == Vector2.ZERO else atan2(sum.x, sum.y)


func _add_ball(to: Image, center: Vector3) -> void:
	var c := view.pose.affine_inverse() * center
	if -c.z < BALL_M * 2:
		return
	var x := _extent(c.x, -c.z)
	var y := _extent(-c.y, -c.z)
	var from := Vector2i((Vector2(x.x, y.x) * CameraView.FOCAL_PX + CameraView.MIDDLE_PX).round())
	var till := Vector2i((Vector2(x.y, y.y) * CameraView.FOCAL_PX + CameraView.MIDDLE_PX).round())
	if from.x >= to.get_width() or till.x <= 0 or from.y >= to.get_height() or till.y <= 0:
		return
	var ball: Image = _ball.duplicate()
	ball.resize(till.x - from.x, till.y - from.y, Image.INTERPOLATE_BILINEAR)
	to.blend_rect(ball, Rect2i(Vector2i.ZERO, ball.get_size()), from)


# From where to where a ball reaches along one side of the picture, as tangents.
static func _extent(aside: float, ahead: float) -> Vector2:
	var to := atan2(aside, ahead)
	var half := asin(BALL_M / Vector2(aside, ahead).length())
	return Vector2(tan(to - half), tan(to + half))


# Orange, with a white band around it.
static func _draw_ball() -> Image:
	var out := Image.create_empty(BALL_PX, BALL_PX, false, Image.FORMAT_RGBA8)
	for y in BALL_PX:
		for x in BALL_PX:
			var at := (Vector2(x, y) + Vector2(0.5, 0.5)) / BALL_PX * 2 - Vector2.ONE
			var c := Color(0.95, 0.93, 0.88) if absf(at.y) < 0.25 else Color(1.0, 0.45, 0.05)
			c = c.darkened(clampf(0.15 + 0.2 * at.y, 0.0, 1.0))
			c.a = 1.0 if at.length() < 1.0 else 0.0
			out.set_pixel(x, y, c)
	return out
