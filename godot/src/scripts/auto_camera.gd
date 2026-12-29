# The main view: auto_view.gd picks where to watch the scan from, until the user moves the camera.
# From then on it only goes where it is told, until animate is switched back on. Left-drag or the
# arrow keys turn, Q and E turn left and right, right or middle drag or WASD slide and the wheel zooms. On a touch screen one
# finger turns, two slide and pinch.
extends Camera3D

signal taken_over  # the user moved the camera, which switched the animation off

const TURN_PER_PX := 0.4
const SLIDE_PER_PX := 0.0015  # in view distances, as KEY_SLIDE
const ZOOM_PER_NOTCH := 1.12
const KEY_TURN := 90.0  # degrees per second
const KEY_SLIDE := 0.7  # view distances per second

var sensor: Node3D
var cloud: Node
var view := preload("res://scripts/auto_view.gd").new()

var animate := true
var _turning := false
var _sliding := false
var _fingers := {}  # finger index -> where it is, pixels


func _take_over() -> void:
	if animate:
		animate = false
		taken_over.emit()


func _process(delta: float) -> void:
	# Keys are read by where they are, so WASD is the same block of keys on every layout.
	var around := clampf(_axis(KEY_LEFT, KEY_RIGHT) + _axis(KEY_Q, KEY_E), -1.0, 1.0)
	_turn(Vector2(around, _axis(KEY_DOWN, KEY_UP)) * KEY_TURN * delta)
	_slide(Vector2(_axis(KEY_A, KEY_D), _axis(KEY_S, KEY_W)) * KEY_SLIDE * delta)
	view.update(delta, cloud, sensor.global_position, animate)
	look_at_from_position(view.eye, view.target, Vector3.UP)


static func _axis(less: Key, more: Key) -> float:
	return float(Input.is_physical_key_pressed(more)) - float(Input.is_physical_key_pressed(less))


# Degrees the camera moves right and up around what it looks at.
func _turn(by: Vector2) -> void:
	if by != Vector2.ZERO:
		_take_over()
		view.turn(by)


# How far the view moves right and up. In view distances, so that the scene shifts by the same
# amount on screen wherever the camera is.
func _slide(by: Vector2) -> void:
	if by != Vector2.ZERO:
		_take_over()
		view.slide((global_basis.x * by.x + global_basis.y * by.y) * view.eye.distance_to(view.target))


func _zoom(by: float) -> void:
	_take_over()
	view.zoom(by)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		if event.pressed:
			_fingers[event.index] = event.position
		else:
			_fingers.erase(event.index)
	elif event is InputEventScreenDrag:
		_drag_finger(event.index, event.position)
	elif event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_turning = event.pressed
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_sliding = event.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed:
					_zoom(1.0 / ZOOM_PER_NOTCH)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					_zoom(ZOOM_PER_NOTCH)
	elif event is InputEventMouseMotion:
		var by := Vector2(-event.relative.x, event.relative.y)
		# Godot also reports the first finger as the left button, so one finger turns by itself. With
		# two down that has to be left out.
		if _turning and _fingers.size() < 2:
			_turn(by * TURN_PER_PX)
		elif _sliding:
			_slide(by * SLIDE_PER_PX)


# Two fingers: their middle slides the view and the gap between them zooms it.
func _drag_finger(index: int, to: Vector2) -> void:
	var was: Vector2 = _fingers.get(index, to)
	_fingers[index] = to
	if _fingers.size() != 2:
		return
	var other := Vector2.ZERO
	for i: int in _fingers:
		if i != index:
			other = _fingers[i]
	var by := (to - was) / 2.0
	_slide(Vector2(-by.x, by.y) * SLIDE_PER_PX)
	var gap := to.distance_to(other)
	if gap > 1.0 and was.distance_to(other) > 1.0 and to != was:
		_zoom(was.distance_to(other) / gap)
