// Colours are worked out per pixel, so switching colour mode costs nothing.
// UV = capture distance, signal (0..1). UV2 = size, coverage. See SurfaceGrid.build.
shader_type spatial;
render_mode cull_disabled;

#include "colour.gdshaderinc"

uniform float brightness = 1.0;  // turned down under the net so that the lines stand out

varying vec3 world_n;
varying vec3 at;

void vertex() {
	world_n = NORMAL;  // the meshes are never moved, so model space is world space
	at = VERTEX;
}

void fragment() {
	ALBEDO = colour_of(at, length(fwidth(at)), UV.x, UV.y * 255.0, UV2.y, normalize(world_n))
		* contour(UV.x, fwidth(UV.x)) * brightness;
	ROUGHNESS = 0.9;
	if (mode == NONE) {
		// Black like the background: only the net shows, and what is behind the surface stays hidden.
		ALBEDO = vec3(0.0);
		SPECULAR = 0.0;
	}
}
