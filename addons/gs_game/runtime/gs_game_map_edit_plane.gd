class_name GSGameMapEditPlane
extends GSSimMapEditPlane
## Lets the map editor work in a 2D game: a transparent SubViewport over the screen holds the editor's 3D markers, seen through an orthographic camera that follows the game's Camera2D, so a click lands where the 2D cursor is. Points live on the plane z = 0 as (x, -y, 0): 2D y grows downward, the plane's up is +y. Convert a game's own positions with [method to_plane] and [method from_plane].

const CAMERA_HEIGHT := 50.0

## Callable() -> Camera2D the game is drawn through.
var camera2d_fn: Callable = Callable()
var camera: Camera3D = null
var content: Node3D = null
## The editor node whose children are the markers; they are scaled up with the view so a pixel-scale 2D game still sees them (see [method gizmo_scale]).
var gizmo_host: Node3D = null
var _viewport: SubViewport = null
var _layer: CanvasLayer = null


static func to_plane(p: Vector2) -> Vector3:
	return Vector3(p.x, -p.y, 0.0)


static func from_plane(p: Vector3) -> Vector2:
	return Vector2(p.x, -p.y)


## The point of the plane under a ray from a camera looking along -z; {} when it runs parallel or away.
static func ray(from: Vector3, dir: Vector3) -> Dictionary:
	if absf(dir.z) < 0.0001:
		return {}
	var t := -from.z / dir.z
	if t < 0.0:
		return {}
	return {"position": from + dir * t, "normal": Vector3.BACK}


## The orthographic view that shows [param extent] 2D units of height centred on [param centre]: its position and size.
static func view_of(centre: Vector2, extent: float) -> Dictionary:
	return {"position": Vector3(centre.x, -centre.y, CAMERA_HEIGHT), "size": maxf(extent, 0.001)}


func _ready() -> void:
	_layer = CanvasLayer.new()
	_layer.layer = 110
	var container := SubViewportContainer.new()
	container.stretch = true
	container.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_viewport = SubViewport.new()
	_viewport.transparent_bg = true
	_viewport.own_world_3d = true
	_viewport.handle_input_locally = true
	camera = Camera3D.new()
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.far = CAMERA_HEIGHT * 2.0
	content = Node3D.new()
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-30.0, 0.0, 0.0)
	_viewport.add_child(camera)
	_viewport.add_child(light)
	_viewport.add_child(content)
	container.add_child(_viewport)
	_layer.add_child(container)
	add_child(_layer)
	follow()


## How much the editor's markers (about 2 units tall) grow for a view [param extent] units tall: they stay about 6 percent of the screen, never below their own size.
static func gizmo_scale(extent: float) -> float:
	return maxf(1.0, extent / 30.0)
