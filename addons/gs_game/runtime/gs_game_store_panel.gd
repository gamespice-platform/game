class_name GSGameStorePanel
extends PanelContainer

## The site store in game: the player's balance, what they own, what they can buy with a Buy button, and a link to the store page. Plain controls, so any game's menu or HUD can parent it.
##
## Reads and buys as the signed-in player through GameSpice Auth's `GSAuthClient` (`get_app` / `post_app`); a game server never buys. Signed out, or after a failed read, the panel says so and offers Retry.

const CHANNEL := "game.store"
## The store as the player sees it: items, prices, wallet and what they own. Relative to the site's app API.
const FRONT_PATH := "store/front"
## Buys one item for the signed-in player.
const PURCHASE_PATH := "store/purchase"
## The registry service that holds the player's session (GameSpice Auth's GSAuthClient).
const AUTH_SERVICE := &"gs_auth_client"
const SIGNED_OUT := "Sign in to see your balance and buy."
const NO_STORE := "Join a server to see this game's store."
const WALLET_KEYS := {"POINTS": "points", "CREDITS": "credits", "APP_POINTS": "appPoints"}
const STORE_PATH := "/dashboard/store"
## The store owners ([code]app:<id>[/code], [code]server:<id>[/code]) that have a store page of their own.
const OWNER_KINDS: Array[String] = ["app", "server"]

## Emitted by the button with the address to open; a game that cannot open a browser listens instead.
signal store_requested(url: String)
signal owned_changed()
## A purchase went through; [param answer] is the site's (`purchase`, `replay`, `wallet`, `held`).
signal purchased(item_id: String, answer: Dictionary)

## Where "Get more" goes. Empty means this game's store page on the site this client signs in against.
var store_url: String = ""

## This game's app id on the site, for the store shown outside a server. Learnt from the first server's store; a game that knows its id may set it.
static var app_id: int = 0

# Idempotency keys of buys with no definite answer yet, by player and item. Static: the menu builds a new panel each time it opens, and a retry must not charge twice.
static var _pending: Dictionary = {}

var _owned: Array = []
var _offers: Array = []
## One entry per store read (the server's, then the game's): `{ref, open, wallet, labels}`.
var _stores: Array[Dictionary] = []
var _off_sale := 0
var _read_serial := 0
var _server_id := 0
var _error: String = ""
var _client: Object = null
var _player_key: String = ""
var _busy := false
var _list: VBoxContainer = null
var _shop: VBoxContainer = null
var _title: Label = null
var _balance: Label = null
var _status: Label = null
var _retry: Button = null
var _button: Button = null


## What the player owns from a `store/front` answer as `{id, key, name, kind, store}`, one per item; owned items no longer listed have no name and are left out.
static func owned_from(body: Dictionary) -> Array:
	var mine := _owned_ids(body)
	var out: Array = []
	for item: Dictionary in _items_of(body):
		var id := _int(item.get("id"))
		if mine.has(id):
			var _e := mine.erase(id)
			out.append({"id": str(id), "key": str(item.get("key", "")), "name": str(item.get("name", item.get("key", id))),
				"kind": str(item.get("kind", "")), "store": _ref_of(body)})
	return out


## What is for sale in a `store/front` answer as `{id, key, name, kind, price, currency, days, open, left, limit, held, owned, store}`; `left` is -1 without a stock, `limit` 0 without one, `days` the renewal period of a subscription.
static func offers_from(body: Dictionary) -> Array:
	var mine := _owned_ids(body)
	var held: Variant = body.get("held")
	var out: Array = []
	for item: Dictionary in _items_of(body):
		var id := _int(item.get("id"))
		out.append({"id": str(id), "key": str(item.get("key", "")), "name": str(item.get("name", item.get("key", id))),
			"kind": str(item.get("kind", "")), "price": _int(item.get("price")), "currency": str(item.get("currency", "")),
			"days": _int(item.get("periodDays")) if str(item.get("billing", "")) == "SUBSCRIPTION" else 0,
			"open": str(item.get("window", "open")) == "open", "left": _int(item.get("stockLeft"), -1), "limit": _int(item.get("maxPerPlayer")),
			"held": _int((held as Dictionary).get(str(id))) if held is Dictionary else 0, "owned": mine.has(id), "store": _ref_of(body)})
	return out


static func _items_of(body: Dictionary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var items: Variant = body.get("items")
	if items is Array:
		for item: Variant in items:
			if item is Dictionary and _int((item as Dictionary).get("id")) > 0:
				out.append(item)
	return out


static func _owned_ids(body: Dictionary) -> Dictionary:
	var out := {}
	var ids: Variant = body.get("owned")
	if ids is Array:
		for id: Variant in ids:
			out[_int(id)] = true
	var subs: Variant = body.get("subscribed")
	if subs is Array:
		for sub: Variant in subs:
			if sub is Dictionary:
				out[_int((sub as Dictionary).get("itemId"))] = true
	var _z := out.erase(0)
	return out


static func _ref_of(body: Dictionary) -> String:
	var owner_row: Variant = body.get("owner")
	return "%s:%d" % [str((owner_row as Dictionary).get("kind", "")), _int((owner_row as Dictionary).get("id"))] if owner_row is Dictionary else ""


# JSON numbers arrive as floats, and any field may be null.
static func _int(value: Variant, missing: int = 0) -> int:
	return int(value) if value is int or value is float else missing


## The store page of [param owner_ref] (`app:<id>` or `server:<id>`) on [param site]: `/dashboard/store/app/<id>` or `/dashboard/store/server/<id>`, else the store's front page. Empty when the site is not known.
static func store_url_for(site: String, owner_ref: String) -> String:
	if site == "":
		return ""
	var kind := owner_ref.get_slice(":", 0)
	var id := owner_ref.get_slice(":", 1) if owner_ref.contains(":") else ""
	if kind in OWNER_KINDS and id.is_valid_int() and int(id) > 0:
		return "%s%s/%s/%s" % [site, STORE_PATH, kind, id]
	return site + STORE_PATH


## Adds a "Store" page to a GameSpice Menu (located by duck typing: null or no `add_page` does nothing) that shows a fresh panel each time it opens. [param client_fn] returns the player's signed-in client (default: the registry's [constant AUTH_SERVICE]), [param server_fn] the id of the server being played (0 for none), [param player_key_fn] a key that keeps two players' unfinished buys apart. Returns the page, or null.
static func add_to_menu(menu: Object, player_key_fn: Callable, client_fn: Callable = Callable(), before: StringName = &"", server_fn: Callable = Callable()) -> Object:
	if menu == null or not menu.has_method(&"add_page"):
		return null
	var page_script: Script = (load("res://addons/gs_game/runtime/gs_game_store_entitlements.gd") as GDScript)._class_script("GSMenuPage")  # GSGameStoreEntitlements, loaded so the two parsers do not hold each other
	if page_script == null:
		return null
	var cache: Array = []
	var page: Object = page_script.call("make", &"store", "Store", "Your balance, what you own and what you can buy.")
	page.set("build", func(_kit: Object, body: Control) -> void:
		var panel := GSGameStorePanel.new()
		panel.set_owned(cache)
		body.add_child(panel)
		panel.owned_changed.connect(func() -> void: cache.assign(panel.owned()))
		var client: Object = client_fn.call() if client_fn.is_valid() else GSRegistry.get_service(AUTH_SERVICE)
		var key: String = str(player_key_fn.call()) if player_key_fn.is_valid() else ""
		await panel.refresh(client, key, int(server_fn.call()) if server_fn.is_valid() else 0))
	menu.call(&"add_page", page, before)
	return page


func _init() -> void:
	name = "StorePanel"
	custom_minimum_size = Vector2(260, 0)
	var col := VBoxContainer.new()
	col.add_theme_constant_override(&"separation", 6)
	add_child(col)
	_balance = Label.new()
	_balance.name = "Balance"
	col.add_child(_balance)
	_status = Label.new()
	_status.name = "Status"
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	col.add_child(_status)
	_retry = Button.new()
	_retry.name = "Retry"
	_retry.text = "Retry"
	_retry.pressed.connect(retry)
	col.add_child(_retry)
	_title = Label.new()
	col.add_child(_title)
	_list = VBoxContainer.new()
	col.add_child(_list)
	_shop = VBoxContainer.new()
	_shop.name = "Shop"
	col.add_child(_shop)
	_button = Button.new()
	_button.name = "GetMore"
	_button.text = "Get more in the store"
	_button.pressed.connect(open_store)
	col.add_child(_button)
	_rebuild()


## Replaces what is shown with [param items] (see [method owned_from]).
func set_owned(items: Array) -> void:
	_owned = items.duplicate()
	_rebuild()
	owned_changed.emit()


func owned() -> Array:
	return _owned


func is_owned(key: String) -> bool:
	for d: Variant in _owned:
		if str((d as Dictionary).get("key", "")) == key:
			return true
	return false


## {enabled, balance, label} from the last read: the game's own points when it has them, else site points. Empty before a read.
func points() -> Dictionary:
	for key: String in ["appPoints", "points"]:
		for store: Dictionary in _stores:
			if (store["wallet"] as Dictionary).get(key) != null:
				return {"enabled": true, "balance": _int(store["wallet"][key]), "label": _label(store, key)}
	return {}


func offers() -> Array:
	return _offers


## The message shown for the last failed read or purchase; empty when the last one worked.
func error_text() -> String:
	return _error


## Reads the store of [param server_id] and of its game as the player signed in on [param client] (`get_app`, GameSpice Auth's GSAuthClient); with no server, the store of [member app_id]. A failed read is returned, logged and shown with a Retry button, and leaves the list as it was. [param player_key] only keeps two players' unfinished buys apart.
func refresh(client: Object, player_key: String = "", server_id: int = 0) -> GSResult:
	_client = client
	_player_key = player_key
	_server_id = server_id
	_read_serial += 1
	var serial := _read_serial
	if client != null and client.has_signal(&"signed_in") and not client.is_connected(&"signed_in", _on_signed_in):
		var _c := client.connect(&"signed_in", _on_signed_in)
	if not _has_session():
		_stores.clear()
		_offers = []
		_off_sale = 0
		set_owned([])
		return _failed(GSResult.fail(GSError.CODE_AUTH, SIGNED_OUT), "session")
	var fronts: Array[Dictionary] = []
	var res: GSResult = await _read_front({"serverId": server_id} if server_id > 0 else ({"appId": app_id} if app_id > 0 else {}))
	if serial != _read_serial:
		return GSResult.fail(GSError.CODE_CANCELLED, "A newer read replaced this one.")
	if res.ok:
		fronts.append(res.value)
		var owner_row: Variant = (res.value as Dictionary).get("owner")
		var learnt := _int((owner_row as Dictionary).get("appId")) if owner_row is Dictionary else 0
		if learnt > 0:
			app_id = learnt
	if server_id > 0 and app_id > 0 and not (res.ok and _ref_of(res.value).begins_with("app:")):
		var game: GSResult = await _read_front({"appId": app_id})
		if serial != _read_serial:
			return GSResult.fail(GSError.CODE_CANCELLED, "A newer read replaced this one.")
		if game.ok:
			fronts.append(game.value)
		else:
			GSLog.warn(CHANNEL, "the game's own store is not readable", {"error": str(game.error)})
	if fronts.is_empty():
		if server_id <= 0 and app_id <= 0 and res.error.http_status == 422:
			return _failed(GSResult.fail(GSError.CODE_STATE, NO_STORE), "session")
		return _failed(res, "read")
	_error = ""
	_apply(fronts)
	return GSResult.success(_owned.size())


## Reads again with the last client, player and server; what the Retry button does.
func retry() -> void:
	if _client != null and is_instance_valid(_client):
		var _r: GSResult = await refresh(_client, _player_key, _server_id)


## Buys [param item_id] at the price shown, as the signed-in player (`post_app`). On success the item counts at once and [signal purchased] fires; a refusal (not enough points, sold out, price changed) is shown and returned. One purchase at a time.
func buy(item_id: String) -> GSResult:
	if _busy:
		return GSResult.fail(GSError.CODE_STATE, "A purchase is already running.")
	if not _has_session():
		return _failed(GSResult.fail(GSError.CODE_AUTH, SIGNED_OUT), "session")
	var offer := _offer(item_id)
	if offer.is_empty():
		return _failed(GSResult.fail(GSError.CODE_INVALID, "That item is not for sale here."), "buy")
	var pending := "%s|%s" % [_player_key, item_id]
	if not _pending.has(pending):
		_pending[pending] = Crypto.new().generate_random_bytes(16).hex_encode()
	_busy = true
	_rebuild()
	var res: GSResult = await _client.call("post_app", PURCHASE_PATH, {"itemId": int(item_id), "idemKey": _pending[pending],
		"price": offer["price"], "currency": offer["currency"]})
	_busy = false
	if not res.ok:
		var status := res.error.http_status
		if status >= 400 and status < 500 and not status in [408, 429]:
			var _e := _pending.erase(pending)
		if status in [404, 409]:
			var _r: GSResult = await refresh(_client, _player_key, _server_id)
		return _failed(res, "buy")
	var _done := _pending.erase(pending)
	var answer: Dictionary = res.value if res.value is Dictionary else {}
	_error = ""
	_bought(offer, answer)
	purchased.emit(item_id, answer)
	# Site points are shared, so a second store's wallet is out of date now.
	if _stores.size() > 1:
		var _r2: GSResult = await refresh(_client, _player_key, _server_id)
	return GSResult.success(answer)


func _bought(offer: Dictionary, answer: Dictionary) -> void:
	var wallet: Variant = answer.get("wallet")
	for store: Dictionary in _stores:
		if wallet is Dictionary and store["ref"] == offer["store"]:
			for key: Variant in wallet:
				if wallet[key] != null:
					store["wallet"][key] = wallet[key]
	# The panel may have been re-read while the purchase ran; mark the offer it shows now.
	for o: Dictionary in _offers:
		if o["id"] == offer["id"]:
			o["held"] = _int(answer.get("held"), int(o["held"]) + 1)
			o["owned"] = true
	if not _owned.any(func(d: Dictionary) -> bool: return str(d.get("id", "")) == offer["id"]):
		_owned.append({"id": offer["id"], "key": offer["key"], "name": offer["name"], "kind": offer["kind"], "store": offer["store"]})
	_rebuild()
	owned_changed.emit()


func _on_signed_in(_identity: Variant = null) -> void:
	await retry()


# A client without is_signed_in (a web game token) is asked; the site's answer decides.
func _has_session() -> bool:
	if _client == null or not is_instance_valid(_client) or not _client.has_method("get_app") or not _client.has_method("post_app"):
		return false
	return not _client.has_method("is_signed_in") or bool(_client.call("is_signed_in"))


func _read_front(query: Dictionary) -> GSResult:
	var res: GSResult = await _client.call("get_app", FRONT_PATH, query)
	if res.ok and not res.value is Dictionary:
		return GSResult.fail(GSError.CODE_INVALID, "The store answer is not an object.")
	return res


func _apply(fronts: Array[Dictionary]) -> void:
	_stores.clear()
	_offers = []
	_off_sale = 0
	var all: Array = []
	for body: Dictionary in fronts:
		var wallet: Variant = body.get("wallet")
		var labels: Variant = body.get("labels")
		var open: Variant = body.get("availability")
		_stores.append({"ref": _ref_of(body), "open": not open is Dictionary or (open as Dictionary).get("open") != false,
			"wallet": (wallet as Dictionary).duplicate() if wallet is Dictionary else {}, "labels": labels if labels is Dictionary else {}})
		var listed := owned_from(body)
		_off_sale += _owned_ids(body).size() - listed.size()
		all.append_array(listed)
		_offers.append_array(offers_from(body))
	set_owned(all)


func _offer(item_id: String) -> Dictionary:
	for o: Dictionary in _offers:
		if o["id"] == item_id:
			return o
	return {}


func _store_of(ref: String) -> Dictionary:
	for store: Dictionary in _stores:
		if store["ref"] == ref:
			return store
	return {"ref": ref, "open": false, "wallet": {}, "labels": {}}


func _label(store: Dictionary, wallet_key: String) -> String:
	var label := str((store["labels"] as Dictionary).get(wallet_key, ""))
	return label if label != "" and label != "<null>" else "points"


func _failed(res: GSResult, what: String) -> GSResult:
	GSLog.warn(CHANNEL, "store panel %s failed" % what, {"error": str(res.error)})
	var msg := res.error.message if res.error != null else "unknown error"
	match what:
		"buy":
			_error = "Could not buy: %s" % msg
		"session":
			_error = msg
		_:
			_error = "The store is unavailable: %s" % msg
	_rebuild()
	return res


## The address "Get more" opens: [member store_url], else the page of the store shown, on the sign-in site.
func resolved_store_url() -> String:
	if store_url != "":
		return store_url
	return store_url_for(GSGameAvatarContent.default_site_url(), str(_stores[0]["ref"]) if not _stores.is_empty() else "")


## The sign-in site's store page; empty when the site is not known. Shared with the loadout menu's locked items.
static func default_store_url() -> String:
	var site := GSGameAvatarContent.default_site_url()
	return site + STORE_PATH if site != "" else ""


func open_store() -> void:
	var url := resolved_store_url()
	if url == "":
		return
	store_requested.emit(url)
	if store_requested.get_connections().size() == 0:
		OS.shell_open(url)


func _rebuild() -> void:
	if _list == null:
		return
	for c: Node in _list.get_children():
		c.queue_free()
		_list.remove_child(c)
	for c: Node in _shop.get_children():
		c.queue_free()
		_shop.remove_child(c)
	var balance := _balance_text()
	_balance.visible = balance != ""
	_balance.text = balance
	_status.visible = _error != ""
	_status.text = _error
	_retry.visible = _error != "" and _client != null
	_title.text = "Store items you own (%d)" % (_owned.size() + _off_sale)
	if _owned.is_empty() and _off_sale == 0:
		_line(_list, "You own nothing from this store yet." if _error == "" else "Nothing to show until the store answers.")
	for d: Dictionary in _owned:
		_line(_list, "%s  [%s]" % [str(d["name"]), str(d["kind"])] if str(d["kind"]) != "" else str(d["name"]))
	if _off_sale > 0:
		_line(_list, "%d no longer on sale" % _off_sale)
	if not _stores.is_empty() and not _stores.any(func(store: Dictionary) -> bool: return store["open"]):
		_line(_shop, "This store is closed right now.")
	var buyable := _offers.filter(func(o: Dictionary) -> bool: return _store_of(o["store"])["open"] and _may_buy_another(o))
	if not buyable.is_empty():
		_line(_shop, "Buy")
	for o: Dictionary in buyable:
		var buy_button := Button.new()
		buy_button.name = "Buy_%s" % o["id"]
		buy_button.text = _offer_text(o)
		buy_button.disabled = _busy or not o["open"] or int(o["left"]) == 0 or not _affordable(o)
		var _c := buy_button.pressed.connect(buy.bind(o["id"]))
		_shop.add_child(buy_button)
	_button.visible = resolved_store_url() != ""


func _line(parent: Control, text: String) -> void:
	var label := Label.new()
	label.text = text
	parent.add_child(label)


# The site decides; this only hides what it would refuse. An owned item with room under its limit can be bought again.
func _may_buy_another(o: Dictionary) -> bool:
	if o["owned"] and int(o["days"]) > 0:
		return false
	return int(o["limit"]) <= 0 or maxi(int(o["held"]), 1 if o["owned"] else 0) < int(o["limit"])


func _affordable(o: Dictionary) -> bool:
	var balance: Variant = (_store_of(o["store"])["wallet"] as Dictionary).get(WALLET_KEYS.get(o["currency"], ""))
	return balance != null and _int(balance) >= int(o["price"])


func _offer_text(o: Dictionary) -> String:
	var text := "%s  %d %s" % [o["name"], o["price"], _label(_store_of(o["store"]), WALLET_KEYS.get(o["currency"], ""))]
	if int(o["days"]) > 0:
		text += " every %d days" % o["days"]
	if not o["open"]:
		text += "  (soon)"
	elif int(o["left"]) == 0:
		text += "  (sold out)"
	return text


# Only the balances something here is priced in; with nothing for sale, the one points() answers.
func _balance_text() -> String:
	var parts: PackedStringArray = []
	for o: Dictionary in _offers:
		var store := _store_of(o["store"])
		var key: String = WALLET_KEYS.get(o["currency"], "")
		var part := "%d %s" % [_int((store["wallet"] as Dictionary).get(key)), _label(store, key)]
		if (store["wallet"] as Dictionary).get(key) != null and not parts.has(part):
			parts.append(part)
	var shown := points()
	if parts.is_empty() and not shown.is_empty():
		parts.append("%d %s" % [shown["balance"], shown["label"]])
	return "Balance: %s" % ", ".join(parts) if not parts.is_empty() else ""
