class_name GSGameAvatarActionRelay
extends GSSimAvatarRelay

## The server half of avatar actions: checks a client's request and tells every peer.
## Refused when the id is not one the peer has equipped, when it asked less than
## [member min_interval_sec] ago, or when [member veto_fn] says no.

const CHANNEL := "game.avatar_action"

## The site's BUILTIN_AVATAR_ACTIONS ids: what anybody may play before equipping anything.
const STARTER_IDS: PackedStringArray = ["wave", "point", "thumbs_up", "nod", "shrug", "cheer", "dance",
	"clap", "bow", "sit", "salute", "arms_crossed", "hands_on_hips"]

const NET_META := &"gs_avatar_action_relay"

var min_interval_sec: float = 0.6

## func(peer_id: int) -> Variant: an Array of equipped ids, or null for the starter set.
var equipped_fn: Callable = Callable()

## func(peer_id: int, id: String) -> bool: true refuses the action.
var veto_fn: Callable = Callable()

## The server-read loadouts; built by [method serve], a child of the manager.
var loadouts: GSGameAvatarLoadouts = null

## Milliseconds; replaced by a suite.
var now_fn: Callable = Callable(Time, &"get_ticks_msec")

## func(peer_id: int) -> Variant: where the player stands (Vector3), or null when unknown. Default: the first entity
## GameSpice Net says they own. A game whose players are not replicated entities sets it.
var position_fn: Callable = Callable()

## A player who got this far from where a looping action began has ended it, as their figure does by itself.
var move_tolerance: float = 0.1

var _net: GSNetManager = null
var _action_type: Script = GSGameAvatarActionMessage
var _starter_ids: PackedStringArray = STARTER_IDS
var _last: Dictionary = {}
## peer id -> [the relayed message, where they stood]: the looping action a late joiner is told of.
var _playing: Dictionary = {}


## Registers the type on [param net], answers requests and stores itself as [constant NET_META].
## [param game] may define `_avatar_actions_equipped(peer)` and `_avatar_action_veto(peer, id)`;
## a game not on [GSGameModule] passes its GameSpice Server as [param server] and its [GSGameRoster] as [param roster].
static func serve(net: GSNetManager, game: Object = null, server: Object = null,
		roster: Object = null) -> GSResult:
	var made := GSGameAvatarActionMessage.register(net)
	if not made.ok:
		return made
	var relay := GSGameAvatarActionRelay.new()
	relay._net = net
	if game != null and game.has_method(&"_avatar_actions_equipped"):
		relay.equipped_fn = Callable(game, &"_avatar_actions_equipped")
	if game != null and game.has_method(&"_avatar_action_veto"):
		relay.veto_fn = Callable(game, &"_avatar_action_veto")
	var _on := net.messages.on(GSGameAvatarActionMessage.NAME, relay._on_message)
	var _ask := net.messages.on(GSGameAvatarLoadoutAsk.NAME, relay._on_ask)
	relay.loadouts = GSGameAvatarLoadouts.new()
	relay.loadouts.name = "AvatarLoadouts"
	relay.loadouts.net = net
	relay.loadouts.relay = relay
	relay.loadouts.server = server
	if roster != null and roster.has_method(&"follow"):
		roster.call(&"follow", relay.loadouts)
	net.add_child(relay.loadouts)
	net.set_meta(NET_META, relay)
	if game is Node and not game is GSGameModule and game.has_method(&"add_cvar") and &"console" in game:
		GSGameModuleWiring.advertise_site_id(game as Node, GSGameAvatarContent.own_server_id)
	return GSResult.success(relay)


## The loadouts [method serve] built on [param net], or null. A server that is not on
## [GSGameModule] calls `add_peer(peer)` / `remove_peer(peer)` on it as players join and leave.
static func loadouts_of(net: GSNetManager) -> GSGameAvatarLoadouts:
	var relay: Variant = net.get_meta(NET_META, null) if net != null else null
	return (relay as GSGameAvatarActionRelay).loadouts if relay is GSGameAvatarActionRelay else null
