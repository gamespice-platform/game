extends Node3D

const Look := preload("gs_game_map_edit_look.gd")

## The world-doc editor's selection marker: a solid ring on the ground and a beam up through the selected item, drawn over the level (no depth test) in [member color], so the selection reads at 1080p and through walls. GameSpice Spawn's check view draws the item itself in thin lines; this only says which one is selected. Moved by [method show_at] on each edit, never per frame.

## Ring and beam colour: the theme's text colour like the selected label, apart from every team, state and point colour.
@export var color := Look.new().colour(&"text", 0.9)
## Ring radius in metres (outer edge).
@export var ring_radius := 0.7
## Beam height in metres.
@export var beam_height := 2.4

var _ring: MeshInstance3D = null
var _beam: MeshInstance3D = null


func _ready() -> void:
	name = "WorldEditMarker"
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = true
	mat.render_priority = 1
	mat.albedo_color = color
	var torus := TorusMesh.new()
	torus.outer_radius = ring_radius
	torus.inner_radius = ring_radius * 0.8
	torus.rings = 32
	torus.ring_segments = 8
	_ring = MeshInstance3D.new()
	_ring.mesh = torus
	_ring.material_override = mat
	_ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_ring.position.y = 0.05
	add_child(_ring)
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.035
	cyl.bottom_radius = 0.035
	cyl.height = beam_height
	cyl.radial_segments = 8
	_beam = MeshInstance3D.new()
	_beam.mesh = cyl
	_beam.material_override = mat
	_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_beam.position.y = beam_height * 0.5
	add_child(_beam)
	visible = false


## Puts the marker at [param at]; [param on] false hides it.
func show_at(at: Vector3, on: bool) -> void:
	visible = on
	if on:
		position = at
