extends SceneTree
## Headless tests for the SpaceMap side of overworld slice 3 (#161): pirates exist, the dock gate, the boarded and
## ship_lost reactions (what is saved, where the ship comes back), the hub unload and repair, the HUD rows and the pause
## under the sector map. The sim itself is covered by test_pirates.gd.
## Run: godot --headless --path . -s tests/test_pirates_space.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_pirates_space_tmp.json"
const DT := 1.0 / 60.0
const VIEW := Rect2(0, 0, 640, 360)

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	await test_pirates_spawn_far_from_the_player()
	await test_dock_gate_while_stalled()
	await test_boarded_saves_and_goes_to_the_boarding()
	await test_won_boarding_returns_to_the_same_spot()
	await test_ship_lost_resets_to_the_hub()
	await test_hub_dock_unloads_and_repairs()
	await test_hud_rows_fit_and_stall_text()
	await test_bar_maxima_follow_the_hull_state()
	await test_sector_map_pauses_combat()
	test_space_map_only_reacts_to_the_sim()
	_cleanup()
	ShipState.snapshot = {}
	print("pirates space tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	for p in [TMP, TMP + ".tmp"]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func _reset() -> void:
	_cleanup()
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	Profile.current.undock_hint_seen = true
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	ShipState.last_notice = ""
	Boarding.finish()
	paused = false
	_went = ""


func _space() -> SpaceMap:
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	return m


func _stack(id: StringName) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), 1)


## One pirate right on top of the ship, the rest removed, then the shield shot to 0 (stalled): the next step boards.
func _arrange_boarding(m: SpaceMap) -> void:
	m.combat.pirates.clear()
	m.combat.pirates.append(PirateShip.new(m.ship.position + Vector2(5, 0), m.ship.position))
	m.ship.hull_state.take_hit(m.ship.hull_state.shield)


func _finish(m: SpaceMap) -> void:
	m.queue_free()
	await process_frame
	_reset()


func test_pirates_spawn_far_from_the_player() -> void:
	_reset()
	var m := _space()
	await process_frame
	check(m.combat != null and m.combat.pirates.size() >= 1 and m.combat.pirates.size() <= 3, "the map opens with 1-3 pirates")
	var far := true
	for p in m.combat.pirates:
		far = far and p.position.distance_to(m.ship.position) >= 900.0
	check(far, "every pirate starts at least 900 px from the ship")
	await _finish(m)


func test_dock_gate_while_stalled() -> void:
	_reset()
	var m := _space()
	await process_frame
	m.combat.pirates.clear()
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	m.ship.hull_state.take_hit(m.ship.hull_state.shield)
	check(m.combat.engines_out() and not m.dock() and _went == "", "a stalled ship cannot dock at the hub")
	for i in 7 * 60:
		m.ship.hull_state.step(DT) # the stall runs out (no hit: the shield stays at 0 for the regen delay at most)
	check(not m.combat.engines_out() and m.dock() and _went == SpaceMap.STASH_SCENE, "the same ship docks once the stall is over")
	await _finish(m)


func test_boarded_saves_and_goes_to_the_boarding() -> void:
	_reset()
	var m := _space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	_arrange_boarding(m)
	m.combat.step(DT)
	check(_went == SpaceMap.RAID_SCENE and Boarding.active(), "a boarding goes to the raid scene with the boarding pending")
	check(Boarding.pending["boarders"] >= 2 and Boarding.pending["boarders"] <= 4, "2-4 boarders")
	var saved: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(TMP))
	check(saved["raid_in_progress"] == true and saved["boarding_in_progress"] == true, "the save carries both in-progress flags")
	check(is_equal_approx(float(saved["ship"]["shield"]), 60.0) and is_equal_approx(float(saved["ship"]["x"]), 2000.0), "the saved ship has a full shield at the boarding spot")
	check(not m.combat.engines_out() and is_equal_approx(float(ShipState.snapshot["shield"]), 60.0), "the stall is cleared in the ship and in the snapshot")
	check(ShipState.raid_from_space, "the boarding returns to space")
	await _finish(m)


func test_won_boarding_returns_to_the_same_spot() -> void:
	_reset()
	var m := _space()
	await process_frame
	m.ship.place(Vector2(2000, 1500), 0.0)
	_arrange_boarding(m)
	m.combat.step(DT)
	var spot := m.boarded_at
	m.queue_free()
	await process_frame
	Profile.get_current().apply_boarding_win(null)
	Boarding.finish()
	var back := _space()
	await process_frame
	check(back.ship.position == spot and spot == Vector2(2000, 1500), "a won boarding puts the ship back where it was boarded")
	check(is_equal_approx(back.ship.hull_state.shield, 60.0), "with a full shield")
	var clear := true
	for p in back.combat.pirates:
		clear = clear and p.position.distance_to(spot) >= 900.0
	check(clear, "and no pirate within 900 px")
	await _finish(back)


func test_ship_lost_resets_to_the_hub() -> void:
	_reset()
	var m := _space()
	await process_frame
	var profile := Profile.get_current()
	profile.hold.auto_place(_stack(&"scrap"))
	m.ship.place(Vector2(2000, 1500), 0.0)
	m.ship.fuel = 12.0
	m.combat.pirates.clear()
	m.ship.hull_state.take_hit(m.ship.hull_state.shield + m.ship.hull_state.hull)
	m.combat.step(DT)
	check(_went == SpaceMap.STASH_SCENE, "hull 0 goes to the stash screen")
	check(profile.hold.items().is_empty() and profile.stash.items().is_empty(), "the hold is gone, not unloaded")
	var reloaded := Profile.load_profile()
	check(reloaded.hold.items().is_empty(), "the saved file has an empty hold")
	check(ShipState.last_notice.contains("destroyed"), "the stash screen gets a notice")
	m.queue_free()
	await process_frame
	var back := _space()
	await process_frame
	var hub := Sector.dock_by_id(&"hub").position + Sector.UNDOCK_OFFSET
	check(back.ship.position == hub and back.ship.fuel == ShipState.MAX_FUEL, "a new shuttle waits at the hub with a full tank")
	check(is_equal_approx(back.ship.hull_state.hull, 100.0) and is_equal_approx(back.ship.hull_state.shield, 60.0), "full hull and shield")
	await _finish(back)


func test_hub_dock_unloads_and_repairs() -> void:
	_reset()
	var m := _space()
	await process_frame
	var profile := Profile.get_current()
	profile.hold.auto_place(_stack(&"scrap"))
	m.combat.pirates.clear()
	m.ship.hull_state.take_hit(30.0)
	m.ship.hull_state.take_hit(40.0) # shield gone, hull hurt; step it out so docking is allowed
	for i in 7 * 60:
		m.ship.hull_state.step(DT)
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	check(m.ship.hull_state.hull < 100.0, "the ship is damaged before the dock")
	check(m.dock(), "docks at the hub")
	check(profile.hold.items().is_empty() and profile.stash.items().size() == 1, "the hold unloads into the stash")
	check(is_equal_approx(m.ship.hull_state.hull, 100.0) and is_equal_approx(m.ship.hull_state.shield, 60.0), "the hub repairs shield and hull")
	await _finish(m)


## #630: the SHIELD/HULL bar maxima come from the ship's hull_state, not the ShipHull defaults.
func test_bar_maxima_follow_the_hull_state() -> void:
	_reset()
	var m := _space()
	await process_frame
	check(m._shield_bar.max_value == 60.0 and m._hull_bar.max_value == 100.0, "default hull_state: bars keep the 60/100 maxima")
	m.ship.hull_state = ShipHull.new(90.0, 150.0)
	await physics_frame
	await physics_frame # the per-frame HUD refresh follows the replaced hull_state
	check(m._shield_bar.max_value == 90.0 and m._hull_bar.max_value == 150.0, "bar maxima follow a modified hull_state")


func test_hud_rows_fit_and_stall_text() -> void:
	_reset()
	var m := _space()
	await process_frame
	m.combat.pirates.clear()
	m._refresh_hud()
	check(not m._engines_label.visible, "no stall text while the engines work")
	for bar in [m._shield_bar, m._hull_bar]:
		var r := Rect2(bar.position, bar.size)
		check(r.position.x >= 140.0 and r.end.x <= 345.0 and r.position.y >= 6.0 and r.end.y <= 16.0, "a bar sits in the fuel row between the fuel bar and the flight label")
	m.ship.hull_state.take_hit(m.ship.hull_state.shield)
	m._refresh_hud()
	check(m._engines_label.visible and m._engines_label.text.begins_with("ENGINES STALLED"), "ENGINES STALLED shows while stalled")
	check(m._engines_label.position.y >= SpaceMap.UNDOCK_HINT_Y and VIEW.encloses(Rect2(m._engines_label.position, m._engines_label.size)), "at or below the undock hint row and inside the screen")
	m._undock_hint.visible = true
	m._refresh_hud()
	check(not m._engines_label.visible, "the stall text yields to the first-undock hint")
	m._undock_hint.visible = false
	Profile.get_current().hold.auto_place(_stack(&"scrap"))
	m._refresh_hud()
	check(m._credits.text.ends_with("HOLD 1"), "the credits row shows the hold's stack count")
	await _finish(m)


func test_sector_map_pauses_combat() -> void:
	_reset()
	var m := _space()
	await process_frame
	m.combat.pirates.clear()
	var p := PirateShip.new(m.ship.position + Vector2(200, 0), m.ship.position)
	m.combat.pirates.append(p)
	m.open_sector_map()
	var before := p.position
	m._physics_process(1.0)
	check(p.position == before and m.combat.shots.is_empty(), "no pirate moves or fires while the sector map is open")
	m._nav_map.close()
	m._physics_process(1.0)
	check(p.position != before, "the pirate moves again once the map closes")
	await _finish(m)


## The plan's D-5 check: SpaceMap decides no outcome itself, it only reads the sim and reacts to its signals.
func test_space_map_only_reacts_to_the_sim() -> void:
	var src := FileAccess.get_file_as_string("res://scripts/overworld/space_map.gd")
	var re := RegEx.create_from_string("take_hit|\\.shield *=|\\.hull *=|_stall|stall_left|hold_loss|apply_boarding")
	check(re.search(src) == null, "space_map.gd has no damage, stall or hold-loss logic of its own")
