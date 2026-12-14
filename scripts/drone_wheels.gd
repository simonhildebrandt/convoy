extends Node3D
## Animates a drone's wheels to match how the drone is actually moving.
## Purely visual - it never affects where the drone goes.
##
## Each child of this node is one wheel's steering pivot (it turns left/right
## around its vertical axis), containing a "Tyre" that rolls around its axle.
##
## Every physics frame we work out how the ground is moving under each wheel,
## which combines two things:
##   - the drone driving along (same for every wheel), and
##   - the drone spinning (each wheel moves in a circle around the centre,
##     faster the further out it is).
## Each wheel then steers to point along that movement and rolls at its speed.
## Driving straight, all wheels point forward. Spinning on the spot, they all
## point around the circle - the "turn in place" pose.

@export var wheel_radius := 0.3
## How fast the wheels can swivel, in radians per second.
@export var steer_speed := 10.0
## Below this ground speed (m/s) a wheel holds its current angle rather than
## twitching around.
@export var min_speed_to_steer := 0.05

var _pivots: Array[Node3D] = []
var _previous_yaw := 0.0

# `owner` is the root node of the scene this node was saved in - here, the
# Drone. It doesn't care how deeply we're nested inside it.
@onready var _drone: CharacterBody3D = owner


func _ready() -> void:
	for child in get_children():
		_pivots.append(child)
	_previous_yaw = _drone.rotation.y


func _physics_process(delta: float) -> void:
	# How fast the drone is spinning (radians per second). angle_difference()
	# handles the wrap-around from +180 to -180 degrees.
	var yaw_rate := angle_difference(_previous_yaw, _drone.rotation.y) / delta
	_previous_yaw = _drone.rotation.y

	# How the drone actually moved this frame (after collisions), converted
	# into the drone's own frame of reference, where -Z is "forward".
	var velocity_local := _drone.global_basis.inverse() * _drone.get_real_velocity()
	velocity_local.y = 0.0

	for pivot in _pivots:
		# Movement of the ground under this wheel = drone's velocity plus the
		# spin. A point at offset (x, z) on a body spinning at rate w moves at
		# (w * z, 0, -w * x) - at right angles to the line from the centre.
		var offset := pivot.position
		var wheel_velocity := velocity_local + Vector3(yaw_rate * offset.z, 0.0, -yaw_rate * offset.x)
		var speed := wheel_velocity.length()
		if speed < min_speed_to_steer:
			continue

		# The steering angle that points the wheel along its movement
		# (0 = straight ahead, the same yaw maths as in drone.gd).
		var angle := atan2(-wheel_velocity.x, -wheel_velocity.z)
		# Never swivel more than 90 degrees: if the ground is moving
		# "backwards" relative to the wheel, flip the angle by 180 and roll
		# in reverse instead.
		var roll_direction := 1.0
		if angle > PI / 2:
			angle -= PI
			roll_direction = -1.0
		elif angle < -PI / 2:
			angle += PI
			roll_direction = -1.0
		pivot.rotation.y = rotate_toward(pivot.rotation.y, angle, steer_speed * delta)

		# Roll: distance travelled / radius = angle turned (in radians).
		# Rolling forward (-Z) means spinning negatively around the axle (X).
		var tyre: Node3D = pivot.get_node("Tyre")
		tyre.rotation.x -= roll_direction * speed / wheel_radius * delta
