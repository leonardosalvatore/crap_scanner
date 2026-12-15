// The strip of colours in the panel.
shader_type canvas_item;

#include "palette.gdshaderinc"

uniform int mode = 0;

void fragment() {
	COLOR = vec4(ramp(mode, UV.x), 1.0);
}
