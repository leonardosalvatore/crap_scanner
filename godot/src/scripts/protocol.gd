# Decoder for the frames the scanner sends over USB serial. The firmware side is
# sketches/nova20_cloud/stream.h, and sr18/bridge.cpp for the SR18; the files have to agree on every
# offset here.
#
# Frame: A5 5A | type u8 | len u16 | payload[len] | crc u8, little endian throughout, crc being
# the XOR of everything from the type byte to the last payload byte. Feeding starts wherever the
# port happened to be when we connected, so the decoder hunts for the magic pair and checks the
# crc before trusting a frame.
class_name NovaProtocol
extends RefCounted

const MAGIC0 := 0xA5
const MAGIC1 := 0x5A
const HEADER := 5  # magic, magic, type, len lo, len hi
const MAX_PAYLOAD := 4096

const HELLO := 0x01
const POINTS := 0x02
const POSE := 0x03
const CLEAR := 0x04
# Only from the SR18
const FAR_POINTS := 0x05  # as POINTS, in steps of more than a millimetre to reach further
const STATE := 0x06
const TEXT := 0x07
const TURN := 0x08  # a piece of a whole turn. Comes through a pipe, so its crc is not worked out

const POINT_SIZE := 8  # i16 x, i16 y, i16 z, u8 normal, u8 reflectivity

# Pose flag bits, matching the firmware's sendPose
const FLAG_RECORDING := 1
const FLAG_TRACKING := 2
const FLAG_STILL := 4
const FLAG_DEDUP := 8
const FLAG_RUNNING := 16

var skipped := 0  # bytes dropped hunting for a frame start
var bad_crc := 0
var raw := PackedByteArray()  # the last frame that next() returned, as it arrived
var pipe := false  # fed by a helper on this computer rather than over a cable

var _buf := PackedByteArray()
var _pos := 0
var _turn := PackedByteArray()  # the pieces so far
var _pieces := 0


func feed(chunk: PackedByteArray) -> void:
	if _pos == _buf.size():
		_buf = chunk
		_pos = 0
		return
	if _pos > 0:
		_buf = _buf.slice(_pos)
		_pos = 0
	_buf.append_array(chunk)


# The next complete frame as a Dictionary, or an empty one when the buffer runs dry.
func next() -> Dictionary:
	while true:
		var left := _buf.size() - _pos
		if left < HEADER + 1:
			return {}
		if _buf[_pos] != MAGIC0 or _buf[_pos + 1] != MAGIC1:
			_pos += 1
			skipped += 1
			continue
		var length := _buf.decode_u16(_pos + 3)
		var whole_turn := pipe and _buf[_pos + 2] == TURN
		if length > MAX_PAYLOAD and not whole_turn:
			_pos += 1
			skipped += 1
			continue
		if left < HEADER + length + 1:
			return {}
		var crc := 0
		if not whole_turn:
			for i in range(_pos + 2, _pos + HEADER + length):
				crc ^= _buf[i]
		if crc != _buf[_pos + HEADER + length]:
			_pos += 1
			bad_crc += 1
			continue
		var type := _buf[_pos + 2]
		var body := _buf.slice(_pos + HEADER, _pos + HEADER + length)
		raw = _buf.slice(_pos, _pos + HEADER + length + 1)
		_pos += HEADER + length + 1
		return _decode(type, body)
	return {}


func _decode(type: int, b: PackedByteArray) -> Dictionary:
	match type:
		HELLO:
			# Protocol 1 had one voxel size at every distance, which is the same as a single level.
			var graded := b[0] >= 2 and b.size() >= 13
			return {
				"type": HELLO,
				"proto": b[0],
				"channels": b[1],
				"voxel_mm": b.decode_u16(2),
				"capacity": b.decode_u32(4),
				"retain_sec": b.decode_u16(8),
				"voxel_near_mm": b.decode_u16(10) if graded else 0,
				"voxel_levels": b[12] if graded else 1,
			}
		POINTS:
			return {
				"type": POINTS,
				"t_ms": b.decode_u32(0),
				"first": b.decode_u32(4),
				"count": b.decode_u16(8),
				"unit_mm": 1,
				"data": b.slice(10),
			}
		FAR_POINTS:
			return {
				"type": POINTS,
				"t_ms": b.decode_u32(0),
				"first": b.decode_u32(4),
				"count": b.decode_u16(8),
				"unit_mm": b[10],
				"data": b.slice(11),
			}
		STATE:
			return {
				"type": STATE,
				"t_ms": b.decode_u32(0),
				"rpm": b.decode_u16(4),
				"lost": b.decode_u16(6) / 100.0,  # percent of the packets
				"dirty": b[8],  # percent of the points seen through a dirty window
				"own_angles": b[9] != 0,
				"hits": b.decode_u32(10),  # points in the last turn
				"level": b[14],  # of the fault: 1 warning, 2 shut down, 3 standby
				"fault": b.decode_u16(15),  # 0 for none
				"fault_name": b.slice(17).get_string_from_utf8(),
			}
		TEXT:
			return {"type": TEXT, "error": b[0] != 0, "text": b.slice(1).get_string_from_utf8()}
		POSE:
			return {
				"type": POSE,
				"t_ms": b.decode_u32(0),
				"pos": Vector3(b.decode_s16(4), b.decode_s16(6), b.decode_s16(8)),
				"forward": _unit(b, 10),
				"up": _unit(b, 16),
				"scan_hz": b.decode_u16(22) / 10.0,
				"flags": b[24],
			}
		CLEAR:
			return {"type": CLEAR, "t_ms": b.decode_u32(0)}
		TURN:
			if not pipe:
				return {"type": type}
			if b.decode_u16(0) == 0:
				_turn.clear()
				_pieces = 0
			_turn.append_array(b.slice(4))
			_pieces += 1
			if _pieces == b.decode_u16(2):
				return turn_of(_turn)
			return {"type": 0}  # to be continued
	return {"type": type}


# A whole turn of the SR18 in the arrays that Godot draws from, as send_turn in sr18/bridge.cpp lays
# them out. Everything is copied as it is, so that ten thousand points take no longer than one.
static func turn_of(b: PackedByteArray) -> Dictionary:
	var n := b.decode_u32(0)
	var corners := b.decode_u32(4)
	var ends := b.decode_u32(8)
	var whole := 20 + n * 125 + (corners + ends) * 4
	if b.size() != whole and b.size() != whole + 4:
		return {"type": 0}
	var at := [20]
	var next := func(bytes: int) -> PackedByteArray:
		at[0] += bytes
		return b.slice(at[0] - bytes, at[0])
	return {
		"type": TURN,
		"count": n,
		"nearest": b.decode_float(12),
		"furthest": b.decode_float(16),
		"pos": next.call(n * 12).to_vector3_array(),
		"nrm": next.call(n * 12).to_vector3_array(),
		"range": next.call(n * 4).to_float32_array(),
		"uv": next.call(n * 8).to_vector2_array(),
		"uv2": next.call(n * 8).to_vector2_array(),
		"instances": next.call(n * 80).to_float32_array(),
		"triangles": next.call(corners * 4).to_int32_array(),
		"lines": next.call(ends * 4).to_int32_array(),
		"refl": next.call(n),
		# How many of the lines go straight down, which come first. Older recordings do not say.
		"down": mini(b.decode_u32(whole), ends / 2) if b.size() > whole else ends / 2,
	}


static func _unit(b: PackedByteArray, at: int) -> Vector3:
	const S := 1.0 / 32767.0
	return Vector3(b.decode_s16(at), b.decode_s16(at + 2), b.decode_s16(at + 4)) * S


# Voxel size for a point at this range: smallest up to near, doubling with every doubling of the
# range after that. Mirror of voxelSize in the firmware; any unit, as long as it is the same one.
static func voxel_at(distance: float, smallest: float, near: float, levels: int) -> float:
	var l := 0
	while l < levels - 1 and distance > near * (1 << l):
		l += 1
	return smallest * (1 << l)


# The scanner's world is millimetres with Z up and +Y along the heading it was calibrated to.
# Godot is metres with Y up and -Z forward, so right-handed maps to right-handed as (x, z, -y).
static func to_godot(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y) * 0.001


static func dir_to_godot(v: Vector3) -> Vector3:
	return Vector3(v.x, v.z, -v.y)


# Mirror of decNormal in the firmware: a unit vector packed into one byte as an octahedral
# mapping with 4 bits per coordinate, so roughly 10 degrees of resolution.
static func decode_normal(c: int) -> Vector3:
	var u := float(c & 15) / 7.5 - 1.0
	var v := float(c >> 4) / 7.5 - 1.0
	var n := Vector3(u, v, 1.0 - absf(u) - absf(v))
	if n.z < 0.0:
		var ou := n.x
		n.x = (1.0 - absf(n.y)) * (1.0 if ou >= 0.0 else -1.0)
		n.y = (1.0 - absf(ou)) * (1.0 if n.y >= 0.0 else -1.0)
	return n.normalized()
