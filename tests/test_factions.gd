extends SceneTree
## Headless faction data tests (#535). Run: godot --headless --path . -s tests/test_factions.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_factions_and_tiers()
	test_display_names()
	test_rivals()
	test_unlocks()
	test_ship_unlocks_resolve()
	test_unlock_tiers()
	test_unlock_tier_mapping()
	print("factions tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_factions_and_tiers() -> void:
	check(Factions.Faction.size() == 3, "exactly 3 factions")
	check(Factions.Faction.keys() == ["AUTHORITY", "FREE_TRADERS", "PIRATES"], "faction order")
	check(Factions.Tier.size() == 5, "exactly 5 tiers")
	check(Factions.Tier.keys() == ["UNKNOWN", "KNOWN", "TRUSTED", "RESPECTED", "HONORED"], "tier order")


func test_display_names() -> void:
	check(Factions.faction_name(Factions.Faction.AUTHORITY) == "Authority", "Authority name")
	check(Factions.faction_name(Factions.Faction.FREE_TRADERS) == "Free Traders", "Free Traders name")
	check(Factions.faction_name(Factions.Faction.PIRATES) == "Pirate clans", "Pirate clans name")
	var expected := ["Unknown", "Known", "Trusted", "Respected", "Honored"]
	for i in expected.size():
		check(Factions.tier_name(i) == expected[i], "tier name " + expected[i])
	check(Factions.faction_name(-1) == "", "faction_name(-1) is empty")
	check(Factions.faction_name(3) == "", "faction_name(3) is empty")
	check(Factions.tier_name(-1) == "", "tier_name(-1) is empty")
	check(Factions.tier_name(5) == "", "tier_name(5) is empty")
	check(Factions.faction_name(Factions.rival_of(Factions.Faction.FREE_TRADERS)) == "", "neutral rival has no name")


func test_rivals() -> void:
	check(Factions.rival_of(Factions.Faction.AUTHORITY) == Factions.Faction.PIRATES, "Authority rival is Pirates")
	check(Factions.rival_of(Factions.Faction.PIRATES) == Factions.Faction.AUTHORITY, "Pirates rival is Authority")
	check(Factions.rival_of(Factions.Faction.FREE_TRADERS) == -1, "Free Traders have no rival")


func test_unlocks() -> void:
	check(Factions.unlocks(Factions.Faction.AUTHORITY) == [&"gunship", &"bounty_tracker", &"armor_blueprint"], "Authority unlocks")
	check(Factions.unlocks(Factions.Faction.FREE_TRADERS) == [&"hauler", &"hold_expander_blueprint", &"cheaper_docking"], "Free Traders unlocks")
	check(Factions.unlocks(Factions.Faction.PIRATES) == [&"interceptor", &"shielded_hold", &"suppressor_blueprint"], "Pirates unlocks")
	var seen := {}
	var dup := false
	for f in Factions.Faction.values():
		for u in Factions.unlocks(f):
			if seen.has(u):
				dup = true
			seen[u] = true
	check(not dup and seen.size() == 9, "no unlock appears under two factions")


func test_ship_unlocks_resolve() -> void:
	for id in [&"gunship", &"hauler", &"interceptor"]:
		check(ShipData.get_ship(id)["id"] == id, "ShipData resolves " + String(id))


func test_unlock_tiers() -> void:
	check(Factions.UNLOCK_TIERS == [Factions.Tier.TRUSTED, Factions.Tier.RESPECTED, Factions.Tier.HONORED], "UNLOCK_TIERS")


func test_unlock_tier_mapping() -> void:
	var T := Factions.Tier
	var want := {
		&"armor_blueprint": T.TRUSTED, &"hold_expander_blueprint": T.TRUSTED, &"suppressor_blueprint": T.TRUSTED,
		&"gunship": T.RESPECTED, &"hauler": T.RESPECTED, &"interceptor": T.RESPECTED,
		&"bounty_tracker": T.HONORED, &"cheaper_docking": T.HONORED, &"shielded_hold": T.HONORED,
	}
	for f in Factions.Faction.values():
		for id in Factions.unlocks(f):
			check(Factions.unlock_tier(f, id) == want[id], "unlock_tier " + String(id))
	check(Factions.unlock_tier(Factions.Faction.AUTHORITY, &"hauler") == -1, "cross-faction id is -1")
	check(Factions.unlock_tier(99, &"gunship") == -1, "unknown faction is -1")
	for f in Factions.Faction.values():
		check(Factions.unlocked_ids(f, T.UNKNOWN).is_empty(), "Unknown unlocks nothing")
		check(Factions.unlocked_ids(f, T.KNOWN).is_empty(), "Known unlocks nothing")
		check(Factions.unlocked_ids(f, T.HONORED) == Factions.unlocks(f), "Honored unlocks all, in order")
		check(Factions.unlocked_ids(f, 99) == Factions.unlocks(f), "high tier clamps")
		check(Factions.unlocked_ids(f, -5).is_empty(), "low tier clamps")
	check(Factions.unlocked_ids(Factions.Faction.AUTHORITY, T.TRUSTED) == [&"armor_blueprint"], "Authority Trusted")
	check(Factions.unlocked_ids(Factions.Faction.AUTHORITY, T.RESPECTED) == [&"gunship", &"armor_blueprint"], "Authority Respected order")
	check(Factions.unlocked_ids(99, T.HONORED).is_empty(), "unknown faction empty")
