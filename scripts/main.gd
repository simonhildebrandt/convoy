extends Node3D
## Top-level game script: drone selection and click-to-move.
##
##   1-9          select that drone
##   1-9 twice    (quickly) also make the camera follow it (WASD to stop)
##   Esc          quit the game (handy while prototyping)
##   Left-click ground        send the selected drone there (replacing its orders)
##   Shift+left-click ground  add a waypoint to the end of the selected drone's queue
##   Left-click a drone       select it
##   Right-click a drone      the selected drone follows it

# Physics layers: 1 is the ground/terrain, 2 is drones. A layer mask is a
# bit field - layer 1 is worth 1, layer 2 is worth 2 - so clicks check both.
const CLICKABLE_LAYERS := 1 | 2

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
		if event.keycode == KEY_ESCAPE:
			get_tree().quit()
			return
		var number: int = event.physical_keycode - KEY_0
		if _drones.has(number):
			var now := Time.get_ticks_msec()
			if number == _last_key_number and now - _last_key_time < DOUBLE_TAP_MS:
				_camera_rig.track(_drones[number])
			select_drone(number)
			_last_key_number = number
			_last_key_time = now

	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_LEFT:
			_on_left_click(event)
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			_on_right_click(event)


## Left-click: on a drone = select it; on the ground = move there.
func _on_left_click(event: InputEventMouseButton) -> void:
	# Holding Option/Alt means "orbiting the camera", so don't give orders.
	if event.alt_pressed:
		return
	var hit := _raycast_under(event.position)
	if hit.is_empty():
		return
	if hit.collider is Drone:
		select_drone(hit.collider.number)
	elif _selected == null:
		return
	elif event.shift_pressed:
		_selected.add_waypoint(hit.position)
	else:
		_selected.set_destination(hit.position)


## Right-click on another drone: the selected drone follows it.
func _on_right_click(event: InputEventMouseButton) -> void:
	if _selected == null:
		return
	var hit := _raycast_under(event.position)
	if not hit.is_empty() and hit.collider is Drone and hit.collider != _selected:
		_selected.follow(hit.collider)


## Fires a ray from the camera through the mouse position. Returns a
## Dictionary describing what it hit - including `collider` (the node) and
## `position` (the exact point) - or an empty one if it hit nothing.
func _raycast_under(screen_pos: Vector2) -> Dictionary:
	var from := _camera.project_ray_origin(screen_pos)
	var to := from + _camera.project_ray_normal(screen_pos) * 1000.0
	var query := PhysicsRayQueryParameters3D.create(from, to, CLICKABLE_LAYERS)
	return get_world_3d().direct_space_state.intersect_ray(query)
