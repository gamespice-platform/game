extends RefCounted

## Where the world-doc editor writes its patch, and the patch it writes: the edits file a maps repo commits beside the world ([code]worlds/<id>/<id>.edits.json[/code], GameSpice Spawn's `GSSpawnWorldPatch`). An exported build cannot write into its own `res://`, so it writes under [constant USER_ROOT] instead and says where. Merging keeps the file's earlier ops before this session's; the result is applied to the world as it was read and must give no error, else nothing is written.

const USER_ROOT := "user://world_edits"


## The edits file for [param world_path]: beside it, or under [constant USER_ROOT] when [param world_path] is in a read-only `res://`.
static func target_path(patch_script: Script, world_path: String, map_id: String) -> String:
	var beside: String = patch_script.call(&"path_for", world_path)
	if world_path.begins_with("res://") and OS.has_feature("template"):
		return "%s/%s/%s" % [USER_ROOT, map_id, beside.get_file()]
	return beside


## The patch to write: this session's [param session] ops after the ops of [param earlier] (the file as it was), unless [param replace]. Applied to a copy of [param raw_world] (the world json as read, before the earlier edits) it must give no error: `{ok, patch, error}`.
static func merged(patch_script: Script, raw_world: Dictionary, earlier: Dictionary, session: Dictionary, replace: bool) -> Dictionary:
	var patch := session.duplicate(true)
	if not replace and not earlier.is_empty():
		var ops: Array = (earlier.get("ops", []) as Array).duplicate(true)
		ops.append_array(session.get("ops", []) as Array)
		patch["ops"] = ops
	var trial := raw_world.duplicate(true)
	var res: Dictionary = patch_script.call(&"apply", trial, patch)
	var errors: PackedStringArray = res.get("errors", PackedStringArray())
	if not errors.is_empty():
		return {"ok": false, "patch": patch, "error": "the edits do not apply to the world: %s" % "; ".join(errors)}
	return {"ok": true, "patch": patch, "error": ""}


## Writes [param patch] to [param path] (making its folder). Returns "" or the reason it could not.
static func write(patch_script: Script, path: String, patch: Dictionary) -> String:
	var dir := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(dir):
		var made := DirAccess.make_dir_recursive_absolute(dir)
		if made != OK:
			return "cannot make %s (%s)" % [dir, error_string(made)]
	var err: Error = patch_script.call(&"save_file", path, patch)
	if err != OK:
		return "cannot write %s (%s)" % [path, error_string(err)]
	return ""
