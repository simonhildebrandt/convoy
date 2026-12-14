@tool
class_name Terrain
extends StaticBody3D
## Procedural hilly terrain, generated from noise.
##
## `@tool` (the first line) makes this script run inside the editor as well as
## in the game, so the terrain appears in the 3D view and rebuilds live when
## you change settings in the Inspector.
##
## The shape is built from three parts:
##   - Rolling hills from the noise.
##   - A flat area around the centre (where the drones start), blending
##     smoothly into the hills.
##   - A rim of higher, steeper hills around the edge, so the world has a
##     natural boundary rather than a sharp edge.
##
## Colour comes from the steepness of the ground (grass -> dirt -> rock), with
## a second, finer noise adding drier patches. It's stored per-vertex, so no
## textures are needed.
##
## The mesh and collision shape are created in code and never saved into the
## scene file (it would add megabytes of vertex data to main.tscn).

## Width and depth in metres. Vertices are 1 m apart.
@export_range(50, 400, 10) var size := 200:
	set(value):
		size = value
		_queue_rebuild()

## Roughly how tall the hills get, in metres.
@export var hill_height := 13.0:
	set(value):
		hill_height = value
		_queue_rebuild()

## The noise that shapes the hills. Click it in the Inspector to try different
## seeds, frequencies (lower = broader hills) and octaves (more = rougher).
@export var noise: FastNoiseLite:
	set(value):
		# Rebuild whenever any of the noise's own settings change, too.
		if noise and noise.changed.is_connected(_queue_rebuild):
			noise.changed.disconnect(_queue_rebuild)
		noise = value
		if noise:
			noise.changed.connect(_queue_rebuild)
		_queue_rebuild()

@export_group("Start area")
## Radius of the flat area around the centre.
@export var flat_radius := 20.0:
	set(value):
		flat_radius = value
		_queue_rebuild()
## How far the flat area takes to blend into the hills.
@export var flat_falloff := 15.0:
	set(value):
		flat_falloff = value
		_queue_rebuild()

@export_group("Rim")
## Extra height of the hills around the edge.
@export var rim_height := 25.0:
	set(value):
		rim_height = value
		_queue_rebuild()
## How far in from the edge the rim starts rising.
@export var rim_width := 30.0:
	set(value):
		rim_width = value
		_queue_rebuild()

@export_group("Colours")
@export var grass_colour := Color(0.40, 0.47, 0.28):
	set(value):
		grass_colour = value
		_queue_rebuild()
@export var dry_grass_colour := Color(0.62, 0.58, 0.38):
	set(value):
		dry_grass_colour = value
		_queue_rebuild()
@export var dirt_colour := Color(0.52, 0.42, 0.30):
	set(value):
		dirt_colour = value
		_queue_rebuild()
@export var rock_colour := Color(0.47, 0.45, 0.42):
	set(value):
		rock_colour = value
		_queue_rebuild()

var _vertices_per_side := 0
var _heights := PackedFloat32Array()
var _mesh_instance: MeshInstance3D
var _collision_shape: CollisionShape3D
var _rebuild_queued := false


func _ready() -> void:
	# Groups are tags any script can search for. Drones use this to find the
	# terrain without needing a direct reference to it.
	add_to_group("terrain")
	if noise == null:
		noise = FastNoiseLite.new()
	# Build immediately (not deferred), so the terrain exists before anything
	# else - like the navigation mesh baking in main.gd - needs it.
	_rebuild()


## Ground height at a world X/Z position (assuming the terrain isn't moved or
## rotated). Smoothly interpolated between vertices.
func height_at(x: float, z: float) -> float:
	if _heights.is_empty():
		return 0.0
	var half := size / 2.0
	# Convert world position to a (fractional) grid position.
	var gx := clampf(x + half, 0.0, size - 0.001)
	var gz := clampf(z + half, 0.0, size - 0.001)
	var ix := int(gx)
	var iz := int(gz)
	var fx := gx - ix
	var fz := gz - iz
	var n := _vertices_per_side
	# Blend the four surrounding vertices ("bilinear interpolation").
	var h00 := _heights[iz * n + ix]
	var h10 := _heights[iz * n + ix + 1]
	var h01 := _heights[(iz + 1) * n + ix]
	var h11 := _heights[(iz + 1) * n + ix + 1]
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz)


## Ask for a rebuild at the end of the frame. When several settings change at
## once (e.g. while the scene loads) this means we only rebuild once.
func _queue_rebuild() -> void:
	if not is_node_ready() or _rebuild_queued:
		return
	_rebuild_queued = true
	_rebuild.call_deferred()


func _rebuild() -> void:
	_rebuild_queued = false
	if noise == null:
		return
	_compute_heights()
	_build_mesh()
	_build_collision()


## The terrain's shape: height at a given world X/Z.
func _shape_height(x: float, z: float) -> float:
	# Hills. Noise gives roughly -0.5..0.5, so this is about +/- hill_height/2.
	var h := noise.get_noise_2d(x, z) * hill_height
	# Flatten towards the centre. smoothstep() goes smoothly from 0 to 1
	# between its first two arguments.
	var from_centre := Vector2(x, z).length()
	h *= smoothstep(flat_radius, flat_radius + flat_falloff, from_centre)
	# Raise the rim. Using the larger of |x| and |z| makes a square rim that
	# matches the square terrain. Noise varies its height so it looks natural.
	var half := size / 2.0
	var to_edge := maxf(absf(x), absf(z))
	var rim := smoothstep(half - rim_width, half, to_edge)
	h += rim * rim_height * (0.75 + noise.get_noise_2d(x * 2.0, z * 2.0))
	return h


func _compute_heights() -> void:
	_vertices_per_side = size + 1
	var n := _vertices_per_side
	var half := size / 2.0
	_heights.resize(n * n)
	for iz in n:
		for ix in n:
			_heights[iz * n + ix] = _shape_height(ix - half, iz - half)


func _build_mesh() -> void:
	var n := _vertices_per_side
	var half := size / 2.0

	# A second, finer noise for patches of drier grass.
	var patch_noise := FastNoiseLite.new()
	patch_noise.seed = noise.seed + 1
	patch_noise.frequency = 0.04

	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colours := PackedColorArray()
	vertices.resize(n * n)
	normals.resize(n * n)
	colours.resize(n * n)

	for iz in n:
		for ix in n:
			var i := iz * n + ix
			var h := _heights[i]
			vertices[i] = Vector3(ix - half, h, iz - half)

			# The normal (which way the surface faces) from the slope between
			# neighbouring vertices.
			var left := _heights[iz * n + maxi(ix - 1, 0)]
			var right := _heights[iz * n + mini(ix + 1, n - 1)]
			var back := _heights[maxi(iz - 1, 0) * n + ix]
			var front := _heights[mini(iz + 1, n - 1) * n + ix]
			var normal := Vector3(left - right, 2.0, back - front).normalized()
			normals[i] = normal

			# Colour. normal.y is 1 on flat ground, falling as it gets steeper.
			var steepness := 1.0 - normal.y
			var patchiness := smoothstep(-0.1, 0.3, patch_noise.get_noise_2d(ix, iz))
			var colour := grass_colour.lerp(dry_grass_colour, patchiness * 0.8)
			colour = colour.lerp(dirt_colour, smoothstep(0.04, 0.12, steepness))
			colour = colour.lerp(rock_colour, smoothstep(0.13, 0.25, steepness))
			colours[i] = colour

	# Two triangles per grid square.
	var indices := PackedInt32Array()
	for iz in n - 1:
		for ix in n - 1:
			var a := iz * n + ix
			var b := a + 1
			var c := a + n
			var d := c + 1
			indices.append_array([a, b, c, b, d, c])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colours
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.roughness = 1.0
	# Draw both sides, so we don't have to worry about which way round the
	# triangles are wound.
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	mesh.surface_set_material(0, material)

	if _mesh_instance == null:
		# Created in code and given no "owner", so it isn't saved into the
		# scene file.
		_mesh_instance = MeshInstance3D.new()
		add_child(_mesh_instance)
	_mesh_instance.mesh = mesh


func _build_collision() -> void:
	# A HeightMapShape3D is a grid of heights, 1 m apart, centred on the node.
	# It matches our mesh exactly and is far cheaper than a triangle mesh.
	var shape := HeightMapShape3D.new()
	shape.map_width = _vertices_per_side
	shape.map_depth = _vertices_per_side
	shape.map_data = _heights
	if _collision_shape == null:
		_collision_shape = CollisionShape3D.new()
		add_child(_collision_shape)
	_collision_shape.shape = shape
