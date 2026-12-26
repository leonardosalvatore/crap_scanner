# The floating sensor window: rides on the scanner and looks along its beam, like the device's own
# sensor view.
# The wheel zooms.
extends Camera3D

const FOV := 70.0  # side to side: FOLLOW_HFOV_DEG in the firmware
const SMOOTH_S := 0.06  # poses arrive at 30 Hz, the screen is faster
const ZOOM_PER_NOTCH := 1.12

var sensor: Node3D
var zoom := 1.0:
	set(value):
		zoom = clampf(value, 0.5, 8.0)
		fov = rad_to_deg(2.0 * atan(tan(deg_to_rad(FOV) / 2.0) / zoom))


func _ready() -> void:
	keep_aspect = Camera3D.KEEP_WIDTH
	zoom = 1.0


func _process(delta: float) -> void:
	var to := sensor.global_transform.orthonormalized()
	global_transform = global_transform.interpolate_with(to, 1.0 - exp(-delta / SMOOTH_S))


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			zoom *= ZOOM_PER_NOTCH
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			zoom /= ZOOM_PER_NOTCH
