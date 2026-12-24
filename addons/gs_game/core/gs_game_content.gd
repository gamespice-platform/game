class_name GSGameContent
extends RefCounted

## The map packs a SERVER names for the running game, fetched and found on the disk.
##
## The server names them, not the game, because a game's `game.yml` is replaced by each release's. Packs are fetched here (via GameSpice Cloud's `ensure`, idempotent) since GameSpice Server does not fetch them; [method ensure_one] fetches one on a map change. Everything is duck-typed, so a missing GameSpice Server or GameSpice Cloud gives an empty list, not a parse error.

const CHANNEL := "game.content"

## The service GameSpice Cloud registers its client under.
const CLOUD_SERVICE := &"gs_cloud_client"


## The pack keys (`<owner>/<name>@<version>`) the server names for the running game's maps,
## the server-only dependencies after them. Empty when nothing is named or the server
## predates the fields.
static func map_keys(server: Object, with_server_dependencies := true) -> PackedStringArray:
	var out := PackedStringArray()
	var games: Object = server.get("games") if server != null else null

	if games == null:
		return out

	var getters := ["current_maps"]

	if with_server_dependencies:
		getters.append("current_server_dependencies")

	for getter in getters:
		if not games.has_method(getter):
			continue

		for key: String in games.call(getter):
			if not out.has(key):
				out.append(key)

	return out


## Where packs signed before the dot -> gs rename mount: the root is in the signed manifest, so it never changes.
const LEGACY_MOUNT_ROOT := "res://dot_cloud/"  # pack-paths: host


## Where a pack key mounts: `res://gs_cloud/<id>/<version>`, or the same path under [constant LEGACY_MOUNT_ROOT] when that is
## where it is. gs-cloud's mount_prefix_for, spelled out so this file does not need GameSpice Cloud to parse.
static func mount_of(key: String) -> String:
	var at := key.rfind("@")
	var id := key.substr(0, at) if at > 0 else key
	var version := key.substr(at + 1) if at > 0 else ""
	return mounted_root("res://gs_cloud/%s/%s" % [id, version if version != "" else "0.0.0"])


## [param prefix] (`res://gs_cloud/<id>/<version>`), or its twin under [constant LEGACY_MOUNT_ROOT] when only that one is mounted.
static func mounted_root(prefix: String) -> String:
	if DirAccess.dir_exists_absolute(prefix):
		return prefix
	var legacy := prefix.replace("res://gs_cloud/", LEGACY_MOUNT_ROOT)
	return legacy if DirAccess.dir_exists_absolute(legacy) else prefix


## Fetches and mounts one pack by key. Succeeds at once when it is already mounted, and
## fails with the reason when there is no content client or the origin refuses it.
static func ensure_one(key: String) -> GSResult:
	var cloud: Object = GSRegistry.get_service(CLOUD_SERVICE)

	if cloud == null or not cloud.has_method("ensure"):
		return GSResult.fail(
			GSError.CODE_STATE,
			"There is no content client to fetch %s with." % key,
			"a build without gs-cloud plays only the maps in its own tree"
		)

	var at := key.rfind("@")

	if at <= 0:
		return GSResult.fail(GSError.CODE_INVALID, "A map pack is <owner>/<name>@<version>.", key)

	var got: Variant = await cloud.call("ensure", StringName(key.substr(0, at)), key.substr(at + 1))

	if not (got is GSResult):
		return GSResult.fail(GSError.CODE_INTERNAL, "The content client answered with something else.")

	return got


## Every map pack the server names, fetched, as `<mount>/<subdir>` directories that exist.
## A pack that cannot be fetched is logged and left out: one missing map is a map nobody
## can change to, not a game that will not load.
static func map_dirs(server: Object, subdir: String, with_server_dependencies := true) -> PackedStringArray:
	var out := PackedStringArray()

	for key in map_keys(server, with_server_dependencies):
		var root := mount_of(key)

		if not DirAccess.dir_exists_absolute(root):
			var got: GSResult = await ensure_one(key)

			if not got.ok:
				GSLog.warn(CHANNEL, "a map pack the server names could not be fetched", {
					"pack": key, "why": str(got.error),
				})
				continue
			root = mount_of(key)

		var dir := root.path_join(subdir) if subdir != "" else root

		if DirAccess.dir_exists_absolute(dir):
			out.append(dir)
		else:
			GSLog.warn(CHANNEL, "a map pack has nothing where this game looks for maps", {
				"pack": key, "looked_in": subdir,
			})

	return out
