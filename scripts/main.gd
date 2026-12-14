extends Node3D
## Top-level game script: drone selection and click-to-move.
##
##   1-9          select that drone
##   1-9 twice    (quickly) also centre the camera on it
##   Left-click   send the selected drone to that point (replacing its orders)
##   Shift+click  add a waypoint to the end of the selected drone's queue

# Physics layer 1 is the ground/terrain. Drones live on layer 2, so our
# click raycast only hits the ground and never a drone.
const GROUND_LAYER_MASK := 1

# Two presses of the same key within this many milliseconds count as a double-tap.
const DOUBLE_TAP_MS := 400

var _drones := {}      # number -> drone, e.g. {1: <Drone1>, 2: <Drone2>}
var _selected = null   # the currently selected drone, or null
var _last_key_number := -1
var _last_key_time := 0

@onready var _camera_rig = $CameraRig
@onready var _camera: Camera3D = $CameraRig/Camera3D


func _ready() -> void:
	# Build the navigation mesh from the ground and rocks (everything under
	# NavigationRegion3D). Doing it at startup means it always matches the
	# level, even after moving rocks around in the editor. `false` = do it
	# right now rather than on a background thread, so it's ready before any
	# drone asks for a path.
	$NavigationRegion3D.bake_navigation_mesh(false)

	# Every child of the "Drones" node is a drone. Index them by their number,
	# so adding a drone is just a matter of dropping another one in the scene.
	for drone in $Drones.get_children():
		_drones[drone.number] = drone
	select_drone(1)


func select_drone(number: int) -> void:
	if not _drones.has(number):
		return
	if _selected:
		_selected.set_selected(false)
	_selected = _drones[number]
	_selected.set_selected(true)


func _unhandled_input(event: InputEvent) -> void:
	# Number keys. `echo` is true for the repeats you get when holding a key
	# down - we only want the initial press.
	if event is InputEventKey and event.pressed and not event.echo:
		var number: int = event.physical_keycode - KEY_0
		if _drones.has(number):
			var now := Time.get_ticks_msec()
			if number == _last_key_number and now - _last_key_time < DOUBLE_TAP_MS:
				_camera_rig.focus_on(_drones[number].global_position)
			select_drone(number)
			_last_key_number = number
			_last_key_time = now

	# Left-click on the ground.
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		if _selected == null:
			return
		var point = _ground_point_under(event.position)
		if point != null:
			if event.shift_pressed:
				_selected.add_waypoint(point)
			else:
				_selected.set_destination(point)


## Fires a ray from the camera through the mouse position and returns the
## point where it hits the ground, or null if it hits nothing.
func _ground_point_under(screen_pos: Vector2):
	var from := _camera.project_ray_origin(screen_pos)
	var to := from + _camera.project_ray_normal(screen_pos) * 1000.0
	var query := PhysicsRayQueryParameters3D.create(from, to, GROUND_LAYER_MASK)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	return hit.position if hit else null
