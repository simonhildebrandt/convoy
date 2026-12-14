extends Node3D
## Orbital camera rig.
##
## How it works: this node (the "rig") sits on the ground at the point we're
## looking at. The Camera3D is a child, pushed backwards along the rig's local Z
## axis by `distance`. Rotating the rig therefore swings the camera around that
## point - like a camera on the end of a stick.
##
## Controls:
##   Middle-mouse drag - orbit
##   Hold Option/Alt + move the mouse - orbit (no button needed; handy on trackpads).
##                     The cursor is hidden and locked while Option is held.
##   Mouse wheel       - zoom in/out
##   W A S D           - pan across the ground

@export var distance := 20.0
@export var min_distance := 5.0
@export var max_distance := 80.0
@export var orbit_sensitivity := 0.005  # radians per pixel of mouse movement
@export var pan_speed := 15.0           # metres per second at the default zoom
@export var zoom_step := 1.1            # each wheel click multiplies/divides distance by this
@export var focus_duration := 0.5       # seconds to glide to a drone

var _focus_tween: Tween

# While Option is held the mouse is "captured": hidden and locked in place, so
# it can't hit the edge of the screen. We remember where the cursor was (in
# screen coordinates) so we can put it back afterwards.
var _mouse_captured := false
var _cursor_screen_pos := Vector2i.ZERO
var _app_has_focus := true

# Yaw = turning left/right around the vertical axis.
# Pitch = tilting up/down. Negative means looking down at the ground.
var _yaw := 0.0
var _pitch := deg_to_rad(-50.0)

@onready var _camera: Camera3D = $Camera3D


func _ready() -> void:
	_apply_transform()


func _unhandled_input(event: InputEvent) -> void:
	# Orbit while the middle mouse button is held, or while Option/Alt is held.
	if event is InputEventMouseMotion and _is_orbit_motion(event):
		_yaw -= event.relative.x * orbit_sensitivity
		_pitch -= event.relative.y * orbit_sensitivity
		# Stop the camera going under the ground or flipping over the top.
		_pitch = clampf(_pitch, deg_to_rad(-85.0), deg_to_rad(-10.0))
		_apply_transform()

	# Zoom with the wheel.
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			distance = maxf(min_distance, distance / zoom_step)
			_apply_transform()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			distance = minf(max_distance, distance * zoom_step)
			_apply_transform()


func _process(delta: float) -> void:
	_update_mouse_capture()

	# Pan with WASD. We read the keys every frame (rather than in
	# _unhandled_input) so holding a key gives smooth continuous movement.
	var input := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W): input.y -= 1
	if Input.is_physical_key_pressed(KEY_S): input.y += 1
	if Input.is_physical_key_pressed(KEY_A): input.x -= 1
	if Input.is_physical_key_pressed(KEY_D): input.x += 1

	if input != Vector2.ZERO:
		# If the player starts panning mid-glide, let them take over.
		if _focus_tween:
			_focus_tween.kill()
		# Turn the input to match the way the camera is facing, so "W" always
		# means "away from me" on screen.
		var move := Vector3(input.x, 0, input.y).normalized().rotated(Vector3.UP, _yaw)
		# Pan faster when zoomed out, so it feels the same at any zoom level.
		position += move * pan_speed * (distance / 20.0) * delta


## Capture the mouse while Option/Alt is held, release it when let go.
## We check the key every frame rather than relying on a single "released"
## event, which is easy to miss.
func _update_mouse_capture() -> void:
	var want_capture := Input.is_key_pressed(KEY_ALT) and _app_has_focus
	if want_capture and not _mouse_captured:
		_cursor_screen_pos = DisplayServer.mouse_get_position()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		_mouse_captured = true
	elif not want_capture and _mouse_captured:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		# warp_mouse() wants a position relative to the window's corner.
		DisplayServer.warp_mouse(_cursor_screen_pos - get_window().position)
		_mouse_captured = false


## Godot sends every node "notifications" about engine events. We use the
## app gaining/losing focus (e.g. Cmd+Tab away mid-orbit) so the cursor is
## never left hidden while you're in another app.
func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_app_has_focus = false
		_update_mouse_capture()
	elif what == NOTIFICATION_APPLICATION_FOCUS_IN:
		_app_has_focus = true


func _is_orbit_motion(event: InputEventMouseMotion) -> bool:
	return event.alt_pressed or event.button_mask & MOUSE_BUTTON_MASK_MIDDLE


## Smoothly glide the camera so it's looking at `point`.
func focus_on(point: Vector3) -> void:
	# A Tween animates a property from its current value to a new one over
	# time. Kill any glide already in progress so two don't fight.
	if _focus_tween:
		_focus_tween.kill()
	_focus_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_focus_tween.tween_property(self, "position", Vector3(point.x, 0, point.z), focus_duration)


func _apply_transform() -> void:
	rotation = Vector3(_pitch, _yaw, 0)
	_camera.position = Vector3(0, 0, distance)
