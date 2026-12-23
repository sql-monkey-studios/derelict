extends SceneTree
## Headless docking-fee rules tests (#703). Run: godot --headless --path . -s tests/test_docking_fees.gd
## Pure rules only. Expected values are literals worked out by hand from the design table. Exits 1 on any failure.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_every_cell()
	test_rounding()
	test_honored_free()
	test_out_of_range()
	print("docking fees tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_every_cell() -> void:
	# Rows: Places.Place (HUB, FRIENDLY_TOWN, LAWLESS_TOWN). Columns: Factions.Tier (UNKNOWN..HONORED).
	var expected := [
		[0, 0, 0, 0, 0],
		[20, 18, 15, 10, 0],
		[30, 27, 23, 15, 0],
	]
	for p in expected.size():
		for t in 5:
			var got := DockingFees.fee(p, t)
			_check(got == expected[p][t], "fee(place %d, tier %d) = %d, got %d" % [p, t, expected[p][t], got])


func test_rounding() -> void:
	_check(DockingFees.fee(Places.Place.FRIENDLY_TOWN, Factions.Tier.KNOWN) == 18, "friendly at Known = 18")
	_check(DockingFees.fee(Places.Place.LAWLESS_TOWN, Factions.Tier.KNOWN) == 27, "lawless at Known = 27")
	_check(DockingFees.fee(Places.Place.LAWLESS_TOWN, Factions.Tier.TRUSTED) == 23, "lawless at Trusted rounds 22.5 up to 23")


func test_honored_free() -> void:
	for p in 3:
		_check(DockingFees.fee(p, Factions.Tier.HONORED) == 0, "Honored docks free at place %d" % p)


func test_out_of_range() -> void:
	_check(DockingFees.fee(-1, 0) == 0, "negative place gives 0")
	_check(DockingFees.fee(99, 0) == 0, "unknown place gives 0")
	_check(DockingFees.fee(Places.Place.LAWLESS_TOWN, -1) == 30, "negative tier treated as Unknown")
	_check(DockingFees.fee(Places.Place.LAWLESS_TOWN, 99) == 30, "high tier treated as Unknown")
	_check(DockingFees.fee(Places.Place.FRIENDLY_TOWN, -5) == 20, "very negative tier treated as Unknown")
