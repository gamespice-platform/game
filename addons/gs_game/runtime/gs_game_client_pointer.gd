class_name GSGameClientPointer
extends GSSimGameClientPointer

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
