extends SceneTree
## Headless overworld slice 1 tests (#157): fuel drain and refill, flight, the sector's dock points, docking at the
## hub and at each derelict, and the return beside a derelict. Run: godot --headless --path . -s tests/test_overworld.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_overworld_tmp.json"

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: the overworld tests stay deterministic (#161)
	Profile.save_path = TMP
	Profile.current = Profile.new()
	test_fuel_drains_only_while_thrusting()
	test_empty_tank_stops_thrust()
	test_flight_moves_and_turns()
	test_sector_layout()
	await test_dock_points()
	await test_return_beside_derelict()
	test_boot_routes_to_space()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("overworld tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_fuel_drains_only_while_thrusting() -> void:
	var s := ShipState.new()
	s.step(1.0, 0.0, 0.0)
	check(s.fuel == ShipState.MAX_FUEL, "coasting burns no fuel")
	s.step(1.0, 1.0, 0.0)
	check(is_equal_approx(s.fuel, ShipState.MAX_FUEL - ShipState.FUEL_PER_SEC), "a second of thrust burns FUEL_PER_SEC")
	s.step(1.0, 0.0, 1.0)
	check(is_equal_approx(s.fuel, ShipState.MAX_FUEL - ShipState.FUEL_PER_SEC), "turning is free")
	s.refuel()
	check(s.fuel == ShipState.MAX_FUEL, "refuel fills the tank")
	s.free()


func test_empty_tank_stops_thrust() -> void:
	var s := ShipState.new()
	s.fuel = 0.1
	s.step(1.0, 1.0, 0.0)
	check(s.fuel == 0.0, "fuel clamps at zero")
	var v := s.velocity
	s.step(1.0, 1.0, 0.0)
	check(s.velocity.length() <= v.length(), "no thrust with an empty tank")
	s.free()


func test_flight_moves_and_turns() -> void:
	var s := ShipState.new()
	s.place(Vector2(500, 500), 0.0)
	for i in 60:
		s.step(1.0 / 60.0, 1.0, 0.0)
	check(s.position.y < 500 and absf(s.position.x - 500) < 0.01, "thrust at heading 0 flies up")
	var h := s.heading
	s.step(0.5, 0.0, 1.0)
	check(s.heading > h, "turning right raises the heading")
	s.place(Vector2(1, 1), 0.0)
	s.velocity = Vector2(-50, -50)
	s.step(1.0, 0.0, 0.0)
	check(s.position == Vector2(0, 0), "the ship stays inside the sector")
	s.free()


func test_sector_layout() -> void:
	var docks := Sector.docks()
	var derelicts := docks.filter(func(d: Sector.Dock) -> bool: return d.kind == Sector.DERELICT)
	check(docks.size() == 3 and derelicts.size() == 2, "the sector has the hub and 2 derelicts")
	check(Sector.nearest_dock(Vector2(0, 0)) == null, "open space has nothing to dock at")
	check(Sector.nearest_dock(docks[0].position + Vector2(10, 0)).id == &"hub", "near the hub finds the hub")


func make_space() -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	_went = ""
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	return m


func test_dock_points() -> void:
	var m := make_space()
	await process_frame
	check(not m.dock(), "docking in open space does nothing")
	check(_went == "", "no scene change in open space")
	# Fly to the hub: burn fuel first, so the refill is visible.
	m.ship.fuel = 10.0
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	check(m.dock() and _went == SpaceMap.STASH_SCENE, "docking at the hub opens the stash screen")
	check(m.ship.fuel == ShipState.MAX_FUEL, "the hub refills the tank (for credits since #160)")
	check(not ShipState.raid_from_space, "a hub dock is not a raid")
	for id in [&"derelict_a", &"derelict_b"]:
		_went = ""
		m.ship.place(Sector.dock_by_id(id).position + Vector2(0, 30), 0.0)
		check(m.dock() and _went == SpaceMap.RAID_SCENE, "docking at %s starts a raid" % id)
		check(ShipState.raid_from_space, "the raid from %s returns to space" % id)
		ShipState.raid_from_space = false
	m.queue_free()
	await process_frame


func test_return_beside_derelict() -> void:
	var m := make_space()
	await process_frame
	var d := Sector.dock_by_id(&"derelict_b")
	m.ship.fuel = 40.0
	m.ship.place(d.position, 0.0)
	m.dock()
	m.queue_free()
	await process_frame
	var back: SpaceMap = SPACE.instantiate()
	root.add_child(back)
	await process_frame
	check(back.ship.position.distance_to(d.position) <= Sector.DOCK_RADIUS + 40.0, "extracting lands you next to that derelict")
	check(back.ship.fuel == 40.0, "fuel carries through the raid")
	check(back.ship.velocity == Vector2.ZERO, "you come back at rest")
	back.queue_free()
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	await process_frame


func test_boot_routes_to_space() -> void:
	check(Boot.route(true, true) == Boot.SPACE_SCENE, "a finished-tutorial save boots into space")
	check(Boot.route(false) == Boot.RAID_SCENE, "a first launch is still the guided raid")
