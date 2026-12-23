class_name ShipModules
extends RefCounted
## Ship module data (#553, epic #71). Data only: no state, no save, no UI, no networking.
## DECIDED (design "Ships and modules", Q61): modules go in typed slots by category, and the three crafted ship
## modules are made from blueprints.
## NOT DECIDED (#1): which category each module sits in, slot sizes, what "big guns" means for a freighter, recipes
## and costs, and what the ship crafting module makes. Do not add a module-to-category map or sizes here.

enum Category { WEAPON, DEFENSE, UTILITY, CARGO, CREW }

const CATEGORY_NAMES: Array[String] = ["Weapon", "Defense", "Utility", "Cargo", "Crew"]

## The shielded hold module id; also a Factions unlock (the other crafted ids are not).
const SHIELDED_HOLD := &"shielded_hold"

## Crafted ship modules (Q61). Only shielded_hold is also a Factions unlock.
const CRAFTED: Array[StringName] = [&"hold_expander", &"fuel_tank", SHIELDED_HOLD]

const CRAFTED_NAMES: Dictionary = {
	&"hold_expander": "Hold expander",
	&"fuel_tank": "Fuel tank",
	&"shielded_hold": "Shielded hold",
}


static func category_name(c: int) -> String:
	return CATEGORY_NAMES[c] if c >= 0 and c < CATEGORY_NAMES.size() else ""


static func crafted_name(id: StringName) -> String:
	return CRAFTED_NAMES.get(id, "")
