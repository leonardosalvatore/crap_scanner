// The outlines of the surface's triangles, in a lighter tint of the colour underneath.
shader_type spatial;
render_mode unshaded, cull_disabled, skip_vertex_transform, shadows_disabled;

#include "colour.gdshaderinc"

varying vec3 world_n;
varying float height;

void vertex() {
	world_n = NORMAL;
	height = VERTEX.y;
	// Slightly towards the camera, or the lines would flicker against the surface they lie on.
	VERTEX = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz * 0.997;
}

void fragment() {
	ALBEDO = mix(colour_of(height, UV.x, UV.y * 255.0, UV2.y, normalize(world_n)), vec3(1.0), 0.45);
	// Cells only a few pixels wide would merge into a solid patch, so the lines fade out instead.
	// UV2.x is the cell's size in metres. abs, because Godot's projection is upside down here.
	float cell_px = UV2.x * abs(PROJECTION_MATRIX[1][1]) * 0.5 * VIEWPORT_SIZE.y / max(-VERTEX.z, 0.01);
	ALPHA = smoothstep(3.0, 10.0, cell_px);
}
