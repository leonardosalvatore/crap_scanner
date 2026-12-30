// What colour something is in the chosen mode. cloud.gd sets the uniforms.
#include "palette.gdshaderinc"

uniform int mode = 0;
uniform float lo = 0.0;  // the ends of the mode's scale
uniform float hi = 1.0;
// How the signal changes every time the distance doubles, so that it can be taken out again.
uniform float refl_per_octave = 0.0;

// What the phone's camera sees, for the mode CAMERA. See CameraView.
uniform sampler2D picture : source_color, filter_linear_mipmap, repeat_disable;
uniform mat4 to_picture;
uniform float picture_focal_px = 0.0;  // 0 without a picture

const float CONTOUR_M = 0.5;
// Greys, for linear light
const float FLOOR_GREY = 0.25;
const float CEILING_GREY = 0.12;
const float UNSEEN_GREY = 0.05;  // where the camera does not look
const float PLAIN_GREY = 0.35;  // dots, voxels and the net without colours

vec3 hsv(float h, float s, float v) {
	vec3 k = abs(fract(vec3(h) + vec3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
	return v * mix(vec3(1.0), clamp(k - 1.0, 0.0, 1.0), s);
}

// The average over the part of the picture that something this wide covers, metres.
vec3 camera_colour(vec3 at, float width) {
	vec3 p = (to_picture * vec4(at, 1.0)).xyz;
	vec2 uv = p.xy / max(p.z, 0.001);
	if (picture_focal_px <= 0.0 || p.z < 0.05 || uv != clamp(uv, 0.0, 1.0)) {
		return vec3(UNSEEN_GREY);
	}
	return textureLod(picture, uv, log2(max(width / p.z * picture_focal_px, 1.0))).rgb;
}

// at is where it is and width how much of it is drawn in this colour, both in metres.
// range is the distance at capture in metres, refl the signal (0..255), coverage in passes.
vec3 colour_of(vec3 at, float width, float range, float refl, float coverage, vec3 n) {
	if (mode == SURFACE) {
		// The more upright, the more colour. What lies flat has none and is grey.
		float upright = clamp((length(n.xz) - 0.15) * 1.5, 0.0, 1.0);
		float wall = n.y < 0.0 ? 1.0 + 0.5 * n.y : 1.0;
		float value = mix(n.y < 0.0 ? CEILING_GREY : FLOOR_GREY, wall, upright);
		return hsv(fract(atan(-n.z, n.x) / TAU + 1.0), upright, value);
	}
	if (mode == NONE) {
		return vec3(PLAIN_GREY);
	}
	if (mode == CAMERA) {
		return camera_colour(at, width);
	}
	float x = at.y;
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
