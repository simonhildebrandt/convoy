extends CharacterBody3D
## A single drone vehicle.
##
## For now it just drives in a straight line to its destination. It turns
## toward the target at a fixed rate and only drives forward once it's roughly
## facing the right way, so it turns on the spot for sharp turns.
## (Pathfinding around obstacles comes later.)

## Emitted when the drone reaches its destination.
signal arrived

@export var max_speed := 6.0        # metres per second
@export var turn_speed := 2.5       # radians per second (~143 degrees/s)
@export var arrive_distance := 0.3  # how close counts as "arrived"
@export var slow_down_distance := 3.0

var _destination := Vector3.ZERO
var _has_destination := false

# Read gravity from Project Settings so it matches the rest of the physics.
var _gravity: float = ProjectSettings.get_setting("physics/3d/default_gravity")


func set_destination(point: Vector3) -> void:
	_destination = point
	_has_destination = true


func _physics_process(delta: float) -> void:
	# Fall if we're in the air; stay put vertically if on the ground.
	if is_on_floor():
		velocity.y = 0.0
	else:
		velocity.y -= _gravity * delta

	# Work out where the destination is relative to us, ignoring height.
	var to_target := _destination - global_position
	to_target.y = 0.0
	var dist := to_target.length()

	if _has_destination and dist <= arrive_distance:
		_has_destination = false
		arrived.emit()

	if not _has_destination:
		velocity.x = 0.0
		velocity.z = 0.0
	else:
		# 1. Turn toward the target.
		# In Godot, "forward" for a node is its -Z axis. This works out the
		# yaw angle that would point -Z at the target.
		var desired_yaw := atan2(-to_target.x, -to_target.z)
		rotation.y = rotate_toward(rotation.y, desired_yaw, turn_speed * delta)

		# 2. Drive forward, but only as fast as we're lined up with the target.
		# dot() is 1 when facing it exactly, 0 when it's off to the side and
		# negative when it's behind. So a drone facing away turns on the spot
		# instead of driving off in the wrong direction.
		var forward := -global_basis.z
		var alignment := forward.dot(to_target / dist)
		var speed := max_speed * clampf(alignment, 0.0, 1.0)
		# Ease off as we get close so we don't overshoot.
		speed *= clampf(dist / slow_down_distance, 0.2, 1.0)

		velocity.x = forward.x * speed
		velocity.z = forward.z * speed

	# move_and_slide() applies velocity and handles collisions (sliding along
	# walls rather than stopping dead).
	move_and_slide()
