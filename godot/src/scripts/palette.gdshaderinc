// The colour scales, as they should look on screen (sRGB). Shared by everything in the scene and the
// legend in the panel. The numbers are the enum Colour in cloud.gd.
const int HEIGHT = 0;
const int DISTANCE = 1;
const int SURFACE = 2;
const int REFLECTIVITY = 3;
const int COVERAGE = 4;
const int NONE = 5;
const int CAMERA = 6;

const float DISTANCE_STEPS = 16.0;
const float DISTANCE_WIDENING = 1.5;  // 1 makes all steps equally wide, more keeps the near ones finer

// Google's Turbo: a rainbow without the uneven jumps. Polynomial fit by Ruofei Du.
vec3 turbo(float x) {
	vec4 v4 = vec4(1.0, x, x * x, x * x * x);
	vec2 v2 = v4.zw * v4.z;
	return clamp(vec3(
		dot(v4, vec4(0.13572138, 4.61539260, -42.66032258, 132.13108234)) + dot(v2, vec2(-152.94239396, 59.28637943)),
		dot(v4, vec4(0.09140261, 2.19418839, 4.84296658, -14.18503333)) + dot(v2, vec2(4.27729857, 2.82956604)),
		dot(v4, vec4(0.10667330, 12.64194608, -60.58204836, 110.36276771)) + dot(v2, vec2(-89.90310912, 27.34824973))
	), 0.0, 1.0);
}

// Matplotlib's Inferno. Polynomial fit by Matt Zucker.
vec3 inferno(float t) {
	vec3 c0 = vec3(0.00021894, 0.00165100, -0.01948090);
	vec3 c1 = vec3(0.10651342, 0.56395644, 3.93271239);
	vec3 c2 = vec3(11.60249308, -3.97285397, -15.94239411);
	vec3 c3 = vec3(-41.70399613, 17.43639888, 44.35414520);
	vec3 c4 = vec3(77.16293570, -33.40235894, -81.80730926);
	vec3 c5 = vec3(-71.31942824, 32.62606426, 73.20951986);
	vec3 c6 = vec3(25.13112622, -12.24266895, -23.07032500);
	return clamp(c0 + t * (c1 + t * (c2 + t * (c3 + t * (c4 + t * (c5 + t * c6))))), 0.0, 1.0);
}

// Colour at t = 0..1 along a mode's scale. The darkest ends are left out: the background is black.
vec3 ramp(int which, float t) {
	t = clamp(t, 0.0, 1.0);
	if (which == HEIGHT) {
		return turbo(mix(0.08, 0.95, t));
	}
	if (which == DISTANCE) {
		// Flat bands from red, nearest, to blue. Each is wider than the one before.
		float band = min(floor(pow(t, 1.0 / DISTANCE_WIDENING) * DISTANCE_STEPS), DISTANCE_STEPS - 1.0);
		return turbo(mix(0.95, 0.08, band / (DISTANCE_STEPS - 1.0)));
	}
	if (which == REFLECTIVITY) {
		return inferno(mix(0.22, 1.0, t));
	}
	return t < 0.5 ? mix(vec3(0.90, 0.15, 0.15), vec3(0.98, 0.80, 0.15), t * 2.0)
		: mix(vec3(0.98, 0.80, 0.15), vec3(0.15, 0.80, 0.35), t * 2.0 - 1.0);
}
