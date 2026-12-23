extends SceneTree
## Headless cross-module consistency tests for Factions, Places and ShipData (#554).
## Run: godot --headless --path . -s tests/test_meta_consistency.gd
## Exits 1 on any failed check.

const SHIP_IDS: Array[StringName] = [&"gunship", &"hauler", &"interceptor"]

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_ship_unlocks()
	test_starter()
	test_place_factions()
	test_unlock_counts()
	print("meta consistency tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_ship_unlocks() -> void:
	var found := 0
	for f in Factions.Faction.values():
		for id in Factions.unlocks(f):
			if SHIP_IDS.has(id):
				found += 1
				var ship := ShipData.get_ship(id)
				check(not ship.is_empty(), "ship unlock %s resolves to ship data" % id)
				check(ship.get("id") == id, "ship unlock %s resolves to its own ship" % id)
	check(found == SHIP_IDS.size(), "each of gunship, hauler, interceptor is unlocked by a faction")


func test_starter() -> void:
	var ship := ShipData.get_ship(ShipData.STARTER)
	check(not ship.is_empty(), "starter ship exists")
	check(ship.get("id") == ShipData.STARTER, "starter resolves to itself")
	for f in Factions.Faction.values():
		check(not Factions.unlocks(f).has(ShipData.STARTER), "starter is not a %s unlock" % Factions.faction_name(f))


func test_place_factions() -> void:
	for p in Places.Place.values():
		var f := Places.faction_of(p)
		check(f >= 0 and f <= 2 and Factions.Faction.values().has(f), "%s faction is a valid Factions.Faction" % Places.place_name(p))
	check(Places.faction_of(Places.Place.HUB) == Factions.Faction.FREE_TRADERS, "hub is Free Traders")
	check(Places.faction_of(Places.Place.FRIENDLY_TOWN) == Factions.Faction.AUTHORITY, "friendly town is the Authority")
	check(Places.faction_of(Places.Place.LAWLESS_TOWN) == Factions.Faction.PIRATES, "lawless town is the Pirates")


func test_unlock_counts() -> void:
	var seen := {}
	for f in Factions.Faction.values():
		var ids := Factions.unlocks(f)
		check(ids.size() == 3, "%s has exactly three unlocks" % Factions.faction_name(f))
		for id in ids:
			seen[id] = true
	check(seen.size() == 9, "all nine unlock ids are unique across factions")
