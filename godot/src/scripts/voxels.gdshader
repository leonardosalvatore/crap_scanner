// A cube per sample.
// INSTANCE_CUSTOM = capture distance, signal (0..255), coverage. COLOR = the normal, as 0..1.
shader_type spatial;
render_mode diffuse_burley;

#include "colour.gdshaderinc"

varying flat vec3 tint;

void vertex() {
	tint = colour_of(MODEL_MATRIX[3].y, INSTANCE_CUSTOM.x, INSTANCE_CUSTOM.y, INSTANCE_CUSTOM.z,
		normalize(COLOR.rgb * 2.0 - 1.0));
}

void fragment() {
	ALBEDO = tint;
	ROUGHNESS = 0.9;
}
