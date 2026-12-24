class_name GSGameShadowRules
extends RefCounted

## Two sun shadow cost rules for a client: props smaller than a size cast no sun shadow, and the sun is drawn in a chosen number of cascades (each cascade draws every caster again; a small prop's shadow is a draw call nobody reads: zombie-zone zs_verystill, 3006 draws to 1782).
## A game sets its values with [method set_game_defaults]; `cl_prop_shadow_min` and `cl_shadow_splits` override them (-1 keeps the game's; 0 is the old behaviour). `r_sun_shadow_splits` still caps the cascades afterwards.
## Sun distance is GameSpice Lighting's (`GSLightProfile.sun_shadow_distance`); world chunk shadows are GameSpice Map's.

const CHANNEL := "gs.game.shadow_rules"
const PROP_CVAR := "cl_prop_shadow_min"
const SPLITS_CVAR := "cl_shadow_splits"
const _RenderQuality := preload("res://addons/gs_game/runtime/gs_game_render_quality.gd")
const _Vis := preload("res://addons/gs_game/runtime/gs_game_client_vis.gd")

## The game's own values: metres under which a prop casts no sun shadow, and sun cascades (0: leave the sun).
static var game_prop_min := 0.0
static var game_splits := 0
## The cvars: -1 keeps the game's value, 0 is the old behaviour, else the value.
static var prop_min_cvar := -1.0
static var splits_cvar := -1


## Sets the game's own values (its config); the cvars still win when set.
static func set_game_defaults(prop_min_m: float, sun_splits: int) -> void:
	game_prop_min = maxf(prop_min_m, 0.0)
	game_splits = maxi(sun_splits, 0)


## Metres under which a prop casts no sun shadow now (0: every prop casts).
static func prop_min() -> float:
	return game_prop_min if prop_min_cvar < 0.0 else prop_min_cvar


## Sun cascades now (0: the sun keeps its own mode).
static func splits() -> int:
	return game_splits if splits_cvar < 0 else splits_cvar


## The DirectionalLight3D mode for [param n] cascades: 1 orthogonal, 2 two splits, more four (the engine's most).
static func mode_for(n: int) -> DirectionalLight3D.ShadowMode:
	if n <= 1:
		return DirectionalLight3D.SHADOW_ORTHOGONAL
	return DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS if n == 2 else DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS


## Turns off the sun shadow of every shadow-casting geometry under [param props] (in the tree) whose longest world side is under [method prop_min]; call once a map's props are built; returns how many.
## A MultiMeshInstance3D is measured by its largest instance, not the box round all of them, so a batch of small props is cut like single ones.
static func trim_props(props: Node) -> int:
	var limit := prop_min()
	if props == null or limit <= 0.0:
		return 0
	var cut := 0
	for g: Node in props.find_children("*", "GeometryInstance3D", true, false):
		var geometry := g as GeometryInstance3D
		if geometry.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_ON:
			continue
		if longest_side(geometry) < limit:
			geometry.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			cut += 1
	GSLog.debug(CHANNEL, "small prop shadows off", {"props": cut, "under_m": limit})
	return cut


## The longest world side of [param geometry]; of a MultiMeshInstance3D, its largest instance's
## (an empty batch is 0). Load-time only: it walks every instance.
static func longest_side(geometry: GeometryInstance3D) -> float:
	var batch := geometry as MultiMeshInstance3D
	if batch != null and batch.multimesh != null and batch.multimesh.mesh != null:
		var multi := batch.multimesh
		var local := multi.mesh.get_aabb()
		var frame := batch.global_transform
		var longest := 0.0
		for i in range(multi.instance_count):
			var s := (frame * multi.get_instance_transform(i) * local).size
			longest = maxf(longest, maxf(s.x, maxf(s.y, s.z)))
		return longest
	var size := (geometry.global_transform * geometry.get_aabb()).size
	return maxf(size.x, maxf(size.y, size.z))


## Sets [param sun]'s cascades to [method splits]; nothing at 0.
static func apply_splits(sun: DirectionalLight3D) -> void:
	var n := splits()
	if n > 0 and is_instance_valid(sun):
		sun.directional_shadow_mode = mode_for(n)


## For a sun just added to the tree (GSGameClient's node_added): its cascades, then the render quality cap, deferred.
static func sun_added(sun: DirectionalLight3D) -> void:
	if splits() > 0:
		_for_live_sun.call_deferred(sun.get_instance_id(), apply_splits)
	if float(_RenderQuality.values[&"r_shadow_distance"]) > 0.0 or float(_RenderQuality.values[&"r_sun_shadow_splits"]) > 0.0:
		_for_live_sun.call_deferred(sun.get_instance_id(), _RenderQuality.cap_sun)


## Calls [param change] with the sun of instance [param id], unless it is gone: a map swapped in the same frame frees its
## sun first, and a deferred call holding the freed object itself is an engine error.
static func _for_live_sun(id: int, change: Callable) -> void:
	var sun := instance_from_id(id) as DirectionalLight3D
	if sun != null:
		change.call(sun)


## Re-applies the cascades, then the render quality cap, to every sun under [param root] (after a cvar change).
static func reapply(root: Node) -> void:
	if root == null:
		return
	for n: Node in root.find_children("*", "DirectionalLight3D", true, false):
		var sun := n as DirectionalLight3D
		apply_splits(sun)
		_RenderQuality.cap_sun(sun)


## Validates and stores a cvar value; a GSResult. Below 0 is the game's own; no upper limit (over 4 draws 4).
static func set_cvar(name: String, v: Variant) -> GSResult:
	var s := str(v)
	if not s.is_valid_float():
		return GSResult.fail(GSError.CODE_INVALID, "%s takes a number (-1 is the game's own, 0 the old behaviour)" % name)
	var f := s.to_float()
	if name == PROP_CVAR:
		prop_min_cvar = -1.0 if f < 0.0 else f
		return GSResult.success(prop_min_cvar)
	splits_cvar = -1 if f < 0.0 else int(f)
	return GSResult.success(splits_cvar)


## Reads `--cl_prop_shadow_min=` and `--cl_shadow_splits=` from the user arguments.
static func apply_cmdline() -> void:
	for a: String in OS.get_cmdline_user_args():
		for n: String in [PROP_CVAR, SPLITS_CVAR]:
			if a.begins_with("--%s=" % n):
				var r := set_cvar(n, a.get_slice("=", 1))
				if not r.ok:
					GSLog.warn(CHANNEL, "bad command line value", {"arg": a})


## Adds both cvars to the client console of [param c] (a GSGameClient) unless the game owns them.
static func add_console_vars(c: Node) -> void:
	var local: Object = _Vis.local_source(c, StringName(PROP_CVAR))
	if local == null:
		return
	local.call(&"add_var", PROP_CVAR, "Props whose longest side is under this many metres cast no sun shadow, read when a map's props are built: -1 the game's own, 0 every prop casts",
		func() -> Variant: return prop_min_cvar,
		func(v: Variant) -> Variant: return set_cvar(PROP_CVAR, v))
	local.call(&"add_var", SPLITS_CVAR, "Sun shadow cascades (1, 2, 4; each redraws its casters): -1 the game's own, 0 the sun's own mode. r_sun_shadow_splits still caps it",
		func() -> Variant: return splits_cvar,
		func(v: Variant) -> Variant:
			var res := set_cvar(SPLITS_CVAR, v)
			if res.ok and c.is_inside_tree():
				reapply(c.get_tree().root)
			return res)
