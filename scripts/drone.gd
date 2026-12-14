extends CharacterBody3D
## A single drone vehicle.
##
## Orders are a queue of waypoints. The drone drives to the first one, drops
## it, then carries on to the next, until the queue is empty.
##
## Movement works in two layers:
##   1. The NavigationAgent3D child plans a route around obstacles (using the
##      level's navigation mesh) and adjusts our velocity to avoid other drones.
##   2. Our own steering then follows that: turn toward where the agent wants
##      us to go, and only drive forward once we're roughly facing that way -
##      so sharp turns happen on the spot.

## Emitted when the drone reaches the last waypoint in its queue.
signal arrived

# A scene is also a resource we can make copies of. preload() loads it once
# when the script loads; instantiate() then makes a fresh marker each time.
const WaypointMarker := preload("res://scenes/waypoint_marker.tscn")

## The number key that selects this drone. Set per-drone in the Inspector,
## and shown floating above it.
@export var number := 1

@export var max_speed := 6.0        # metres per second
@export var turn_speed := 2.5       # radians per second (~143 degrees/s)
@export var slow_down_distance := 3.0
## How close counts as "reached" for the final waypoint...
@export var final_arrive_distance := 0.3
## ...and for waypoints along the way, which only need passing near.
@export var pass_through_distance := 1.0

var _waypoints: Array[Vector3] = []
var _markers: Array[Node3D] = []   # one marker per waypoint, same order
var _safe_velocity := Vector3.ZERO

# Read gravity from Project Settings so it matches the rest of the physics.
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")

@onready var _agent: NavigationAgent3D = $NavigationAgent3D
@onready var _label: Label3D = $Label
@onready var _selection_ring: Node3D = $SelectionRing
# "Route" has top_level switched on, which means it ignores the drone's
# position and sits at the world origin. Anything we put inside it can then
# be positioned in plain world coordinates and stays put as the drone moves.
@onready var _route: Node3D = $Route
@onready var _route_line: MeshInstance3D = $Route/RouteLine


func _ready() -> void:
	_label.text = str(number)
	set_selected(false)
	_agent.max_speed = max_speed
	# Avoidance works like this: each frame we tell the agent the velocity we
	# *want* (agent.velocity = ...). Once the navigation server has compared
	# all the drones, it calls this back with a *safe* velocity that steers
	# clear of the others. We store it and steer toward it next frame.
	_agent.velocity_computed.connect(func(safe: Vector3): _safe_velocity = safe)
	# An ImmediateMesh is a mesh we can redraw from code every frame - ideal
	# for a line that follows the drone. We create it here rather than in the
	# scene file so every drone gets its own (resources in a scene file are
	# shared between all copies of that scene by default).
	_route_line.mesh = ImmediateMesh.new()


func set_selected(selected: bool) -> void:
	_selection_ring.visible = selected


## Replace all current orders with a single destination.
func set_destination(point: Vector3) -> void:
	clear_waypoints()
	add_waypoint(point)


## Add a waypoint to the end of the queue.
func add_waypoint(point: Vector3) -> void:
	_waypoints.append(point)
	var marker := WaypointMarker.instantiate()
	_route.add_child(marker)
	marker.position = point
	_markers.append(marker)
	_update_agent_target()


func clear_waypoints() -> void:
	for marker in _markers:
		marker.queue_free()  # delete the node (safely, at the end of the frame)
	_markers.clear()
	_waypoints.clear()


## Point the navigation agent at the first waypoint in the queue.
func _update_agent_target() -> void:
	if _waypoints.is_empty():
		return
	# Pass loosely through intermediate waypoints; stop precisely at the last.
	var is_last := _waypoints.size() == 1
	_agent.target_desired_distance = final_arrive_distance if is_last else pass_through_distance
	# Setting target_position makes the agent plan a path there.
	_agent.target_position = _waypoints[0]


## Called when we reach the first waypoint: drop it and head for the next.
func _advance_waypoint() -> void:
	_waypoints.pop_front()
	_markers.pop_front().queue_free()
	if _waypoints.is_empty():
		arrived.emit()
	else:
		_update_agent_target()


func _process(_delta: float) -> void:
	_draw_route_line()


func _physics_process(delta: float) -> void:
	# Fall if we're in the air; stay put vertically if on the ground.
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= _gravity * delta

	if not _waypoints.is_empty() and _agent.is_navigation_finished():
		_advance_waypoint()
	# The agent's target only changes when we set it, so if a waypoint was
	# just dropped the agent now knows about the next one.

	if _waypoints.is_empty():
		# Still report a zero velocity, so other drones' avoidance knows
		# we're parked here.
		_agent.velocity = Vector3.ZERO
		velocity.x = 0.0
		velocity.z = 0.0
	else:
		# The next corner on the planned path.
		var next := _agent.get_next_path_position()
		var to_next := next - global_position
		to_next.y = 0.0

		# Only ease off as we approach the *final* waypoint, so we sweep
		# through the intermediate ones without slowing down.
		var speed := max_speed
		if _waypoints.size() == 1:
			speed *= clampf(_agent.distance_to_target() / slow_down_distance, 0.2, 1.0)

		var desired := Vector3.ZERO
		if to_next.length() > 0.01:
			desired = to_next.normalized() * speed
		_agent.velocity = desired  # avoidance will answer via _safe_velocity
		_steer_toward(_safe_velocity, delta)

	# move_and_slide() applies velocity and handles collisions (sliding along
	# walls rather than stopping dead).
	move_and_slide()


## Turn toward the direction of `wanted`, then drive forward - but only as fast
## as we're lined up with it.
func _steer_toward(wanted: Vector3, delta: float) -> void:
	var flat := Vector3(wanted.x, 0.0, wanted.z)
	var wanted_speed := flat.length()
	if wanted_speed < 0.01:
		velocity.x = 0.0
		velocity.z = 0.0
		return
	var dir := flat / wanted_speed

	# In Godot, "forward" for a node is its -Z axis. This works out the yaw
	# angle that would point -Z along `dir`.
	var desired_yaw := atan2(-dir.x, -dir.z)
	rotation.y = rotate_toward(rotation.y, desired_yaw, turn_speed * delta)

	# dot() is 1 when facing `dir` exactly, 0 when it's off to the side and
	# negative when it's behind. So a drone facing away turns on the spot
	# instead of driving off in the wrong direction.
	var forward := -global_basis.z
	var speed := wanted_speed * clampf(forward.dot(dir), 0.0, 1.0)
	velocity.x = forward.x * speed
	velocity.z = forward.z * speed


## Redraw the line from the drone through each queued waypoint.
func _draw_route_line() -> void:
	var mesh: ImmediateMesh = _route_line.mesh
	mesh.clear_surfaces()
	if _waypoints.is_empty():
		return
	var lift := Vector3.UP * 0.1  # just above the ground so it isn't hidden
	mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	mesh.surface_add_vertex(global_position + lift)
	for point in _waypoints:
		mesh.surface_add_vertex(point + lift)
	mesh.surface_end()
