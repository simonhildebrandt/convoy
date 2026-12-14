class_name Drone
extends CharacterBody3D
## A single drone vehicle.
##
## A drone has one of two kinds of orders:
##   - A queue of waypoints. It drives to the first one, drops it, then
##     carries on to the next, until the queue is empty.
##   - Following another drone (its "leader"), staying a set distance behind.
##
## Movement works in three layers:
##   1. Path: we ask the navigation server for a route around obstacles to
##      wherever we're heading, and work through its corners one by one.
##   2. Avoidance: the NavigationAgent3D child takes the velocity we'd like and
##      adjusts it so we don't drive into other drones.
##   3. Steering: turn toward that velocity, and only drive forward once we're
##      roughly facing that way - so sharp turns happen on the spot.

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
## How much climbing slows us down. At 1.0, a 20 degree climb takes about a
## third off our speed. Downhill isn't affected.
@export var uphill_slowdown := 1.0
## How quickly the model tilts to match the slope of the ground.
@export var tilt_smoothing := 10.0
## Where the wheels touch the ground, as +/- offsets from the centre. Used to
## sample the ground height under each wheel when tilting the model.
@export var wheel_offset := Vector2(0.8, 0.8)
## How far the model sits into the ground, in metres - a little squash so the
## tyres look like they're bearing weight rather than hovering.
@export var ground_sink := 0.05
@export var slow_down_distance := 3.0
## How close counts as "reached" for the final waypoint...
@export var final_arrive_distance := 0.3
## ...and for waypoints along the way, which only need passing near.
@export var pass_through_distance := 1.0
## How close (horizontally) counts as reaching a corner on the path.
@export var corner_distance := 0.75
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
var _terrain: Terrain  # found via its group in _ready(); may be null

# The current path: a list of corners from the navigation server, and which
# one we're heading for. _path_goal is where the path leads.
var _path := PackedVector3Array()
var _path_index := 0
var _path_goal := Vector3.ZERO
var _path_query := NavigationPathQueryParameters3D.new()
var _path_result := NavigationPathQueryResult3D.new()

# Read gravity from Project Settings so it matches the rest of the physics.
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")

@onready var _agent: NavigationAgent3D = $NavigationAgent3D
# Everything you can see (body, wheels...) is inside "Model", so we can tilt it
# to match the ground while the collision box underneath stays upright.
@onready var _model: Node3D = $Model
@onready var _label: Label3D = $Label
@onready var _selection_ring: Node3D = $SelectionRing
# "Route" has top_level switched on, which means it ignores the drone's
# position and sits at the world origin. Anything we put inside it can then
# be positioned in plain world coordinates and stays put as the drone moves.
@onready var _route: Node3D = $Route
@onready var _route_line: MeshInstance3D = $Route/RouteLine


func _ready() -> void:
	_label.text = str(number)
	_terrain = get_tree().get_first_node_in_group("terrain")
	set_selected(false)
	_agent.max_speed = max_speed
	# Avoidance works like this: each frame we tell the agent the velocity we
	# *want* (see _request_velocity). Once the navigation server has compared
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
	if _waypoints.size() == 1:
		_plan_path_to(point)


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


## Called when we reach the first waypoint: drop it and head for the next.
func _advance_waypoint() -> void:
	_waypoints.pop_front()
	_markers.pop_front().queue_free()
	if _waypoints.is_empty():
		arrived.emit()
	else:
		_plan_path_to(_waypoints[0])


# --- Paths -------------------------------------------------------------------

## Ask the navigation server for a route from here to `goal`.
## If `goal` can't be reached (e.g. it's up a cliff), the path ends at the
## nearest point we *can* reach - so arriving at the path's end is "done".
func _plan_path_to(goal: Vector3) -> void:
	_path_goal = goal
	_path_query.map = get_world_3d().navigation_map
	_path_query.start_position = global_position
	_path_query.target_position = goal
	# Straighten out tiny zigzags left by the shape of the navmesh polygons.
	_path_query.simplify_path = true
	_path_query.simplify_epsilon = 0.5
	NavigationServer3D.query_path(_path_query, _path_result)
	_path = _path_result.path
	_path_index = 0


## The corner we're currently heading for, moving on to the next one once
## we're close enough. Distances are measured flat (ignoring height): the path
## floats a little above the ground by an amount that varies with the slope,
## so a 3D distance could leave us circling a corner we're already on top of.
func _next_corner() -> Vector3:
	while _path_index < _path.size() - 1 and _flat_distance_to(_path[_path_index]) < corner_distance:
		_path_index += 1
	return _path[_path_index]


## True once we're on the last corner of the path and within `tolerance` of it.
func _reached_path_end(tolerance: float) -> bool:
	return not _path.is_empty() and _path_index == _path.size() - 1 \
		and _flat_distance_to(_path[-1]) <= tolerance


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
	if _path.is_empty() or _path_goal.distance_to(_leader.global_position) > 0.5:
		_plan_path_to(_leader.global_position)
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
	elif not _waypoints.is_empty():
		# The navigation map takes a moment to be ready when the game starts,
		# so a path asked for too early comes back empty: just ask again.
		if _path.is_empty():
			_plan_path_to(_waypoints[0])
		# Pass loosely through intermediate waypoints; stop precisely at the last.
		var tolerance := final_arrive_distance if _waypoints.size() == 1 else pass_through_distance
		if _reached_path_end(tolerance):
			_advance_waypoint()
		should_move = not _waypoints.is_empty() and not _path.is_empty()

	if not should_move:
		# Still report a zero velocity, so other drones' avoidance knows
		# we're parked here.
		_request_velocity(Vector3.ZERO)
		velocity.x = 0.0
		velocity.z = 0.0
	else:
		# The next corner on the planned path.
		var next := _next_corner()
		var to_next := next - global_position
		to_next.y = 0.0

		var desired := Vector3.ZERO
		if to_next.length() > 0.01:
			desired = to_next.normalized() * _desired_speed()
		_request_velocity(desired)  # avoidance will answer via _safe_velocity
		_steer_toward(_safe_velocity, delta)

	# move_and_slide() applies velocity and handles collisions (sliding along
	# walls rather than stopping dead).
	move_and_slide()
	_update_tilt(delta)


## Tell the avoidance system the velocity we'd like; it replies (via the
## agent's velocity_computed signal) with a safe one that avoids other drones.
## We talk to the NavigationServer directly, using the agent's ID ("RID"),
## because the agent node only passes velocities on while it's navigating to a
## target of its own - and we plan our own paths instead.
func _request_velocity(wanted: Vector3) -> void:
	NavigationServer3D.agent_set_velocity(_agent.get_rid(), wanted)


## Tilt and position the visible model so it sits on the ground beneath its
## wheels.
##
## The collision box stays upright, so on a slope it rests on its uphill edge
## and the drone's origin ends up above the ground. If the model just hung
## from the origin it would hover, so we also move it down to the height of
## the ground under the wheels.
func _update_tilt(delta: float) -> void:
	var target_rotation := Quaternion.IDENTITY  # level, if we're in the air
	var target_height := 0.0
	if is_on_floor():
		# The ground's "up" direction, in the drone's own frame of reference.
		var ground_up := (global_basis.inverse() * _ground_normal()).normalized()
		# A Quaternion is a way of storing a rotation. This one is "the
		# rotation that turns straight-up into ground_up".
		target_rotation = Quaternion(Vector3.UP, ground_up)
		target_height = _ground_height_under_wheels() - global_position.y - ground_sink

	# Smoothly blend towards the targets (the same "fraction of the way each
	# frame" trick as the camera). slerp() is the rotation version of lerp().
	var blend := 1.0 - exp(-tilt_smoothing * delta)
	_model.quaternion = _model.quaternion.slerp(target_rotation, blend)
	_model.position.y = lerpf(_model.position.y, target_height, blend)


## Average terrain height under the four wheels, relative to nothing in
## particular (world height). Falls back to "just below our origin" if there's
## no terrain, or if we're clearly standing on something else (e.g. a rock),
## where the terrain underneath would be far below us.
func _ground_height_under_wheels() -> float:
	var fallback := global_position.y
	if _terrain == null:
		return fallback
	var h := _wheel_ground_heights()
	var average := (h[0] + h[1] + h[2] + h[3]) / 4.0
	if absf(average - global_position.y) > 1.0:
		return fallback
	return average


## How fast we'd like to go right now, easing off as we near where we'll stop.
func _desired_speed() -> float:
	var stop_distance := INF
	if _leader:
		stop_distance = _flat_distance_to(_leader.global_position) - follow_distance
	elif _waypoints.size() == 1:
		# Only ease off for the *final* waypoint, so we sweep through the
		# intermediate ones without slowing down.
		stop_distance = _flat_distance_to(_path[-1])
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

	# Slow down going uphill. The floor normal leans back towards us on an
	# uphill, so its dot product with "forward" is negative - roughly minus
	# the sine of the slope angle.
	if is_on_floor():
		var climb := -forward.dot(_ground_normal())
		if climb > 0.0:
			speed *= clampf(1.0 - climb * uphill_slowdown, 0.3, 1.0)
	velocity.x = forward.x * speed
	velocity.z = forward.z * speed


## Which way the ground under the drone faces, judged from the terrain height
## under each of the four wheels. Much steadier than the physics engine's floor
## normal, which comes from whichever single triangle the box is touching.
func _ground_normal() -> Vector3:
	if _terrain == null:
		return get_floor_normal()
	var w := wheel_offset
	var h := _wheel_ground_heights()
	var front_left := h[0]
	var front_right := h[1]
	var back_left := h[2]
	var back_right := h[3]
	# Two lines across the wheels - left-to-right and back-to-front - in world
	# space. The surface's "up" is at right angles to both: their cross product.
	var across := global_basis.x * (2.0 * w.x) + Vector3.UP * (((front_right + back_right) - (front_left + back_left)) / 2.0)
	var along := -global_basis.z * (2.0 * w.y) + Vector3.UP * (((front_left + front_right) - (back_left + back_right)) / 2.0)
	return across.cross(along).normalized()


## Terrain height under each wheel: front-left, front-right, back-left,
## back-right (front = -Z in the drone's frame).
func _wheel_ground_heights() -> Array[float]:
	var w := wheel_offset
	return [
		_terrain_height_at_local(-w.x, -w.y),
		_terrain_height_at_local(w.x, -w.y),
		_terrain_height_at_local(-w.x, w.y),
		_terrain_height_at_local(w.x, w.y),
	]


func _terrain_height_at_local(x: float, z: float) -> float:
	var p := global_transform * Vector3(x, 0.0, z)
	return _terrain.height_at(p.x, p.z)


func _flat_distance_to(point: Vector3) -> float:
	return Vector2(point.x - global_position.x, point.z - global_position.z).length()


## Redraw the route line: along the actual path we're following (around
## obstacles), then straight on through any further queued waypoints.
func _draw_route_line() -> void:
	var mesh: ImmediateMesh = _route_line.mesh
	mesh.clear_surfaces()
	var points: Array[Vector3] = []
	if _leader:
		points.append_array(_path.slice(_path_index))
		points.append(_leader.global_position)
	elif not _waypoints.is_empty():
		points.append_array(_path.slice(_path_index))
		points.append_array(_waypoints.slice(1))
	if points.is_empty():
		return
	var lift := Vector3.UP * 0.1  # just above the ground so it isn't hidden
	mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	mesh.surface_add_vertex(global_position + lift)
	for point in points:
		mesh.surface_add_vertex(point + lift)
	mesh.surface_end()
