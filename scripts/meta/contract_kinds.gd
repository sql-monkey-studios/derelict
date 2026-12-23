class_name ContractKinds
extends RefCounted
## Decided contract kinds and sources (#548, docs/design.md "Contracts"). Data only: no state, no networking.
## Early Access ships the first four kinds; SMUGGLING and PASSENGER are post-EA and excluded from ea_kinds().

enum Kind { FETCH, KILL, TIMED_DELIVERY, BOUNTY, SMUGGLING, PASSENGER }
enum Source { HUB_BOARD, TOWN }

const _NAMES := {
	Kind.FETCH: "fetch",
	Kind.KILL: "kill",
	Kind.TIMED_DELIVERY: "timed_delivery",
	Kind.BOUNTY: "bounty",
	Kind.SMUGGLING: "smuggling",
	Kind.PASSENGER: "passenger",
}


## Lowercase snake_case name for a kind; "" for an unknown value.
static func kind_name(k: int) -> String:
	return _NAMES.get(k, "")


## True for kinds shipped in Early Access (the first four); false for SMUGGLING, PASSENGER and unknown values.
static func is_ea(k: int) -> bool:
	return k == Kind.FETCH or k == Kind.KILL or k == Kind.TIMED_DELIVERY or k == Kind.BOUNTY


## The EA kinds in declaration order.
static func ea_kinds() -> Array[int]:
	var out: Array[int] = []
	for k in Kind.values():
		if is_ea(k):
			out.append(k)
	return out


## Where contracts are offered from, in declaration order.
static func sources() -> Array[int]:
	var out: Array[int] = []
	for s in Source.values():
		out.append(s)
	return out


## Valid KILL contract targets.
static func kill_targets() -> Array[StringName]:
	var out: Array[StringName] = [&"boss", &"npc_pirate"]
	return out
