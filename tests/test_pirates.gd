extends SceneTree
## Headless tests for overworld slice 3 (#161): roaming pirates, shield/hull, the engine stall, ship combat outcomes
## and the hold-loss rule. Everything runs on the simulation classes with no SpaceMap in the tree (server-owned shape).
## Run: godot --headless --path . -s tests/test_pirates.gd

const DT := 1.0 / 60.0
const IDS: Array[StringName] = [&"ammo", &"bandage", &"medkit", &"frag", &"pistol", &"smg", &"rifle", &"alien_alloy", &"scrap", &"battery"]

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_shield_then_hull()
	test_stall_rule()
	test_stall_blocks_flight()
	test_ship_dict_compat()
	test_anchors_far_from_docks()
	test_spawn()
	test_chase_radius()
	test_safe_zone()
	test_fire()
	test_turret_damage()
	test_stalled_player_is_boarded_in_time()
	test_board_trigger_once()
	test_ship_lost_beats_boarded()
	test_hold_fire_while_disabled()
	test_step_paused_is_noop()
	test_step_latched_is_noop()
	test_shot_expiry_and_hit()
	test_null_ship_helpers()
	test_hold_loss_fraction()
	test_boarders_for()
	print("pirates tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _combat(seed_value := 1, pos := Vector2(2500, 2000)) -> SpaceCombat:
	var ship := ShipState.new()
	ship.place(pos, 0.0)
	var c := SpaceCombat.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	c.setup(ship, rng)
	return c


func _free(c: SpaceCombat) -> void:
	c.ship.free()
	c.free()


func test_shield_then_hull() -> void:
	var h := ShipHull.new(60.0, 100.0)
	h.take_hit(40.0)
	check(h.shield == 20.0 and h.hull == 100.0, "a hit drains the shield first")
	h.take_hit(25.0)
	check(h.shield == 0.0 and h.hull == 95.0, "damage past the shield spills into the hull (25 on shield 20: hull -5)")
	check(h.is_stalled(), "the shield reaching 0 stalls the engines")
	h.take_hit(500.0)
	check(h.is_destroyed() and h.hull == 0.0, "hull 0 is destroyed and never negative")


func test_stall_rule() -> void:
	var h := ShipHull.new()
	h.take_hit(60.0)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "a stall lasts STALL_TIME")
	h.step(0.5)
	h.take_hit(10.0) # at shield 0: not re-armed, the stall does not restart
	check(h.stall_left < ShipHull.STALL_TIME - 0.4, "a second hit at shield 0 does not re-stall")
	for i in int(7.0 / DT):
		h.step(DT)
	check(not h.is_stalled(), "the stall ends after STALL_TIME")
	check(h.shield > 0.0, "the shield regenerates after REGEN_DELAY without a hit")
	h.take_hit(h.shield)
	check(is_equal_approx(h.stall_left, ShipHull.STALL_TIME), "once regenerated above 0, a hit to 0 stalls again")


func test_stall_blocks_flight() -> void:
	var ship := ShipState.new()
	ship.place(Vector2(2000, 2000), 0.0)
	ship.velocity = Vector2(40, 0)
	ship.hull_state.take_hit(60.0)
	var fuel := ship.fuel
	for i in 60:
		ship.step_jets(DT, 1.0, 0.0, 0.0, 0.0)
	check(ship.is_stalled(), "the ship is stalled at shield 0")
	check(is_equal_approx(ship.velocity.x, 40.0) and ship.velocity.y == 0.0, "no key and no flight assist acts while stalled: the ship coasts")
	check(ship.fuel == fuel, "no fuel burns while stalled")
	var all_off := true
	for j in ShipState.JETS:
		all_off = all_off and ship.jets[j] == 0.0
	check(all_off, "every jet is off while stalled")
	var spd := ship.velocity.length()
	ship.step(DT, 1.0, 0.0)
	check(ship.velocity.length() <= spd and ship.fuel == fuel, "rotate_thrust thrust is ignored while stalled")
	var fired := ship.tick_turret(DT, true)
	check(fired, "the turret still fires while stalled")
	var t := 0.0
	while ship.is_stalled() and t < 20.0:
		ship.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
		t += DT
	check(t > ShipHull.STALL_TIME - 1.1 and t < ShipHull.STALL_TIME - 0.9, "the stall ends STALL_TIME after the hit (1 s already flown)")
	ship.free()


func test_ship_dict_compat() -> void:
	var ship := ShipState.new()
	var old := {"fuel": 50.0, "x": 1500.0, "y": 1500.0, "heading": 0.0, "last_dock": "hub", "waypoint": ""}
	check(ship.from_dict(old) and ship.hull_state.shield == 60.0 and ship.hull_state.hull == 100.0, "a #160 ship dict without shield/hull loads full")
	ship.hull_state.take_hit(70.0)
	var d := ship.to_dict()
	var back := ShipState.new()
	check(back.from_dict(d) and back.hull_state.shield == 0.0 and back.hull_state.hull == 90.0, "shield and hull round-trip")
	check(not back.is_stalled(), "a loaded ship is not stalled; a ship saved at shield 0 does not stall on its next hit")
	var bad := old.duplicate()
	bad["shield"] = NAN
	bad["hull"] = 10.0
	var third := ShipState.new()
	check(third.from_dict(bad) and third.hull_state.shield == 60.0 and third.hull_state.hull == 10.0, "a non-finite shield falls back to full, the rest still loads")
	ship.free()
	back.free()
	third.free()


func test_anchors_far_from_docks() -> void:
	var ok := true
	for a in Sector.pirate_anchors():
		for d in Sector.docks():
			ok = ok and a.distance_to(d.position) >= 900.0
	check(ok, "every pirate anchor is at least 900 px from every dock")


func test_spawn() -> void:
	var spots: Array[Vector2] = [Sector.dock_by_id(Sector.HUB).position + Sector.UNDOCK_OFFSET,
		Sector.dock_by_id(&"derelict_a").position + Sector.UNDOCK_OFFSET, Sector.dock_by_id(&"derelict_b").position + Sector.UNDOCK_OFFSET]
	for a in Sector.pirate_anchors():
		spots.append(a + Vector2(100, 0))
	var hub := Sector.dock_by_id(Sector.HUB).position
	var counts_ok := true
	var safe_ok := true
	var far_ok := true
	for spot in spots:
		for seed_value in range(1, 21):
			var c := _combat(seed_value, spot)
			c.spawn_pirates(spot)
			counts_ok = counts_ok and c.pirates.size() >= 1 and c.pirates.size() <= 3
			for p in c.pirates:
				safe_ok = safe_ok and p.position.distance_to(hub) >= Sector.HUB_SAFE_RADIUS
				far_ok = far_ok and p.position.distance_to(spot) >= 900.0
			_free(c)
	check(counts_ok, "1-3 pirates spawn for seeds 1..20 from every start")
	check(safe_ok, "no pirate spawns inside the hub safe zone")
	check(far_ok, "pirates spawn at least 900 px from the player")
	var c := _combat(1)
	c.spawn_count_override = 0
	c.spawn_pirates(spots[0])
	check(c.pirates.is_empty(), "spawn_count_override 0 spawns none")
	_free(c)


func _pirate_near(dist: float, anchor := Vector2(2000, 2000)) -> PirateShip:
	return PirateShip.new(Vector2(2000, 2000), anchor)


func test_chase_radius() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	var p := _pirate_near(0.0)
	p.think(DT, Vector2(2499, 2000), false, rng)
	check(p.state == PirateShip.State.CHASE, "a pirate 499 px away chases")
	var q := _pirate_near(0.0)
	q.think(DT, Vector2(2501, 2000), false, rng)
	check(q.state == PirateShip.State.ROAM, "a pirate 501 px away roams")
	p.position = Vector2(2000, 2000)
	p.think(DT, Vector2(2760, 2000), false, rng)
	check(p.state == PirateShip.State.ROAM, "a chasing pirate gives up past the 750 px leash")


func test_safe_zone() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var hub := Sector.dock_by_id(Sector.HUB).position
	var p := PirateShip.new(hub + Vector2(0, -500), hub) # anchor on the hub: its roam targets reach into the zone
	var player := hub + Vector2(0, 100)
	var chased := false
	var inside := false
	for i in 600:
		p.think(DT, player, false, rng)
		chased = chased or p.state == PirateShip.State.CHASE
		inside = inside or p.position.distance_to(hub) < Sector.HUB_SAFE_RADIUS - 0.01
	check(not chased, "a pirate never chases a player inside the hub safe zone")
	check(not inside, "a pirate never enters the hub safe zone")


func test_fire() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var p := PirateShip.new(Vector2(2000, 2000), Vector2(2000, 2000))
	var fires := 0
	for i in 60:
		if p.think(DT, Vector2(2200, 2000), false, rng):
			fires += 1
	check(fires >= 1 and fires <= 2, "a chasing pirate in range fires, respecting its cooldown (%d shots in 1 s)" % fires)
	var far := PirateShip.new(Vector2(2000, 2000), Vector2(2000, 2000))
	var far_fires := 0
	for i in 30:
		if far.think(DT, Vector2(2400, 2000), false, rng):
			far_fires += 1
	check(far_fires == 0, "a pirate out of range does not fire")


func test_turret_damage() -> void:
	var c := _combat(2, Vector2(2000, 2000))
	var p := PirateShip.new(Vector2(2000, 1900), Vector2(2000, 1900))
	c.pirates.append(p)
	c.ship.aim_turret(Vector2.UP)
	c.ship.tick_turret(DT, true)
	var t := 0
	while p.hull_state.shield == PirateShip.SHIELD and t < 90:
		c.step(DT)
		c.ship.tick_turret(DT, false)
		t += 1
	check(p.hull_state.shield == PirateShip.SHIELD - ShipState.TURRET_DAMAGE, "a bolt that reaches a pirate takes TURRET_DAMAGE off its shield")
	check(c.ship.bolts.is_empty(), "the bolt is consumed by the hit")
	t = 0
	while not c.pirates.is_empty() and t < 900:
		c.ship.tick_turret(DT, true)
		c.step(DT)
		t += 1
	check(c.pirates.is_empty(), "a pirate at hull 0 is removed")
	_free(c)


func test_stalled_player_is_boarded_in_time() -> void:
	var c := _combat(4, Vector2(2500, 2000))
	c.ship.hull_state.take_hit(c.ship.hull_state.shield)
	c.ship.velocity = Vector2(130, 0) # coasting away at top speed, no drag
	c.pirates.append(PirateShip.new(Vector2(2240, 2000), Vector2(2240, 2000)))
	var boarded := [0]
	c.boarded.connect(func(_n: int, _s: int) -> void: boarded[0] += 1)
	var shots_while_stalled := 0
	var t := 0.0
	while boarded[0] == 0 and t < ShipHull.STALL_TIME:
		c.ship.position += c.ship.velocity * DT
		c.ship.hull_state.step(DT)
		var before := c.shots.size()
		c.step(DT)
		if c.ship.hull_state.shield <= 0.0:
			shots_while_stalled += c.shots.size() - before
		t += DT
	check(shots_while_stalled == 0, "a pirate holds fire on a disabled target")
	check(boarded[0] == 1, "the pirate reaches board range before the stall ends (%.2f s)" % t)
	_free(c)


func test_board_trigger_once() -> void:
	var c := _combat(9, Vector2(2500, 2000))
	c.ship.hull_state.take_hit(c.ship.hull_state.shield)
	c.pirates.append(PirateShip.new(Vector2(2510, 2000), Vector2(2510, 2000)))
	var got: Array[int] = []
	c.boarded.connect(func(n: int, _s: int) -> void: got.append(n))
	for i in 30:
		c.step(DT)
	check(got.size() == 1 and got[0] >= Boarding.BOARDERS_MIN and got[0] <= Boarding.BOARDERS_MAX, "boarded fires exactly once with 2-4 boarders")
	check(not c.can_dock(), "the ship cannot dock once boarded")
	var healthy := _combat(9, Vector2(2500, 2000))
	check(healthy.can_dock(), "a healthy ship can dock")
	var stalled := _combat(9)
	stalled.ship.hull_state.take_hit(60.0)
	check(not stalled.can_dock(), "a stalled ship cannot dock")
	_free(c)
	_free(healthy)
	_free(stalled)


func test_ship_lost_beats_boarded() -> void:
	var c := _combat(11, Vector2(2500, 2000))
	c.ship.hull_state.take_hit(60.0)
	c.ship.hull_state.hull = 5.0
	c.pirates.append(PirateShip.new(Vector2(2510, 2000), Vector2(2510, 2000)))
	c.shots.append({"pos": c.ship.position, "vel": Vector2.ZERO, "damage": 20.0, "life": 1.0})
	var lost := [0]
	var boarded := [0]
	c.ship_lost.connect(func() -> void: lost[0] += 1)
	c.boarded.connect(func(_n: int, _s: int) -> void: boarded[0] += 1)
	for i in 10:
		c.step(DT)
	check(lost[0] == 1 and boarded[0] == 0, "hull 0 emits ship_lost once and nobody boards in the same tick")
	_free(c)


func test_hold_fire_while_disabled() -> void:
	var c := _combat(13, Vector2(2500, 2000))
	var p := PirateShip.new(Vector2(2300, 2000), Vector2(2300, 2000))
	c.pirates.append(p)
	c.ship.hull_state.take_hit(60.0)
	var fired_at_disabled := 0
	var regenerated := false
	for i in int(10.0 / DT):
		p.position = Vector2(2300, 2000) # keep it out of board range
		p.velocity = Vector2.ZERO
		var disabled := c.ship.hull_state.shield <= 0.0
		var before := c.shots.size()
		c.ship.hull_state.step(DT)
		c.step(DT)
		if disabled and c.ship.hull_state.shield <= 0.0:
			fired_at_disabled += maxi(0, c.shots.size() - before)
		regenerated = regenerated or c.ship.hull_state.shield > 0.0
	check(fired_at_disabled == 0, "pirates fire nothing at a target whose shield is 0")
	check(regenerated, "the shield regenerates above 0 after the stall")
	c.ship.hull_state.take_hit(c.ship.hull_state.shield)
	check(c.ship.hull_state.is_stalled(), "a later hit to 0 stalls again")
	check(not c.ship.hull_state.is_destroyed(), "the hull survives (damage came only from spill)")
	_free(c)


func _hold_of(n: int) -> Inventory:
	var inv := Inventory.new(10, 6)
	for i in n:
		inv.auto_place(ItemStack.new(ItemRegistry.get_def(IDS[i]), 1))
	return inv


func test_hold_loss_fraction() -> void:
	var expected := {10: 5, 5: 3, 1: 1, 0: 0}
	for n in expected:
		var all_ok := true
		for seed_value in range(1, 21):
			var rng := RandomNumberGenerator.new()
			rng.seed = seed_value
			var hold := _hold_of(n)
			var lost := Boarding.hold_loss(hold, Boarding.HOLD_LOSS_FRACTION, rng)
			var ids := {}
			for s in lost:
				ids[s.def.id] = true
			all_ok = all_ok and lost.size() == expected[n] and ids.size() == lost.size() and hold.items().size() == n - expected[n]
		check(all_ok, "a hold of %d stacks loses %d (ceil of half), distinct, the rest untouched" % [n, expected[n]])
	var a := RandomNumberGenerator.new()
	a.seed = 42
	var b := RandomNumberGenerator.new()
	b.seed = 42
	var la := Boarding.hold_loss(_hold_of(10), 0.5, a)
	var lb := Boarding.hold_loss(_hold_of(10), 0.5, b)
	var same := la.size() == lb.size()
	for i in la.size():
		same = same and la[i].def.id == lb[i].def.id
	check(same, "the same seed loses the same stacks")


func test_boarders_for() -> void:
	var ok := true
	for s in range(1, 50):
		var n := Boarding.boarders_for(s)
		ok = ok and n >= 2 and n <= 4
	check(ok, "boarders_for is always 2..4")


func test_step_paused_is_noop() -> void:
	var c := _combat(21, Vector2(2500, 2000))
	var p := PirateShip.new(Vector2(2300, 2000), Vector2(2300, 2000)) # in chase and fire range of the ship
	c.pirates.append(p)
	c.shots.append({"pos": Vector2(2000, 2000), "vel": Vector2(100, 0), "damage": 8.0, "life": 1.0})
	c.paused = true
	var start := p.position
	for i in 120:
		c.step(DT)
	check(c.shots.size() == 1 and c.shots[0].pos == Vector2(2000, 2000) and is_equal_approx(c.shots[0].life, 1.0), "a paused step moves no shot and spawns none")
	check(p.position == start and p.state == PirateShip.State.ROAM, "a paused pirate does not think (position and state unchanged)")
	c.paused = false
	for i in 30:
		c.step(DT)
	check(not c.shots.is_empty() and c.shots[0].pos != Vector2(2000, 2000) and c.shots[0].damage == 8.0 and p.position != start, "unpausing resumes the shot and the pirate")
	_free(c)


func test_step_latched_is_noop() -> void:
	for kind in [SpaceCombat.Outcome.SHIP_LOST, SpaceCombat.Outcome.BOARDED]:
		var c := _combat(23, Vector2(2500, 2000))
		var lost := [0]
		var boarded := [0]
		c.ship_lost.connect(func() -> void: lost[0] += 1)
		c.boarded.connect(func(_n: int, _s: int) -> void: boarded[0] += 1)
		c.ship.hull_state.take_hit(c.ship.hull_state.shield)
		c.pirates.append(PirateShip.new(Vector2(2510, 2000), Vector2(2510, 2000)))
		if kind == SpaceCombat.Outcome.SHIP_LOST:
			c.ship.hull_state.hull = 5.0
			c.shots.append({"pos": c.ship.position, "vel": Vector2.ZERO, "damage": 20.0, "life": 1.0})
		c.step(DT)
		var label := "SHIP_LOST" if kind == SpaceCombat.Outcome.SHIP_LOST else "BOARDED"
		check(c.outcome == kind, "%s latches on the first step" % label)
		check(lost[0] + boarded[0] == 1, "%s emits its signal once" % label)
		c.shots.append({"pos": Vector2(2000, 2000), "vel": Vector2(100, 0), "damage": 8.0, "life": 1.0})
		var pirate_pos := c.pirates[0].position if not c.pirates.is_empty() else Vector2.ZERO
		for i in 60:
			c.step(DT)
		check(c.shots[c.shots.size() - 1].pos == Vector2(2000, 2000), "a step after %s moves no shot" % label)
		check(lost[0] + boarded[0] == 1 and c.outcome == kind, "a step after %s emits nothing more (lost %d, boarded %d)" % [label, lost[0], boarded[0]])
		check(c.pirates.is_empty() or c.pirates[0].position == pirate_pos, "a pirate does not think after %s" % label)
		_free(c)


func test_shot_expiry_and_hit() -> void:
	var c := _combat(25, Vector2(2500, 2000))
	var shield := c.ship.hull_state.shield
	var hull := c.ship.hull_state.hull
	c.shots.append({"pos": Vector2(2000, 2000), "vel": Vector2.ZERO, "damage": 20.0, "life": DT * 0.5})
	c.shots.append({"pos": Vector2(2000, 2100), "vel": Vector2.ZERO, "damage": 20.0, "life": 1.0})
	c.step(DT)
	check(c.shots.size() == 1 and is_equal_approx(c.shots[0].life, 1.0 - DT), "a far shot whose life is shorter than one step is removed; a long-lived one stays")
	check(c.ship.hull_state.shield == shield and c.ship.hull_state.hull == hull, "an expired far shot does not damage the ship")
	c.shots.clear()
	c.shots.append({"pos": c.ship.position + Vector2(SpaceCombat.SHIP_RADIUS * 0.5, 0), "vel": Vector2.ZERO, "damage": 12.0, "life": 1.0})
	c.step(DT)
	check(c.shots.is_empty(), "a shot inside SHIP_RADIUS is consumed")
	check(is_equal_approx(c.ship.hull_state.shield, shield - 12.0) and c.ship.hull_state.hull == hull, "the hit takes its damage off the shield")
	c.shots.append({"pos": c.ship.position, "vel": Vector2.ZERO, "damage": 100.0, "life": 1.0})
	c.step(DT)
	check(c.shots.is_empty() and c.ship.hull_state.shield == 0.0 and c.ship.hull_state.hull < hull, "damage past the shield spills into the hull")
	_free(c)


func test_null_ship_helpers() -> void:
	var c := SpaceCombat.new()
	check(not c.engines_out(), "engines_out is false with no ship")
	check(c.stall_time() == 0.0, "stall_time is 0.0 with no ship")
	c.shots.append({"pos": Vector2.ZERO, "vel": Vector2(10, 0), "damage": 8.0, "life": 1.0})
	c.step(DT)
	check(c.outcome == SpaceCombat.Outcome.NONE and c.shots[0].pos == Vector2.ZERO, "step with no ship is a no-op and does not error")
	c.free()
