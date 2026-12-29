# Serial port access for the viewer.
#
# Godot has no serial API, and its FileAccess refuses to open a character device outright, so the
# port is reached with the shell instead: two `cat` processes started by OS.execute_with_pipe, one
# pumping the port into a pipe we read and one pumping a pipe we write back out to the port. That
# keeps the viewer dependency-free, needing nothing but stty and cat.
#
# Reading and writing need a process each. They cannot share one, because a shell hands a
# background job /dev/null for its stdin, so a backgrounded writer would silently swallow
# everything sent to it. `exec` keeps each pid pointing at the cat itself, which is what killing
# has to reach for the port to be released.
#
# Reads happen on a thread because the pipe blocks until bytes arrive.
class_name SerialPort
extends RefCounted

# Raw mode with the modem-control lines left alone: -hupcl and clocal stop the ESP32 from being
# reset when a reader or writer opens and closes the port.
const STTY_ARGS := ["raw", "-echo", "-echoe", "-echok", "-hupcl", "clocal", "115200"]
const READER := 'stty -F "$0" raw -echo -hupcl clocal 115200 2>/dev/null; exec cat "$0"'
const WRITER := 'exec cat > "$0"'
const DRAIN_MS := 200  # longest close() waits for the last command to reach the port

var path := ""
var last_path := ""  # what was open last, for reopen()

var _pid := -1
var _pipe: FileAccess = null
var _tx_pid := -1
var _tx: FileAccess = null
var _thread: Thread = null
var _mutex := Mutex.new()
var _inbox := PackedByteArray()
var _stop := false


# Ports currently plugged in, as {path, label}. /dev/serial/by-id carries the device's own name,
# which is how you tell the scanner apart from any other USB serial gadget.
static func list() -> Array[Dictionary]:
	var ports: Array[Dictionary] = []
	var seen := {}
	const BY_ID := "/dev/serial/by-id"
	if DirAccess.dir_exists_absolute(BY_ID):
		for name in DirAccess.get_files_at(BY_ID):
			var link := BY_ID + "/" + name
			var target := _resolve(link)
			seen[target] = true
			ports.append({"path": link, "label": name})
	for name in DirAccess.get_files_at("/dev"):
		if not (name.begins_with("ttyACM") or name.begins_with("ttyUSB")):
			continue
		var dev := "/dev/" + name
		if not seen.has(dev):
			ports.append({"path": dev, "label": name})
	ports.sort_custom(func(a, b): return a["label"] < b["label"])
	return ports


static func _resolve(link: String) -> String:
	var out := []
	if OS.execute("readlink", ["-f", link], out, false) != 0 or out.is_empty():
		return link
	return String(out[0]).strip_edges()


func is_open() -> bool:
	return _pipe != null


# False once the reader has exited, which is what happens when the device is unplugged.
func is_alive() -> bool:
	return _pid > 0 and OS.is_process_running(_pid)


# Returns "" on success, otherwise a message fit to show in the UI.
func open(port_path: String) -> String:
	close()
	var out := []
	var rc := OS.execute("stty", ["-F", port_path] + STTY_ARGS, out, true)
	if rc != 0:
		var why := String(out[0]).strip_edges() if not out.is_empty() else "exit %d" % rc
		if why.contains("Permission denied"):
			why += "  (add yourself to the dialout group and log back in)"
		return why
	var reader := OS.execute_with_pipe("sh", ["-c", READER, port_path])
	if reader.is_empty() or not reader.has("stdio"):
		return "could not start the serial reader (sh/cat missing?)"
	var writer := OS.execute_with_pipe("sh", ["-c", WRITER, port_path])
	if writer.is_empty() or not writer.has("stdio"):
		OS.kill(reader["pid"])
		return "could not start the serial writer (sh/cat missing?)"
	path = port_path
	last_path = port_path
	_pid = reader["pid"]
	_pipe = reader["stdio"]
	_tx_pid = writer["pid"]
	_tx = writer["stdio"]
	_stop = false
	_inbox = PackedByteArray()
	_thread = Thread.new()
	_thread.start(_read_loop)
	return ""


# Opens what was open last.
func reopen() -> String:
	return open(last_path)


func close() -> void:
	if _pipe == null:
		return
	_stop = true
	# Closing our end lets the writer finish what it was sent and exit. Killing it straight away
	# could lose a stop command that is still in the pipe.
	_tx.close()
	var deadline := Time.get_ticks_msec() + DRAIN_MS
	while OS.is_process_running(_tx_pid) and Time.get_ticks_msec() < deadline:
		OS.delay_msec(2)
	# Killing the cats closes their end of the pipes, which unblocks the reader thread's read().
	for pid in [_pid, _tx_pid]:
		if pid > 0 and OS.is_process_running(pid):
			OS.kill(pid)
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null
	_pipe = null
	_tx = null
	_pid = -1
	_tx_pid = -1
	path = ""


# Everything received since the last call.
func take() -> PackedByteArray:
	if _pipe == null:
		return PackedByteArray()
	_mutex.lock()
	var got := _inbox
	_inbox = PackedByteArray()
	_mutex.unlock()
	return got


func send(text: String) -> void:
	if _tx == null:
		return
	_tx.store_buffer(text.to_ascii_buffer())
	_tx.flush()


func _read_loop() -> void:
	while not _stop:
		var chunk := _pipe.get_buffer(1 << 16)
		if chunk.is_empty():
			if _pipe.eof_reached() or not _pipe.is_open():
				break
			OS.delay_msec(2)
			continue
		_mutex.lock()
		_inbox.append_array(chunk)
		_mutex.unlock()
