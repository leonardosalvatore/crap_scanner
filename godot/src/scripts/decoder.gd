# Decodes what comes from the SR18 on a thread. A whole turn is close to 2 MB, and working through
# that would make a frame late five times a second.
#
# Work goes by the NovaProtocol it is for. Changing to a new one, as every connection does, leaves
# behind whatever was still on its way for the one before.
class_name Decoder
extends RefCounted

# Frames of single points that are handed out at a time: adding them to the cloud is slow. The rest
# waits for the next picture, which still makes several times what the sensor can send.
const POINT_FRAMES := 8

var _thread: Thread = null
var _mutex := Mutex.new()  # for everything below
var _work := Semaphore.new()
var _todo: Array[Array] = []  # [protocol, bytes, prepare]
var _done: Array[Array] = []  # [protocol, packet, the frame as it came]
var _busy := false
var _quit := false


# prepare is called on the thread with each packet, to add to it what else takes long.
func feed(proto: NovaProtocol, bytes: PackedByteArray, prepare := Callable()) -> void:
	if bytes.is_empty():
		return
	if _thread == null:
		_quit = false
		_thread = Thread.new()
		_thread.start(_loop)
	_mutex.lock()
	_todo.append([proto, bytes, prepare])
	_mutex.unlock()
	_work.post()


# What has been decoded since, as [packet, frame] each. With all it waits for everything that was fed.
func take(proto: NovaProtocol, all := false) -> Array[Array]:
	var out: Array[Array] = []
	while all and _is_busy():
		OS.delay_msec(1)
	_mutex.lock()
	var points := 0
	var used := 0
	for d in _done:
		if d[0] == proto:
			points += int(d[1]["type"] == NovaProtocol.POINTS)
			if points > POINT_FRAMES and not all:
				break
			out.append([d[1], d[2]])
		used += 1
	_done = _done.slice(used)
	_mutex.unlock()
	return out


func stop() -> void:
	if _thread == null:
		return
	_mutex.lock()
	_quit = true
	_todo.clear()
	_done.clear()
	_mutex.unlock()
	_work.post()
	_thread.wait_to_finish()
	_thread = null


func _is_busy() -> bool:
	_mutex.lock()
	var busy := _busy or not _todo.is_empty()
	_mutex.unlock()
	return busy


func _loop() -> void:
	while true:
		_work.wait()
		_mutex.lock()
		var job: Array = [] if _todo.is_empty() else _todo.pop_front()
		_busy = not job.is_empty()
		var quit := _quit
		_mutex.unlock()
		if quit:
			return
		if job.is_empty():
			continue
		var proto: NovaProtocol = job[0]
		proto.feed(job[1])
		var got: Array[Array] = []
		while true:
			var pkt := proto.next()
			if pkt.is_empty():
				break
			if job[2].is_valid():
				job[2].call(pkt)
			got.append([proto, pkt, proto.raw])
		_mutex.lock()
		_done.append_array(got)
		_busy = false
		_mutex.unlock()
