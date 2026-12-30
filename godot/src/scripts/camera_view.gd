# Where the phone's camera sits on the SR18 and how it sees, to find any point in its picture.
#
# The phone is mounted sideways and looks away from the SR18's cable: along +z here, with -x to the
# right of its picture. All in the axes and metres of the scene, the sensor being at the origin.
class_name CameraView
extends RefCounted

const SIZE := Vector2i(640, 480)  # of all pictures
# Unless the phone says otherwise: the factory calibration of a Pixel 6a's main camera, whose full picture is 4032 x 3024.
const FOCAL_PX := 3099.7 * 640 / 4032
const MIDDLE_PX := Vector2(2008.0, 1518.6) * 640 / 4032
const TILT_DEG := 16.0  # up, so that the demo's covers the SR18's -8 to +40 degrees
const PLACE := Vector3(0.0, 0.08, 0.06)  # of the lens. A guess, until there is a setup for it

# The camera's own axes: x right, y up, -z ahead.
var pose: Transform3D
var focal := FOCAL_PX
var middle := MIDDLE_PX


func _init(tilt_deg := TILT_DEG, place := PLACE) -> void:
	pose = Transform3D(Basis(Vector3.UP, PI) * Basis(Vector3.RIGHT, deg_to_rad(tilt_deg)), place)


# Takes a point to (u, v, 1) * its distance ahead of the camera, u and v being 0..1 across the
# picture and down. Flipped: camera and sensor hang upside down together, and the points were turned
# the right way up.
func to_picture(flipped := false) -> Transform3D:
	var f := Vector2(focal, focal) / Vector2(SIZE)
	var c := middle / Vector2(SIZE)
	var lens := Basis(Vector3(f.x, 0, 0), Vector3(0, -f.y, 0), Vector3(-c.x, -c.y, -1))
	var turned := Transform3D(Basis(Vector3.BACK, PI if flipped else 0.0), Vector3.ZERO)
	return Transform3D(lens, Vector3.ZERO) * (turned * pose).affine_inverse()


# The direction that a pixel looks in.
func ray(pixel: Vector2) -> Vector3:
	var at := (pixel - middle) / focal
	return (pose.basis * Vector3(at.x, -at.y, -1)).normalized()
