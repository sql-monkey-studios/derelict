class_name ShipData
extends RefCounted
## Ship types (#201). Each ship names its flight control scheme in its data, so the scheme is chosen per ship and
## never by a player setting: the starter ship flies with four jets (SCHEME_FOUR_JET), and the fast interceptor
## uses rotate-and-thrust with sharp turning (SCHEME_ROTATE_THRUST, still supported by ShipState.step).
## ShipState (and later the dedicated server) reads these numbers.

const STARTER := &"starter"
const HAULER := &"hauler"
const INTERCEPTOR := &"interceptor"
const GUNSHIP := &"gunship"
## W/A/S/D fire the four hull jets; the hull keeps a fixed orientation and only the turret aims (mouse / right stick).
const SCHEME_FOUR_JET := &"four_jet"
## Turn left/right and thrust forward (the slice 1 Asteroids-style flight).
const SCHEME_ROTATE_THRUST := &"rotate_thrust"


## The data of one ship type: id, title, scheme, weight (1.0 = the starter; heavier accelerates and brakes slower),
## module_slots (typed slots in total), turret_seats (gunship 3 including the pilot's, the others 1) and hold (the cargo
## grid size as a Vector2i).
## TUNABLES (#416, #1): the owner has not set numbers. Only the ordering is decided: hold hauler > gunship > starter >
## interceptor, weight hauler and gunship above 1.0 and interceptor below, module slots shuttle 2 / interceptor 1 /
## gunship 3 / hauler 4. Every weight and hold size below is a placeholder that keeps that order.
static func get_ship(id: StringName) -> Dictionary:
	match id:
		HAULER:
			return {"id": HAULER, "title": "Hauler", "scheme": SCHEME_FOUR_JET, "weight": 1.6, "module_slots": 4, "turret_seats": 1, "hold": Vector2i(10, 6)}
		INTERCEPTOR:
			return {"id": INTERCEPTOR, "title": "Interceptor", "scheme": SCHEME_ROTATE_THRUST, "weight": 0.6, "module_slots": 1, "turret_seats": 1, "hold": Vector2i(4, 3)}
		GUNSHIP:
			return {"id": GUNSHIP, "title": "Gunship", "scheme": SCHEME_FOUR_JET, "weight": 1.4, "module_slots": 3, "turret_seats": 3, "hold": Vector2i(8, 5)}
		_:
			return {"id": STARTER, "title": "Starter Shuttle", "scheme": SCHEME_FOUR_JET, "weight": 1.0, "module_slots": 2, "turret_seats": 1, "hold": Vector2i(6, 4), "shield": 60, "hull": 100}


static func starter() -> Dictionary:
	return get_ship(STARTER)
