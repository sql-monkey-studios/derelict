class_name PlanetKinds
extends RefCounted
## Planet kind data (#552, epics #73, #78). Data only: no state, no save, no UI, no networking.
## DECIDED (design "Space map and flight", "Planets and danger rings", "Raids on planets"): the four planet kinds,
## the three raid-site types and the faction each holds, and the three event kinds.
## NOT DECIDED (#1): what each event does, how often events appear, danger-ring numbers, and which place gets which
## derelict type (EA place list Q84 is open). Do not add those here.

enum Kind { HUB, RAID, FRIENDLY_TOWN, LAWLESS_TOWN }
enum RaidSite { DERELICT, OUTPOST, VAULT }

const KIND_NAMES: Array[String] = ["Hub", "Raid planet", "Friendly town", "Lawless town"]
const RAID_SITE_NAMES: Array[String] = ["Derelict", "Outpost", "Vault"]

## Rotating per-planet event modifiers.
const EVENT_KINDS: Array[StringName] = [&"solar_storm", &"power_surge", &"infestation"]
const EVENT_NAMES: Array[String] = ["Solar storm", "Power surge", "Infestation"]


static func kind_name(k: int) -> String:
	return KIND_NAMES[k] if k >= 0 and k < KIND_NAMES.size() else ""


## True for the two town kinds only.
static func is_town(k: int) -> bool:
	return k == Kind.FRIENDLY_TOWN or k == Kind.LAWLESS_TOWN


static func site_name(s: int) -> String:
	return RAID_SITE_NAMES[s] if s >= 0 and s < RAID_SITE_NAMES.size() else ""


## The faction that holds a raid site: derelicts creatures, outposts scavengers, vaults security drones.
static func faction_of(s: int) -> StringName:
	match s:
		RaidSite.DERELICT:
			return &"creatures"
		RaidSite.OUTPOST:
			return &"scavengers"
		RaidSite.VAULT:
			return &"security_drones"
		_:
			return &""


static func event_name(e: StringName) -> String:
	var i := EVENT_KINDS.find(e)
	return EVENT_NAMES[i] if i >= 0 else ""
