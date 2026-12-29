# The SR18, reached through sr18/build/sr18_bridge. Same methods as SerialPort, so main.gd treats
# both alike.
#
# The SR18 talks at 3125000 baud, which stty cannot set, and needs Benewake's SDK to start. The
# helper does both and hands over frames that protocol.gd understands. Its adapter has two ports:
# data arrives on the one, commands leave on the other.
class_name Sr18Port
extends RefCounted

const BY_ID := "/dev/serial/by-id"
const DATA := "-if02"
const COMMANDS := "-if00"
const LOG := "user://sr18.log"  # what the SDK has to say
const QUIT_MS := 1500  # longest close() waits for the helper to let go

var last_args := []  # what the helper was launched with, for reopen()
var options := {}  # name -> value, the helper's own names

var _pid := -1
var _pipe: FileAccess = null
var _thread: Thread = null
var _mutex := Mutex.new()
var _inbox := PackedByteArray()


static func helper() -> String:
	return ProjectSettings.globalize_path("res://").path_join("../../sr18/build/sr18_bridge").simplify_path()


static func is_built() -> bool:
	return FileAccess.file_exists(helper())


# The adapters plugged in, as {path, label}. The path goes without the port's own ending.
static func list() -> Array[Dictionary]:
	if not DirAccess.dir_exists_absolute(BY_ID):
		return []
	return pairs(DirAccess.get_files_at(BY_ID))


static func pairs(names: PackedStringArray) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for name in names:
		if name.ends_with(DATA) and names.has(name.trim_suffix(DATA) + COMMANDS):
			var adapter := name.trim_suffix(DATA)
			out.append({"path": BY_ID.path_join(adapter), "label": adapter.trim_prefix("usb-")})
	return out


func is_open() -> bool:
	return _pipe != null


func is_alive() -> bool:
	return _pid > 0 and OS.is_process_running(_pid)


# Returns "" on success, otherwise a message fit to show in the UI.
func open(path: String) -> String:
	close()
	if not is_built():
		return "The SR18 helper is not built. Close the viewer and run ./run.sh, which builds it."
	return launch(["--rx", path + DATA, "--tx", path + COMMANDS])


# Starts the helper with the options added to these.
func launch(args: Array) -> String:
	last_args = args.duplicate()
	for name: String in options:
		args.append_array(["--" + name, str(options[name])])
	return start(helper(), args)


# Launches the helper as it was the last time.
func reopen() -> String:
	close()
	return launch(last_args.duplicate())


# The log goes to a file: a pipe that nobody empties would fill up and stop the helper.
func start(program: String, args: Array) -> String:
	var run := OS.execute_with_pipe("sh", ["-c", 'log=$1; shift; exec "$@" 2>"$log"', "sh",
		ProjectSettings.globalize_path(LOG), program] + args)
	if run.is_empty() or not run.has("stdio"):
		return "could not start the SR18 helper"
	_pid = run["pid"]
	_pipe = run["stdio"]
	_inbox = PackedByteArray()
	_thread = Thread.new()
	_thread.start(_read_loop.bind(_pipe))
	return ""


# The helper ends its output at once when told to quit, and stops the sensor after that by itself.
func close() -> void:
	if _pipe == null:
		return
	send("X")
	var until := Time.get_ticks_msec() + QUIT_MS
	while _thread.is_alive() and Time.get_ticks_msec() < until:
		OS.delay_msec(5)
	if _thread.is_alive():
		OS.kill(_pid)  # which ends its output, and with that the thread
	_thread.wait_to_finish()
	_thread = null
	_pipe.close()
	_pipe = null
	_pid = -1


func take() -> PackedByteArray:
	_mutex.lock()
	var got := _inbox
	_inbox = PackedByteArray()
	_mutex.unlock()
	return got


func send(text: String) -> void:
	if _pipe != null and is_alive():
		_pipe.store_buffer((text + "\n").to_ascii_buffer())
		_pipe.flush()


func set_option(name: String, value: int) -> void:
	options[name] = value
	send("%s %d" % [name, value])


func _read_loop(pipe: FileAccess) -> void:
	while true:
		var chunk := pipe.get_buffer(1 << 16)
		if chunk.is_empty():
			if pipe.eof_reached() or pipe.get_error() != OK or not is_alive():
				break
			OS.delay_msec(5)
			continue
		_mutex.lock()
		_inbox.append_array(chunk)
		_mutex.unlock()
