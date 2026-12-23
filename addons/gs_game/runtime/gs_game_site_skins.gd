extends RefCounted
## The site's avatar skins on a one-slot kit figure, as gs-user-avatar documents. A game passes its schema id and stock count:
## `stock_avatar_fn = Skins.stock_avatar.bind(SCHEMA_ID)`, `avatar_translate_fn = Skins.from_site.bind(SCHEMA_ID)`.
## Data only, and gs-user-avatar is loaded by path: a game without it loads this file and gets null.

const AVATAR_PATH := "res://addons/gs_user_avatar/core/gs_avatar.gd"
const SCHEMA_PATH := "res://addons/gs_user_avatar/core/gs_avatar_schema.gd"
const SLOT_PATH := "res://addons/gs_user_avatar/core/gs_avatar_slot.gd"
const PART_PATH := "res://addons/gs_user_avatar/core/gs_avatar_part.gd"
const SLOT_SKIN := &"skin"
## The kit's eighteen people. The first [constant STOCK_COUNT] are the ones a player with no avatar is drawn from.
const SKINS: Array[StringName] = [
	&"skin_a", &"skin_b", &"skin_c", &"skin_e", &"skin_f", &"skin_k",
	&"skin_d", &"skin_g", &"skin_h", &"skin_i", &"skin_j", &"skin_l",
	&"skin_m", &"skin_n", &"skin_o", &"skin_p", &"skin_q", &"skin_r",
]
const STOCK_COUNT := 6


## The atlas of each of [constant SKINS] in [param dir] (`.../Textures`), in the same order.
static func atlases(dir: String) -> Array[String]:
	var out: Array[String] = []
	for id in SKINS:
		out.append("%s/texture-%s.png" % [dir.trim_suffix("/"), String(id).trim_prefix("skin_")])
	return out


## A GSAvatarSchema with one required "Person" slot, every part free.
static func schema(schema_id: StringName) -> Resource:
	if not ResourceLoader.exists(SCHEMA_PATH):
		return null
	var s: Resource = (load(SCHEMA_PATH) as GDScript).new()
	s.set(&"id", schema_id)
	s.set(&"version", 1)
	var skin: Resource = (load(SLOT_PATH) as GDScript).new()
	skin.set(&"id", SLOT_SKIN)
	skin.set(&"display_name", "Person")
	skin.set(&"required", true)
	skin.set(&"default_part", SKINS[0])
	(s.get(&"slots") as Array).append(skin)
	for id in SKINS:
		var part: Resource = (load(PART_PATH) as GDScript).new()
		part.set(&"id", id)
		part.set(&"slot", SLOT_SKIN)
		part.set(&"display_name", "Person %s" % String(id).trim_prefix("skin_").to_upper())
		part.set(&"free", true)
		part.set(&"colour_channels", 0)
		(s.get(&"parts") as Array).append(part)
	return s


static func stock_index(player_id: StringName, stock_count: int = STOCK_COUNT) -> int:
	return int(hash(String(player_id)) & 0x7fffffff) % clampi(stock_count, 1, SKINS.size())


## The avatar a player with none of their own wears: the skin their id hashes to.
static func stock_avatar(player_id: StringName, schema_id: StringName, stock_count: int = STOCK_COUNT) -> Resource:
	return _make(schema_id, SKINS[stock_index(player_id, stock_count)])


## Which of [constant SKINS] a document of [param schema_id] asks for, or -1.
static func skin_index(avatar: Resource, schema_id: StringName) -> int:
	if avatar == null or avatar.get(&"schema_id") != schema_id:
		return -1
	return SKINS.find(avatar.call(&"part_in", SLOT_SKIN))


## A member's site avatar as one of the kit's people: the skin of their top. Null for a skin the kit
## lacks or a document that is not the site's. See `GSPlatformIdentity.avatar_translate_fn`.
static func from_site(foreign: Resource, schema_id: StringName) -> Resource:
	var letter := site_letter(foreign, &"top")
	var skin := StringName("skin_%s" % letter)
	if letter == "" or not SKINS.has(skin):
		return null
	return _make(schema_id, skin)


## The letter of the site's skin in [param slot] of its `builtin` document, or "". The site files a
## part as `<slot>.<option>` (`top.skin-k`); a bare `skin-k` is read too.
static func site_letter(foreign: Resource, slot: StringName) -> String:
	if foreign == null or foreign.get(&"schema_id") != &"builtin":
		return ""
	var part := String(foreign.call(&"part_in", slot)).trim_prefix(String(slot) + ".")
	if part.length() != 6 or not part.begins_with("skin-"):
		return ""
	var letter := part.substr(5, 1)
	return letter if letter >= "a" and letter <= "r" else ""


static func _make(schema_id: StringName, skin: StringName) -> Resource:
	if not ResourceLoader.exists(AVATAR_PATH):
		return null
	var avatar: Resource = (load(AVATAR_PATH) as GDScript).call(&"make", schema_id)
	avatar.call(&"set_part", SLOT_SKIN, skin)
	return avatar
