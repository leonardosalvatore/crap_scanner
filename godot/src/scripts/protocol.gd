# Decoder for the frames the scanner sends over USB serial. The firmware side is
# sketches/nova20_cloud/stream.h; the two files have to agree on every offset here.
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

const POINT_SIZE := 8  # i16 x, i16 y, i16 z, u8 normal, u8 reflectivity

# Pose flag bits, matching the firmware's sendPose
const FLAG_RECORDING := 1
const FLAG_TRACKING := 2
const FLAG_STILL := 4
const FLAG_DEDUP := 8
const FLAG_RUNNING := 16

var skipped := 0  # bytes dropped hunting for a frame start
var bad_crc := 0

var _buf := PackedByteArray()
var _pos := 0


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
		if length > MAX_PAYLOAD:
			_pos += 1
			skipped += 1
			continue
		if left < HEADER + length + 1:
			return {}
		var crc := 0
		for i in range(_pos + 2, _pos + HEADER + length):
			crc ^= _buf[i]
		if crc != _buf[_pos + HEADER + length]:
			_pos += 1
			bad_crc += 1
			continue
		var type := _buf[_pos + 2]
		var body := _buf.slice(_pos + HEADER, _pos + HEADER + length)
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
				"data": b.slice(10),
			}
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
	return {"type": type}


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
