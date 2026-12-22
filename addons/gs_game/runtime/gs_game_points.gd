extends RefCounted

## App points for any GSGameModule: a reporter is built when this server has an app id and a signing
## key (`user://app_points.json`, `GS_POINTS_*`, `--points-*`), and nothing otherwise.

const CHANNEL := "game.points"
const CONFIG_PATH := "user://app_points.json"
const NODE_NAME := "AppPointsReporter"
const REPORTER_PATH := "res://addons/gs_achievements/net/gs_points_reporter.gd"
const CONFIG_SCRIPT_PATH := "res://addons/gs_achievements/net/gs_points_reporter_config.gd"


## The reporter added under [param module], or null while events are off.
static func attach(module: Node, config_path: String = CONFIG_PATH) -> Node:
	if not ResourceLoader.exists(REPORTER_PATH) or not ResourceLoader.exists(CONFIG_SCRIPT_PATH):
		return null
	var config: Resource = (load(CONFIG_SCRIPT_PATH) as GDScript).new()
	var loaded: GSResult = config.call(&"load_layered", config_path if FileAccess.file_exists(config_path) else "")
	if int(config.get(&"app_id")) <= 0 and str(config.get(&"private_key_path")).strip_edges() == "" \
			and str(config.get(&"private_key_pem")).strip_edges() == "":
		return null
	if not loaded.ok:
		GSLog.result(CHANNEL, "app points events are off: the points config is invalid", loaded)
		return null
	var reporter: Node = (load(REPORTER_PATH) as GDScript).new()
	reporter.name = NODE_NAME
	module.add_child(reporter)
	var configured: GSResult = reporter.call(&"configure", config)
	if not configured.ok:
		# configure logged why.
		module.remove_child(reporter)
		reporter.queue_free()
		return null
	return reporter


## The key the backbone issued the player on [param session] for this app, or "" for a guest and a bot.
static func key_of(session: GSClientSession) -> String:
	var identity: Variant = session.identity if session != null else null
	var claims: Variant = (identity as Object).get("claims") if identity is Object else null
	return str((claims as Dictionary).get("scoped_key", "")) if claims is Dictionary else ""


## Files [param event_key] under the key the backbone issued the player on [param session].
static func report(reporter: Node, session: GSClientSession, event_key: String, count: int, meta: Dictionary) -> GSResult:
	if reporter == null:
		return GSResult.fail(GSError.CODE_STATE, "App points events are off.")
	var key := key_of(session)
	if key == "":
		return GSResult.fail(GSError.CODE_STATE, "This player has no platform key.")
	return reporter.call(&"report", key, event_key, count, meta)
