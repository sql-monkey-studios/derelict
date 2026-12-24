class_name RaidInstances
extends RefCounted
## Pure raid instance join rule (#551, #799; docs/design.md "Networking", raid director). No state, no networking, no
## UI. Server code only; a client must never decide who joins an instance.
##
## An instance is a Dictionary: players (int: live runs plus seats), seconds_left (float) and, optionally, peers (int:
## the connection slots in use, connected + held + max(waiting, seats)). Callers list instances oldest first.

## Players one instance holds (D16).
const CAPACITY := 8
## An instance with less time left than this cannot be joined.
const MIN_JOIN_SECONDS := 8 * 60


## True only with room (players and peers below their caps) and at least `min_left` seconds left.
static func can_join(players: int, seconds_left: float, min_left: float = MIN_JOIN_SECONDS, peers: int = 0) -> bool:
	return players < CAPACITY and peers < NetRaid.MAX_PEERS and seconds_left >= min_left


## Index of the instance to join: the busiest joinable one, then the one with most time left, then the oldest. -1 means
## "start a new one".
static func pick(instances: Array, min_left: float = MIN_JOIN_SECONDS) -> int:
	var best := -1
	for i in instances.size():
		var players := int(instances[i]["players"])
		var left := float(instances[i]["seconds_left"])
		if not can_join(players, left, min_left, int(instances[i].get("peers", 0))):
			continue
		if best < 0 or players > int(instances[best]["players"]) \
				or (players == int(instances[best]["players"]) and left > float(instances[best]["seconds_left"])):
			best = i
	return best
