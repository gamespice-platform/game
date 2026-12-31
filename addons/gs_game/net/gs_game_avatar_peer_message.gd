extends GSNetMessage

## Which session a peer is (server to clients), so a client, which has no add_player map, can find
## the figure of the peer an avatar action or loadout names. A [member userid] of 0 forgets them.
## No class_name: consumers preload it, so linking this needs no re-import.

const NAME := &"game.avatar_peer"

var actor: int = 0
var userid: int = 0
