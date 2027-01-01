class_name GSGamePropCatalogue
extends RefCounted

## The props a map editor can place: every scene in the installed asset folders, by id. Nothing is loaded until a prop is used.
##
## An id is the file's path under its folder without the extension (`crate`, `food/barrel`), so a layer names no path and a server can only make a client load what that client has installed. [method add_catalogue] takes a GameSpice Props GSPropCatalogue as well.

const DEFAULT_DIRS := ["res://addons/gs_map/props"]
const EXTENSIONS := ["glb", "gltf", "tscn", "scn"]

## id -> {id, name, category, path, scale}
var _props: Dictionary = {}
var _scenes: Dictionary = {}


## A catalogue of [param dirs]; earlier folders win an id. A missing folder is skipped.
static func make(dirs: Array = DEFAULT_DIRS) -> GSGamePropCatalogue:
	var c := GSGamePropCatalogue.new()
	for dir: String in dirs:
		c.add_dir(dir)
	return c


func add_dir(root: String) -> int:
	return _scan(root.trim_suffix("/"), "")


## Adds the props of a GSPropCatalogue (duck-typed: `props`, each with id, display_name, category, scene_path and meta).
func add_catalogue(catalogue: Object) -> int:
	var n := 0
	var defs: Variant = catalogue.get("props") if catalogue != null else null
	var all: Array = (defs as Dictionary).values() if defs is Dictionary else (defs as Array if defs is Array else [])
	for def: Variant in all:
		if not (def is Object):
			continue
		var meta: Variant = (def as Object).get("meta")
		var extra: Dictionary = meta if meta is Dictionary else {}
		var path := str((def as Object).get("scene_path"))
		if path.is_empty() or path == "<null>":
			path = str(extra.get("model", ""))
		if _add(str((def as Object).get("id")), str((def as Object).get("display_name")), str((def as Object).get("category")), path, float(extra.get("model_scale", 1.0))):
			n += 1
	return n


func size() -> int:
	return _props.size()


func has(id: String) -> bool:
	return _props.has(id)


## `{id, name, category, path, scale}`, or empty.
func entry(id: String) -> Dictionary:
	return (_props.get(id, {}) as Dictionary).duplicate()


func categories() -> PackedStringArray:
	var seen := {}
	for id: String in _props:
		seen[_props[id]["category"]] = true
	var out := PackedStringArray(seen.keys())
	out.sort()
	return out


## The props whose id, name or category contains [param text], in [param category] ("" is any), by id.
func search(text: String = "", category: String = "") -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var ids := _props.keys()
	ids.sort()
	var want := text.strip_edges().to_lower()
	for id: String in ids:
		var e: Dictionary = _props[id]
		if not category.is_empty() and str(e["category"]) != category:
			continue
		if want.is_empty() or ("%s %s %s" % [id, e["name"], e["category"]]).to_lower().contains(want):
			out.append(e.duplicate())
	return out


## The prop's scene, kept once loaded; null when it is unknown or does not load.
# hot-script: rules runs on a request, a roster change or a map load. Per-tick work here: WRITE IT IN RUST.
func scene(id: String) -> PackedScene:
	if not _scenes.has(id):
		var path := str((_props.get(id, {}) as Dictionary).get("path", ""))
		_scenes[id] = load(path) as PackedScene if not path.is_empty() and ResourceLoader.exists(path) else null
	return _scenes[id]


## A new visual of the prop for a palette preview or a ghost; null when it has none. The caller frees it.
func instance(id: String) -> Node3D:
	var packed := scene(id)
	if packed == null:
		return null
	var made := packed.instantiate()
	var node := made as Node3D
	if node == null:
		made.free()
		return null
	node.scale *= float((_props[id] as Dictionary)["scale"])
	return node


func _scan(root: String, sub: String) -> int:
	var n := 0
	var here := root.path_join(sub) if not sub.is_empty() else root
	# ResourceLoader lists an exported build's remapped files under their own names; DirAccess does not.
	for file in ResourceLoader.list_directory(here):
		var rel := sub.path_join(file) if not sub.is_empty() else file
		if file.ends_with("/"):
			n += _scan(root, rel.trim_suffix("/"))
		elif EXTENSIONS.has(file.get_extension().to_lower()):
			var id := rel.get_basename()
			if _add(id, file.get_basename().replace("_", " ").replace("-", " ").capitalize(), sub if not sub.is_empty() else "general", root.path_join(rel), 1.0):
				n += 1
	return n


func _add(id: String, label: String, category: String, path: String, model_scale: float) -> bool:
	if _props.has(id) or path.is_empty() or not GSGameMapLayer.is_safe_id(id):
		return false
	_props[id] = {"id": id, "name": label, "category": category if not category.is_empty() else "general", "path": path, "scale": model_scale}
	return true
