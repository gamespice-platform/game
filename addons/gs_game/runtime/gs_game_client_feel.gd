class_name GSGameClientFeel
extends RefCounted

## The combat-feel driver of [GSGameClient]; the client keeps the state.


static func add(c: Node, feel: GSGameCombatFeel, crosshair: Control, arsenal_fn: Callable, camera_fn: Callable) -> void:
	c._feel = feel
	c._feel_crosshair = crosshair
	c._feel_arsenal_fn = arsenal_fn
	c._feel_camera_fn = camera_fn
	if c.link != null:
		feel.follow_cvars(c.link)
	if c.console != null:
		var _bound := feel.bind_console(c.console, crosshair)
