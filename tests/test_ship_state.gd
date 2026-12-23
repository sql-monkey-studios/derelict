extends SceneTree
## Headless ShipState helper tests (#472): fuel helpers, clear_jets and the save snapshot.
## Run: godot --headless --path . -s tests/test_ship_state.gd. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	var saved_snapshot: Dictionary = ShipState.snapshot.duplicate(true)
	test_has_fuel()
	test_is_low()
	test_missing_units_and_cost()
	test_clear_jets()
	test_snapshot_round_trip()
	test_snapshot_rejects_bad_data()
	ShipState.snapshot = saved_snapshot
	print("ship state tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_has_fuel() -> void:
	var s := ShipState.new()
	s.fuel = 0.0
	check(not s.has_fuel(), "has_fuel is false at fuel 0")
	s.fuel = 0.001
	check(s.has_fuel(), "has_fuel is true just above 0")
	s.fuel = 0.0
	s.velocity = Vector2.ZERO
	s.step(0.1, 1.0, 0.0)
	check(s.velocity.length() == 0.0, "thrust with no fuel leaves speed unchanged")
	check(s.fuel == 0.0, "thrust with no fuel leaves fuel unchanged")
	s.free()


func test_is_low() -> void:
	var s := ShipState.new()
	s.fuel = ShipState.MAX_FUEL * ShipState.LOW_FUEL_FRACTION
	check(not s.is_low(), "is_low is false at exactly the threshold")
	s.fuel = ShipState.MAX_FUEL * ShipState.LOW_FUEL_FRACTION - 0.01
	check(s.is_low(), "is_low is true just below the threshold")
	s.free()


func test_missing_units_and_cost() -> void:
	var s := ShipState.new()
	s.fuel = ShipState.MAX_FUEL
	check(s.missing_units() == 0, "missing_units is 0 when full")
	s.fuel = ShipState.MAX_FUEL - 0.2
	check(s.missing_units() == 1, "a partial unit counts as 1")
	check(s.refuel_cost() == s.missing_units() * ShipState.FUEL_PRICE, "refuel_cost is missing_units * FUEL_PRICE (partial)")
	s.fuel = 0.0
	check(s.missing_units() == ceili(ShipState.MAX_FUEL), "empty tank misses ceil(MAX_FUEL)")
	check(s.refuel_cost() == ceili(ShipState.MAX_FUEL) * ShipState.FUEL_PRICE, "refuel_cost of an empty tank")
	s.free()


func test_clear_jets() -> void:
	var s := ShipState.new()
	for j in ShipState.JETS:
		s.jets[j] = 0.7
	s.boosting = true
	check(s.jet_power() > 0.0, "jets fire before clearing")
	s.clear_jets()
	var all_zero := true
	for j in ShipState.JETS:
		if s.jets[j] != 0.0:
			all_zero = false
	check(all_zero, "clear_jets zeroes every jet")
	check(not s.boosting, "clear_jets drops boosting")
	check(s.jet_power() == 0.0, "jet_power is 0 after clear_jets")
	s.free()


func test_snapshot_round_trip() -> void:
	var s := ShipState.new()
	s.fuel = 42.0
	s.position = Vector2(500, 600)
	s.heading = 1.0
	var before := s.to_dict()
	s.save_snapshot()
	s.fuel = 7.0
	s.position = Vector2(10, 20)
	s.heading = -2.0
	check(s.to_dict() != before, "state changed after saving")
	check(s.load_snapshot(), "load_snapshot returns true for a saved snapshot")
	check(s.to_dict() == before, "load_snapshot restores to_dict")
	s.free()


func test_snapshot_rejects_bad_data() -> void:
	var s := ShipState.new()
	s.fuel = 33.0
	s.position = Vector2(100, 200)
	var before := s.to_dict()
	ShipState.snapshot = {}
	check(not s.load_snapshot(), "empty snapshot returns false")
	check(s.to_dict() == before, "empty snapshot leaves state unchanged")
	ShipState.snapshot = {"fuel": "lots", "x": null, "garbage": [1, 2]}
	check(not s.load_snapshot(), "garbage snapshot returns false")
	check(s.to_dict() == before, "garbage snapshot leaves state unchanged")
	s.free()
