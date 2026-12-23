class_name Alliances
extends RefCounted
## Pure in-raid alliance rules (#559, docs/design.md "Social"). No clock, no save, no networking: callers pass `now` in
## seconds. Server code only; a client must never decide friendly fire or damage.
##
## `now` must be monotonic: seconds on one fixed server clock that never goes backwards. A backwards `now` would
## extend a BREAKING block.
##
## An alliance link is a Dictionary: a and b (account id strings), state (State), left_at (int sec, set by leave).

enum State { OFFERED, ALLIED, BREAKING, ENDED }

## Friendly fire stays blocked this long after an ally leaves (design "~5 s"; exactly 5).
const BREAK_SEC := 5


## New OFFERED link from `a` to `b`. Returns {} when a == b.
static func offer(a: String, b: String) -> Dictionary:
	if a == b:
		return {}
	return {"a": a, "b": b, "state": State.OFFERED, "left_at": 0}


## Only `b` may accept, and only an OFFERED link; it becomes ALLIED. False otherwise.
static func accept(link: Dictionary, by: String) -> bool:
	if int(link.get("state", -1)) != State.OFFERED or by != link["b"]:
		return false
	link["state"] = State.ALLIED
	return true


## Either member may leave an ALLIED link; it becomes BREAKING with left_at = now. False otherwise.
static func leave(link: Dictionary, by: String, now: int) -> bool:
	if int(link.get("state", -1)) != State.ALLIED or (by != link["a"] and by != link["b"]):
		return false
	link["state"] = State.BREAKING
	link["left_at"] = now
	return true


## True while ALLIED, and while BREAKING until now - left_at >= BREAK_SEC. Never for OFFERED, ENDED or an empty link.
static func friendly_fire_blocked(link: Dictionary, now: int) -> bool:
	match int(link.get("state", -1)):
		State.ALLIED:
			return true
		State.BREAKING:
			return now - int(link["left_at"]) < BREAK_SEC
	return false


## Moves an elapsed BREAKING link to ENDED. No-op for any other state or an empty link.
static func settle(link: Dictionary, now: int) -> void:
	if int(link.get("state", -1)) == State.BREAKING and now - int(link["left_at"]) >= BREAK_SEC:
		link["state"] = State.ENDED
