extends SceneTree
## Headless ship module data tests (#553). Run: godot --headless --path . -s tests/test_ship_modules.gd
## Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_categories()
	test_category_names()
	test_crafted_ids()
	test_crafted_names()
	test_shielded_hold_matches_factions()
	print("ship modules tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_categories() -> void:
	check(ShipModules.Category.size() == 5, "exactly 5 categories")
	check(ShipModules.Category.keys() == ["WEAPON", "DEFENSE", "UTILITY", "CARGO", "CREW"], "category order")


func test_category_names() -> void:
	var expected := ["Weapon", "Defense", "Utility", "Cargo", "Crew"]
	var seen := {}
	for i in expected.size():
		check(ShipModules.category_name(i) == expected[i], "category name " + expected[i])
		seen[ShipModules.category_name(i)] = true
	check(seen.size() == 5 and not seen.has(""), "category names unique and non-empty")
	check(ShipModules.CATEGORY_NAMES.size() == ShipModules.Category.size(), "category names match the enum size")
	check(ShipModules.category_name(-1) == "", "negative category has no name")
	check(ShipModules.category_name(ShipModules.Category.size()) == "", "out-of-range category has no name")


func test_crafted_ids() -> void:
	check(ShipModules.CRAFTED == [&"hold_expander", &"fuel_tank", &"shielded_hold"], "crafted ids")
	var seen := {}
	for id in ShipModules.CRAFTED:
		seen[id] = true
	check(seen.size() == 3, "crafted ids unique")


func test_crafted_names() -> void:
	var seen := {}
	for id in ShipModules.CRAFTED:
		var n := ShipModules.crafted_name(id)
		check(n != "", "crafted name non-empty for " + String(id))
		seen[n] = true
	check(seen.size() == 3, "crafted names unique")
	check(ShipModules.crafted_name(&"shielded_hold") == "Shielded hold", "Shielded hold name")
	check(ShipModules.crafted_name(&"nope") == "", "unknown crafted module has no name")
	check(ShipModules.CRAFTED_NAMES.size() == ShipModules.CRAFTED.size(), "crafted names match the crafted ids")
	check(ShipModules.SHIELDED_HOLD == &"shielded_hold", "SHIELDED_HOLD id")
	check(ShipModules.CRAFTED.has(ShipModules.SHIELDED_HOLD), "CRAFTED contains SHIELDED_HOLD")


func test_shielded_hold_matches_factions() -> void:
	check(ShipModules.CRAFTED.has(&"shielded_hold"), "CRAFTED has shielded_hold")
	check(Factions.unlocks(Factions.Faction.PIRATES).has(&"shielded_hold"), "Pirates unlock shielded_hold")
