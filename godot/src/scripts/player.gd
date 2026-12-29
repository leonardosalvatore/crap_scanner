# Reads a recording back at the speed it was made. See recording.gd for the format.
class_name Player
extends RefCounted

# A frame that takes longer than this slows playback down, rather than piling up work for the next.
const MAX_STEP_S := 0.1

var length := 0.0  # seconds
var position := 0.0

var _files := PackedStringArray()
var _file: FileAccess = null
var _next := {}  # the record coming up, with _file at its frames
var _start := 0  # of the oldest record still there, ms
var _head := PackedByteArray()  # what to begin with


# False if there is nothing to play.
func open(dir: String) -> bool:
	close()
	var info := Recording.info(dir)
	if info.is_empty():
		return false
	_start = info["start"]
	length = (info["end"] - _start) / 1000.0
	position = 0.0
	_files = Recording.files(dir)
	_head = PackedByteArray()
	_advance(true)
	return is_playing()


func is_playing() -> bool:
	return not _next.is_empty()


func close() -> void:
	_file = null
	_next = {}
	_files = PackedStringArray()


# The frames that are due after this many more seconds.
func take(delta: float) -> PackedByteArray:
	position = minf(position + minf(delta, MAX_STEP_S), length)
	var out := _head
	_head = PackedByteArray()
	while is_playing() and _next["t"] - _start <= roundi(position * 1000):
		out.append_array(_file.get_buffer(_next["size"]))
		_advance(false)
	return out


# Finds the next record, in the next file if need be. Only the first file's header is played: for the
# others, what it says has been played already.
func _advance(first: bool) -> void:
	_next = {} if _file == null else Recording.read_record(_file)
	while _next.is_empty() and not _files.is_empty():
		_file = FileAccess.open(_files[0], FileAccess.READ)
		_files.remove_at(0)
		if _file == null:
			continue
		var head := Recording.read_header(_file)
		if head.is_empty():
			continue
		_next = Recording.read_record(_file)
		if first and not _next.is_empty():
			_head = head["hello"] + head["pose"]
	if _next.is_empty():
		_file = null
