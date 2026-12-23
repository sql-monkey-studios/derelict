extends SceneTree
## Headless raid instance join rule tests (#551). Run: godot --headless --path . -s tests/test_raid_instances.gd
## Pure rules only; no clock, no networking. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_full_refused()
	test_boundary_players_and_time()
	test_empty_instance_joins()
	test_pick_first_joinable()
	test_pick_none()
	print("raid instances tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _inst(players: int, seconds_left: float) -> Dictionary:
	return {"players": players, "seconds_left": seconds_left}


func test_full_refused() -> void:
	_check(not RaidInstances.can_join(6, 900.0), "full instance refused")
	_check(not RaidInstances.can_join(7, 900.0), "over-full instance refused")


func test_boundary_players_and_time() -> void:
	_check(RaidInstances.can_join(5, 480.0), "5 players with 8:00 left joins")
	_check(not RaidInstances.can_join(5, 479.0), "7:59 left refused")
	_check(not RaidInstances.can_join(5, 479.99), "just under 8:00 refused")


func test_empty_instance_joins() -> void:
	_check(RaidInstances.can_join(0, 600.0), "empty instance with time joins")


func test_pick_first_joinable() -> void:
	var list := [_inst(6, 900.0), _inst(2, 100.0), _inst(3, 600.0), _inst(0, 900.0)]
	_check(RaidInstances.pick(list) == 2, "pick returns the first joinable index")
	_check(RaidInstances.pick([_inst(1, 480.0)]) == 0, "single joinable instance is index 0")


func test_pick_none() -> void:
	_check(RaidInstances.pick([]) == -1, "empty list gives -1")
	_check(RaidInstances.pick([_inst(6, 900.0), _inst(6, 700.0)]) == -1, "all full gives -1")
	_check(RaidInstances.pick([_inst(1, 60.0), _inst(0, 479.0)]) == -1, "all late gives -1")
