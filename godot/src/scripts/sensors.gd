# The sensors the viewer knows, and what differs between them.
class_name Sensors
extends RefCounted

enum { NOVA20, SR18 }
const DEMO := 2  # comes after these in the list: an SR18 that is simulated, so no sensor of its own

const ALL: Array[Dictionary] = [
	{
		"id": "nova20",
		"name": "NOVA 20",
		"title": "NOVA 20 scanner",
		"reach": 8.0,  # metres; how long a beam is drawn that meets nothing known
		"render": 2,  # Cloud.Render.SURFACE
		"view_yaw": 0.0,  # degrees from the sensor's -z to where the sensor view looks
		"view_fov": 70.0,  # and how wide: FOLLOW_HFOV_DEG in the firmware
	},
	{
		"id": "sr18",
		"name": "SR18",
		"title": "SR18 LiDAR",
		"reach": 50.0,
		"render": 0,  # Cloud.Render.DOTS
		"view_yaw": 180.0,  # away from its cable, as the phone's camera does. That is its -Y
		"view_fov": 90.0,
	},
]
const NOVA20_FAN_DEG := 40.0  # first to last beam: onLidarFrame in the firmware
const NOVA20_BEAMS := 20
# Where the SR18's channels look, degrees up and to the right. The standard angles from its SDK, for
# the simulation only: the real one is asked for its own.
const SR18_UP: Array[float] = [40.08, 37.18, 34.43, 31.74, 29.07, 26.41, 23.75, 21.10, 18.46, 15.82,
	13.19, 10.56, 7.92, 5.28, 2.64, -0.01, -4.01, -7.99]
const SR18_RIGHT: Array[float] = [0.337, 0.339, 0.341, 0.344, 0.348, 0.354, 0.360, 0.367, 0.374, 0.384,
	0.393, 0.404, 0.415, 0.428, 0.441, 0.456, 7.272, 7.342]


# Where each beam points within the sensor's fan, degrees from the middle. None for the SR18: its
# beams go round five times a second, so there is no place to draw them at.
static func beams(sensor: int) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	if sensor == NOVA20:
		for i in NOVA20_BEAMS:
			out.append((float(i) / (NOVA20_BEAMS - 1) - 0.5) * NOVA20_FAN_DEG)
	return out


static func find(id: String) -> int:
	for i in ALL.size():
		if ALL[i]["id"] == id:
			return i
	return NOVA20
