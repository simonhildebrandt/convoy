extends CharacterBody3D
## A single drone vehicle.
##
## Movement works in two layers:
##   1. The NavigationAgent3D child plans a route around obstacles (using the
##      level's navigation mesh) and adjusts our velocity to avoid other drones.
##   2. Our own steering then follows that: turn toward where the agent wants
##      us to go, and only drive forward once we're roughly facing that way -
##      so sharp turns happen on the spot.

## Emitted when the drone reaches its destination.
signal arrived

## The number key that selects this drone. Set per-drone in the Inspector,
## and shown floating above it.
@export var number := 1

@export var max_speed := 6.0        # metres per second
@export var turn_speed := 2.5       # radians per second (~143 degrees/s)
@export var slow_down_distance := 3.0

var _moving := false
var _safe_velocity := Vector3.ZERO

# Read gravity from Project Settings so it matches the rest of the physics.
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")

@onready var _agent: NavigationAgent3D = $NavigationAgent3D
@onready var _label: Label3D = $Label
@onready var _selection_ring: Node3D = $SelectionRing
# The marker is a child of the drone so each drone owns its own, but it has
# "top_level" switched on, which means it ignores the drone's position and
# stays where we put it in the world.
@onready var _marker: Node3D = $DestinationMarker


func _ready() -> void:
	_label.text = str(number)
	set_selected(false)
	_marker.visible = false
	_agent.max_speed = max_speed
	# Avoidance works like this: each frame we tell the agent the velocity we
	# *want* (agent.velocity = ...). Once the navigation server has compared
	# all the drones, it calls this back with a *safe* velocity that steers
	# clear of the others. We store it and steer toward it next frame.
	_agent.velocity_computed.connect(func(safe: Vector3): _safe_velocity = safe)


func set_selected(selected: bool) -> void:
	_selection_ring.visible = selected


func set_destination(point: Vector3) -> void:
	# Setting target_position makes the agent plan a path there.
	_agent.target_position = point
	_moving = true
	_marker.global_position = point
	_marker.visible = true


func _physics_process(delta: float) -> void:
	# Fall if we're in the air; stay put vertically if on the ground.
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= _gravity * delta

	if _moving and _agent.is_navigation_finished():
		_moving = false
		_marker.visible = false
		arrived.emit()

	if not _moving:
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

		# Ease off as we approach the final destination so we don't overshoot.
		var remaining := _agent.distance_to_target()
		var speed := max_speed * clampf(remaining / slow_down_distance, 0.2, 1.0)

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
