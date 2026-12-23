extends SceneTree
## Headless docking speed tests (#779): a ship docks only at ShipState.DOCK_MAX_SPEED or slower, at the hub and at the
## derelicts, and the dock hint says why it is refused. Run: godot --headless --path . -s tests/test_dock_speed.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_dock_speed_tmp.json"

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: deterministic (#161)
	Profile.save_path = TMP
	test_limit()
	await test_every_dock_refuses_a_fast_ship()
	await test_interact_key()
	await test_flight_assist_brakes_into_a_dock()
	await test_dry_ship_still_has_the_beacon()
	await test_hint()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("dock speed tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_space() -> SpaceMap:
	Profile.current = Profile.new()
	Profile.current.credits = 500
	ShipState.snapshot = {}
	ShipState.end_dock_visit()
	_went = ""
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	m.set_physics_process(false) # the tests step the ship themselves
	return m


func finish(m: SpaceMap) -> void:
	m.queue_free()
	await process_frame
	ShipState.snapshot = {}
	ShipState.end_dock_visit()


## Puts the ship on dock `id`, moving at `velocity`.
func approach(m: SpaceMap, id: StringName, velocity: Vector2) -> void:
	m.ship.place(Sector.dock_by_id(id).position, 0.0)
	m.ship.velocity = velocity


func test_limit() -> void:
	var s := ShipState.new()
	check(s.slow_enough_to_dock(), "a ship at rest is slow enough")
	s.velocity = Vector2(0, -ShipState.DOCK_MAX_SPEED)
	check(s.slow_enough_to_dock(), "exactly the limit is slow enough")
	s.velocity = Vector2(0, -ShipState.DOCK_MAX_SPEED - 0.5)
	check(not s.slow_enough_to_dock(), "just over the limit is too fast")
	s.velocity = Vector2(20, 20)
	check(not s.slow_enough_to_dock(), "the speed counts, not each axis (20 and 20 is 28)")
	s.free()


func test_every_dock_refuses_a_fast_ship() -> void:
	for d in Sector.docks():
		var m := make_space()
		await process_frame
		m.ship.last_dock = &"elsewhere"
		approach(m, d.id, Vector2(ShipState.MAX_SPEED, 0))
		var at := m.ship.position
		check(not m.dock() and _went == "", "%s refuses a ship at top speed" % d.id)
		check(m.ship.velocity.x == ShipState.MAX_SPEED and m.ship.position == at, "%s: a refused ship flies on untouched" % d.id)
		check(not ShipState.raid_from_space and ShipState.raid_dock == &"" and m.ship.last_dock == &"elsewhere", "%s: a refused dock starts nothing" % d.id)
		m.ship.velocity = Vector2(ShipState.DOCK_MAX_SPEED, 0)
		var expected := SpaceMap.STASH_SCENE if d.kind == Sector.HUB else SpaceMap.RAID_SCENE
		check(m.dock() and _went == expected, "%s takes the same ship once it has slowed down" % d.id)
		await finish(m)


func test_interact_key() -> void:
	var m := make_space()
	await process_frame
	var e := InputEventAction.new()
	e.action = &"interact"
	e.pressed = true
	approach(m, &"derelict_a", Vector2(0, 80))
	m._unhandled_input(e)
	check(_went == "", "pressing dock at 80 px/s does nothing")
	m.ship.velocity = Vector2(0, 10)
	m._unhandled_input(e)
	check(_went == SpaceMap.RAID_SCENE, "pressing dock at 10 px/s starts the raid")
	await finish(m)


## The limit is reachable in play: from top speed at the edge of the dock circle, letting go of the keys is enough.
func test_flight_assist_brakes_into_a_dock() -> void:
	var m := make_space()
	await process_frame
	var d := Sector.dock_by_id(&"derelict_b")
	m.ship.place(d.position - Vector2(Sector.DOCK_RADIUS, 0), 0.0)
	m.ship.velocity = Vector2(ShipState.MAX_SPEED, 0)
	var ticks := 0
	while not m.ship.slow_enough_to_dock() and ticks < 600:
		m.ship.step_jets(1.0 / 60.0, 0.0, 0.0, 0.0, 0.0)
		ticks += 1
	var past := m.ship.position.x - d.position.x # before dock() moves the ship
	check(m.dock(), "flight assist slows a top-speed ship in time to dock (%d ticks, %.0f px past the centre)" % [ticks, past])
	await finish(m)


func test_dry_ship_still_has_the_beacon() -> void:
	var m := make_space()
	await process_frame
	approach(m, &"hub", Vector2(60, 0))
	m.ship.fuel = 0.0
	m.ship.step_jets(0.1, 0.0, 0.0, 0.0, 0.0)
	check(m.ship.velocity.x == 60.0 and not m.dock(), "a dry ship cannot brake, so it cannot dock at speed")
	m._refresh_hud()
	check(m._hint.text.contains("Too fast to dock") and m._hint.text.contains("Distress beacon"), "the dry hint says both why and the way out")
	check(m.beacon(1.0) and m.ship.has_fuel() and m.ship.velocity == Vector2.ZERO, "the beacon tows it to the hub, refuelled and at rest")
	m._close_tow_panel()
	approach(m, &"hub", Vector2(15, 0))
	m.ship.fuel = 0.0
	check(m.dock() and _went == SpaceMap.STASH_SCENE, "a dry ship that drifts in slowly still docks")
	await finish(m)


func test_hint() -> void:
	var m := make_space()
	await process_frame
	approach(m, &"derelict_a", Vector2(ShipState.DOCK_MAX_SPEED, 0))
	m._refresh_hud()
	check(m._hint.text == "E: dock at Derelict Freighter" and m._hint.modulate == Color.WHITE, "a slow ship gets the dock key")
	m.ship.velocity = Vector2(ShipState.DOCK_MAX_SPEED + 0.2, 0)
	m._refresh_hud()
	check(m._hint.text == "Too fast to dock at Derelict Freighter: speed 26, max 25", "a fast ship is told its speed, rounded up past the limit")
	check(m._hint.modulate == SpaceMap.TOO_FAST_COLOR, "the too-fast hint is amber")
	m.ship.velocity = Vector2(ShipState.MAX_SPEED, 0)
	m.ship.fuel = 0.0
	m._refresh_hud()
	var w := ThemeDB.fallback_font.get_string_size(m._hint.text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	check(8.0 + w <= 640.0, "the longest hint (dry and too fast) is %d px wide at x=8, inside 640" % w)
	m.ship.fuel = 50.0
	m.ship.position = Vector2(1500, 900)
	m._refresh_hud()
	check(m._hint.text == "" and m._hint.modulate == Color.WHITE, "no hint in open space, however fast")
	await finish(m)
