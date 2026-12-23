extends SceneTree
## Headless planet kind data tests (#552). Run: godot --headless --path . -s tests/test_planet_kinds.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_kinds()
	test_is_town()
	test_raid_sites()
	test_events()
	print("planet kinds tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _names_ok(names: Array) -> bool:
	var seen := {}
	for n in names:
		if String(n).is_empty() or seen.has(n):
			return false
		seen[n] = true
	return true


func test_kinds() -> void:
	check(PlanetKinds.Kind.keys() == ["HUB", "RAID", "FRIENDLY_TOWN", "LAWLESS_TOWN"], "kind order")
	var names: Array = []
	for k in PlanetKinds.Kind.values():
		names.append(PlanetKinds.kind_name(k))
	check(names.size() == 4 and _names_ok(names), "kind names non-empty and unique")
	check(PlanetKinds.kind_name(PlanetKinds.Kind.LAWLESS_TOWN) == "Lawless town", "lawless town name")
	check(PlanetKinds.KIND_NAMES.size() == PlanetKinds.Kind.size(), "kind names match the enum size")
	check(PlanetKinds.kind_name(-1) == "", "negative kind has no name")
	check(PlanetKinds.kind_name(PlanetKinds.Kind.size()) == "", "out-of-range kind has no name")


func test_is_town() -> void:
	check(not PlanetKinds.is_town(PlanetKinds.Kind.HUB), "hub is not a town")
	check(not PlanetKinds.is_town(PlanetKinds.Kind.RAID), "raid planet is not a town")
	check(PlanetKinds.is_town(PlanetKinds.Kind.FRIENDLY_TOWN), "friendly town is a town")
	check(PlanetKinds.is_town(PlanetKinds.Kind.LAWLESS_TOWN), "lawless town is a town")


func test_raid_sites() -> void:
	check(PlanetKinds.RaidSite.keys() == ["DERELICT", "OUTPOST", "VAULT"], "raid site order")
	check(PlanetKinds.faction_of(PlanetKinds.RaidSite.DERELICT) == &"creatures", "derelicts hold creatures")
	check(PlanetKinds.faction_of(PlanetKinds.RaidSite.OUTPOST) == &"scavengers", "outposts hold scavengers")
	check(PlanetKinds.faction_of(PlanetKinds.RaidSite.VAULT) == &"security_drones", "vaults hold security drones")
	var names: Array = []
	for s in PlanetKinds.RaidSite.values():
		names.append(PlanetKinds.site_name(s))
	check(names.size() == 3 and _names_ok(names), "site names non-empty and unique")
	check(PlanetKinds.RAID_SITE_NAMES.size() == PlanetKinds.RaidSite.size(), "site names match the enum size")
	check(PlanetKinds.site_name(-1) == "", "negative site has no name")
	check(PlanetKinds.site_name(PlanetKinds.RaidSite.size()) == "", "out-of-range site has no name")


func test_events() -> void:
	check(PlanetKinds.EVENT_KINDS == [&"solar_storm", &"power_surge", &"infestation"], "exactly three event kinds")
	var names: Array = []
	for e in PlanetKinds.EVENT_KINDS:
		names.append(PlanetKinds.event_name(e))
	check(_names_ok(names), "event names non-empty and unique")
	check(PlanetKinds.event_name(&"solar_storm") == "Solar storm", "solar storm name")
	check(PlanetKinds.event_name(&"nope") == "", "unknown event has no name")
