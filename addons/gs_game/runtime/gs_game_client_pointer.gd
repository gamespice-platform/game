class_name GSGameClientPointer
extends RefCounted

## Holds [GSGameClient]'s pointer for nodes in the [code]gs_pointer_modal[/code] group (GameSpice UI's ballot) while their [code]pointer_mode_changed(on)[/code] says they freed the mouse. Duck-typed by group and signal, so this names nothing in GameSpice UI. It also hands every node entering the tree to gs_game_client_notice.gd, which puts a refused workbench or map-editor key on screen.

const _Notice := preload("res://addons/gs_game/runtime/gs_game_client_notice.gd")
const _TreeWatch := preload("res://addons/gs_game/runtime/gs_game_tree_watch.gd")


static func wire(c: Node) -> void:
	if not c.is_inside_tree():
		return
	var tree := c.get_tree()
	watch_tree(c, &"modals", [], ["gs_pointer_modal"], _Notice.CLASSES, c._on_node_added)
	for node in tree.get_nodes_in_group(&"gs_pointer_modal"):
		adopt(node, c)
	_Notice.wire(c)


## Calls [param added], a method of [param c], for the nodes asked for as they enter the tree, once per [param use]. Without the native
## watch it hears of every node, so it checks what it is given.
# native-twin: GSSimTreeWatch.watch
static func watch_tree(c: Node, use: StringName, classes: PackedStringArray, groups: PackedStringArray, scripts: PackedStringArray, added: Callable) -> void:
	var tree := c.get_tree()
	if c._tree_watches.has(use) or tree.node_added.is_connected(added):
		return
	var watch := _TreeWatch.over(c, GSGameClient, [added.get_method()], "client %s" % use, classes, groups, scripts, added)
	if watch != null:
		c._tree_watches[use] = watch
	else:
		tree.node_added.connect(added)


static func adopt(node: Node, c) -> void:
	_Notice.adopt(node, c)
	if not node.is_in_group(&"gs_pointer_modal") or not node.has_signal(&"pointer_mode_changed"):
		return
	# A bound static Callable compares equal across clients: connect would refuse the second, so a lambda.
	var mark := StringName("gs_pointer_held_by_%d" % c.get_instance_id())
	if node.has_meta(mark):
		return
	node.set_meta(mark, true)
	node.connect(&"pointer_mode_changed", func(on: bool) -> void: on_mode_changed(on, c, node))
	node.tree_exiting.connect(c.release_pointer.bind(node))
	if node.has_method(&"is_pointer_mode") and bool(node.call(&"is_pointer_mode")):
		c.hold_pointer(node)


static func on_mode_changed(on: bool, c, node: Node) -> void:
	if not is_instance_valid(c):
		return
	if on:
		c.hold_pointer(node)
	else:
		c.release_pointer(node)


static func escape_frees(c: Node, event: InputEvent) -> bool:
	if not c.escape_releases_pointer or not c.capture_pointer or not c._set_up or c.gate_only:
		return false
	var key := event as InputEventKey
	if key == null or not key.pressed or key.echo or key.physical_keycode != KEY_ESCAPE:
		return false
	if not c._pointer_captured() or c.is_menu_open() or c._chat_typing() or c._busy():
		return false
	c._free_pointer()
	return true


static func click_captures(c: Node, event: InputEvent) -> void:
	if not c.capture_pointer or not c._set_up or c.gate_only:
		return
	var click := event as InputEventMouseButton
	if click == null or not click.pressed or Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		return
	if c.is_menu_open() or c._chat_typing() or c._busy() or not c.is_shown() or not c._pointer_wanted():
		return
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


## The menu opened or closed: frees the mouse, or captures it again where a browser allows.
static func menu_state(c: Node, any_open: bool) -> void:
	c._menu_open = any_open
	if c.capture_pointer:
		if any_open:
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		elif not GSPlatform.is_web() and not c._busy() and c._pointer_wanted():
			# A browser refuses a capture that is not a click; _unhandled_input takes it.
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	c.menu_state_changed.emit(any_open)
	c._refresh_blocked()
