extends SceneTree
## Headless overworld slice 2 tests (#160): ship state in the profile (quit and relaunch in space), drifting when dry,
## the distress beacon and tow, paid fuel, the low-fuel gauge and beacon hint, and that every new label fits the
## 640x360 viewport in the pixel font. Run: godot --headless --path . -s tests/test_overworld2.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_overworld2_tmp.json"

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: the overworld tests stay deterministic (#161)
	Profile.save_path = TMP
	Profile.current = Profile.new()
	test_ship_dict_round_trip()
	test_profile_saves_ship()
	test_dry_ship_ignores_thrust_and_drifts()
	test_refuel_price()
	await test_hub_dock_charges_per_unit()
	await test_hub_dock_refuses_when_broke()
	await test_hub_dock_partial_refuel()
	await test_beacon_action()
	await test_beacon_tows_to_hub_for_a_fee()
	await test_beacon_pirates_stub()
	await test_beacon_when_broke_and_with_fuel()
	await test_relaunch_restores_fuel_and_position()
	await test_gauge_and_hint()
	await test_labels_fit_the_viewport()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("overworld2 tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_space(credits := 500) -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	_went = ""
	Profile.current = Profile.new()
	Profile.current.credits = credits
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	return m


func finish(m: SpaceMap) -> void:
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func test_ship_dict_round_trip() -> void:
	var a := ShipState.new()
	a.place(Vector2(1234, 567), 1.25)
	a.fuel = 41.5
	a.last_dock = &"derelict_b"
	var d: Dictionary = JSON.parse_string(JSON.stringify(a.to_dict())) # through real JSON, as the profile stores it
	var b := ShipState.new()
	check(b.from_dict(d), "a saved ship dict loads")
	check(b.position == Vector2(1234, 567) and is_equal_approx(b.heading, 1.25) and b.fuel == 41.5 and b.last_dock == &"derelict_b", "position, heading, fuel and last dock survive JSON")
	check(b.velocity == Vector2.ZERO, "a restored ship is at rest")
	var c := ShipState.new()
	c.fuel = 12.0
	check(not c.from_dict({}) and not c.from_dict({"fuel": "x", "x": 1, "y": 1, "heading": 0}), "an empty or malformed dict is refused")
	check(c.fuel == 12.0, "a refused dict changes nothing")
	check(c.from_dict({"fuel": 999, "x": -50, "y": 99999, "heading": 0}), "out-of-range values still load")
	check(c.fuel == ShipState.MAX_FUEL and c.position == Vector2(0, c.bounds.end.y), "fuel and position are clamped into the tank and the sector")
	c.fuel = 12.0
	check(not c.from_dict({"fuel": NAN, "x": 1, "y": 1, "heading": 0}) and not c.from_dict({"fuel": 5, "x": INF, "y": 1, "heading": 0})
			and not c.from_dict({"fuel": 5, "x": 1, "y": -INF, "heading": NAN}), "NaN and Inf are refused")
	check(c.fuel == 12.0, "a NaN or Inf dict changes nothing")
	a.free()
	b.free()
	c.free()


func test_profile_saves_ship() -> void:
	var p := Profile.new()
	check(p.ship.is_empty(), "a new profile has never flown")
	var s := ShipState.new()
	s.place(Vector2(900, 800), 0.5)
	s.fuel = 22.0
	p.ship = s.to_dict()
	Profile.save_path = TMP
	check(p.save(), "the profile saves with a ship")
	var back := Profile.load_profile()
	var t := ShipState.new()
	check(t.from_dict(back.ship) and t.fuel == 22.0 and t.position == Vector2(900, 800), "the ship reloads from the profile file")
	var old := {"version": 3, "stash": [], "loadout": [], "pouch": []}
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(JSON.stringify(old))
	f.close()
	check(Profile.load_profile().ship.is_empty(), "an older save without a ship loads with none")
	s.free()
	t.free()


func test_dry_ship_ignores_thrust_and_drifts() -> void:
	var s := ShipState.new()
	s.place(Vector2(2000, 1500), 0.0)
	s.velocity = Vector2(0, -60)
	s.fuel = 0.0
	var h := s.heading
	for i in 60:
		s.step(1.0 / 60.0, 1.0, 0.0)
	check(s.fuel == 0.0, "a dry tank stays at 0 however hard you thrust")
	check(s.velocity.length() < 60.0, "thrust adds no speed when dry (the ship only slows)")
	check(s.position.y < 1500 and s.position.y > 1500 - 60.0, "the ship keeps drifting the way it was going")
	check(s.heading == h, "no thrust and no turn input keeps the heading")
	s.free()


func test_refuel_price() -> void:
	var s := ShipState.new()
	s.fuel = 40.0
	check(s.refuel_cost() == 60 * ShipState.FUEL_PRICE, "refuelling costs FUEL_PRICE per missing unit")
	s.fuel = 99.5
	check(s.refuel_cost() == ShipState.FUEL_PRICE, "a partial unit counts as one")
	s.fuel = 40.0
	check(s.buy_refuel(59 * ShipState.FUEL_PRICE) == 59 * ShipState.FUEL_PRICE and s.fuel == 99.0, "short credits buy as many units as they cover (partial refuel)")
	s.fuel = 5.0
	check(s.buy_refuel(40) == 40 * ShipState.FUEL_PRICE and s.fuel == 5.0 + 40.0 / ShipState.FUEL_PRICE, "5 fuel and 40 credits buy 40 units")
	check(s.buy_refuel(0) == 0 and s.fuel == 5.0 + 40.0 / ShipState.FUEL_PRICE, "0 credits sells nothing")
	s.fuel = 40.0
	check(s.buy_refuel(60 * ShipState.FUEL_PRICE) == 60 * ShipState.FUEL_PRICE and s.fuel == ShipState.MAX_FUEL, "exact credits buys a full tank")
	check(s.buy_refuel(0) == 0, "a full tank costs nothing, even with no credits")
	var hub := Vector2(1000, 1500)
	s.place(hub, 0.0)
	var near := s.tow_fee(hub)
	s.place(hub + Vector2(2000, 0), 0.0)
	check(near == ShipState.TOW_BASE_FEE and s.tow_fee(hub) > near, "the tow fee grows with the distance to the hub")
	s.free()


func test_hub_dock_charges_per_unit() -> void:
	var m := make_space(500)
	await process_frame
	m.ship.fuel = 40.0
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	check(m.dock() and _went == SpaceMap.STASH_SCENE, "docking at the hub opens the stash")
	check(m.ship.fuel == ShipState.MAX_FUEL, "the hub tops up the tank")
	check(Profile.current.credits == 500 - 60 * ShipState.FUEL_PRICE, "the credits drop by 60 units of fuel")
	check(ShipState.last_notice.contains("Refuelled"), "a paid refuel leaves a notice")
	await check_stash_notice("Refuelled")
	_went = ""
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	m.dock()
	check(Profile.current.credits == 500 - 60 * ShipState.FUEL_PRICE, "a full tank costs nothing more")
	await finish(m)


func test_hub_dock_refuses_when_broke() -> void:
	var m := make_space(0)
	await process_frame
	m.ship.fuel = 40.0
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	check(m.dock() and _went == SpaceMap.STASH_SCENE, "you can still dock (and sell) with no credits")
	check(m.ship.fuel == 40.0 and Profile.current.credits == 0, "no fuel is sold and no credits are taken")
	check(ShipState.last_notice.contains("No fuel bought"), "a notice says nothing was bought")
	await check_stash_notice("No fuel bought")
	await finish(m)


func test_hub_dock_partial_refuel() -> void:
	var m := make_space(40)
	await process_frame
	m.ship.fuel = 5.0
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	check(m.dock(), "docks with 40 credits and 5 fuel")
	check(m.ship.fuel == 5.0 + 40.0 / ShipState.FUEL_PRICE and Profile.current.credits == 0, "all 40 credits buy fuel")
	await check_stash_notice("tank not full")
	await finish(m)


## The map is gone once the stash opens; the stash screen shows the refuel result once and clears it.
func check_stash_notice(expect: String) -> void:
	var stash: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(stash)
	await process_frame
	check(stash._notice.text.contains(expect), "the stash screen shows the refuel notice ('%s')" % stash._notice.text)
	check(ShipState.last_notice.is_empty(), "the notice is one-shot")
	stash.queue_free()
	await process_frame


func test_beacon_tows_to_hub_for_a_fee() -> void:
	var m := make_space(500)
	await process_frame
	var hub := Sector.dock_by_id(&"hub")
	m.ship.place(Vector2(3500, 300), 1.0)
	m.ship.fuel = 0.0
	var fee := m.ship.tow_fee(hub.position)
	m.ship.step(0.5, 1.0, 0.0)
	check(m.ship.fuel == 0.0 and m.ship.velocity == Vector2.ZERO, "dry: thrust does nothing")
	check(m.beacon(1.0), "the beacon works when dry")
	check(Profile.current.credits == 500 - fee and fee > ShipState.TOW_BASE_FEE, "credits drop by the tow fee (%d)" % fee)
	check(m.ship.position.distance_to(hub.position) <= Sector.DOCK_RADIUS + 100.0, "the tow drops you at the hub")
	check(m.ship.fuel == ShipState.MAX_FUEL, "the tow refuels you")
	check(m.ship.velocity == Vector2.ZERO and m.ship.last_dock == &"hub", "at rest, last dock is the hub")
	check(m._tow_panel.visible and m._tow_text.text.contains(str(fee)), "the tow screen shows the fee")
	check(Profile.load_profile().credits == 500 - fee, "the charge is saved")
	await finish(m)


func test_beacon_action() -> void:
	var keys := []
	var pad := []
	for e in InputMap.action_get_events(&"distress_beacon"):
		if e is InputEventKey:
			keys.append(e.physical_keycode)
		elif e is InputEventJoypadButton:
			pad.append(e.button_index)
	check(keys == [KEY_B] and pad == [JOY_BUTTON_Y], "distress_beacon is B and pad Y")
	var m := make_space(500)
	await process_frame
	var ev := InputEventAction.new()
	ev.action = &"distress_beacon"
	ev.pressed = true
	m.ship.place(Vector2(3500, 300), 0.0)
	m._unhandled_input(ev)
	check(not m._tow_panel.visible and Profile.current.credits == 500, "the action does nothing while there is fuel")
	m.ship.fuel = 0.0
	m._unhandled_input(ev)
	check(m._tow_panel.visible, "the action sends the beacon when dry")
	await finish(m)


func test_beacon_pirates_stub() -> void:
	var m := make_space(500)
	await process_frame
	m.ship.place(Vector2(3500, 300), 1.0)
	m.ship.fuel = 0.0
	check(m.beacon(0.0), "a low roll sends the beacon")
	check(m._tow_text.text.contains("Pirates answered"), "a pirate answers (stub)")
	check(m.ship.fuel == ShipState.MAX_FUEL and m.ship.position.distance_to(Sector.dock_by_id(&"hub").position) < 200.0, "the stub tows you to the hub anyway")
	check(Profile.current.credits == 500, "the pirate stub takes no credits")
	await finish(m)
	# The unforced beacon draws from its own rng: about PIRATE_CHANCE of rolls are pirates.
	var m2 := make_space(500)
	await process_frame
	m2.rng.seed = 160
	var pirates := 0
	for i in 400:
		m2.ship.place(Vector2(3500, 300), 1.0)
		m2.ship.fuel = 0.0
		m2.beacon()
		if m2._tow_text.text.contains("Pirates"):
			pirates += 1
	check(pirates > 60 and pirates < 140, "about a quarter of beacons draw pirates (%d of 400)" % pirates)
	await finish(m2)


func test_beacon_when_broke_and_with_fuel() -> void:
	var m := make_space(30)
	await process_frame
	m.ship.place(Vector2(3500, 300), 1.0)
	check(not m.beacon(1.0), "the beacon does nothing while there is fuel")
	check(Profile.current.credits == 30 and m.ship.position == Vector2(3500, 300), "nothing changed")
	m.ship.fuel = 0.0
	check(m.beacon(1.0) and Profile.current.credits == 0, "a broke ship pays what it has and is still towed")
	check(m.ship.fuel == ShipState.MAX_FUEL, "and gets a full tank")
	await finish(m)


func test_relaunch_restores_fuel_and_position() -> void:
	var m := make_space(500)
	await process_frame
	m.ship.place(Vector2(2100, 1700), 0.8)
	m.ship.fuel = 33.0
	m.ship.last_dock = &"derelict_a"
	m.persist() # what quitting (or the autosave) does
	await finish(m)
	# A fresh launch: nothing in memory, only the file.
	ShipState.snapshot = {}
	Profile.current = null
	var back: SpaceMap = SPACE.instantiate()
	root.add_child(back)
	await process_frame
	check(back.ship.fuel == 33.0, "relaunch restores the fuel")
	check(back.ship.position == Vector2(2100, 1700) and back.ship.heading == 0.0, "relaunch restores the position, and a four-jet hull loads upright (heading 0, #201)")
	check(back.ship.last_dock == &"derelict_a", "relaunch restores the last dock")
	await finish(back)
	# Drifting dry when you quit: still dry on return.
	var d := make_space(500)
	await process_frame
	d.ship.fuel = 0.0
	d.ship.place(Vector2(1500, 900), 0.0)
	d.persist()
	await finish(d)
	Profile.current = null
	var again: SpaceMap = SPACE.instantiate()
	root.add_child(again)
	await process_frame
	check(again.ship.fuel == 0.0 and again.ship.position == Vector2(1500, 900), "a dry ship is still dry and in place after relaunch")
	await finish(again)


func test_gauge_and_hint() -> void:
	var m := make_space(500)
	await process_frame
	m.ship.place(Vector2(3500, 300), 0.0)
	m.ship.fuel = 20.0
	m._refresh_hud()
	check(m._fuel_fill.bg_color == SpaceMap.FUEL_COLOR, "the gauge is normal at 20%")
	m.ship.fuel = 19.9
	m._refresh_hud()
	check(m._fuel_fill.bg_color == SpaceMap.LOW_FUEL_COLOR, "the gauge turns red below 20%")
	check(not m._hint.text.contains("Distress beacon"), "no beacon hint while there is fuel")
	m.ship.fuel = 0.0
	m._refresh_hud()
	check(m._hint.text.contains("Distress beacon: B"), "the beacon hint shows when dry")
	check(m._fuel_fill.bg_color == SpaceMap.LOW_FUEL_COLOR, "the gauge stays red when dry")
	check(m._credits.text == "CREDITS 500  HOLD 0", "the credits show on the HUD, with the hold's stack count (#161)")
	await finish(m)


func width(text: String) -> float:
	var w := 0.0
	for line in text.split("\n"):
		w = maxf(w, ThemeDB.fallback_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x)
	return w


func test_labels_fit_the_viewport() -> void:
	var m := make_space(99999)
	await process_frame
	# Worst case hint: dry, at the longest-named dock, with a big fee.
	var dock := Sector.dock_by_id(&"derelict_a")
	m.ship.place(dock.position, 0.0)
	m.ship.fuel = 0.0
	m._refresh_hud()
	check(8.0 + width(m._hint.text) <= 640.0, "dry hint at a dock is %d px wide at x=8, inside 640" % width(m._hint.text))
	m.ship.place(Vector2(4000, 3000), 0.0)
	m._refresh_hud()
	check(8.0 + width(m._hint.text) <= 640.0, "dry hint with the biggest fee is %d px wide at x=8, inside 640" % width(m._hint.text))
	m._credits.text = "CREDITS 999999"
	check(8.0 + width(m._credits.text) <= 640.0, "credits label fits")
	for msg in ["No fuel bought: need %d credits" % (int(ShipState.MAX_FUEL) * ShipState.FUEL_PRICE),
			"Bought %d fuel for %d credits: tank not full" % [int(ShipState.MAX_FUEL) - 1, 99999],
			"Refuelled: %d credits" % 99999]:
		m._notice.text = msg
		check(8.0 + width(msg) <= 640.0, "space notice '%s' fits (%d px)" % [msg, width(msg)])
		check(250.0 + width(msg + "  |  Free kit issued") <= 640.0, "stash notice with the free-kit note fits (%d px at x=250)" % (250.0 + width(msg + "  |  Free kit issued")))
	m.beacon(0.0)
	await process_frame
	var pirate_w := width(m._tow_text.text)
	check(pirate_w + 16.0 <= m._tow_panel.size.x, "pirate message (%d px) fits the tow panel (%d px)" % [pirate_w, m._tow_panel.size.x])
	m.ship.fuel = 0.0
	m.ship.place(Vector2(4000, 3000), 0.0)
	m.beacon(1.0)
	await process_frame
	var tow_w := width(m._tow_text.text)
	check(tow_w + 16.0 <= m._tow_panel.size.x, "tow message (%d px) fits the tow panel (%d px)" % [tow_w, m._tow_panel.size.x])
	var r := Rect2(m._tow_panel.position, m._tow_panel.get_combined_minimum_size().max(m._tow_panel.size))
	check(Rect2(0, 0, 640, 360).encloses(r), "the tow panel sits inside the viewport")
	await finish(m)
