// Eye-dome lighting: darkens every pixel by how much closer its neighbours are. That outlines whatever
// stands in front of something else. Used for voxels and the surface, see _update_look in main.gd.
//
// Drawn as one rectangle over the picture that multiplies what is there. It comes before everything
// see-through (render_priority in main.tscn), so rays, net and range circles stay as bright as they were.
shader_type spatial;
render_mode unshaded, blend_mul, depth_test_disabled, depth_draw_never, cull_disabled, shadows_disabled, fog_disabled;

uniform sampler2D depth_texture : hint_depth_texture, filter_nearest, repeat_disable;
uniform float strength = 1.0;

const float RADIUS_PX = 1.5;  // in a view 900 pixels high
const float GAIN = 60.0;
const float DARKEST = 0.1;  // so that what is behind an edge keeps some of its colour

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

// Metres from the camera, as a power of two: the same step counts alike near and far.
float log_depth(float raw, mat4 inv_projection) {
	vec4 v = inv_projection * vec4(0.0, 0.0, raw, 1.0);
	return log2(max(-v.z / v.w, 0.001));
}

void fragment() {
	float raw = textureLod(depth_texture, SCREEN_UV, 0.0).r;
	if (raw <= 0.0) {
		discard;  // the background, infinitely far away
	}
	float here = log_depth(raw, INV_PROJECTION_MATRIX);
	vec2 px = max(RADIUS_PX * VIEWPORT_SIZE.y / 900.0, 1.0) / VIEWPORT_SIZE;
	float closer = 0.0;
	for (int i = 0; i < 8; i++) {
		float a = float(i) * TAU / 8.0;
		float there = textureLod(depth_texture, SCREEN_UV + vec2(cos(a), sin(a)) * px, 0.0).r;
		if (there > 0.0) {
			closer += max(here - log_depth(there, INV_PROJECTION_MATRIX), 0.0);
		}
	}
	ALBEDO = vec3(max(exp(-closer / 8.0 * GAIN * strength), DARKEST));
}
