class_name RaidInstances
extends RefCounted
## Pure raid instance join rule (#551, docs/design.md "Raids on planets", Live instances). No state, no networking, no
## UI. Server code only; a client must never decide who joins an instance.
##
## Design wording: a live instance holds "about 6 players each. You join one with room and at least 8 min left,
## otherwise a new one starts." The 6 is a placeholder for "about 6".
##
## An instance is a Dictionary: players (int), seconds_left (float).
##
## NOT DECIDED (do not treat the code as the answer):
## - How an instance is chosen among several joinable ones (pick() takes the first in list order as a stand-in).
## - The stirred-up-mob amount for late joiners.

## Players one instance holds (placeholder for the design's "about 6").
const CAPACITY := 6
## An instance with less time left than this cannot be joined.
const MIN_JOIN_SECONDS := 8 * 60


## True only with room (players < CAPACITY) and at least MIN_JOIN_SECONDS left.
static func can_join(players: int, seconds_left: float) -> bool:
	return players < CAPACITY and seconds_left >= MIN_JOIN_SECONDS


## Index of the first joinable instance in `instances`, or -1 meaning "start a new one".
static func pick(instances: Array) -> int:
	for i in instances.size():
		if can_join(int(instances[i]["players"]), float(instances[i]["seconds_left"])):
			return i
	return -1
