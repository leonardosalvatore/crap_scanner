// What colour something is in the chosen mode. cloud.gd sets the uniforms.
#include "palette.gdshaderinc"

uniform int mode = 0;
uniform float lo = 0.0;  // the ends of the mode's scale
uniform float hi = 1.0;
// How the signal changes every time the distance doubles, so that it can be taken out again.
uniform float refl_per_octave = 0.0;

const float CONTOUR_M = 0.5;

vec3 hsv(float h, float s, float v) {
	vec3 k = abs(fract(vec3(h) + vec3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
	return v * mix(vec3(1.0), clamp(k - 1.0, 0.0, 1.0), s);
}

// range is the distance at capture in metres, refl the signal (0..255), coverage in passes.
vec3 colour_of(float height, float range, float refl, float coverage, vec3 n) {
	if (mode == SURFACE) {
		float value = n.y < 0.0 ? 1.0 + 0.5 * n.y : 1.0;
		return hsv(fract(atan(-n.z, n.x) / TAU + 1.0), clamp((length(n.xz) - 0.15) * 1.5, 0.0, 1.0), value);
	}
	float x = height;
	if (mode == DISTANCE) {
		x = range;
	} else if (mode == REFLECTIVITY) {
		x = refl - refl_per_octave * log2(max(range, 0.05));
	} else if (mode == COVERAGE) {
		x = coverage;
	}
	vec3 c = ramp(mode, (x - lo) / max(hi - lo, 0.001));
	return pow(c, vec3(2.2));  // lighting works on linear colours
}

// Faint lines at every half metre from the scanner. width is how much range one pixel spans.
float contour(float range, float width) {
	if (mode != DISTANCE) {
		return 1.0;
	}
	float off = abs(fract(range / CONTOUR_M + 0.5) - 0.5) * CONTOUR_M;
	float line = 1.0 - smoothstep(width, 2.0 * width, off);
	return 1.0 - 0.5 * line * (1.0 - smoothstep(0.05, 0.15, width));
}
