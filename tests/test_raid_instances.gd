extends SceneTree
## Headless raid instance join rule tests (#551, #799). Run: godot --headless --path . -s tests/test_raid_instances.gd
## Pure rules only; no clock, no networking. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_full_refused()
	test_boundary_players_and_time()
	test_empty_instance_joins()
	test_longer_threshold()
	test_connection_slots()
	test_pick_busiest()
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
	_check(RaidInstances.CAPACITY == 8, "capacity is 8")
	_check(not RaidInstances.can_join(8, 900.0), "full instance refused")
	_check(not RaidInstances.can_join(9, 900.0), "over-full instance refused")


func test_boundary_players_and_time() -> void:
	_check(RaidInstances.can_join(7, 480.0), "7 players with 8:00 left joins")
	_check(not RaidInstances.can_join(7, 479.0), "7:59 left refused")
	_check(not RaidInstances.can_join(7, 479.99), "just under 8:00 refused")


func test_empty_instance_joins() -> void:
	_check(RaidInstances.can_join(0, 600.0), "empty instance with time joins")


func test_longer_threshold() -> void:
	_check(not RaidInstances.can_join(0, 511.0, 512.0), "511 s is under a 512 s threshold")
	_check(RaidInstances.can_join(0, 512.0, 512.0), "512 s meets a 512 s threshold")
	_check(RaidInstances.pick([_inst(3, 511.0), _inst(1, 512.0)], 512.0) == 1, "pick honours the threshold")


func test_connection_slots() -> void:
	var full := {"players": 7, "seconds_left": 900.0, "peers": 8}
	_check(RaidInstances.pick([full]) == -1, "no free connection slot: not joinable")
	full["peers"] = 7
	_check(RaidInstances.pick([full]) == 0, "one free connection slot: joinable")


func test_pick_busiest() -> void:
	var list := [_inst(2, 900.0), _inst(8, 900.0), _inst(5, 600.0), _inst(5, 700.0), _inst(5, 700.0),
			_inst(7, 100.0)]
	_check(RaidInstances.pick(list) == 3, "busiest joinable, then most time left, then oldest (first listed)")
	_check(RaidInstances.pick([_inst(1, 480.0)]) == 0, "single joinable instance is index 0")


func test_pick_none() -> void:
	_check(RaidInstances.pick([]) == -1, "empty list gives -1")
	_check(RaidInstances.pick([_inst(8, 900.0), _inst(8, 700.0)]) == -1, "all full gives -1")
	_check(RaidInstances.pick([_inst(1, 60.0), _inst(0, 479.0)]) == -1, "all late gives -1")
