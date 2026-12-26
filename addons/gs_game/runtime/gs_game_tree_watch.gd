extends RefCounted

## Calls back for the few nodes an owner asks for as they enter the tree. GameSpice Sim's [code]GSSimTreeWatch[/code] filters the
## thousands a map load adds; [method over] answers null without it, and the owner connects [code]node_added[/code] itself.

const WATCH_CLASS := &"GSSimTreeWatch"

## Off: every owner filters in script (the parity suites).
static var native := true


## A running watch for nodes of [param classes], in [param groups] or with a script of [param scripts] (global class names), held by
## the caller until it ends. Null when [param owner] overrides one of [param hooks] over [param base], or off the tree.
static func over(owner: Node, base: Script, hooks: PackedStringArray, system: String, classes: PackedStringArray, groups: PackedStringArray, scripts: PackedStringArray, added: Callable) -> Object:
	if not native or not owner.is_inside_tree() or not ClassDB.class_exists(WATCH_CLASS) or GSNativeHooks.overridden(owner, base, hooks, system):
		return null
	var watch: Object = ClassDB.instantiate(WATCH_CLASS)
	watch.call(&"watch", owner.get_tree(), classes, groups, scripts, added, Callable())
	return watch
