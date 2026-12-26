# The sensor view floats over the main view as a small window of its own. Drag its bar to move it,
# pull any edge or corner to resize. It starts in the top right corner at a quarter of the screen's
# area, and stays in the corner it was left in when the window is resized or goes full screen.
# Only the frame around the view takes the mouse: inside it the wheel still zooms the camera.
extends Control

const AREA_SHARE := 1.0 / 4.0  # of the screen, so each side is the square root of that
const EDGE := 8.0  # px from the frame's sides that resize, the corners take both
const GAP := Vector2(14, 14)  # from the screen's corner it starts in
const MIN_SIZE := Vector2(180, 135)

var _moving := false
var _edges := Vector2i.ZERO  # -1, 0 or 1 per axis: which sides the drag took hold of
var _from := Rect2()  # where the frame was when the drag started
var _grabbed := Vector2.ZERO  # and where the mouse was
var _gap := Vector2.ZERO  # how far the frame sits from the sides it holds on to
var _far: Array[bool] = [false, false]  # per axis: it holds the right or bottom side, not left or top


func _ready() -> void:
	var start := start_rect(get_parent_area_size())
	size = start.size
	position = start.position
	_hold()
	get_viewport().size_changed.connect(_follow_screen)


# Where the frame starts out on a screen of this size.
static func start_rect(screen: Vector2) -> Rect2:
	var s := (screen * sqrt(AREA_SHARE)).max(MIN_SIZE).min(screen)
	return Rect2(Vector2(screen.x - s.x - GAP.x, GAP.y).maxf(0.0), s)


# The frame holds on to whichever side of the screen it is nearest to on each axis, so that one left
# in a corner stays in that corner, rather than drifting into the middle or off the screen.
func _hold() -> void:
	var screen := get_parent_area_size()
	for axis in 2:
		var near: float = position[axis]
		var far: float = screen[axis] - position[axis] - size[axis]
		_far[axis] = far < near
		_gap[axis] = maxf(minf(near, far), 0.0)


func _follow_screen() -> void:
	var screen := get_parent_area_size()
	size = size.min(screen)
	var at := position
	for axis in 2:
		at[axis] = screen[axis] - size[axis] - _gap[axis] if _far[axis] else _gap[axis]
	position = at.clamp(Vector2.ZERO, (screen - size).maxf(0.0))


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_edges = _edges_at(event.position) if event.pressed else Vector2i.ZERO
		_moving = event.pressed and _edges == Vector2i.ZERO
		_from = Rect2(position, size)
		_grabbed = get_global_mouse_position()
		if not event.pressed:
			_hold()
		accept_event()
	elif event is InputEventMouseMotion and (_moving or _edges != Vector2i.ZERO):
		var by := get_global_mouse_position() - _grabbed
		if _moving:
			position = (_from.position + by).clamp(Vector2.ZERO, _room())
		else:
			var r := _from
			for axis in 2:
				if _edges[axis] < 0:  # the near side moves, the far one stays put
					var far := r.position[axis] + r.size[axis]
					r.position[axis] = clampf(r.position[axis] + by[axis], 0.0, far - MIN_SIZE[axis])
					r.size[axis] = far - r.position[axis]
				elif _edges[axis] > 0:
					var most: float = get_parent_area_size()[axis] - r.position[axis]
					r.size[axis] = clampf(r.size[axis] + by[axis], MIN_SIZE[axis], most)
			position = r.position
			size = r.size
		accept_event()


# How far the top left corner can go before the frame leaves the screen.
func _room() -> Vector2:
	return (get_parent_area_size() - size).maxf(0.0)


func _edges_at(at: Vector2) -> Vector2i:
	var e := Vector2i.ZERO
	for axis in 2:
		if at[axis] < EDGE:
			e[axis] = -1
		elif at[axis] > size[axis] - EDGE:
			e[axis] = 1
	return e


func _get_cursor_shape(at: Vector2 = Vector2.ZERO) -> int:
	var e := _edges if _edges != Vector2i.ZERO else _edges_at(at)
	if e == Vector2i.ZERO:
		return Control.CURSOR_MOVE
	if e.x == 0:
		return Control.CURSOR_VSIZE
	if e.y == 0:
		return Control.CURSOR_HSIZE
	return Control.CURSOR_FDIAGSIZE if e.x == e.y else Control.CURSOR_BDIAGSIZE
