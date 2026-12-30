// The voxels in between: the SR18's rows are several times further apart than the points in a row, so
// this puts cubes along the lines that join a point to the one below it. cloud.gd passes the turn on
// as it is and everything is worked out here, so it costs no time on the CPU and nothing in a recording.
//
// One instance is one line of the turn's net, and its mesh is a stack of STEPS cubes. Where no line
// was drawn there is nothing to join, so gaps between separate things stay open.
shader_type spatial;
render_mode diffuse_burley, skip_vertex_transform;

#include "colour.gdshaderinc"
#include "cube.gdshaderinc"

uniform sampler2D points : filter_nearest, repeat_disable;  // the MultiMesh buffer, 5 texels per point
uniform sampler2D ends : filter_nearest, repeat_disable;  // pairs of indices into it, a texel each
uniform float grow = 1.0;

const float STEPS = 12.0;  // as in cloud.gd
const float FILL = 0.9;  // a cube's part of a column, as in sr18/turn.h

varying flat vec3 tint;

int end_at(int i) {
	int width = textureSize(ends, 0).x;
	ivec4 b = ivec4(round(texelFetch(ends, ivec2(i % width, i / width), 0) * 255.0));
	return b.r + b.g * 256 + b.b * 65536;
}

vec4 point_at(int i, int part) {
	int per_row = textureSize(points, 0).x / 5;
	return texelFetch(points, ivec2(i % per_row * 5 + part, i / per_row), 0);
}

void vertex() {
	int a = end_at(INSTANCE_ID * 2);
	int b = end_at(INSTANCE_ID * 2 + 1);
	// Three rows of the transform, then the normal as 0..1, then range, signal and coverage
	vec4 ax = point_at(a, 0), ay = point_at(a, 1), az = point_at(a, 2);
	vec4 bx = point_at(b, 0), by = point_at(b, 1), bz = point_at(b, 2);
	vec3 pa = vec3(ax.w, ay.w, az.w);
	vec3 pb = vec3(bx.w, by.w, bz.w);
	float size_a = ay.y;
	float size_b = by.y;

	// Only the lines straight down. Those along a row and across are less, or more, than half a column.
	float turned = abs(atan(pa.x * pb.z - pa.z * pb.x, dot(pa.xz, pb.xz)));
	float column = size_a / max(length(pa.xz), 0.001);  // FILL of one
	bool down = turned < 0.55 * column;

	// As many cubes as fit between the two measured ones without reaching into them or each other. Two
	// cubes are clear of each other once they are a cube's width apart along one of their sides, so on
	// a slope they have to be further apart than that.
	vec3 along = pb - pa;
	float gap = max(length(along), 0.0001);
	vec2 away = normalize(pa.xz + pb.xz);
	float straight = max(abs(along.y), abs(dot(along.xz, away))) / gap;
	float cube = max(size_a, size_b) * grow;
	float space = gap * straight - cube;  // measured along that side, as is all that follows
	float count = clamp(round(space / cube), 0.0, STEPS);

	// Cubes wider than a column would reach into those of the next one, so leave out columns.
	float columns = round(TAU / column * FILL);
	float skip = max(ceil(grow * FILL - 0.01), 1.0);
	float number = floor((atan(pa.x, -pa.z) / TAU + 0.5) * columns);
	bool kept = mod(number, skip) < 0.5;

	float k = UV2.x;
	if (!down || !kept || k >= count) {
		POSITION = vec4(0.0, 0.0, -2.0, 1.0);  // all corners in one place, so nothing is drawn
	} else {
		float room = space / count;
		float t = (cube * 0.5 + (k + 0.5) * room) / (gap * straight);
		vec3 at = mix(pa, pb, t);
		float size = min(mix(size_a, size_b, t) * grow, room);
		// Facing the scanner, as the measured ones do
		vec2 out_ = at.xz / max(length(at.xz), 0.001);
		mat3 turn = mat3(vec3(-out_.y, 0.0, out_.x), vec3(0.0, 1.0, 0.0), vec3(-out_.x, 0.0, -out_.y));
		face_camera((CAMERA_POSITION_WORLD - at) * turn, VERTEX, NORMAL);
		VERTEX = (VIEW_MATRIX * vec4(at + turn * (VERTEX * size), 1.0)).xyz;
		NORMAL = normalize(mat3(VIEW_MATRIX) * (turn * NORMAL));
		POSITION = PROJECTION_MATRIX * vec4(VERTEX, 1.0);
		vec3 n = mix(point_at(a, 3).rgb, point_at(b, 3).rgb, t) * 2.0 - 1.0;
		vec3 seen = mix(point_at(a, 4).rgb, point_at(b, 4).rgb, t);
		tint = colour_of(at, size, seen.x, seen.y, seen.z, normalize(n + vec3(0.0, 0.0001, 0.0)));
	}
}

void fragment() {
	ALBEDO = tint;
	ROUGHNESS = 0.9;
}
