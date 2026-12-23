class_name LootTable
extends RefCounted
## Weighted loot tables (#5). Simulation only: a container's contents are rolled here from a seeded RNG,
## never by the UI. The seed comes from the level's loot seed plus the container's index, so the same
## level seed always gives the same crates.

## Crate rolls: {id, weight, min, max} (min/max = stack count).
const CRATE := [
	{"id": &"ammo", "weight": 40, "min": 10, "max": 40},
	{"id": &"medkit", "weight": 20, "min": 1, "max": 1},
	{"id": &"bandage", "weight": 12, "min": 1, "max": 1},
	{"id": &"scrap", "weight": 20, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 8, "min": 1, "max": 1},
	{"id": &"frag", "weight": 6, "min": 1, "max": 1},
	{"id": &"battery", "weight": 10, "min": 1, "max": 2}, # flashlight battery (#143)
	{"id": &"pistol", "weight": 5, "min": 1, "max": 1},
	{"id": &"smg", "weight": 4, "min": 1, "max": 1},
	{"id": &"rifle", "weight": 3, "min": 1, "max": 1},
	# Armor (#14): light pieces 2, heavy 1. A rolled piece may get a perk (ArmorSet.roll_perk).
	{"id": &"cap", "weight": 2, "min": 1, "max": 1},
	{"id": &"helmet", "weight": 1, "min": 1, "max": 1},
	{"id": &"vest", "weight": 2, "min": 1, "max": 1},
	{"id": &"plate", "weight": 1, "min": 1, "max": 1},
	{"id": &"pants", "weight": 2, "min": 1, "max": 1},
	{"id": &"greaves", "weight": 1, "min": 1, "max": 1},
	{"id": &"runners", "weight": 2, "min": 1, "max": 1},
	{"id": &"combat_boots", "weight": 1, "min": 1, "max": 1},
]
const CRATE_ROLLS_MIN := 2
const CRATE_ROLLS_MAX := 4

## A mob body: one gun from this table, plus ammo.
const MOB_GUN := [
	{"id": &"pistol", "weight": 50, "min": 1, "max": 1},
	{"id": &"smg", "weight": 35, "min": 1, "max": 1},
	{"id": &"rifle", "weight": 15, "min": 1, "max": 1},
]
const MOB_AMMO_MIN := 15
const MOB_AMMO_MAX := 45
## Chance a mob body also holds one armor piece (#14), from MOB_ARMOR.
const MOB_ARMOR_CHANCE := 0.15
const MOB_ARMOR := [
	{"id": &"cap", "weight": 3, "min": 1, "max": 1},
	{"id": &"helmet", "weight": 1, "min": 1, "max": 1},
	{"id": &"vest", "weight": 3, "min": 1, "max": 1},
	{"id": &"plate", "weight": 1, "min": 1, "max": 1},
	{"id": &"pants", "weight": 3, "min": 1, "max": 1},
	{"id": &"greaves", "weight": 1, "min": 1, "max": 1},
	{"id": &"runners", "weight": 3, "min": 1, "max": 1},
	{"id": &"combat_boots", "weight": 1, "min": 1, "max": 1},
]

## A crawler's body (#43): creature loot, never a gun. 1-2 rolls.
const CRAWLER := [
	{"id": &"scrap", "weight": 70, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 30, "min": 1, "max": 1},
]
## A spitter's body (#187): creature loot, never a gun. 1-2 rolls.
const SPITTER := [
	{"id": &"scrap", "weight": 60, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 40, "min": 1, "max": 1},
]
## A brute's body (#189): heavy creature loot, never a gun. 2-3 rolls; the plated hide can yield armor.
const BRUTE := [
	{"id": &"alien_alloy", "weight": 45, "min": 1, "max": 2},
	{"id": &"scrap", "weight": 35, "min": 1, "max": 2},
	{"id": &"vest", "weight": 10, "min": 1, "max": 1},
	{"id": &"plate", "weight": 10, "min": 1, "max": 1},
]
## The infested captain's body (#34): always the captain's ID card, one guaranteed roll from this high tier, and ammo.
const CAPTAIN_HIGH := [
	{"id": &"rifle", "weight": 3, "min": 1, "max": 1},
	{"id": &"medkit", "weight": 3, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 2, "min": 1, "max": 1},
	{"id": &"helmet", "weight": 1, "min": 1, "max": 1},
	{"id": &"plate", "weight": 1, "min": 1, "max": 1},
]
## The captain's vault crates (#93): top tier only, 3-4 rolls each.
const VAULT := [
	{"id": &"rifle", "weight": 4, "min": 1, "max": 1},
	{"id": &"medkit", "weight": 3, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 3, "min": 1, "max": 2},
	{"id": &"helmet", "weight": 2, "min": 1, "max": 1},
	{"id": &"plate", "weight": 2, "min": 1, "max": 1},
	{"id": &"greaves", "weight": 2, "min": 1, "max": 1},
	{"id": &"combat_boots", "weight": 2, "min": 1, "max": 1},
]
const VAULT_ROLLS_MIN := 3
const VAULT_ROLLS_MAX := 4
## A scavenger (#106): the gun it carries (rolled from its loot seed), and its body's one extra roll.
const SCAV_GUN := [
	{"id": &"pistol", "weight": 60, "min": 1, "max": 1},
	{"id": &"smg", "weight": 40, "min": 1, "max": 1},
]
const SCAV := [
	{"id": &"bandage", "weight": 25, "min": 1, "max": 1},
	{"id": &"scrap", "weight": 30, "min": 1, "max": 2},
	{"id": &"medkit", "weight": 15, "min": 1, "max": 1},
	{"id": &"frag", "weight": 10, "min": 1, "max": 1},
	{"id": &"cap", "weight": 5, "min": 1, "max": 1},
	{"id": &"vest", "weight": 5, "min": 1, "max": 1},
	{"id": &"alien_alloy", "weight": 10, "min": 1, "max": 1},
]
const SCAV_AMMO_MIN := 10
const SCAV_AMMO_MAX := 30
## A scavenger's dropped gun keeps this fraction of its durability (when guns have durability, #99).
const SCAV_GUN_WEAR := 0.4
const CRAWLER_ROLLS_MIN := 1
const CRAWLER_ROLLS_MAX := 2
const SPITTER_ROLLS_MIN := 1
const SPITTER_ROLLS_MAX := 2
const BRUTE_ROLLS_MIN := 2
const BRUTE_ROLLS_MAX := 3


## Blueprints (#378, #397: owner override of grill Q62). Blueprints are the rarest loot: they never drop from ordinary
## crates, mob or scavenger bodies or the captain. Only a crate in the locked loot room (the vault strongroom behind the
## locked K door, fill_vault) rolls one, as that fill's LAST roll so every seeded layout is unchanged. Common and rare
## blueprints both come only from there, the rare one less often. (High-danger planets wait for a planet danger level.)
const COMMON_BLUEPRINTS := [
	{"id": &"bp_ammo_cache", "weight": 1, "min": 1, "max": 1},
	{"id": &"bp_medkit_assembly", "weight": 1, "min": 1, "max": 1},
]
const RARE_BLUEPRINTS := [
	{"id": &"bp_plate_carrier", "weight": 1, "min": 1, "max": 1},
	{"id": &"bp_ext_mag", "weight": 1, "min": 1, "max": 1}, # attachment blueprints (#380)
	{"id": &"bp_scope", "weight": 1, "min": 1, "max": 1},
	{"id": &"bp_suppressor", "weight": 1, "min": 1, "max": 1},
]
const VAULT_BLUEPRINT_CHANCE := 0.12 ## per locked-room (vault) crate: a blueprint of any kind
const VAULT_RARE_SHARE := 0.3 ## of those, the share that is from RARE_BLUEPRINTS (the rest are common)

## Weapon attachments (#380) as raid loot: crates, vault crates and the captain's body each roll one extra chance from
## this table as the fill's last roll (after a vault crate's blueprint roll), so every earlier roll is unchanged. Mob and
## scavenger guns never spawn with attachments.
const ATTACHMENTS := [
	{"id": &"ext_mag", "weight": 3, "min": 1, "max": 1},
	{"id": &"scope", "weight": 2, "min": 1, "max": 1},
	{"id": &"suppressor", "weight": 1, "min": 1, "max": 1},
]
const CRATE_ATTACHMENT_CHANCE := 0.04 ## per crate
const VAULT_ATTACHMENT_CHANCE := 0.20 ## per vault crate
const CAPTAIN_ATTACHMENT_CHANCE := 0.20 ## the captain's body


## Seed for the container at `index` in a level whose loot seed is `level_seed`.
static func seed_for(level_seed: int, index: int) -> int:
	return hash([level_seed, index])


## Fills `inv` with 2-4 weighted crate rolls. Rolls that do not fit are dropped.
static func fill_crate(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	for i in rng.randi_range(CRATE_ROLLS_MIN, CRATE_ROLLS_MAX):
		inv.auto_place(_stack(rng, _pick(rng, CRATE)))
	_chance_roll(inv, rng, CRATE_ATTACHMENT_CHANCE, ATTACHMENTS) # #380, the last roll


## Fills `inv` with one gun from MOB_GUN and a stack of ammo.
static func fill_mob(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	inv.auto_place(_stack(rng, _pick(rng, MOB_GUN)))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), rng.randi_range(MOB_AMMO_MIN, MOB_AMMO_MAX)))
	if rng.randf() < MOB_ARMOR_CHANCE: # rolled after the gun and ammo, so those rolls are unchanged
		inv.auto_place(_stack(rng, _pick(rng, MOB_ARMOR)))


## Fills `inv` with 3-4 rolls from VAULT. `blueprints` is false for a crate that is not in the locked room (the supply drop).
static func fill_vault(inv: Inventory, seed: int, blueprints := true) -> void:
	var rng := _rng(seed)
	for i in rng.randi_range(VAULT_ROLLS_MIN, VAULT_ROLLS_MAX):
		inv.auto_place(_stack(rng, _pick(rng, VAULT)))
	if blueprints and rng.randf() < VAULT_BLUEPRINT_CHANCE: # the only blueprint source (#397)
		var table := RARE_BLUEPRINTS if rng.randf() < VAULT_RARE_SHARE else COMMON_BLUEPRINTS
		inv.auto_place(_stack(rng, _pick(rng, table)))
	_chance_roll(inv, rng, VAULT_ATTACHMENT_CHANCE, ATTACHMENTS) # #380, the last roll (the supply drop's too)


## Fills `inv` with 1-2 rolls from CRAWLER (scrap or alien alloy).
static func fill_crawler(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	for i in rng.randi_range(CRAWLER_ROLLS_MIN, CRAWLER_ROLLS_MAX):
		inv.auto_place(_stack(rng, _pick(rng, CRAWLER)))


## Fills `inv` with 1-2 rolls from SPITTER (scrap or alien alloy).
static func fill_spitter(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	for i in rng.randi_range(SPITTER_ROLLS_MIN, SPITTER_ROLLS_MAX):
		inv.auto_place(_stack(rng, _pick(rng, SPITTER)))


## Fills `inv` with 2-3 rolls from BRUTE (#189).
static func fill_brute(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	for i in rng.randi_range(BRUTE_ROLLS_MIN, BRUTE_ROLLS_MAX):
		inv.auto_place(_stack(rng, _pick(rng, BRUTE)))


## The gun a scavenger with this loot seed carries (&"pistol" or &"smg").
static func scav_gun(seed: int) -> StringName:
	return _pick(_rng(hash([seed, &"scav_gun"])), SCAV_GUN).id


## Fills `inv` with a scavenger's body (#106): the gun it used (worn), 10-30 ammo and one SCAV roll.
static func fill_scav(inv: Inventory, seed: int, gun_id: StringName) -> void:
	var rng := _rng(seed)
	var g := ItemStack.new(ItemRegistry.get_def(gun_id), 1)
	if g.max_durability > 0.0:
		g.durability = g.max_durability * SCAV_GUN_WEAR
	inv.auto_place(g)
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), rng.randi_range(SCAV_AMMO_MIN, SCAV_AMMO_MAX)))
	inv.auto_place(_stack(rng, _pick(rng, SCAV)))


## Fills `inv` with the captain's ID card (placed first, so it always fits), one CAPTAIN_HIGH roll and ammo.
static func fill_captain(inv: Inventory, seed: int) -> void:
	var rng := _rng(seed)
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"captain_id"), 1))
	inv.auto_place(_stack(rng, _pick(rng, CAPTAIN_HIGH)))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), rng.randi_range(MOB_AMMO_MIN, MOB_AMMO_MAX)))
	_chance_roll(inv, rng, CAPTAIN_ATTACHMENT_CHANCE, ATTACHMENTS) # #380, the last roll


## One item from `table` with probability `chance`, placed if it fits (#380: an attachment).
static func _chance_roll(inv: Inventory, rng: RandomNumberGenerator, chance: float, table: Array) -> void:
	if rng.randf() < chance:
		inv.auto_place(_stack(rng, _pick(rng, table)))


static func _rng(seed: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	return rng


static func _pick(rng: RandomNumberGenerator, table: Array) -> Dictionary:
	var total := 0
	for e in table:
		total += int(e.weight)
	var r := rng.randi_range(1, total)
	for e in table:
		r -= int(e.weight)
		if r <= 0:
			return e
	return table[-1]


static func _stack(rng: RandomNumberGenerator, entry: Dictionary) -> ItemStack:
	var s := ItemStack.new(ItemRegistry.get_def(entry.id), rng.randi_range(int(entry.min), int(entry.max)))
	if s.def.is_armor():
		s.perk = ArmorSet.roll_perk(s.def.armor_slot, rng) # rolled at generation time, from the same seed
	return s
