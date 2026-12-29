# How a recording lies on disk. recorder.gd writes it and player.gd reads it.
#
# A recording is a folder of files numbered in the order they were written, so that the oldest part
# can be dropped by deleting a file. Each file can be played without the ones before it:
#
#   magic | sensor id | HELLO frame | POSE frame    the last three each with their size first, u16
#   records: t_ms u32 | size u32 | whole frames     t_ms counts from when Rec was pressed
#   end:     t_ms u32 | END u32                     missing if the viewer was cut off
#
# Little endian throughout. The frames are as the sensor sent them, see protocol.gd. A turn of the SR18
# is always in one record. Only Godot's own file functions are used, so this works on any platform.
class_name Recording
extends RefCounted

const ROOT := "user://recordings"
const SLOTS := 5
const FILES := 8  # that a full recording is split into, or more if records do not fill them
const LIMITS_MB: Array[int] = [20, 100, 300]
const MAGIC := "SCANREC1"
const END := 0xFFFFFFFF
const ENDING := 8  # bytes of a record's header, and of the end


# The files of a recording, oldest first.
static func files(dir: String) -> PackedStringArray:
	var out := PackedStringArray()
	if DirAccess.dir_exists_absolute(dir):
		for name in DirAccess.get_files_at(dir):
			if name.get_extension() == "rec":
				out.append(dir.path_join(name))
	out.sort()
	return out


static func file_name(dir: String, index: int) -> String:
	return dir.path_join("%08d.rec" % index)


# False if a file could not be deleted.
static func erase(dir: String) -> bool:
	for path in files(dir):
		if DirAccess.remove_absolute(path) != OK:
			return false
	return true


static func header(sensor: String, hello: PackedByteArray, pose: PackedByteArray) -> PackedByteArray:
	var out := MAGIC.to_ascii_buffer()
	for part: PackedByteArray in [sensor.to_ascii_buffer(), hello, pose]:
		var size := PackedByteArray([0, 0])
		size.encode_u16(0, part.size())
		out.append_array(size)
		out.append_array(part)
	return out


# Leaves the file at its first record. Empty if it is not one of ours.
static func read_header(file: FileAccess) -> Dictionary:
	if file.get_buffer(MAGIC.length()) != MAGIC.to_ascii_buffer():
		return {}
	var parts: Array[PackedByteArray] = []
	for i in 3:
		if file.get_length() - file.get_position() < 2:
			return {}
		var size := file.get_16()
		if file.get_length() - file.get_position() < size:
			return {}
		parts.append(file.get_buffer(size))
	return {"sensor": parts[0].get_string_from_ascii(), "hello": parts[1], "pose": parts[2]}


# The next record as {t, size}, with the file at its frames. Empty at the end, or where it was cut off.
static func read_record(file: FileAccess) -> Dictionary:
	if file.get_length() - file.get_position() < ENDING:
		return {}
	var t := file.get_32()
	var size := file.get_32()
	if size == END or size > file.get_length() - file.get_position():
		return {}
	return {"t": t, "size": size}


# What a recording holds, as {sensor, start, end, bytes}. Empty if there is nothing to play.
static func info(dir: String) -> Dictionary:
	var out := {}
	for path in files(dir):
		var file := FileAccess.open(path, FileAccess.READ)
		if file == null:
			continue
		var head := read_header(file)
		var first := {} if head.is_empty() else read_record(file)
		if first.is_empty():
			continue
		if out.is_empty():
			out = {"sensor": head["sensor"], "start": first["t"], "end": first["t"], "bytes": 0}
		out["end"] = maxi(out["end"], _end_of(file, first))
		out["bytes"] += file.get_length()
	return out


# The time a file runs to. The file is just past the header of its first record.
static func _end_of(file: FileAccess, record: Dictionary) -> int:
	var at := file.get_position()
	file.seek(file.get_length() - ENDING)
	var t := file.get_32()
	if file.get_32() == END:
		return t
	file.seek(at)
	while not record.is_empty():
		t = record["t"]
		file.seek(file.get_position() + record["size"])
		record = read_record(file)
	return t
