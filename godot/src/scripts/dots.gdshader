// One screen-space point per sample.
// INSTANCE_CUSTOM = capture distance, signal (0..255), coverage. COLOR = the normal, as 0..1.
shader_type spatial;
render_mode unshaded;

#include "colour.gdshaderinc"

varying flat vec3 tint;

void vertex() {
	POINT_SIZE = 3.0;
	tint = colour_of(MODEL_MATRIX[3].xyz, MODEL_MATRIX[1].y, INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, INSTANCE_CUSTOM.z,
		normalize(COLOR.rgb * 2.0 - 1.0));
}

void fragment() {
	ALBEDO = tint;
	ROUGHNESS = 0.9;
}
