class_name ScavKits
extends RefCounted
## The scav run's kit table (#335, docs/design.md "Scav run"): cheap loadouts issued when a raid starts with no gun and the
## scav cooldown is clear (Profile.begin_raid). Data only. Every kit holds a gun and ammo so the player can fight, and its
## total trader value (what the trader pays, Profile.sell_price) stays under the cheapest gun purchase (pistol, 200 cr).

## Each kit: a name and its items as [item id, count] pairs.
const KITS: Array[Dictionary] = [
	{"name": "Pistol and ammo", "items": [[&"pistol", 1], [&"ammo", 24]]},
	{"name": "Pistol, ammo and bandage", "items": [[&"pistol", 1], [&"ammo", 12], [&"bandage", 1]]},
	{"name": "Pistol, ammo and battery", "items": [[&"pistol", 1], [&"ammo", 24], [&"battery", 1]]},
]


## Index of the kit a seed picks. The caller's seed is the only randomness.
static func pick_index(seed_value: int) -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng.randi_range(0, KITS.size() - 1)


## Fresh stacks for kit `index`.
static func stacks(index: int) -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	for pair in KITS[index]["items"]:
		var s := ItemStack.new(ItemRegistry.get_def(pair[0]), pair[1])
		s.scav = true # #420: scav issue, worthless to the trader and the workbench
		out.append(s)
	return out


## What the trader pays for the whole kit.
static func value(index: int) -> int:
	var total := 0
	for s in stacks(index):
		s.scav = false # the unmarked trader value, what the kit would be worth if it were ordinary stock (#420)
		total += Profile.sell_price(s)
	return total
