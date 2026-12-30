// A cube per sample.
// INSTANCE_CUSTOM = capture distance, signal (0..255), coverage. COLOR = the normal, as 0..1.
shader_type spatial;
render_mode diffuse_burley;

#include "colour.gdshaderinc"
#include "cube.gdshaderinc"

uniform float grow = 1.0;  // the slider in the panel: how many times its own size a cube is drawn

varying flat vec3 tint;

void vertex() {
	face_camera((CAMERA_POSITION_WORLD - MODEL_MATRIX[3].xyz) * mat3(MODEL_MATRIX), VERTEX, NORMAL);
	VERTEX *= grow;
	tint = colour_of(MODEL_MATRIX[3].xyz, MODEL_MATRIX[1].y * grow, INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, INSTANCE_CUSTOM.z,
		normalize(COLOR.rgb * 2.0 - 1.0));
}

void fragment() {
	ALBEDO = tint;
	ROUGHNESS = 0.9;
}
