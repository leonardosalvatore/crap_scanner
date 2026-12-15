# Orbit camera: left-drag turns, right or middle drag slides, wheel zooms.
#
# Drags that start over the control panel are ignored, so using the UI never swings the view.
extends Camera3D

const MIN_DIST := 0.2
const MAX_DIST := 200.0
const TURN_PER_PX := 0.4
const ZOOM_PER_NOTCH := 1.12

@export var ui_root: Control

var target := Vector3.ZERO
var yaw := 30.0
var pitch := -25.0
var distance := 6.0

var _turning := false
var _sliding := false


func _ready() -> void:
	_place()


func reset() -> void:
	target = Vector3.ZERO
	yaw = 30.0
	pitch = -25.0
	distance = 6.0
	_place()


func _over_ui(at: Vector2) -> bool:
	return ui_root != null and ui_root.get_global_rect().has_point(at)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and _over_ui(mb.position):
			return
		match mb.button_index:
			MOUSE_BUTTON_LEFT:
				_turning = mb.pressed
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_sliding = mb.pressed
			MOUSE_BUTTON_WHEEL_UP:
				if mb.pressed:
					distance = maxf(distance / ZOOM_PER_NOTCH, MIN_DIST)
					_place()
			MOUSE_BUTTON_WHEEL_DOWN:
				if mb.pressed:
					distance = minf(distance * ZOOM_PER_NOTCH, MAX_DIST)
					_place()
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _turning:
			yaw -= mm.relative.x * TURN_PER_PX
			pitch = clampf(pitch - mm.relative.y * TURN_PER_PX, -89.0, 89.0)
			_place()
		elif _sliding:
			# A pixel should shift the scene by the same amount wherever the camera is, so the
			# pan speed follows the distance.
			var k := distance * 0.0015
			target -= global_transform.basis.x * mm.relative.x * k
			target += global_transform.basis.y * mm.relative.y * k
			_place()


func _place() -> void:
	var y := deg_to_rad(yaw)
	var p := deg_to_rad(pitch)
	var offset := Vector3(
		cos(p) * sin(y),
		sin(-p),
		cos(p) * cos(y),
	) * distance
	global_position = target + offset
	look_at(target, Vector3.UP)
