extends RefCounted

## Puts a refused key on screen: a [GSGameWorkbench]'s `denied` and a [GSGameMapEditMode]'s `refused` reach the player as a notice, never only a log line. [GSGameClient] adopts every one that enters the tree (and those already in it when it wires), so a game writes nothing; a game with its own HUD line sets [member GSGameClient.notice_fn]. Preloaded by [GSGameClientPointer], no class_name.

const WORKBENCH_GROUP := &"gs_workbench"
const MAP_EDIT_GROUP := &"gs_map_edit"
## The classes [method adopt] takes, for a watch that asks only for them.
const CLASSES: PackedStringArray = ["GSGameWorkbench", "GSGameMapEditMode"]


## Connects every workbench and map editor already in the tree to [param c].
static func wire(c: Node) -> void:
	if not c.is_inside_tree():
		return
	for group: StringName in [WORKBENCH_GROUP, MAP_EDIT_GROUP]:
		for node: Node in c.get_tree().get_nodes_in_group(group):
			adopt(node, c)


## Connects [param node]'s refusal signal to [method say] on [param c], once per client. Anything else is ignored.
static func adopt(node: Node, c: Node) -> void:
	var sig := &""
	if node is GSGameWorkbench:
		sig = &"denied"
	elif node is GSGameMapEditMode:
		sig = &"refused"
	else:
		return
	var mark := StringName("gs_notice_to_%d" % c.get_instance_id())
	if node.has_meta(mark):
		return
	node.set_meta(mark, true)
	# A lambda, not a bound static: two clients' bound Callables compare equal and the second connect is refused.
	node.connect(sig, func(reason: String) -> void:
		if is_instance_valid(c):
			say(c, reason))


## Shows [param text] to the player: [member GSGameClient.notice_fn] when the game set one, else the menu's toast, else the chat's notice line. True when something drew it.
static func say(c: Node, text: String) -> bool:
	if text.is_empty():
		return false
	var fn: Callable = c.get(&"notice_fn")
	if fn.is_valid():
		fn.call(text)
		return true
	for target: Variant in [c.get(&"menu"), c.get(&"chat")]:
		if target == null or not is_instance_valid(target):
			continue
		var o: Object = target
		for method: StringName in [&"toast", &"notice"]:
			if o.has_method(method):
				o.call(method, text)
				return true
	GSLog.warn("game.client", "nowhere to show a notice", {"text": text})
	return false
