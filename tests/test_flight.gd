extends SceneTree
## Headless overworld flight tests (#201): the four-jet scheme (each key's thrust direction, jets combining, inertia,
## flight assist, fuel, boost, weight), the mouse/stick-aimed turret that is independent of the hull, the per-ship
## scheme in ShipData (rotate_thrust still works), the input bindings, the waypoint (set/clear, the M map's location
## list and clicks) and that every new label fits 640x360 in 8 px type.
## Run: godot --headless --path . -s tests/test_flight.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_flight_tmp.json"
const DT := 1.0 / 60.0
const VIEW := Rect2(0, 0, 640, 360)

var _failures := 0
var _checks := 0
var _ships: Array[ShipState] = []


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: the flight tests stay deterministic (#161)
	Profile.save_path = TMP
	Profile.current = Profile.new()
	test_each_key_fires_its_jet_and_thrusts_the_opposite_way()
	test_jets_combine()
	test_inertia_with_assist_off()
	test_assist_brakes_to_a_stop()
	test_assist_is_per_axis()
	test_fuel_burn()
	test_boost()
	test_weight()
	test_empty_tank_coasts()
	test_turret_is_independent_of_the_hull()
	test_ship_data_names_the_scheme()
	test_input_bindings()
	await test_space_map_flies_by_scheme()
	await test_pad_aim_and_analog_jets()
	await test_flight_assist_toggle_and_hud()
	await test_jet_sound_and_flames()
	test_waypoint_state()
	await test_waypoint_in_the_sector_map()
	await test_waypoint_markers()
	await test_labels_fit()
	test_space_actions_do_not_clash()
	for s in _ships:
		s.free()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("flight tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


## A mid-sector ship with the given assist setting, so no bound is hit.
func make_ship(assist := false) -> ShipState:
	var s := ShipState.new()
	s.flight_assist = assist
	s.place(Vector2(2000, 1500), 0.0)
	_ships.append(s)
	return s


func run_ticks(s: ShipState, n: int, up := 0.0, down := 0.0, left := 0.0, right := 0.0, boost := false) -> void:
	for i in n:
		s.step_jets(DT, up, down, left, right, boost)


func fired(s: ShipState) -> Array:
	return ShipState.JETS.filter(func(j: StringName) -> bool: return s.jets[j] > 0.0)


func test_each_key_fires_its_jet_and_thrusts_the_opposite_way() -> void:
	var s := make_ship()
	run_ticks(s, 30, 1.0)
	check(s.velocity.y < 0.0 and s.velocity.x == 0.0 and fired(s) == [ShipState.JET_BOTTOM], "W fires the bottom jet and the ship goes up")
	s = make_ship()
	run_ticks(s, 30, 0.0, 1.0)
	check(s.velocity.y > 0.0 and s.velocity.x == 0.0 and fired(s) == [ShipState.JET_TOP], "S fires the top jet and the ship goes down")
	s = make_ship()
	run_ticks(s, 30, 0.0, 0.0, 1.0)
	check(s.velocity.x < 0.0 and s.velocity.y == 0.0 and fired(s) == [ShipState.JET_RIGHT], "A fires the right jet and the ship goes left")
	s = make_ship()
	run_ticks(s, 30, 0.0, 0.0, 0.0, 1.0)
	check(s.velocity.x > 0.0 and s.velocity.y == 0.0 and fired(s) == [ShipState.JET_LEFT], "D fires the left jet and the ship goes right")
	var expect := ShipState.JET_ACCEL * 0.5
	check(is_equal_approx(s.velocity.x, expect), "a jet accelerates the ship JET_ACCEL px/s^2 (%.1f after 0.5 s)" % s.velocity.x)
	check(s.heading == 0.0, "the hull keeps its orientation")


func test_jets_combine() -> void:
	var s := make_ship()
	run_ticks(s, 30, 1.0, 0.0, 0.0, 1.0)
	check(s.velocity.y < 0.0 and s.velocity.x > 0.0 and is_equal_approx(absf(s.velocity.x), absf(s.velocity.y)), "W + D fires two jets and flies diagonally up-right")
	check(fired(s).size() == 2, "both jets show a flame")
	s = make_ship()
	run_ticks(s, 30, 1.0, 1.0)
	check(s.velocity.length() < 0.001 and fired(s).size() == 2, "W + S fires both jets and they cancel")
	s = make_ship()
	run_ticks(s, 60, 1.0, 0.0, 1.0)
	check(s.velocity.y < 0.0 and s.velocity.x < 0.0, "W + A flies up-left")


func test_inertia_with_assist_off() -> void:
	var s := make_ship(false)
	run_ticks(s, 60, 0.0, 0.0, 0.0, 1.0) # a second of D
	var v := s.velocity
	var fuel := s.fuel
	var x := s.position.x
	run_ticks(s, 240, 0.0, 0.0, 0.0, 0.0) # 4 s of coasting
	check(s.velocity.is_equal_approx(v) and v.x > 0.0, "with assist off the ship keeps its velocity (inertia)")
	check(s.position.x > x + 3.0 * v.x, "and keeps moving: %.0f px in 4 s" % (s.position.x - x))
	check(s.fuel == fuel and fired(s).is_empty(), "coasting fires no jet and burns no fuel")


func test_assist_brakes_to_a_stop() -> void:
	var s := make_ship(false)
	run_ticks(s, 60, 1.0, 0.0, 0.0, 1.0) # up-right for a second
	s.flight_assist = true
	var started := s.velocity
	var ticks := 0
	var reversed := false
	var braked_with: Array = []
	while s.velocity.length() > 0.0 and ticks < 600:
		s.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
		ticks += 1
		for j in fired(s):
			if not braked_with.has(j):
				braked_with.append(j)
		if s.velocity.x < 0.0 or s.velocity.y > 0.0:
			reversed = true
	check(s.velocity == Vector2.ZERO and ticks < 600, "with assist on and no key the ship brakes to a dead stop (%d ticks)" % ticks)
	check(not reversed, "the braking never overshoots into the other direction")
	check(braked_with.has(ShipState.JET_TOP) and braked_with.has(ShipState.JET_RIGHT) and started.x > 0.0 and started.y < 0.0,
		"it brakes with the opposing jets: moving up fires the top jet, moving right fires the right one")
	s.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
	check(fired(s).is_empty(), "a stopped ship fires nothing")


func test_assist_is_per_axis() -> void:
	var s := make_ship(false)
	run_ticks(s, 60, 1.0, 0.0, 0.0, 1.0)
	s.flight_assist = true
	var vx := s.velocity.x
	run_ticks(s, 90, 0.0, 0.0, 0.0, 1.0) # still holding D: only the vertical axis is braked
	check(s.velocity.y == 0.0 and s.velocity.x >= vx, "assist brakes the axis with no key and leaves the held one alone")


func test_fuel_burn() -> void:
	var s := make_ship(false)
	run_ticks(s, 60, 1.0)
	check(is_equal_approx(s.fuel, ShipState.MAX_FUEL - ShipState.JET_FUEL_PER_SEC), "one jet burns JET_FUEL_PER_SEC per second")
	s = make_ship(false)
	run_ticks(s, 60, 1.0, 0.0, 0.0, 1.0)
	check(is_equal_approx(s.fuel, ShipState.MAX_FUEL - 2.0 * ShipState.JET_FUEL_PER_SEC), "two jets burn twice as much")
	s = make_ship(false)
	run_ticks(s, 60, 0.5)
	check(is_equal_approx(s.fuel, ShipState.MAX_FUEL - 0.5 * ShipState.JET_FUEL_PER_SEC), "a half-pushed stick burns half")
	# Assist braking costs fuel; coasting does not.
	var braker := make_ship(false)
	braker.velocity = Vector2(80, 0)
	braker.flight_assist = true
	var before := braker.fuel
	run_ticks(braker, 120, 0.0, 0.0, 0.0, 0.0)
	check(braker.velocity == Vector2.ZERO and braker.fuel < before, "assist braking burns fuel (%.2f)" % (before - braker.fuel))
	var coaster := make_ship(false)
	coaster.velocity = Vector2(80, 0)
	before = coaster.fuel
	run_ticks(coaster, 120, 0.0, 0.0, 0.0, 0.0)
	check(coaster.fuel == before and coaster.velocity.x == 80.0, "coasting with assist off burns no fuel")
	var stopped := make_ship(true)
	run_ticks(stopped, 120, 0.0, 0.0, 0.0, 0.0)
	check(stopped.fuel == ShipState.MAX_FUEL, "a ship at rest burns nothing with assist on")


func test_boost() -> void:
	var plain := make_ship()
	run_ticks(plain, 30, 1.0)
	var boosted := make_ship()
	run_ticks(boosted, 30, 1.0, 0.0, 0.0, 0.0, true)
	check(is_equal_approx(boosted.velocity.y, plain.velocity.y * ShipState.BOOST_THRUST), "boost fires the held jet %sx harder" % ShipState.BOOST_THRUST)
	var burn_plain := ShipState.MAX_FUEL - plain.fuel
	var burn_boost := ShipState.MAX_FUEL - boosted.fuel
	check(is_equal_approx(burn_boost, burn_plain * ShipState.BOOST_FUEL) and boosted.boosting, "and burns %sx the fuel" % ShipState.BOOST_FUEL)
	var idle := make_ship()
	run_ticks(idle, 10, 0.0, 0.0, 0.0, 0.0, true)
	check(not idle.boosting and idle.fuel == ShipState.MAX_FUEL, "boost with no jet held does nothing")


func test_weight() -> void:
	var light := make_ship()
	run_ticks(light, 30, 1.0)
	var heavy := make_ship()
	heavy.apply_data({"id": &"hauler", "scheme": ShipData.SCHEME_FOUR_JET, "weight": 2.0})
	run_ticks(heavy, 30, 1.0)
	check(is_equal_approx(heavy.velocity.y * 2.0, light.velocity.y), "a ship twice as heavy accelerates half as fast")
	var l := make_ship(false)
	l.velocity = Vector2(80, 0)
	l.flight_assist = true
	var h := make_ship(false)
	h.apply_data({"id": &"hauler", "scheme": ShipData.SCHEME_FOUR_JET, "weight": 2.0})
	h.velocity = Vector2(80, 0)
	h.flight_assist = true
	var lt := 0
	while l.velocity.length() > 0.0 and lt < 2000:
		l.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
		lt += 1
	var ht := 0
	while h.velocity.length() > 0.0 and ht < 2000:
		h.step_jets(DT, 0.0, 0.0, 0.0, 0.0)
		ht += 1
	check(ht > lt * 1.8, "and brakes more slowly (%d ticks vs %d)" % [ht, lt])


func test_empty_tank_coasts() -> void:
	var s := make_ship(true)
	s.velocity = Vector2(50, 0)
	s.fuel = 0.0
	run_ticks(s, 60, 1.0)
	check(s.velocity == Vector2(50, 0) and fired(s).is_empty() and s.fuel == 0.0, "an empty tank fires no jet, not even the assist, and the ship coasts")
	s.fuel = 0.001 # the last drops: a weaker burn, never negative fuel
	run_ticks(s, 10, 1.0)
	check(s.fuel == 0.0 and s.velocity.y > -ShipState.JET_ACCEL * 0.2, "the last drops of fuel give a weak burn and clamp at zero")


func test_turret_is_independent_of_the_hull() -> void:
	var s := make_ship()
	s.aim_turret(Vector2(1, 0))
	check(is_zero_approx(s.turret_angle) and s.turret_dir().is_equal_approx(Vector2.RIGHT), "the turret aims at the cursor direction")
	var heading := s.heading
	run_ticks(s, 30, 1.0, 0.0, 1.0)
	s.aim_turret(Vector2(0, 1))
	check(s.heading == heading and s.turret_dir().is_equal_approx(Vector2.DOWN), "flying never turns the hull or the turret, and aiming never turns the hull")
	s.aim_turret(Vector2.ZERO)
	check(s.turret_dir().is_equal_approx(Vector2.DOWN), "a zero aim vector keeps the last aim")
	var velocity := s.velocity
	s.aim_turret(Vector2(-1, -1))
	check(s.velocity == velocity, "aiming does not push the ship")
	check(s.tick_turret(DT, true) and s.bolts.size() == 1, "firing launches a tracer bolt")
	check(not s.tick_turret(DT, true) and s.bolts.size() == 1, "the turret has a cooldown")
	check(s.bolts[0].vel.normalized().dot(Vector2(-1, -1).normalized()) > 0.9, "the bolt flies along the aim")
	for i in int(ShipState.BOLT_LIFE / DT) + 2:
		s.tick_turret(DT, false)
	check(s.bolts.is_empty(), "bolts expire")


func test_ship_data_names_the_scheme() -> void:
	check(ShipData.starter().scheme == ShipData.SCHEME_FOUR_JET, "the starter ship's data names the four-jet scheme")
	var s := ShipState.new()
	check(s.scheme == ShipData.SCHEME_FOUR_JET and s.weight == 1.0, "a new ship takes its scheme and weight from the starter data")
	s.apply_data({"id": &"interceptor", "scheme": ShipData.SCHEME_ROTATE_THRUST, "weight": 0.6})
	check(s.scheme == ShipData.SCHEME_ROTATE_THRUST and is_equal_approx(s.weight, 0.6), "another ship's data selects rotate_thrust")
	check(ShipData.get_ship(&"nonsense").scheme == ShipData.SCHEME_FOUR_JET, "an unknown ship id falls back to the starter")
	s.free()


func binding_names(action: StringName) -> Array[String]:
	var out: Array[String] = []
	for e in InputMap.action_get_events(action):
		out.append(InputGlyphs.event_name(e))
	return out


func test_input_bindings() -> void:
	check(binding_names(&"jet_up").has("W") and binding_names(&"jet_down").has("S") and binding_names(&"jet_left").has("A") and binding_names(&"jet_right").has("D"), "W/S/A/D are the jet keys")
	for a in [&"jet_up", &"jet_down", &"jet_left", &"jet_right"]:
		check(binding_names(a).has("L Stick"), "the left stick fires %s (analog)" % a)
	check(binding_names(&"ship_boost").has("Shift") and binding_names(&"ship_boost").has("LB"), "Shift and the left bumper boost")
	check(binding_names(&"flight_assist").has("F") and binding_names(&"flight_assist").has("A"), "F and the pad A button toggle flight assist")
	check(binding_names(&"ship_fire").has("Mouse L") and binding_names(&"ship_fire").has("RT"), "the left mouse button and the right trigger fire the turret")
	check(binding_names(&"aim_right").has("R Stick") and binding_names(&"aim_up").has("R Stick"), "the right stick aims the turret")


func make_space(scheme := ShipData.SCHEME_FOUR_JET) -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	InputDevice.current = InputDevice.KBM
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	Profile.current.undock_hint_seen = true
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(_path: String) -> void: pass
	root.add_child(m)
	if scheme != ShipData.SCHEME_FOUR_JET:
		m.ship.apply_data({"id": &"interceptor", "scheme": scheme, "weight": 1.0})
	return m


func finish(m: SpaceMap) -> void:
	for a in [&"jet_up", &"jet_down", &"jet_left", &"jet_right", &"ship_boost", &"ship_fire", &"move_up", &"move_left", &"move_right", &"aim_right"]:
		Input.action_release(a)
	InputDevice.current = InputDevice.KBM
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func action_event(action: StringName) -> InputEventAction:
	var ev := InputEventAction.new()
	ev.action = action
	ev.pressed = true
	return ev


func test_space_map_flies_by_scheme() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	Input.action_press(&"jet_up")
	m._fly(0.1)
	check(m.ship.velocity.y < 0.0 and m.ship.heading == 0.0, "the starter ship flies with its four jets (the hull stays at heading 0)")
	Input.action_release(&"jet_up")
	Input.action_press(&"move_left")
	m._fly(0.1)
	check(m.ship.heading == 0.0, "the old turn keys do nothing to a four-jet hull")
	await finish(m)
	m = make_space(ShipData.SCHEME_ROTATE_THRUST)
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	Input.action_press(&"move_right")
	Input.action_press(&"move_up")
	m._fly(0.1)
	check(m.ship.heading > 0.0 and m.ship.velocity.length() > 0.0 and m.ship.jet_power() == 0.0, "a rotate_thrust ship still turns with A/D and thrusts with W (selected by its ship data)")
	check(m.flight_hud_text() == "", "a rotate_thrust ship has no flight assist HUD")
	await finish(m)


func test_pad_aim_and_analog_jets() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	InputDevice.current = InputDevice.PAD
	Input.action_press(&"aim_right", 1.0)
	var aim := m.aim_direction()
	m.ship.aim_turret(aim)
	check(aim.normalized().is_equal_approx(Vector2.RIGHT) and is_zero_approx(m.ship.turret_angle), "the right stick aims the turret")
	Input.action_release(&"aim_right")
	check(m.aim_direction().normalized().is_equal_approx(Vector2.RIGHT), "the last stick aim holds while the stick rests")
	InputDevice.current = InputDevice.KBM
	check(m.aim_direction().is_equal_approx(m.get_global_mouse_position() - m.ship.position), "on keyboard and mouse the turret aims at the cursor")
	# Left stick: analog strength scales the jet.
	Input.action_press(&"jet_right", 0.5)
	m._fly(0.5)
	var half := m.ship.velocity.x
	check(half > 0.0 and is_equal_approx(half, ShipState.JET_ACCEL * 0.5 * 0.5) and is_equal_approx(m.ship.jets[ShipState.JET_LEFT], 0.5), "a half-pushed stick fires the jet at half power")
	await finish(m)


func test_flight_assist_toggle_and_hud() -> void:
	var m := make_space()
	await process_frame
	check(m.ship.flight_assist and m.flight_hud_text().contains("flight assist ON"), "flight assist is on by default and the HUD says so")
	m._unhandled_input(action_event(&"flight_assist"))
	check(not m.ship.flight_assist and m.flight_hud_text().contains("flight assist OFF"), "F toggles it off, and the HUD shows OFF")
	m._unhandled_input(action_event(&"flight_assist"))
	check(m.ship.flight_assist, "F toggles it back on")
	m._refresh_hud()
	check(m._flight_label.text.contains("W A S D") and m._flight_label.text.contains("Shift"), "the HUD names the jet and boost keys")
	InputDevice.current = InputDevice.PAD
	m._on_device_changed(InputDevice.PAD)
	check(m._flight_label.text.contains("L Stick") and m._flight_label.text.contains("LB"), "and re-words them for a pad")
	m.open_sector_map()
	m._unhandled_input(action_event(&"flight_assist"))
	check(m.ship.flight_assist, "F does nothing under the sector map")
	await finish(m)


func test_jet_sound_and_flames() -> void:
	check(SpaceMap.jet_volume_db(0.0, false) == SpaceMap.JET_SILENT_DB, "no jet, no sound")
	check(SpaceMap.jet_volume_db(1.0, false) > SpaceMap.JET_SILENT_DB and SpaceMap.jet_volume_db(2.0, false) > SpaceMap.jet_volume_db(1.0, false), "more jets are louder")
	check(is_equal_approx(SpaceMap.jet_volume_db(1.0, true) - SpaceMap.jet_volume_db(1.0, false), SpaceMap.JET_BOOST_DB), "boost is louder")
	check(Sfx.stream(&"jet_thrust") is AudioStreamWAV, "the jet loop loads")
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	Input.action_press(&"jet_down")
	m._physics_process(DT)
	check(m.ship.jets[ShipState.JET_TOP] > 0.0 and m.jet_db > SpaceMap.JET_SILENT_DB, "a held key shows a flame on its jet and plays the sound")
	Input.action_release(&"jet_down")
	m.ship.flight_assist = true
	m._physics_process(DT) # assist brakes: the opposing jet fires visibly (and audibly) by itself
	check(m.ship.jets[ShipState.JET_BOTTOM] > 0.0 and m.jet_db > SpaceMap.JET_SILENT_DB, "assist braking fires its jet visibly and audibly too")
	m.ship.velocity = Vector2.ZERO
	m._physics_process(DT)
	check(m.jet_db == SpaceMap.JET_SILENT_DB and m.ship.jet_power() == 0.0, "at rest it is silent")
	await finish(m)


func test_waypoint_state() -> void:
	var s := make_ship()
	check(s.waypoint == &"", "no waypoint at first")
	check(s.toggle_waypoint(&"derelict_a") and s.waypoint == &"derelict_a", "a waypoint is set on a dock")
	check(s.toggle_waypoint(&"derelict_b") and s.waypoint == &"derelict_b", "setting another moves it")
	check(not s.toggle_waypoint(&"derelict_b") and s.waypoint == &"", "setting it on the same dock clears it")
	s.toggle_waypoint(&"nowhere")
	check(s.waypoint == &"", "an unknown dock sets nothing")
	s.toggle_waypoint(&"hub")
	var saved := s.to_dict()
	var copy := make_ship()
	check(copy.from_dict(saved) and copy.waypoint == &"hub", "the waypoint is saved with the ship")
	var old := saved.duplicate()
	old.erase("waypoint")
	copy.from_dict(old)
	check(copy.waypoint == &"", "an older save without one loads with none")
	saved["waypoint"] = "gone"
	copy.from_dict(saved)
	check(copy.waypoint == &"", "a saved waypoint on a dock that no longer exists is dropped")


func click(map: NavMap, at: Vector2) -> void:
	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	ev.position = at
	map._gui_input(ev)


func test_waypoint_in_the_sector_map() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2000, 1600), 1.2)
	m.open_sector_map()
	var ids: Array = m._nav_map.entries.map(func(e: Dictionary) -> StringName: return e.id)
	var want: Array = Sector.docks().map(func(d: Sector.Dock) -> StringName: return d.id)
	check(m._nav_map.visible and ids == want, "the M map lists every location in the sector: %s" % [ids])
	var dot := NavMap.map_point(Sector.dock_by_id(&"derelict_a").position)
	click(m._nav_map, dot)
	check(m.ship.waypoint == &"derelict_a" and m._nav_map.waypoint == &"derelict_a", "clicking a location's dot on the map sets the waypoint")
	check(Profile.get_current().ship.get("waypoint") == "derelict_a", "and it is saved at once")
	click(m._nav_map, dot)
	check(m.ship.waypoint == &"", "clicking it again clears it")
	click(m._nav_map, NavMap.row_rect(2).get_center())
	check(m.ship.waypoint == &"derelict_b", "clicking a row in the list sets it too")
	click(m._nav_map, Vector2(310, 290))
	check(m.ship.waypoint == &"derelict_b", "clicking empty map space changes nothing")
	m._nav_map.close()
	m.open_sector_map()
	check(m._nav_map.waypoint == &"derelict_b", "reopening the map shows the waypoint")
	m._nav_map.close()
	# Pad / keyboard: Up/Down pick a row and ui_accept sets it.
	m.ship.waypoint = &""
	m.open_sector_map()
	m._unhandled_input(action_event(&"ui_down"))
	m._unhandled_input(action_event(&"ui_accept"))
	check(m._nav_map.selected == 1 and m.ship.waypoint == &"derelict_a", "Down then accept sets the waypoint on the second row")
	m._unhandled_input(action_event(&"ui_accept"))
	check(m.ship.waypoint == &"", "accept again clears it")
	m._unhandled_input(action_event(&"ui_up"))
	check(m._nav_map.selected == 0, "Up moves back")
	# Docking at the waypoint ends it.
	m._nav_map.close()
	m.ship.toggle_waypoint(&"derelict_a")
	m.ship.place(Sector.dock_by_id(&"derelict_a").position + Vector2(10, 0), 0.0)
	m.dock()
	check(m.ship.waypoint == &"", "docking at the waypoint clears it")
	await finish(m)


func test_waypoint_markers() -> void:
	var ship_pos := Vector2(200, 200)
	var plain := NavMarkers.layout(ship_pos, 100.0)
	var with_wp := NavMarkers.layout(ship_pos, 100.0, NavInfo.VIEW, &"derelict_a")
	var a_plain := plain.filter(func(mk: Dictionary) -> bool: return mk.id == &"derelict_a")
	var a_wp := with_wp.filter(func(mk: Dictionary) -> bool: return mk.id == &"derelict_a")
	check(a_plain.size() == 1 and a_wp.size() == 1 and a_wp[0].waypoint and not a_plain[0].waypoint, "an off-screen waypoint gets a flagged HUD marker")
	check(a_wp[0].lines[0] == "WP Derelict Freighter" and a_wp[0].dir == a_plain[0].dir, "tagged WP, still pointing at the dock")
	var others := with_wp.filter(func(mk: Dictionary) -> bool: return mk.waypoint)
	check(others.size() == 1, "only the waypoint is flagged")
	var fits := true
	for mk in with_wp:
		fits = fits and NavMarkers.TEXT_AREA.encloses(mk.text_rect)
	check(fits, "the WP-tagged marker text stays inside the marker area")
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	m.ship.toggle_waypoint(&"hub")
	m._refresh_hud()
	var hub := m._nav_markers.markers.filter(func(mk: Dictionary) -> bool: return mk.id == &"hub")
	check(hub.size() == 1 and hub[0].waypoint, "the live HUD marks the waypoint")
	await finish(m)


func test_labels_fit() -> void:
	var m := make_space()
	await process_frame
	var widest := 0.0
	for state in [[true, false], [false, false], [true, true]]:
		m.ship.flight_assist = state[0]
		m.ship.boosting = state[1]
		for pad in [false, true]:
			InputDevice.current = InputDevice.PAD if pad else InputDevice.KBM
			for line in m.flight_hud_text().split("\n"):
				widest = maxf(widest, NavInfo.text_width(line))
	check(widest > 0.0 and widest <= m._flight_label.size.x, "the flight HUD lines fit their label (%.0f of %.0f px)" % [widest, m._flight_label.size.x])
	var r := Rect2(m._flight_label.position, m._flight_label.size)
	check(VIEW.encloses(r) and r.end.y <= NavMarkers.AREA.position.y, "the flight HUD is on screen and clear of the edge markers")
	check(m._flight_label.get_theme_font_size("font_size") % 8 == 0, "the flight HUD font is a multiple of 8 (%d)" % m._flight_label.get_theme_font_size("font_size"))
	var wide := 0.0
	for pad in [false, true]:
		wide = maxf(wide, NavInfo.text_width(NavMap.waypoint_footer_text(pad)))
	check(wide > 0.0 and NavMap.LIST_X + wide <= 640.0, "the map's waypoint footer fits (%.0f px)" % wide)
	check(NavInfo.FONT_SIZE % 8 == 0, "map and marker text is 8 px")
	var row := NavInfo.text_width("Derelict Freighter  [WP]")
	check(NavMap.LIST_X + row <= NavMap.MAP_RECT.position.x, "a waypoint row's title fits left of the map (%.0f px)" % row)
	await finish(m)




## Actions used while flying must not share a key or pad button, or one press would do two things in space (a pad
## player pressing X to dock must not toggle flight assist).
func test_space_actions_do_not_clash() -> void:
	var actions: Array[StringName] = [&"jet_up", &"jet_down", &"jet_left", &"jet_right", &"ship_boost", &"flight_assist",
		&"ship_fire", &"interact", &"distress_beacon", &"sector_map"] # ui_accept and ui_cancel only act under the map, which swallows every other key
	var seen := {}
	var clash := ""
	for a in actions:
		for e in InputMap.action_get_events(a):
			var key := ""
			if e is InputEventKey:
				key = "key %d" % (e.physical_keycode if e.physical_keycode != KEY_NONE else e.keycode)
			elif e is InputEventJoypadButton:
				key = "pad button %d" % e.button_index
			if key != "" and seen.has(key) and seen[key] != a:
				clash += "%s: %s and %s; " % [key, seen[key], a]
			seen[key] = a
	check(clash == "", "no key or pad button is shared between the actions used in space (%s)" % clash)
