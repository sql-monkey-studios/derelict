class_name Blueprints
extends RefCounted
## Crafting blueprints (#378, grill Q55/Q62): loot items found in raids that teach a workbench recipe. Pure data, no UI.
## A blueprint is learned at the workbench (Profile.learn_blueprint: the item is consumed and the recipe is stored on the
## profile for good, kept through death) or kept as a stash item to sell to the trader or trade. Common blueprints drop
## from any container or body; rare ones only from the captain and the vault (LootTable). The "high-danger planets" source
## of Q62 waits for planets to have a danger level; there is no such concept in the game yet.
## Every recipe obeys the Workbench balance rule (asserted in tests/test_workbench.gd).

const COMMON := &"common"
const RARE := &"rare"

## id: the blueprint item; short: its 2-3 letter label; rarity; value: credits; recipe: a Workbench recipe the blueprint teaches.
## The three attachment blueprints (#380) are rare and use scrap only: a recipe with alien alloy would salvage back an
## alloy worth more than the attachment (the salvage "never more value" rule).
const DEFS: Array[Dictionary] = [
	{"id": &"bp_ammo_cache", "name": "Ammo Cache Blueprint", "short": "BAC", "rarity": COMMON, "value": 120,
			"recipe": {"inputs": [[&"alien_alloy", 1]], "output": &"ammo", "count": 300}},
	{"id": &"bp_medkit_assembly", "name": "Medkit Assembly Blueprint", "short": "BMD", "rarity": COMMON, "value": 120,
			"recipe": {"inputs": [[&"bandage", 4]], "output": &"medkit", "count": 1}},
	{"id": &"bp_plate_carrier", "name": "Plate Carrier Blueprint", "short": "BPC", "rarity": RARE, "value": 800,
			"recipe": {"inputs": [[&"alien_alloy", 2]], "output": &"plate", "count": 1}},
	{"id": &"bp_ext_mag", "name": "Extended Mag Blueprint", "short": "BXM", "rarity": RARE, "value": 250,
			"recipe": {"inputs": [[&"scrap", 7]], "output": &"ext_mag", "count": 1}},
	{"id": &"bp_scope", "name": "Scope Blueprint", "short": "BSC", "rarity": RARE, "value": 300,
			"recipe": {"inputs": [[&"scrap", 9]], "output": &"scope", "count": 1}},
	{"id": &"bp_suppressor", "name": "Suppressor Blueprint", "short": "BSU", "rarity": RARE, "value": 400,
			"recipe": {"inputs": [[&"scrap", 12]], "output": &"suppressor", "count": 1}},
]


static func ids() -> Array[StringName]:
	var out: Array[StringName] = []
	for d in DEFS:
		out.append(d.id)
	return out


static func is_blueprint(id: StringName) -> bool:
	return not entry(id).is_empty()


## The table entry for a blueprint id, or {}.
static func entry(id: StringName) -> Dictionary:
	for d in DEFS:
		if d.id == id:
			return d
	return {}


## The recipe a blueprint teaches, or {} for an id that is not a blueprint.
static func recipe(id: StringName) -> Dictionary:
	return entry(id).get("recipe", {})


static func is_rare(id: StringName) -> bool:
	return entry(id).get("rarity", COMMON) == RARE


## Blueprint ids of one rarity, in table order.
static func ids_of(rarity: StringName) -> Array[StringName]:
	var out: Array[StringName] = []
	for d in DEFS:
		if d.rarity == rarity:
			out.append(d.id)
	return out


## The tooltip text: what it teaches and what you can do with it.
static func description(id: StringName, names: Dictionary) -> String:
	var r := recipe(id)
	var parts: Array[String] = []
	for pair in r.inputs:
		parts.append("%d %s" % [pair[1], names[pair[0]]])
	var out: String = names[r.output]
	if r.count > 1:
		out = "%d %s" % [r.count, out]
	return "Learn at the workbench: %s -> %s. Or sell or trade it." % [" + ".join(parts), out]
