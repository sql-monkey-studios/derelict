class_name Crimes
extends RefCounted
## Pure crime rules (#546, docs/design.md "Reputation", "Player bounties and Wanted"). No state, no clock, no save, no
## networking. Server code only; a client must never decide these.
##
## A witness is a Dictionary of an NPC: saw (bool), silenced (bool; silenced or scared before reporting). Only NPCs
## witness (grill Q44).

## Where an attack happened. Wanted and witness rules apply only in towns and space safe zones (grill Q14).
enum Zone { RAID, TOWN, SAFE_SPACE, LAWLESS_SPACE }


## True only for an attack on a player in TOWN or SAFE_SPACE. A RAID kill is never a crime.
static func is_crime(zone: int, victim_is_player: bool) -> bool:
	if not victim_is_player:
		return false
	return zone == Zone.TOWN or zone == Zone.SAFE_SPACE


## The crime counts when at least one witness saw it and none of the seeing witnesses was silenced before reporting.
## No witnesses means it never counts.
static func counts(witnesses: Array) -> bool:
	var saw_any := false
	for w in witnesses:
		if bool(w.get("saw", false)):
			if bool(w.get("silenced", false)):
				return false
			saw_any = true
	return saw_any


## The Authority refuses docking to Wanted players (grill Q58).
static func authority_refuses_docking(wanted: bool) -> bool:
	return wanted
