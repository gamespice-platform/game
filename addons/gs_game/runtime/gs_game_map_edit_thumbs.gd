extends SubViewport

## Palette pictures of props: one small off-screen world that renders one prop at a time, filling each texture it handed out. Nothing renders headless or while [method set_running] is off. No class_name.

const EDGE := 96
const FROM := Vector3(0.7, 0.6, 1.0)

var catalogue: GSGamePropCatalogue = null

var _icons: Dictionary[String, ImageTexture] = {}
var _queue: Array[String] = []
var _camera: Camera3D = null
var _busy := false
var _running := true


func _init() -> void:
	size = Vector2i(EDGE, EDGE)
	own_world_3d = true
	transparent_bg = true
	render_target_update_mode = SubViewport.UPDATE_DISABLED


func _ready() -> void:
	_camera = Camera3D.new()
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	add_child(_camera)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-45.0, 30.0, 0.0)
	add_child(sun)
	var fill := DirectionalLight3D.new()
	fill.rotation_degrees = Vector3(-20.0, -120.0, 0.0)
	fill.light_energy = 0.5
	add_child(fill)


## The texture for [param prop]: blank now, painted when its turn comes.
func icon(prop: String) -> ImageTexture:
	if not _icons.has(prop):
		_icons[prop] = ImageTexture.create_from_image(Image.create_empty(EDGE, EDGE, false, Image.FORMAT_RGBA8))
		_queue.append(prop)
	return _icons[prop]


func set_running(on: bool) -> void:
	_running = on


func waiting() -> int:
	return _queue.size()


## The box of every mesh under [param node], seen through [param at].
static func bounds(node: Node, at: Transform3D) -> AABB:
	var out := AABB()
	var mi := node as MeshInstance3D
	if mi != null and mi.mesh != null:
		out = at * mi.mesh.get_aabb()
	for child in node.get_children():
		var box := bounds(child, at * (child as Node3D).transform if child is Node3D else at)
		if box.has_surface():
			out = out.merge(box) if out.has_surface() else box
	return out


func _process(_delta: float) -> void:
	if _busy or not _running or _queue.is_empty() or _camera == null or DisplayServer.get_name() == "headless":
		return
	_render(_queue.pop_front())


func _render(prop: String) -> void:
	var node := catalogue.instance(prop)
	if node == null:
		return
	_busy = true
	add_child(node)
	var box := bounds(node, node.transform)
	var reach := maxf(box.size.length(), 0.05)
	_camera.size = reach * 1.05
	_camera.far = reach * 8.0
	_camera.position = box.get_center() + FROM.normalized() * reach * 2.0
	_camera.look_at(box.get_center())
	render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	var image := get_texture().get_image()
	if image != null and not image.is_empty():
		image.convert(Image.FORMAT_RGBA8)
		_icons[prop].set_image(image)
	remove_child(node)
	node.free()
	_busy = false
