extends Node3D
## Top-level game script. For now it just turns left-clicks on the ground
## into destinations for the drone.

# Physics layer 1 is the ground/terrain. The drone lives on layer 2, so our
# click raycast only hits the ground and never the drone itself.
const GROUND_LAYER_MASK := 1

@onready var _camera: Camera3D = $CameraRig/Camera3D
@onready var _drone = $Drone
@onready var _marker: Node3D = $DestinationMarker


func _ready() -> void:
	# A signal lets the drone tell us it's arrived without needing to know
	# anything about the marker.
	_drone.arrived.connect(func(): _marker.visible = false)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var point = _ground_point_under(event.position)
		if point != null:
			_drone.set_destination(point)
			_marker.global_position = point
			_marker.visible = true


## Fires a ray from the camera through the mouse position and returns the
## point where it hits the ground, or null if it hits nothing.
func _ground_point_under(screen_pos: Vector2):
	var from := _camera.project_ray_origin(screen_pos)
	var to := from + _camera.project_ray_normal(screen_pos) * 1000.0
	var query := PhysicsRayQueryParameters3D.create(from, to, GROUND_LAYER_MASK)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	return hit.position if hit else null
