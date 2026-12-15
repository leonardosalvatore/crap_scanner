// The three colour modes of cloud.gd, worked out per pixel so that switching costs nothing.
// UV.x is the average capture distance in metres, UV.y the average reflectivity.
shader_type spatial;
render_mode cull_disabled;

uniform int mode = 0;
uniform float range_m = 2.0;
uniform float refl_lo = 0.0;
uniform float refl_hi = 1.0;

varying vec3 world_n;

vec3 hsv(float h, float s, float v) {
	vec3 k = abs(fract(vec3(h) + vec3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
	return v * mix(vec3(1.0), clamp(k - 1.0, 0.0, 1.0), s);
}

void vertex() {
	world_n = NORMAL;  // the meshes are never moved, so model space is world space
}

void fragment() {
	if (mode == 1) {
		vec3 n = normalize(world_n);
		float value = n.y < 0.0 ? 1.0 + 0.5 * n.y : 1.0;
		ALBEDO = hsv(fract(atan(-n.z, n.x) / TAU + 1.0), clamp((length(n.xz) - 0.15) * 1.5, 0.0, 1.0), value);
	} else if (mode == 2) {
		ALBEDO = vec3(0.2 + 0.8 * clamp((UV.y - refl_lo) / (refl_hi - refl_lo), 0.0, 1.0));
	} else {
		ALBEDO = hsv(clamp(UV.x / range_m, 0.0, 1.0) * 0.75, 0.9, 1.0);
	}
	ROUGHNESS = 0.9;
}
