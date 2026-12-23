extends SceneTree
## Headless place data tests (#547). Run: godot --headless --path . -s tests/test_places.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_places()
	test_display_names()
	test_factions()
	test_lawless()
	test_market_board()
	test_services()
	test_start()
	print("places tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_places() -> void:
	check(Places.Place.size() == 3, "exactly 3 places")
	check(Places.Place.keys() == ["HUB", "FRIENDLY_TOWN", "LAWLESS_TOWN"], "place order")


func test_display_names() -> void:
	check(Places.place_name(Places.Place.HUB) == "Hub", "Hub name")
	check(Places.place_name(Places.Place.FRIENDLY_TOWN) == "Friendly town", "Friendly town name")
	check(Places.place_name(Places.Place.LAWLESS_TOWN) == "Lawless town", "Lawless town name")
	check(Places.PLACE_NAMES.size() == Places.Place.size(), "place names match the enum size")
	check(Places.place_name(-1) == "", "negative place has no name")
	check(Places.place_name(Places.Place.size()) == "", "out-of-range place has no name")


func test_factions() -> void:
	check(Places.faction_of(Places.Place.HUB) == Factions.Faction.FREE_TRADERS, "hub is Free Traders")
	check(Places.faction_of(Places.Place.FRIENDLY_TOWN) == Factions.Faction.AUTHORITY, "friendly town is the Authority")
	check(Places.faction_of(Places.Place.LAWLESS_TOWN) == Factions.Faction.PIRATES, "lawless town is the Pirates")
	check(Places.faction_of(Places.Place.LAWLESS_TOWN) == Factions.rival_of(Places.faction_of(Places.Place.FRIENDLY_TOWN)), "towns are rival factions")
	check(Places.faction_of(-1) == -1, "faction_of(-1) is -1")
	check(Places.faction_of(3) == -1, "faction_of(3) is -1")


func test_lawless() -> void:
	check(not Places.is_lawless(Places.Place.HUB), "hub is not lawless")
	check(not Places.is_lawless(Places.Place.FRIENDLY_TOWN), "friendly town is not lawless")
	check(Places.is_lawless(Places.Place.LAWLESS_TOWN), "lawless town is lawless")


func test_market_board() -> void:
	for p in Places.Place.values():
		check(Places.has_market_board(p), "market board at " + Places.place_name(p))


func test_services() -> void:
	check(Places.services(Places.Place.HUB) == [&"home_docks"], "hub services")
	check(Places.services(Places.Place.FRIENDLY_TOWN) == [&"bounties", &"payoffs", &"clinic"], "friendly town services")
	check(Places.services(Places.Place.LAWLESS_TOWN) == [&"fence", &"smuggler", &"fight_pit"], "lawless town services")


func test_start() -> void:
	check(Places.is_start(Places.Place.HUB), "hub is the start")
	check(not Places.is_start(Places.Place.FRIENDLY_TOWN), "friendly town is not the start")
	check(not Places.is_start(Places.Place.LAWLESS_TOWN), "lawless town is not the start")
