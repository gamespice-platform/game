class_name GSGameShaderWarm
extends RefCounted

## The boot-cover world shader warm-up for a game that draws converted (lightmapped) maps, moved out of Fatal Contact: GameSpice
## Map's world and prop shaders compiled one a frame under the cover (the first world material otherwise held one frame 85 ms on
## staging02, the first textured prop 89 ms). [GSGameClient] runs [method start] when [member GSGameClient.use_world_shader_warm] is
## on; a client that times the warm itself (Fatal Contact, while its map builds) awaits [method warm_world_async].
## The lightmap shader group is armed by [GSGameClient] itself ([member GSGameClient.arm_shader_group]).

const CHANNEL := "game.client.shaders"
## The gate reason held while the world shaders compile.
const HOLD := &"world_shaders"
const SURFACES_SCRIPT := "res://addons/gs_map/surfaces/gs_map_surfaces.gd"
const PROPS_SCRIPT := "res://addons/gs_map/bsp/gs_map_bsp_mesh.gd"


## Compiles GameSpice Map's world shaders, then its prop shaders, one a frame of [param tree]. False at once without GameSpice Map
## or headless (nothing is drawn). Reports [constant GSLoadProgress.SHADERS] (world, then props) for the busy bar. A second call returns as soon as gs-map's own once-only guard says so.
static func warm_world_async(tree: SceneTree) -> bool:
	if GSPlatform.is_headless() or tree == null or not ResourceLoader.exists(SURFACES_SCRIPT):
		return false
	var surfaces := load(SURFACES_SCRIPT) as Script
	if surfaces == null:
		return false
	var props: Script = load(PROPS_SCRIPT) as Script if ResourceLoader.exists(PROPS_SCRIPT) else null
	var steps := 2 if props != null else 1
	GSLoadProgress.report(GSLoadProgress.SHADERS, 0, steps)
	await surfaces.call(&"warm_shaders_async", tree)
	if props != null:
		GSLoadProgress.report(GSLoadProgress.SHADERS, 1, steps)
		await props.call(&"warm_prop_shaders_async", tree)
	GSLoadProgress.finish(GSLoadProgress.SHADERS)
	return true


## [method warm_world_async] under [param gate], held as [constant HOLD] while the shaders compile if it is still closed. Fire and forget.
static func start(parent: Node, gate: GSLoadGate) -> void:
	if parent == null or GSPlatform.is_headless():
		return
	var held := gate != null and is_instance_valid(gate) and not gate.is_open()
	if held:
		gate.hold(HOLD, "Preparing shaders")
	var began := Time.get_ticks_msec()
	var warmed: bool = await warm_world_async(parent.get_tree())
	if held and is_instance_valid(gate):
		gate.release(HOLD)
	if warmed:
		GSLog.debug(CHANNEL, "world shaders warmed", {"msec": Time.get_ticks_msec() - began})
