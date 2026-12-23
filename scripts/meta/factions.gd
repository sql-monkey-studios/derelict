class_name Factions
extends RefCounted
## Faction data (#535, epic #75). Data only: no state, no save, no UI, no networking.
## DECIDED (grill Q58, Q67, Q70): three factions, five tiers, the Authority/Pirates rivalry and the unlock table.
## DECIDED (design.md, Q70, Q67): unlock tier by kind: blueprint = Trusted, ship = Respected, module or perk = Honored.
## FIRST PASS (design.md "Factions and standing", TM draft 2026-11-27): standing points, tier thresholds, rival loss
## and discount sizes are decided and live in standing.gd (#706), not here: this file stays data only.

enum Faction { AUTHORITY, FREE_TRADERS, PIRATES }
enum Tier { UNKNOWN, KNOWN, TRUSTED, RESPECTED, HONORED }

const FACTION_NAMES: Array[String] = ["Authority", "Free Traders", "Pirate clans"]
const TIER_NAMES: Array[String] = ["Unknown", "Known", "Trusted", "Respected", "Honored"]

## The three tiers where unlocks come (Q70).
const UNLOCK_TIERS: Array[int] = [Tier.TRUSTED, Tier.RESPECTED, Tier.HONORED]


static func faction_name(f: int) -> String:
	return FACTION_NAMES[f] if f >= 0 and f < FACTION_NAMES.size() else ""


static func tier_name(t: int) -> String:
	return TIER_NAMES[t] if t >= 0 and t < TIER_NAMES.size() else ""


## The rival faction, or -1 when the faction has none (Free Traders are neutral, Q70).
static func rival_of(f: int) -> int:
	match f:
		Faction.AUTHORITY:
			return Faction.PIRATES
		Faction.PIRATES:
			return Faction.AUTHORITY
		_:
			return -1


## Unlock ids per faction (Q67). Plain labels; gunship, hauler and interceptor match ShipData ids.
static func unlocks(f: int) -> Array[StringName]:
	match f:
		Faction.AUTHORITY:
			return [&"gunship", &"bounty_tracker", &"armor_blueprint"]
		Faction.FREE_TRADERS:
			return [&"hauler", &"hold_expander_blueprint", &"cheaper_docking"]
		Faction.PIRATES:
			return [&"interceptor", &"shielded_hold", &"suppressor_blueprint"]
		_:
			return []


## Tier at which an unlock id opens for faction f: blueprints Trusted, ships Respected, modules/perks Honored.
## -1 when the id is not one of that faction's unlocks.
static func unlock_tier(f: int, unlock_id: StringName) -> int:
	if not unlocks(f).has(unlock_id):
		return -1
	match unlock_id:
		&"armor_blueprint", &"hold_expander_blueprint", &"suppressor_blueprint":
			return Tier.TRUSTED
		&"gunship", &"hauler", &"interceptor":
			return Tier.RESPECTED
		_:
			return Tier.HONORED


## Unlock ids of faction f open at `tier` (unlock tier <= tier), in unlocks(f) order. Out-of-range tier clamps.
static func unlocked_ids(f: int, tier: int) -> Array[StringName]:
	var out: Array[StringName] = []
	var t := clampi(tier, Tier.UNKNOWN, Tier.HONORED)
	for id in unlocks(f):
		if unlock_tier(f, id) <= t:
			out.append(id)
	return out
