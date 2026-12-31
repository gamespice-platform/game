class_name GSGameNetLink
extends GSSimGameNetLink

## The five remote calls a game's own wire needs, on one node that exists on both ends. A game subclasses this and sets [member channel]; nothing else.
## Godot refuses an RPC unless both ends declare the same `@rpc` set and routes it by NODE PATH: one script on both ends, the node named the same under a same-named parent ([GSServer] and [GSClientLink], both `Server`). Place it with [GSGameLink].
## Getting it wrong is no error: a client connects, goes quiet, and is timed out for not authenticating. `@rpc` annotations are inherited, so a subclass on both ends keeps the set identical by construction.

const _Perf := preload("res://addons/gs_game/runtime/gs_game_profiler.gd")

## The ordered state channel: snapshots, events, input, requests. Kept apart from voice so fifty packets a second never sit behind a chat line.
const CHANNEL_STATE := 1
## Voice gets a channel to itself.
const CHANNEL_VOICE := 2

## The log channel, set by the subclass (for example `"ph.link"`).
var channel: String = "link"
## The game's bridge: `send_chat`, `receive_snapshot`, `receive_event`, `receive_input`, `receive_request`, `receive_voice`.
var bridge: Node = null
## Whether this end is the authority; refuses an obviously misrouted call early.
var is_server: bool = false
## Where calls go instead of onto the network: `func(method: StringName, peer_id: int, payload: PackedByteArray)`, `method` one of `snapshot`, `event`, `input`, `request` or `voice`.
## A test seam: `headless_net` puts a server and a client in one process with a lossy loopback, since a real socket never reproduces the same loss twice. Unset in every real deployment.
var loopback: Callable = Callable()

var _transport_log: Script = GSLog
var _transport_profiler: Script = _Perf
var _fc_transport: bool = false
var _was_live: bool = false

var snapshots_sent: int = 0
var snapshots_received: int = 0
var events_sent: int = 0
var events_received: int = 0
var inputs_sent: int = 0
var inputs_received: int = 0
var requests_sent: int = 0
var requests_received: int = 0
var voice_sent: int = 0
var voice_received: int = 0


@rpc` set and routes it by NODE PATH: one script on both ends, the node named the same under a same-named parent ([GSServer] and [GSClientLink], both `Server`). Place it with [GSGameLink].
## Getting it wrong is no error: a client connects, goes quiet, and is timed out for not authenticating. `@rpc` annotations are inherited, so a subclass on both ends keeps the set identical by construction.

const _Perf := preload("res://addons/gs_game/runtime/gs_game_profiler.gd")

## The ordered state channel: snapshots, events, input, requests. Kept apart from voice so fifty packets a second never sit behind a chat line.
const CHANNEL_STATE := 1
## Voice gets a channel to itself.
const CHANNEL_VOICE := 2

## The log channel, set by the subclass (for example `"ph.link"`).
var channel: String = "link"
## The game's bridge: `send_chat`, `receive_snapshot`, `receive_event`, `receive_input`, `receive_request`, `receive_voice`.
var bridge: Node = null
## Whether this end is the authority; refuses an obviously misrouted call early.
var is_server: bool = false
## Where calls go instead of onto the network: `func(method: StringName, peer_id: int, payload: PackedByteArray)`, `method` one of `snapshot`, `event`, `input`, `request` or `voice`.
## A test seam: `headless_net` puts a server and a client in one process with a lossy loopback, since a real socket never reproduces the same loss twice. Unset in every real deployment.
var loopback: Callable = Callable()

var _transport_log: Script = GSLog
var _transport_profiler: Script = _Perf
var _fc_transport: bool = false
var _was_live: bool = false

var snapshots_sent: int = 0
var snapshots_received: int = 0
var events_sent: int = 0
var events_received: int = 0
var inputs_sent: int = 0
var inputs_received: int = 0
var requests_sent: int = 0
var requests_received: int = 0
var voice_sent: int = 0
var voice_received: int = 0


## One routed chat line, to one peer. An EVENT on this game's own wire, not gs-server's chat manager: [GSChatRouter] has the rules, and a second path would be a second rule set.
func send_chat(peer_id: int, wire: Dictionary) -> void:
	if bridge != null:
		bridge.send_chat(peer_id, wire)


@rpc("authority", "unreliable", "call_remote", CHANNEL_STATE)
func _net_snapshot(payload: PackedByteArray) -> void:
	ingest(&"snapshot", payload)


@rpc("authority", "reliable", "call_remote", CHANNEL_STATE)
func _net_event(payload: PackedByteArray) -> void:
	ingest(&"event", payload)


@rpc("any_peer", "unreliable", "call_remote", CHANNEL_STATE)
func _net_client_input(payload: PackedByteArray) -> void:
	ingest(&"input", payload)


@rpc("any_peer", "reliable", "call_remote", CHANNEL_STATE)
func _net_request(payload: PackedByteArray) -> void:
	ingest(&"request", payload)


@rpc("any_peer", "unreliable", "call_remote", CHANNEL_VOICE)
func _net_voice(payload: PackedByteArray) -> void:
	ingest(&"voice", payload)


## What this end has done, for a test or a console.
func describe() -> Dictionary:
	return {
		"server": is_server,
		"snapshots": [snapshots_sent, snapshots_received],
		"events": [events_sent, events_received],
		"inputs": [inputs_sent, inputs_received],
		"requests": [requests_sent, requests_received],
		"voice": [voice_sent, voice_received],
	}


## [method describe] as lines.
func describe_lines() -> PackedStringArray:
	return PackedStringArray([
		"link       %s" % ("server" if is_server else "client"),
		"snapshots  %d sent, %d received" % [snapshots_sent, snapshots_received],
		"events     %d sent, %d received" % [events_sent, events_received],
		"inputs     %d sent, %d received" % [inputs_sent, inputs_received],
		"requests   %d sent, %d received" % [requests_sent, requests_received],
		"voice      %d sent, %d received" % [voice_sent, voice_received],
	])
