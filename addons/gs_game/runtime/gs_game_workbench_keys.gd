extends RefCounted

## The workbench's keys: the toggle action's default, and F8 as a second way in.


## Gives [param action] the semicolon unless something (GameSpice Menu's bindings) already registered it.
static func ensure(action: StringName) -> void:
	if InputMap.has_action(action):
		return
	InputMap.add_action(action)
	var key := InputEventKey.new()
	key.physical_keycode = KEY_SEMICOLON
	InputMap.action_add_event(action, key)


## Whether [param event] opens or closes the workbench: [param action], or F8 unless the game bound F8 to something of its own.
static func is_toggle(event: InputEvent, action: StringName) -> bool:
	var key := event as InputEventKey
	if key == null:
		return false
	if key.is_action_pressed(action, false, true):
		return true
	if not key.pressed or key.echo or (key.physical_keycode != KEY_F8 and key.keycode != KEY_F8) or key.get_modifiers_mask() != 0:
		return false
	for name: StringName in InputMap.get_actions():
		if name != action and not String(name).begins_with("ui_") and InputMap.event_is_action(key, name, true):
			return false
	return true
