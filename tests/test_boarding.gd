extends SceneTree
## Headless tests for the boarding scene (#161 W3): the raid scene in boarding mode (2-4 pirate boarders in a
## shuttle interior, a cockpit extract that opens when they are dead, a 5:00 clock that ends as a win), its result
## wording, the next-scene route and how Main applies a won or lost boarding to the profile.
## Run: godot --headless --path . -s tests/test_boarding.gd

const TMP := "user://test_boarding_tmp.json"
const MAIN_SCENE := preload("res://scenes/main.tscn")

var _failures := 0
var _checks := 0
var _went: Array[String] = []


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_shuttle_interior_is_a_valid_room()
	await test_scene_shape()
	await test_mode_order_beats_the_guided_map()
	await test_null_guards()
	await test_win_by_cockpit()
	await test_timeout_is_a_win()
	await test_loss()
	test_labels_and_titles()
	_cleanup()
	Profile.current = null
	Boarding.finish()
	ShipState.snapshot = {}
	ShipState.last_notice = ""
	ShipState.raid_from_space = false
	print("boarding tests: %d checks, %d failed" % [_checks, _failures])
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


func _stack(id: StringName, count := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), count)


## A fresh profile with a hold of three stacks, a boarding pending and marked started, the scene instantiated.
func _start(boarders: int, tutorial_done := true) -> Main:
	Profile.current = Profile.new()
	Profile.current.tutorial_done = tutorial_done
	Profile.current.hold.auto_place(_stack(&"medkit"))
	Profile.current.hold.auto_place(_stack(&"scrap"))
	Profile.current.hold.auto_place(_stack(&"rifle"))
	Profile.current.raid_in_progress = true
	Profile.current.boarding_in_progress = true
	Boarding.begin(boarders, 7)
	ShipState.raid_from_space = true
	_went.clear()
	var main: Main = MAIN_SCENE.instantiate()
	root.add_child(main)
	await process_frame
	var raid := main.get_node("Raid") as Raid
	raid.scene_changer = func(path: String) -> void: _went.append(path)
	return main


func _finish(main: Main) -> void:
	main.queue_free()
	await process_frame
	paused = false
	Boarding.finish()
	ShipState.raid_from_space = false
	Profile.current = null


func _boarders(main: Main) -> Array[Scavenger]:
	var out: Array[Scavenger] = []
	for c in main.get_children():
		if c is Scavenger:
			out.append(c)
	return out


func _cockpit(raid: Raid) -> ExtractZone:
	for z in raid.zones:
		if z.zone_name == Boarding.COCKPIT:
			return z
	return null


func _wait_physics(n: int) -> void:
	for i in n:
		await physics_frame


# --- the room --------------------------------------------------------------------

func test_shuttle_interior_is_a_valid_room() -> void:
	var room := RoomChunk.parse(FileAccess.get_file_as_string(Boarding.SHUTTLE_PATH))
	check(room.errors().is_empty(), "the shuttle interior passes the room checks %s" % [room.errors()])
	check(room.width() == 32 and room.height() == 9, "the interior is 32x9 tiles")
	check(room.cells_of("P").size() == 1 and room.cells_of("m").size() >= Boarding.BOARDERS_MAX, "one player spot and room for the most boarders")
	check(not RoomLibrary.all().any(func(r: RoomChunk) -> bool: return r.id == room.id), "the room library never serves it to a raid")


# --- scene shape -----------------------------------------------------------------

func test_scene_shape() -> void:
	var main := await _start(3)
	var raid := main.get_node("Raid") as Raid
	check(main.level.layout == Level.Layout.BOARDING and main.boarding and not main.guided, "main builds the boarding layout")
	check(Level.W == 32 and Level.H == 9, "the level is 32x9 tiles")
	var boarders := _boarders(main)
	check(boarders.size() == 3, "exactly 3 boarders")
	check(boarders.all(func(s: Scavenger) -> bool: return s.pirate), "every boarder is a pirate")
	var mobs := main.get_children().filter(func(n: Node) -> bool: return n is Mob)
	check(mobs.size() == 3 and main.captain == null and main.stalker == null, "no other mob kind, no captain, no stalker")
	check(raid.power_switch == null and raid.events == null, "no power switch and no raid events")
	var cockpit := _cockpit(raid)
	check(cockpit != null and not cockpit.is_open, "the cockpit extract starts closed")
	check(cockpit != null and cockpit.label() == "COCKPIT (BOARDERS ABOARD)", "and says why: '%s'" % (cockpit.label() if cockpit != null else ""))
	check(raid.boarding and is_equal_approx(raid.raid_duration, Boarding.TIME) and raid.time_left > Boarding.TIME - 1.0 and raid.timeout_outcome == Raid.Outcome.EXTRACTED, "the clock is 5:00 and running out is a win")
	check(not main.level.dark, "the interior is lit")
	check(main.player.global_position == main.level.player_spawn and main.level.player_spawn.x < 100.0, "the player starts at the west end")
	check(Profile.current.raid_in_progress and Profile.current.boarding_in_progress, "main leaves the boarding flags to the outcome")
	await _finish(main)


func test_mode_order_beats_the_guided_map() -> void:
	var main := await _start(2, false)
	check(main.level.layout == Level.Layout.BOARDING and not main.guided, "a pending tutorial never turns a boarding into the guided map")
	check(_boarders(main).size() == 2, "the 2 boarders spawned")
	await _finish(main)


func test_null_guards() -> void:
	var main := await _start(2)
	var raid := main.get_node("Raid") as Raid
	check(not raid.try_interact(), "interact does nothing without a power switch")
	var ev := InputEventAction.new()
	ev.action = &"debug_event"
	ev.pressed = true
	raid._unhandled_input(ev) # a SCRIPT ERROR here fails the file (run_all greps the output)
	check(not raid.is_over(), "the debug event key does nothing in a boarding")
	for b in _boarders(main):
		b.take_damage(9999.0)
	await _wait_physics(2)
	check(_cockpit(raid).is_open, "killing the last boarder opens the cockpit without a switch")
	await _finish(main)


# --- outcomes --------------------------------------------------------------------

func test_win_by_cockpit() -> void:
	var main := await _start(3)
	var raid := main.get_node("Raid") as Raid
	var boarders := _boarders(main)
	for i in boarders.size():
		boarders[i].take_damage(9999.0)
		await _wait_physics(1)
		check(_cockpit(raid).is_open == (i == boarders.size() - 1), "the cockpit opens only after boarder %d of %d" % [i + 1, boarders.size()])
	main.player.inventory.auto_place(_stack(&"bandage"))
	raid.extract_time = 0.2
	main.player.global_position = _cockpit(raid).position + _cockpit(raid).size / 2.0
	await _wait_physics(40)
	check(raid.is_over() and raid.outcome == Raid.Outcome.EXTRACTED, "standing in the cockpit wins")
	var st := raid.stats
	check(st.title() == "BOARDERS REPELLED", "title: %s" % st.title())
	check(st.exit_line() == "Boarders repelled at the cockpit", "exit line: %s" % st.exit_line())
	check(st.kills_by_type.get("Pirate", 0) == 3, "kills are listed as Pirate: %s" % [st.kills_by_type])
	check(st.xp_gained == raid.kill_xp, "no extract XP, only kill XP (%d)" % st.xp_gained)
	var p := Profile.current
	var hold_ids := p.hold.items().map(func(s: ItemStack) -> StringName: return s.def.id)
	check(hold_ids.has(&"medkit") and hold_ids.has(&"scrap") and hold_ids.has(&"rifle"), "the earlier hold stacks are still there")
	check(hold_ids.has(&"bandage"), "the bag went into the hold")
	check(p.loadout.items().is_empty() and p.stash.items().is_empty(), "the bag is empty and nothing went to the stash")
	check(not p.raid_in_progress and not p.boarding_in_progress, "both flags are cleared")
	check(not Boarding.active(), "the boarding is finished")
	check(raid.next_scene() == SpaceMap.SPACE_SCENE, "continue returns to space")
	raid.to_stash()
	check(_went == [SpaceMap.SPACE_SCENE], "to_stash changes to the space scene: %s" % [_went])
	check(not ShipState.raid_from_space, "the dock visit is over")
	var saved := Profile.load_profile()
	check(saved.hold.items().size() == p.hold.items().size() and not saved.boarding_in_progress, "the saved profile has the hold and no flags")
	await _finish(main)


func test_timeout_is_a_win() -> void:
	var main := await _start(2)
	var raid := main.get_node("Raid") as Raid
	raid.time_left = 0.01
	await _wait_physics(4)
	check(raid.is_over() and raid.outcome == Raid.Outcome.EXTRACTED, "running out the clock is a win")
	check(raid.stats.title() == "BOARDERS REPELLED", "same title")
	check(raid.stats.exit_line() == "The boarders gave up", "exit line: %s" % raid.stats.exit_line())
	check(raid.stats.xp_gained == 0, "no extract XP")
	check(raid.next_scene() == SpaceMap.SPACE_SCENE, "continue returns to space")
	check(Profile.current.hold.items().size() == 3 and not Profile.current.boarding_in_progress, "the hold is intact and the flags cleared")
	await _finish(main)


func test_loss() -> void:
	ShipState.last_notice = ""
	var main := await _start(2)
	var raid := main.get_node("Raid") as Raid
	var p := Profile.current
	main.player.inventory.auto_place(_stack(&"bandage"))
	main.player.take_damage(9999.0)
	await _wait_physics(2)
	check(raid.outcome == Raid.Outcome.KIA, "dying loses the boarding")
	check(raid.stats.title() == "BOARDED: PIRATES RAIDED YOUR HOLD", "title: %s" % raid.stats.title())
	check(raid.stats.exit_line() == "", "no exit line")
	check(p.loadout.items().is_empty(), "the on-foot kit is lost")
	var stash_ids := p.stash.items().map(func(s: ItemStack) -> StringName: return s.def.id)
	var kept := [&"medkit", &"scrap", &"rifle"].filter(func(id: StringName) -> bool: return stash_ids.has(id))
	check(p.hold.items().is_empty() and kept.size() == 1, "3 hold stacks: ceil(3 x 0.5) = 2 lost, 1 unloaded to the stash (%s)" % [kept])
	check(ShipState.last_notice.begins_with("Pirates took from your hold: "), "notice: %s" % ShipState.last_notice)
	check(not p.raid_in_progress and not p.boarding_in_progress and not Boarding.active(), "flags cleared, boarding finished")
	check(raid.next_scene() == SpaceMap.STASH_SCENE, "continue goes to the stash")
	raid.to_stash()
	check(_went == [SpaceMap.STASH_SCENE], "to_stash changes to the stash scene: %s" % [_went])
	await _finish(main)
	ShipState.last_notice = ""


func test_labels_and_titles() -> void:
	var s := Scavenger.new()
	check(s.kill_label() == "Scavenger", "a normal scavenger keeps its label")
	s.pirate = true
	check(s.kill_label() == "Pirate", "a pirate is labelled Pirate")
	s.free()
	var stats := RaidStats.new()
	stats.outcome = Raid.Outcome.KIA
	check(stats.title() == "KILLED IN ACTION", "a raid's titles are unchanged")
	var z := ExtractZone.new()
	z.setup("COCKPIT", Rect2(0, 0, 16, 16), true)
	check(z.label() == "COCKPIT (NO POWER)", "the default closed label is NO POWER")
	z.closed_label = "BOARDERS ABOARD"
	check(z.label() == "COCKPIT (BOARDERS ABOARD)", "a boarding names the real reason")
	z.free()
	check(RaidStats.new().boarding == false, "stats default to a normal raid")
