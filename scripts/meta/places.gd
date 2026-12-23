class_name Places
extends RefCounted
## Place data (#547, epic #75). Data only: no state, no save, no UI, no networking.
## DECIDED: the hub and the two Early Access towns, which faction holds each, and the services each offers.
## The hub is the start place; the friendly town is the Authority's; the lawless town is the Pirates'.
## NOT DECIDED (#1): prices, unlock tiers for services, travel costs. Do not add those here.

enum Place { HUB, FRIENDLY_TOWN, LAWLESS_TOWN }

const PLACE_NAMES: Array[String] = ["Hub", "Friendly town", "Lawless town"]


static func place_name(p: int) -> String:
	return PLACE_NAMES[p] if p >= 0 and p < PLACE_NAMES.size() else ""


## The faction that holds the place (Factions.Faction), or -1 for an unknown place.
static func faction_of(p: int) -> int:
	match p:
		Place.HUB:
			return Factions.Faction.FREE_TRADERS
		Place.FRIENDLY_TOWN:
			return Factions.Faction.AUTHORITY
		Place.LAWLESS_TOWN:
			return Factions.Faction.PIRATES
		_:
			return -1


static func is_lawless(p: int) -> bool:
	return p == Place.LAWLESS_TOWN


## Every place has a market board.
static func has_market_board(_p: int) -> bool:
	return true


static func services(p: int) -> Array[StringName]:
	match p:
		Place.HUB:
			return [&"home_docks"]
		Place.FRIENDLY_TOWN:
			return [&"bounties", &"payoffs", &"clinic"]
		Place.LAWLESS_TOWN:
			return [&"fence", &"smuggler", &"fight_pit"]
		_:
			return []


## Only the hub is where a new player starts.
static func is_start(p: int) -> bool:
	return p == Place.HUB
