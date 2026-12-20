class_name GSGameServerSettings
extends RefCounted

## Every live server setting (console cvar) as workbench sets, so moderators and admins see all of them, not a hand-picked few.
## Cvars are grouped by their name prefix (`sv_`, `mp_`, `bot_`, ...) into kinds `server_<prefix>`. The cvars that decide who may
## do what (protected, needs-permission, cheat, secrets, the workbench's own) go to kind [constant ADMIN_KIND], which needs
## [constant ADMIN_FLAG]; the rest need only the ordinary edit flag (`cvar`, a moderator's). Values apply live through
## [method GSGameWorkbench.bind_cvar_set] and persist with the workbench's Save.

const KIND_PREFIX := "server_"
const ADMIN_KIND := "server_admin"
const MISC_KIND := "server_misc"
const ADMIN_FLAG := "root"
const HTTP_CVAR := "sv_workbench_http"
const HTTP_ALLOWED_CVAR := "sv_workbench_http_allowed"
const HTTP_PORT_CVAR := "sv_workbench_http_port"
## The web interface's port when neither cfg/server.yml (`workbench.port`) nor the cvar names one.
const HTTP_DEFAULT_PORT := 8790
const SECRET_WORDS := ["password", "rcon", "token", "secret", "workbench", "admin", "auth"]


## Registers the web-interface cvars (on by default; the admin may forbid the interface with `sv_workbench_http_allowed 0`).
static func ensure_cvars(console: GSConsole) -> void:
	if console.find_cvar(HTTP_CVAR) == null:
		var _a := console.cvar(HTTP_CVAR, "1", "Serve the workbench web interface (0 off, 1 on); needs sv_workbench_http_allowed", GSConVar.FLAG_ARCHIVE).with_range(0, 1)
	if console.find_cvar(HTTP_ALLOWED_CVAR) == null:
		var _b := console.cvar(HTTP_ALLOWED_CVAR, "1", "Allow the workbench web interface at all (0 forbids it and hides its controls)", GSConVar.FLAG_ARCHIVE).with_range(0, 1)
	if console.find_cvar(HTTP_PORT_CVAR) == null:
		var _c := console.cvar(HTTP_PORT_CVAR, str(HTTP_DEFAULT_PORT), "Port of the workbench web interface (0 picks a free port; a port in use falls back to a free one); applies when the interface starts", GSConVar.FLAG_ARCHIVE).with_range(0, 65535)


## "int" | "bool" | "float" | "string", from the cvar's default and range.
static func type_of(c: GSConVar) -> String:
	var d := c.default_value
	if d == "true" or d == "false" or (c.has_min and c.has_max and c.min_value == 0.0 and c.max_value == 1.0 and d.is_valid_int()):
		return "bool"
	if d.is_valid_int():
		return "int"
	if d.is_valid_float():
		return "float"
	return "string"


## True when [param c] belongs on the admin page.
static func is_admin(c: GSConVar) -> bool:
	if c.has_flag(GSConVar.FLAG_PROTECTED) or c.has_flag(GSConVar.FLAG_NEEDS_PERMISSION) or c.has_flag(GSConVar.FLAG_CHEAT):
		return true
	var n := c.name.to_lower()
	for w: String in SECRET_WORDS:
		if n.contains(w):
			return true
	return false


## {kind: {"label": String, "admin": bool, "types": {cvar: type}}} for every cvar of [param console] that can change live,
## minus the names in [param skip].
static func plan(console: GSConsole, skip: Dictionary = {}) -> Dictionary:
	var by_prefix := {}
	var admin := {}
	for name: String in console.cvar_names():
		var c := console.find_cvar(name)
		if c == null or skip.has(name) or c.has_flag(GSConVar.FLAG_HIDDEN) or c.has_flag(GSConVar.FLAG_CLIENT_ONLY) or c.has_flag(GSConVar.FLAG_STARTUP_ONLY):
			continue
		if is_admin(c):
			admin[name] = type_of(c)
			continue
		var prefix := _prefix(name)
		if not by_prefix.has(prefix):
			by_prefix[prefix] = {}
		(by_prefix[prefix] as Dictionary)[name] = type_of(c)
	var out := {}
	var misc := {}
	var prefixes: Array = by_prefix.keys()
	prefixes.sort()
	for prefix: String in prefixes:
		var types: Dictionary = by_prefix[prefix]
		if types.size() < 2:
			misc.merge(types)
		else:
			out[KIND_PREFIX + prefix] = {"label": "Server: %s settings" % prefix, "admin": false, "types": types}
	if not misc.is_empty():
		out[MISC_KIND] = {"label": "Server: other settings", "admin": false, "types": misc}
	if not admin.is_empty():
		out[ADMIN_KIND] = {"label": "Server: admin settings (admins only)", "admin": true, "types": admin}
	return out


static func _prefix(name: String) -> String:
	var head := name.get_slice("_", 0).to_lower()
	var clean := ""
	for ch in head:
		if (ch >= "a" and ch <= "z") or (ch >= "0" and ch <= "9"):
			clean += ch
	return clean if not clean.is_empty() else "misc"


## Adds every planned set to [param wb] (bound live to the cvars). Value: {kind: flag required} for the kinds that need more than the ordinary edit flag.
static func install(wb: GSGameWorkbench, console: GSConsole, runtime: Object, skip: Dictionary = {}) -> Dictionary:
	ensure_cvars(console)
	var gated := {}
	var made_plan := plan(console, skip)
	for kind: String in made_plan:
		var entry: Dictionary = made_plan[kind]
		var made := GSGameWorkbench.cvar_set(console, entry["types"], kind, "gs_server")
		if made == null:
			continue
		GSGameWorkbench.bind_cvar_set(made, runtime, console)
		wb.add_set(made, str(entry["label"]))
		if bool(entry["admin"]):
			gated[kind] = ADMIN_FLAG
	return gated
