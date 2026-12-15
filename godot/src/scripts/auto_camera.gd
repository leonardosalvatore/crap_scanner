# The left half: auto_view.gd picks where to watch the scan from. Left-drag or the arrow keys turn,
# right or middle drag or WASD slide and the wheel zooms, all relative to what it picks.
extends Camera3D

const TURN_PER_PX := 0.4
const SLIDE_PER_PX := 0.0015  # in view distances, as KEY_SLIDE
const ZOOM_PER_NOTCH := 1.12
const KEY_TURN := 90.0  # degrees per second
const KEY_SLIDE := 0.7  # view distances per second

var sensor: Node3D
var cloud: Node
var view := preload("res://scripts/auto_view.gd").new()

var _turning := false
var _sliding := false


func reset() -> void:
	view.reset()


func _process(delta: float) -> void:
	# Keys are read by where they are, so WASD is the same block of keys on every layout.
	_turn(Vector2(_axis(KEY_LEFT, KEY_RIGHT), _axis(KEY_DOWN, KEY_UP)) * KEY_TURN * delta)
	_slide(Vector2(_axis(KEY_A, KEY_D), _axis(KEY_S, KEY_W)) * KEY_SLIDE * delta)
	view.update(delta, cloud, sensor.global_position)
	look_at_from_position(view.eye, view.target, Vector3.UP)


static func _axis(less: Key, more: Key) -> float:
	return float(Input.is_physical_key_pressed(more)) - float(Input.is_physical_key_pressed(less))


# Degrees the camera moves right and up around what it looks at.
func _turn(by: Vector2) -> void:
	if by != Vector2.ZERO:
		view.turn(by)


# How far the view moves right and up. In view distances, so that the scene shifts by the same
# amount on screen wherever the camera is.
func _slide(by: Vector2) -> void:
	if by != Vector2.ZERO:
		view.slide((global_basis.x * by.x + global_basis.y * by.y) * view.eye.distance_to(view.target))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_turning = event.pressed
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_sliding = event.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed:
					view.zoom = maxf(view.zoom / ZOOM_PER_NOTCH, 0.3)
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					view.zoom = minf(view.zoom * ZOOM_PER_NOTCH, 3.0)
	elif event is InputEventMouseMotion:
		var by := Vector2(-event.relative.x, event.relative.y)
		if _turning:
			_turn(by * TURN_PER_PX)
		elif _sliding:
			_slide(by * SLIDE_PER_PX)
