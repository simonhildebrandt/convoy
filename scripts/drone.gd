class_name Drone
extends CharacterBody3D
## A single drone vehicle.
##
## A drone has one of two kinds of orders:
##   - A queue of waypoints. It drives to the first one, drops it, then
##     carries on to the next, until the queue is empty.
##   - Following another drone (its "leader"), staying a set distance behind.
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
## Turn on the spot until we're facing within this angle of where we want to
## go; only then start driving, speeding up as we line up fully. Driving while
## badly misaligned makes the drone sweep wide arcs and circle nearby points.
@export_range(5, 90) var drive_angle_degrees := 60.0
@export var slow_down_distance := 3.0
## How close counts as "reached" for the final waypoint...
@export var final_arrive_distance := 0.3
## ...and for waypoints along the way, which only need passing near.
@export var pass_through_distance := 1.0
## When following, how far behind the leader to stop (centre to centre).
@export var follow_distance := 4.5
## When following and stopped, how much further the leader must pull away
## before we set off again.
@export var follow_restart_margin := 1.0

var _waypoints: Array[Vector3] = []
var _markers: Array[Node3D] = []   # one marker per waypoint, same order
var _leader: Drone = null          # the drone we're following, if any
var _follow_parked := false        # following, but close enough to wait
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


# --- Orders ------------------------------------------------------------------

## Replace all current orders with a single destination.
func set_destination(point: Vector3) -> void:
	clear_waypoints()
	add_waypoint(point)


## Add a waypoint to the end of the queue. Stops any following.
func add_waypoint(point: Vector3) -> void:
	_leader = null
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


## Start following `leader`. Returns false (and does nothing) if that would
## create a loop - e.g. 1 follows 2 follows 1 - since nobody would lead.
func follow(leader: Drone) -> bool:
	var d := leader
	while d != null:
		if d == self:
			return false
		d = d._leader
	clear_waypoints()
	_leader = leader
	_follow_parked = false
	return true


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


## Following: decide whether to move, and keep the agent aimed at the leader.
## Returns true if we should be moving this frame.
func _update_follow() -> bool:
	var gap := _flat_distance_to(_leader.global_position)
	# Stop once we're close enough, but don't set off again until the leader
	# has pulled a bit further away. Without that gap between "stop" and
	# "start" distances we'd jitter on and off right at the boundary.
	if _follow_parked:
		if gap > follow_distance + follow_restart_margin:
			_follow_parked = false
	elif gap <= follow_distance:
		_follow_parked = true
	if _follow_parked:
		return false
	# Re-plan the path only when the leader has moved a little, rather than
	# every single frame.
	if _agent.target_position.distance_to(_leader.global_position) > 0.5:
		_agent.target_position = _leader.global_position
	return true


# --- Movement ----------------------------------------------------------------

func _process(_delta: float) -> void:
	_draw_route_line()


func _physics_process(delta: float) -> void:
	# Fall if we're in the air; stay put vertically if on the ground.
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= _gravity * delta

	var should_move := false
	if _leader:
		should_move = _update_follow()
	else:
		if not _waypoints.is_empty() and _agent.is_navigation_finished():
			_advance_waypoint()
		should_move = not _waypoints.is_empty()

	if not should_move:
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

		var desired := Vector3.ZERO
		if to_next.length() > 0.01:
			desired = to_next.normalized() * _desired_speed()
		_agent.velocity = desired  # avoidance will answer via _safe_velocity
		_steer_toward(_safe_velocity, delta)

	# move_and_slide() applies velocity and handles collisions (sliding along
	# walls rather than stopping dead).
	move_and_slide()


## How fast we'd like to go right now, easing off as we near where we'll stop.
func _desired_speed() -> float:
	var stop_distance := INF
	if _leader:
		stop_distance = _flat_distance_to(_leader.global_position) - follow_distance
	elif _waypoints.size() == 1:
		# Only ease off for the *final* waypoint, so we sweep through the
		# intermediate ones without slowing down.
		stop_distance = _agent.distance_to_target()
	return max_speed * clampf(stop_distance / slow_down_distance, 0.2, 1.0)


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

	# dot() gives the cosine of the angle between where we're facing and
	# where we want to go: 1 when lined up exactly, falling to 0 at 90 degrees.
	# inverse_lerp() maps that onto 0..1 between "at drive_angle" and "dead
	# on", so we sit still (turning on the spot) until within drive_angle,
	# then speed up smoothly as we line up.
	var forward := -global_basis.z
	var alignment := forward.dot(dir)
	var drive_threshold := cos(deg_to_rad(drive_angle_degrees))
	var speed := wanted_speed * clampf(inverse_lerp(drive_threshold, 1.0, alignment), 0.0, 1.0)
	velocity.x = forward.x * speed
	velocity.z = forward.z * speed


func _flat_distance_to(point: Vector3) -> float:
	return Vector2(point.x - global_position.x, point.z - global_position.z).length()


## Redraw the route line: from the drone through each queued waypoint, or to
## the leader when following.
func _draw_route_line() -> void:
	var mesh: ImmediateMesh = _route_line.mesh
	mesh.clear_surfaces()
	var points: Array[Vector3] = []
	if _leader:
		points = [_leader.global_position]
	else:
		points = _waypoints
	if points.is_empty():
		return
	var lift := Vector3.UP * 0.1  # just above the ground so it isn't hidden
	mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	mesh.surface_add_vertex(global_position + lift)
	for point in points:
		mesh.surface_add_vertex(point + lift)
	mesh.surface_end()
