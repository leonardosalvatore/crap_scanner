// A cube never shows more than three of its sides, so its mesh has only those towards +x, +y and +z,
// see cube() in cloud.gd. This turns each to the opposite side if that is the one the camera sees.
// eye is where the camera is from the middle of the cube, along the cube's own axes.
void face_camera(vec3 eye, inout vec3 vertex, inout vec3 normal) {
	if (dot(eye, normal) < 0.0) {
		vec3 axis = normal.yzx;  // half a turn about this one, so that the front stays the front
		vertex = 2.0 * dot(vertex, axis) * axis - vertex;
		normal = -normal;
	}
}
