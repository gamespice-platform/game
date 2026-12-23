extends RefCounted

## The cvar half of [GSGameWorkbench]'s cvar sets: read a cvar, write one, and keep a runtime's edits flowing into them.


static func value_of(c: GSConVar, type: String) -> Variant:
	match type:
		"int":
			return c.get_int()
		"bool":
			return c.get_bool()
		"float":
			return c.get_float()
	return c.get_string()


static func push(console: GSConsole, name: String, value: Variant, channel: String) -> bool:
	var text := ("1" if value else "0") if value is bool else str(value)
	var res := console.set_cvar(name, text)
	if not res.ok:
		GSLog.warn(channel, "cvar refused the workbench value", {"cvar": name, "value": text, "error": res.error.message})
	return res.ok


## Follows [param runtime]'s edits of [param set]'s file [param id] into [param console]; [param pushed] is the last value given to each cvar.
static func follow(runtime: GSProfileRuntime, set: GSProfileSet, id: String, console: GSConsole, pushed: Dictionary, channel: String) -> void:
	# One static method for every set, not a lambda each: a game's statics can keep the runtime to exit, and the engine corrupts its heap freeing a lambda that outlives its script. The list, because connect() ignores bound arguments and refuses the same method twice.
	var follows: Array = runtime.get_meta(&"cvar_sets", [])
	if follows.is_empty():
		runtime.set_meta(&"cvar_sets", follows)
		runtime.profile_changed.connect(_on_changed.bind(follows))
	follows.append({"set": set, "id": id, "console": console, "pushed": pushed, "channel": channel})


static func _on_changed(kind: String, id: String, _rev: int, follows: Array) -> void:
	for f: Dictionary in follows:
		var set: GSProfileSet = f["set"]
		# A runtime can outlive a console; passing a freed one on would end the loop and stop every later set following.
		if kind != set.rel_path or id != f["id"] or not is_instance_valid(f["console"]):
			continue
		var now := set.load_profile(id)
		if not now.ok:
			continue
		var values: Dictionary = (now.value as GSProfile).values
		var pushed: Dictionary = f["pushed"]
		# Only what this edit moved: a cvar changed at the console since is left alone.
		for name: String in pushed:
			if values.has(name) and str(values[name]) != str(pushed[name]):
				pushed[name] = values[name]
				push(f["console"], name, values[name], f["channel"])
