# Writes what the sensor sends to disk, never more than a set size: the oldest file goes when there is
# no room for more. See recording.gd for the format.
#
# Writing happens on a thread, so that a slow disk does not hold up the picture.
class_name Recorder
extends RefCounted

const RECORD_BYTES := 1 << 16  # frames are gathered up to about this much. A turn may be larger
const MAX_WAITING := 64 << 20  # bytes in memory for a disk that does not keep up

var error := ""  # why it stopped by itself, fit to show in the UI

var _dir := ""
var _sensor := ""
var _limit := 0  # bytes, for all files together
var _began := 0
var _thread: Thread = null
var _hello := PackedByteArray()
var _pose := PackedByteArray()
var _record := PackedByteArray()  # being gathered
var _head := PackedByteArray()  # the header for a file that would start with it
var _in_turn := false

var _mutex := Mutex.new()  # for everything below
var _work := Semaphore.new()
var _queue: Array[Dictionary] = []
var _waiting := 0
var _quit := false
var _failed := ""
var _sizes: Array[int] = []  # of the files on disk
var _starts: Array[int] = []  # and the time each starts at
var _end := 0


func is_recording() -> bool:
	return _thread != null


# Replaces what is in the folder. hello and pose are the last such frames, or empty. Returns "" on
# success, otherwise a message fit to show in the UI.
func start(dir: String, sensor: String, limit: int, hello: PackedByteArray, pose: PackedByteArray) -> String:
	stop()
	if DirAccess.make_dir_recursive_absolute(dir) != OK or not Recording.erase(dir):
		return "cannot write the recording"
	error = ""
	_dir = dir
	_sensor = sensor
	_limit = limit
	_hello = hello
	_pose = pose
	_record = PackedByteArray()
	_in_turn = false
	_queue.clear()
	_waiting = 0
	_quit = false
	_failed = ""
	_sizes.clear()
	_starts.clear()
	_end = 0
	_began = Time.get_ticks_msec()
	_thread = Thread.new()
	_thread.start(_write_loop)
	return ""


# Takes one frame as it came from the sensor.
func add(raw: PackedByteArray) -> void:
	if _thread == null:
		return
	var type := raw[2]
	match type:
		NovaProtocol.TEXT:
			return  # about the connection, not the scan
		NovaProtocol.TURN:
			var piece := raw.decode_u16(NovaProtocol.HEADER)
			if piece == 0:
				_in_turn = false  # should the one before have been cut short
				commit()
				_in_turn = true
			elif not _in_turn:
				return  # the rest of a turn that began before Rec
			_gather(raw)
			if piece + 1 == raw.decode_u16(NovaProtocol.HEADER + 2):
				_in_turn = false
				commit()
			return
	_gather(raw)
	if type == NovaProtocol.HELLO:
		_hello = raw
	elif type == NovaProtocol.POSE:
		_pose = raw
	if _record.size() >= RECORD_BYTES:
		commit()


# Hands what was gathered to the thread. Call it whenever there is nothing more to add for now.
func commit() -> void:
	if _thread == null or _in_turn or _record.is_empty():
		return
	_mutex.lock()
	var failed := _failed
	if failed == "" and _waiting > MAX_WAITING:
		failed = "the disk is too slow"
	if failed == "":
		_queue.append({"t": Time.get_ticks_msec() - _began, "head": _head, "data": _record})
		_waiting += _record.size()
	_mutex.unlock()
	_record = PackedByteArray()
	if failed != "":
		stop()
		error = failed
		return
	_work.post()


# Finishes the recording. A turn that is not complete is left out.
func stop() -> void:
	if _thread == null:
		return
	commit()
	if _thread == null:
		return  # commit found that it had failed
	_mutex.lock()
	_quit = true
	_mutex.unlock()
	_work.post()
	_thread.wait_to_finish()
	_thread = null
	error = _failed


# What is on disk by now, as {seconds, bytes}.
func progress() -> Dictionary:
	_mutex.lock()
	var bytes := 0
	for size in _sizes:
		bytes += size
	var ms := 0 if _starts.is_empty() else _end - _starts[0]
	_mutex.unlock()
	return {"seconds": ms / 1000.0, "bytes": bytes}


func _gather(raw: PackedByteArray) -> void:
	if _record.is_empty():
		_head = Recording.header(_sensor, _hello, _pose)
	_record.append_array(raw)


func _write_loop() -> void:
	var file: FileAccess = null
	var index := 0
	var t := 0
	var failed := ""
	while failed == "":
		_work.wait()
		_mutex.lock()
		var todo := _queue
		_queue = []
		var quit := _quit
		_mutex.unlock()
		for record in todo:
			var data: PackedByteArray = record["data"]
			var head: PackedByteArray = record["head"]
			var needs := Recording.ENDING + data.size()
			var fresh := file == null or file.get_position() + needs + Recording.ENDING > _limit / Recording.FILES
			if fresh:
				if file != null:
					_finish(file, t)
					file = null
				needs += head.size() + Recording.ENDING
			failed = _make_room(needs, index, fresh)
			if failed != "":
				break
			if fresh:
				file = FileAccess.open(Recording.file_name(_dir, index), FileAccess.WRITE)
				if file == null:
					failed = "cannot write the recording"
					break
				index += 1
				file.store_buffer(head)
			t = record["t"]
			file.store_32(t)
			file.store_32(data.size())
			var stored := file.store_buffer(data)
			file.flush()
			if not stored or file.get_error() != OK:
				failed = "cannot write the recording. Is the disk full?"
				break
			_mutex.lock()
			if fresh:
				_sizes.append(0)
				_starts.append(t)
			_sizes[-1] = file.get_position() + Recording.ENDING
			_end = t
			_waiting -= data.size()
			_mutex.unlock()
		if quit and failed == "":
			break
	if file != null:
		_finish(file, t)
	_mutex.lock()
	_failed = failed
	_mutex.unlock()


func _finish(file: FileAccess, t: int) -> void:
	file.store_32(t)
	file.store_32(Recording.END)
	file.close()


# Deletes the oldest files until this many more bytes fit, but not the one being written. next is the
# number that the next file gets. Returns what went wrong, if anything.
func _make_room(bytes: int, next: int, fresh: bool) -> String:
	var total := bytes
	for size in _sizes:
		total += size
	while total > _limit:
		if _sizes.size() <= (0 if fresh else 1):
			return "the limit is too small for this sensor"
		if DirAccess.remove_absolute(Recording.file_name(_dir, next - _sizes.size())) != OK:
			return "cannot delete the oldest part"
		_mutex.lock()
		total -= _sizes.pop_front()
		_starts.pop_front()
		_mutex.unlock()
	return ""
