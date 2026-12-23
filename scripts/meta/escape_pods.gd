class_name EscapePods
extends RefCounted
## Pure escape pod and crew hold tab rules (#541, docs/design.md "Escape pods and the hold", grill Q68, Q69, Q73).
## No clock, no save, no networking. Server code only; a client must never decide these outcomes.

## The flight home takes about this long (grill Q73).
const FLIGHT_SEC := 60

## Each crew member's locked hold tab is a fixed 4x3 grid (design.md "Escape pods and the hold", first pass).
const CREW_TAB_COLS := 4
const CREW_TAB_ROWS := 3
const CREW_TAB_CELLS := CREW_TAB_COLS * CREW_TAB_ROWS


## Cells the crew tabs add on top of the ship's hold. Tabs are extra space: they never shrink the owner's hold.
## A negative crew count is treated as no crew.
static func crew_tab_extra_cells(crew_count: int) -> int:
	return maxi(crew_count, 0) * CREW_TAB_CELLS


## What a ship-destroyed ejection costs. The ship and its hold are always lost; personal gear is lost only when the pod
## is shot down in a lawless sector. A shot-down pod outside a lawless sector cannot happen: treated as not shot down.
## Lost gear is not destroyed: it drops as lootable loot at the pod's wreck, attachments still on any gun (Q71). The
## server spawns that drop and decides who loots it.
static func outcome(sector_lawless: bool, pod_shot_down: bool) -> Dictionary:
	var shot_down := sector_lawless and pod_shot_down
	return {
		"keeps_gear": not shot_down,
		"gear_drops_at_wreck": shot_down,
		"loses_ship": true,
		"loses_hold": true,
	}


## The flight home can be skipped in safe sectors only.
static func can_skip(sector_lawless: bool) -> bool:
	return not sector_lawless


## The ship owner cannot take from a crew tab (grill Q69).
static func owner_can_take_from_crew_tab() -> bool:
	return false


## Only the tab owner may access a crew tab; the ship owner gets no access.
static func can_access_tab(accessor: String, tab_owner: String, _ship_owner: String) -> bool:
	return accessor == tab_owner
