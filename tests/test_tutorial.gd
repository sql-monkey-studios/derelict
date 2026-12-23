extends SceneTree
## Headless guided-first-raid tests (#103): a new profile gets the guided raid on a fixed 3x2 map with 2 weak mobs
## and the lights on, a finished (or migrated) profile does not, the contextual prompts show one at a time and once
## each (saved in the profile), the guided raid ends into the normal flow, the stash screen can replay it and debug
## builds can skip it. Run: godot --headless --path . -s tests/test_tutorial.gd. Exits 1 on any failed check.

const TMP := "user://test_tutorial_tmp.json"
const MAIN_SCENE := preload("res://scenes/main.tscn")
## The hand-picked rooms of the guided map, sorted (GuidedRaid.ROOMS).
const GUIDED_ROOMS := ["bridge_shuttle", "cargo_airlock", "cargo_hatch", "cargo_stacks", "medbay_generator", "medbay_lab"]
## A normal raid's mob, for comparing the guided raid's weak ones (scenes/mob.tscn defaults).
const NORMAL_MOB_HP := 60.0
const NORMAL_MOB_DAMAGE := 8.0

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	_cleanup()
	test_a_new_profile_has_the_tutorial_pending()
	test_an_old_save_migrates_as_tutorial_done()
	test_tutorial_state_round_trips()
	test_replay_resets_the_tutorial()
	test_guided_raid_is_wanted_only_while_pending()
	await test_the_guided_map_is_fixed_3x2()
	test_the_guided_raid_has_no_swarms()
	await test_a_new_profile_gets_the_guided_raid()
	await test_a_finished_profile_gets_a_normal_raid()
	await test_prompts_show_one_at_a_time_and_once()
	test_explainers_chain_behind_their_prompt_one_at_a_time()
	test_follow_ups_lost_to_an_early_raid_end_show_later()
	test_a_prompt_auto_dismisses_after_show_time()
	test_low_hp_jumps_the_queue_and_others_append()
	test_trigger_rejects_unknown_showing_and_pending_ids()
	test_poll_does_nothing_when_dead_or_the_raid_is_over()
	test_extract_is_not_dismissed_by_an_action_and_idle_ignores_events()
	test_a_device_change_rewords_the_prompt()
	await test_situations_trigger_their_prompts_once()
	await test_the_guided_raid_ends_into_normal_flow()
	await test_debug_skip_is_gated()
	await test_stash_screen_replays_the_tutorial()
	await test_hub_hint_shows_once_after_the_guided_raid()
	_cleanup()
	Profile.current = null
	print("tutorial tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


func _write(text: String) -> void:
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func action(name: StringName) -> InputEventAction:
	var e := InputEventAction.new()
	e.action = name
	e.pressed = true
	return e


## A profile with the tutorial still to do, as a first launch gets it.
func new_player_profile() -> Profile:
	_cleanup()
	return Profile.load_profile()


func start_main(profile: Profile) -> Node:
	Profile.current = profile
	var main: Node = MAIN_SCENE.instantiate()
	root.add_child(main)
	await frames(3)
	return main


func stop_main(main: Node) -> void:
	paused = false
	main.queue_free()
	await frames(2)


# --- profile ----------------------------------------------------------------------

func test_a_new_profile_has_the_tutorial_pending() -> void:
	var p := new_player_profile()
	check(not p.tutorial_done and p.tutorial_seen.is_empty(), "a new profile (no save yet) has the tutorial to do and no prompts seen")


func test_an_old_save_migrates_as_tutorial_done() -> void:
	_write('{"version":2,"stash":[],"loadout":[],"pouch":[],"credits":500}')
	check(Profile.load_profile().tutorial_done, "a save from before the tutorial loads as done (existing players skip it)")
	_write('{"version":1,"stash":[],"loadout":[],"pouch":[]}')
	check(Profile.load_profile().tutorial_done, "a v1 save loads as done too")


func test_tutorial_state_round_trips() -> void:
	var p := new_player_profile()
	p.mark_prompt_seen(&"move")
	var q := Profile.load_profile()
	check(not q.tutorial_done and q.has_seen_prompt(&"move") and not q.has_seen_prompt(&"ladder"),
		"a seen prompt is saved; the tutorial stays pending")
	q.finish_tutorial()
	check(Profile.load_profile().tutorial_done, "finishing the tutorial is saved")


func test_replay_resets_the_tutorial() -> void:
	var p := new_player_profile()
	p.mark_prompt_seen(&"crate")
	p.finish_tutorial()
	p.replay_tutorial()
	var q := Profile.load_profile()
	check(not q.tutorial_done and not q.has_seen_prompt(&"crate"), "replay sets the tutorial pending again with every prompt unseen")


func test_guided_raid_is_wanted_only_while_pending() -> void:
	var p := new_player_profile()
	check(GuidedRaid.wanted(p), "a new profile wants the guided raid")
	p.finish_tutorial()
	check(not GuidedRaid.wanted(p), "a finished profile does not")
	check(not GuidedRaid.wanted(null), "no profile (main.tscn launched directly) gets a normal raid")


# --- the guided map ------------------------------------------------------------------

func test_the_guided_raid_has_no_swarms() -> void:
	var lv := Level.new()
	lv.swarm_spawns.append(Vector2(100, 100)) # a swarm the rolled map might carry
	lv.swarm_sizes.append(6)
	GuidedRaid.trim(lv)
	check(lv.swarm_spawns.is_empty() and lv.swarm_sizes.is_empty(), "trim() clears swarm spawns and sizes")
	var g := Level.new()
	GuidedRaid.configure(g)
	root.add_child(g)
	GuidedRaid.trim(g) # as main does after the map is built
	check(g.swarm_spawns.is_empty() and g.swarm_sizes.is_empty(), "the trimmed guided level has no swarms")
	check(g.all_mob_spawns().size() == g.mob_spawns.size(), "the guided level's only mob spawns are its gunners")
	g.free()
	lv.free()


func test_the_guided_map_is_fixed_3x2() -> void:
	var sigs := []
	for i in 2:
		var lv := Level.new()
		GuidedRaid.configure(lv)
		root.add_child(lv)
		check(Level.W == 3 * RoomChunk.W and Level.H == 2 * RoomChunk.H, "the guided map is 3x2 rooms (%dx%d tiles)" % [Level.W, Level.H])
		check(Array(lv.room_ids) == GUIDED_ROOMS, "it uses the hand-picked rooms (%s)" % [lv.room_ids])
		check(not lv.dark, "the guided map is lit")
		var open := lv.extracts.filter(func(e: Dictionary) -> bool: return not e.conditional)
		check(not open.is_empty() and not lv.crate_spawns.is_empty(), "it has an open extract and crates")
		sigs.append(lv.room_layout.signature())
		lv.free()
	check(sigs[0] == sigs[1], "the guided map is the same every time")


func test_a_new_profile_gets_the_guided_raid() -> void:
	var main := await start_main(new_player_profile())
	var lv: Level = main.get_node("Level")
	var mobs := main.get_children().filter(func(n: Node) -> bool: return n is Mob)
	check(Array(lv.room_ids) == GUIDED_ROOMS, "a new profile's first raid is on the guided map")
	check(mobs.size() == 2 and mobs.all(func(m: Mob) -> bool: return not (m is Crawler) and not (m is Captain)),
		"the guided raid has 2 gunners, no crawlers and no boss (%d mobs)" % mobs.size())
	check(mobs.all(func(m: Mob) -> bool: return m.max_hp < NORMAL_MOB_HP and m.bullet_damage < NORMAL_MOB_DAMAGE),
		"its mobs are weak")
	check(not main.get_children().any(func(n: Node) -> bool: return n is CanvasModulate), "the guided raid is lit (no darkness tint)")
	check(main.get_node_or_null("TutorialPrompts") is TutorialPrompts, "the guided raid shows tutorial prompts")
	await stop_main(main)


func test_a_finished_profile_gets_a_normal_raid() -> void:
	var p := new_player_profile()
	p.finish_tutorial()
	var main := await start_main(p)
	var lv: Level = main.get_node("Level")
	check(Level.W == RoomLayout.DEFAULT_CELLS.x * RoomChunk.W and lv.dark, "a finished profile gets a full, dark raid")
	check(main.get_node_or_null("TutorialPrompts") == null, "and no tutorial prompts")
	await stop_main(main)


# --- prompts ---------------------------------------------------------------------

func test_prompts_show_one_at_a_time_and_once() -> void:
	var p := new_player_profile()
	var tp := TutorialPrompts.new()
	tp.setup(p)
	root.add_child(tp)
	check(tp.current == &"move" and p.has_seen_prompt(&"move"), "the move and jump prompt shows at the start and is saved as seen")
	check(tp.trigger(&"crate") and tp.current == &"move", "a second prompt waits while one shows")
	check(not tp.handle_event(action(&"interact")) and tp.current == &"move", "another prompt's action does not dismiss it")
	check(tp.handle_event(action(&"jump")) and tp.current == &"goal", "one of its actions dismisses it and its explainer shows next")
	tp.dismiss()
	check(tp.current == &"crate", "then the waiting prompt")
	check(tp.handle_event(action(&"inventory")) and tp.current == &"weight", "the crate prompt is dismissed with Tab and its explainer follows")
	tp.dismiss()
	check(tp.current == &"loot_risk", "then the loot-risk explainer, also behind the crate")
	tp.dismiss()
	check(tp.current == &"", "the queue is empty")
	check(not tp.trigger(&"move") and not tp.trigger(&"crate") and tp.current == &"", "a seen prompt never shows again")
	tp.free()
	var again := TutorialPrompts.new()
	again.setup(Profile.load_profile())
	root.add_child(again)
	check(again.current == &"" and not again.trigger(&"crate"), "seen prompts stay seen across sessions")
	check(again.trigger(&"ladder") and again.current == &"ladder", "an unseen prompt still shows")
	again.free()


func test_explainers_chain_behind_their_prompt_one_at_a_time() -> void:
	var p := new_player_profile()
	var tp := TutorialPrompts.new()
	tp.setup(p)
	root.add_child(tp)
	_dismiss_all(tp)
	var seen: Array[StringName] = []
	tp.shown.connect(func(id: StringName) -> void: seen.append(id))
	tp.trigger(&"enemy")
	check(tp.current == &"enemy" and tp.pending == [&"enemy_armor", &"durability"], "enemy queues the armor and durability explainers")
	_dismiss_all(tp)
	tp.trigger(&"crate")
	_dismiss_all(tp)
	tp.trigger(&"extract")
	_dismiss_all(tp)
	check(seen == [&"enemy", &"enemy_armor", &"durability", &"crate", &"weight", &"loot_risk", &"extract"], "explainers show in order (%s)" % [seen])
	var all := true
	for id in seen:
		all = all and p.has_seen_prompt(id) and TutorialPrompts.text_for(id, false) != ""
	check(all, "each explainer is saved as seen and has text")
	check(not tp.trigger(&"enemy") and tp.pending.is_empty(), "explainers never repeat")
	tp.free()


func test_follow_ups_lost_to_an_early_raid_end_show_later() -> void:
	var p := new_player_profile()
	var tp := TutorialPrompts.new()
	tp.setup(p)
	root.add_child(tp)
	_dismiss_all(tp)
	tp.trigger(&"crate")
	check(tp.current == &"crate", "the crate prompt shows")
	tp.pending.clear() # the raid ends (death, extract, MIA) before its explainers show
	_dismiss_all(tp)
	check(p.has_seen_prompt(&"crate") and not p.has_seen_prompt(&"weight"), "the parent is seen, its explainers are not")
	tp.free()
	var next := TutorialPrompts.new()
	next.setup(p) # a later raid
	root.add_child(next)
	check(next.trigger(&"crate") and next.current == &"weight", "the next crate delivers the lost explainer even though the crate prompt was seen")
	_dismiss_all(next)
	check(p.has_seen_prompt(&"loot_risk") and not next.trigger(&"crate"), "all explainers get delivered, then it stops")
	next.free()


## A fresh profile and a prompts node in the tree with the opening "move" prompt (and its follow-up) cleared.
func _idle_prompts() -> TutorialPrompts:
	var tp := TutorialPrompts.new()
	tp.setup(new_player_profile())
	root.add_child(tp)
	_dismiss_all(tp)
	return tp


func test_a_prompt_auto_dismisses_after_show_time() -> void:
	var tp := _idle_prompts()
	tp.trigger(&"ladder")
	tp.trigger(&"extract")
	check(tp.current == &"ladder" and tp.pending == [&"extract"] and tp._left == TutorialPrompts.SHOW_TIME,
		"a shown prompt starts with SHOW_TIME left and the next waits")
	tp._physics_process(TutorialPrompts.SHOW_TIME - 0.5)
	check(tp.current == &"ladder" and tp._left == 0.5, "just before SHOW_TIME the prompt is still showing")
	tp._physics_process(0.5)
	check(tp.current == &"extract" and tp.pending.is_empty(), "at SHOW_TIME it goes away and the next pending prompt shows")
	check(tp._left == TutorialPrompts.SHOW_TIME, "the timer resets to SHOW_TIME for the next prompt")
	tp._physics_process(TutorialPrompts.SHOW_TIME - 0.5)
	check(tp.current == &"extract", "the next prompt gets its own full SHOW_TIME")
	tp._physics_process(0.5)
	check(tp.current == &"", "and auto-dismisses with nothing waiting")
	tp.free()


func test_low_hp_jumps_the_queue_and_others_append() -> void:
	var tp := _idle_prompts()
	tp.trigger(&"ladder")
	tp.trigger(&"extract")
	tp.trigger(&"enemy")
	check(tp.pending == [&"extract", &"enemy", &"enemy_armor", &"durability"], "other prompts are appended in order (%s)" % [tp.pending])
	check(tp.trigger(&"low_hp") and tp.current == &"ladder" and tp.pending[0] == &"low_hp", "low HP goes to the front of pending")
	check(tp.pending.slice(1) == [&"extract", &"enemy", &"enemy_armor", &"durability"], "and the rest keep their order behind it")
	tp.dismiss()
	check(tp.current == &"low_hp", "so it shows next")
	tp.free()


func test_trigger_rejects_unknown_showing_and_pending_ids() -> void:
	var tp := _idle_prompts()
	check(not tp.trigger(&"no_such_prompt") and tp.current == &"" and tp.pending.is_empty(), "an unknown id is rejected with no change")
	tp.trigger(&"ladder")
	tp.trigger(&"extract")
	check(not tp.trigger(&"ladder") and tp.current == &"ladder" and tp.pending == [&"extract"], "the id currently showing is rejected")
	check(not tp.trigger(&"extract") and tp.pending == [&"extract"], "an id already pending is rejected without queueing it twice")
	tp.free()


func test_poll_does_nothing_when_dead_or_the_raid_is_over() -> void:
	var tp := _idle_prompts()
	var player: Player = load("res://scenes/player.tscn").instantiate()
	var raid := Raid.new() # not in the tree: only its run state is read
	tp.setup(tp.profile, player, null, raid)
	player.hp = player.max_hp * 0.3
	tp.poll()
	check(tp.current == &"low_hp", "a living player at low HP triggers the meds prompt on poll")
	_dismiss_all(tp)
	tp.profile.tutorial_seen.erase(&"low_hp")
	player.hp = 0.0
	tp.poll()
	check(tp.current == &"" and tp.pending.is_empty(), "a dead player (hp <= 0) triggers nothing on poll")
	tp.profile.tutorial_seen.erase(&"low_hp") # independent of the dead case: low_hp is unseen here either way
	player.hp = player.max_hp * 0.3
	raid.outcome = Raid.Outcome.MIA
	check(raid.is_over(), "the raid is over")
	tp.poll()
	check(tp.current == &"" and tp.pending.is_empty(), "poll triggers nothing once the raid is over, even at low HP")
	tp.free()
	raid.free()
	player.free()


func test_extract_is_not_dismissed_by_an_action_and_idle_ignores_events() -> void:
	var tp := _idle_prompts()
	check(not tp.handle_event(action(&"jump")), "with no current prompt handle_event returns false")
	tp.trigger(&"extract")
	check(tp.current == &"extract", "the extract prompt shows")
	var any := false
	for a in [&"jump", &"interact", &"fire", &"move_left", &"use_med", &"inventory"]:
		any = any or tp.handle_event(action(a))
	check(not any and tp.current == &"extract", "no action press dismisses the extract prompt (it has no dismissing actions)")
	tp.free()


func test_a_device_change_rewords_the_prompt() -> void:
	var was := InputDevice.current
	InputDevice.current = InputDevice.KBM
	var tp := TutorialPrompts.new()
	tp.setup(new_player_profile())
	root.add_child(tp)
	_dismiss_all(tp)
	tp.trigger(&"crate")
	var label: Label = tp._label
	var kbm := TutorialPrompts.text_for(&"crate", false)
	var pad := TutorialPrompts.text_for(&"crate", true)
	check(kbm != pad, "the crate prompt reads differently on keyboard and on pad")
	check(label.text.begins_with(kbm), "the label shows the keyboard wording")
	var shown_count := [0]
	tp.shown.connect(func(_id: StringName) -> void: shown_count[0] += 1)
	InputDevice.current = InputDevice.PAD
	InputDevice.hub.device_changed.emit(InputDevice.PAD)
	check(label.text.begins_with(pad) and not label.text.begins_with(kbm), "a device change re-words the label for the pad")
	check(tp.current == &"crate" and shown_count[0] == 0, "with no re-trigger: the same prompt is still showing")
	InputDevice.current = InputDevice.KBM
	InputDevice.hub.device_changed.emit(InputDevice.KBM)
	check(label.text.begins_with(kbm), "and back to the keyboard wording")
	tp.free()
	InputDevice.current = was


func _dismiss_all(tp: TutorialPrompts) -> void:
	while tp.current != &"":
		tp.dismiss()


func _ladder_point(lv: Level) -> Vector2:
	for y in Level.H:
		for x in Level.W:
			if lv.get_cell_atlas_coords(Vector2i(x, y)) == Level.T_LADDER and lv.get_cell_atlas_coords(Vector2i(x, y + 1)) != Level.T_LADDER:
				return Vector2(x * Level.TILE + Level.TILE / 2.0, (y + 1) * Level.TILE)
	return Vector2(-1, -1)


func _visit(main: Node, at: Vector2, n := 6) -> void:
	var player: Player = main.get_node("Player")
	player.global_position = at
	player.velocity = Vector2.ZERO
	await frames(n)


func test_situations_trigger_their_prompts_once() -> void:
	var p := new_player_profile()
	var main := await start_main(p)
	var tp: TutorialPrompts = main.get_node("TutorialPrompts")
	var lv: Level = main.get_node("Level")
	var player: Player = main.get_node("Player")
	var raid: Raid = main.get_node("Raid")
	var counts := {}
	tp.shown.connect(func(id: StringName) -> void: counts[id] = counts.get(id, 0) + 1)
	_dismiss_all(tp)
	var calm := lv.player_spawn
	var ladder := _ladder_point(lv)
	check(ladder.x >= 0, "the guided map has a ladder")
	await _visit(main, ladder)
	check(tp.current == &"ladder", "standing by a ladder shows the ladder prompt")
	_dismiss_all(tp)
	await _visit(main, lv.crate_spawns[0])
	check(tp.current == &"crate", "standing at a crate shows the crate prompt")
	_dismiss_all(tp)
	var open: Dictionary = lv.extracts.filter(func(e: Dictionary) -> bool: return not e.conditional)[0]
	await _visit(main, open.rect.get_center() + Vector2(0, open.rect.size.y / 2.0 - 1.0))
	check(raid.current_zone != null and tp.current == &"extract", "standing in an open extract shows the extract prompt")
	_dismiss_all(tp)
	var mob: Mob = main.get_children().filter(func(n: Node) -> bool: return n is Mob)[0]
	await _visit(main, mob.global_position + Vector2(-48, -2), 4)
	# A gunner may already have come into sight on an earlier stop; either way the prompt has shown by now.
	check(tp.current == &"enemy" or counts.get(&"enemy", 0) == 1, "seeing an enemy shows the shoot and reload prompt")
	_dismiss_all(tp)
	await _visit(main, calm, 2)
	player.hp = player.max_hp * 0.3
	await frames(2)
	check(tp.current == &"low_hp", "low HP shows the meds prompt")
	_dismiss_all(tp)
	# Every situation again: nothing shows twice.
	for at in [ladder, lv.crate_spawns[0], calm]:
		await _visit(main, at, 3)
	check(tp.current == &"" and tp.pending.is_empty(), "a situation seen before shows nothing the second time")
	var once := true
	for id in [&"move", &"ladder", &"crate", &"extract", &"enemy", &"low_hp"]:
		once = once and counts.get(id, 0) == (0 if id == &"move" else 1) and p.has_seen_prompt(id)
	check(once, "each prompt fired once and is saved as seen (%s)" % [counts])
	await stop_main(main)


# --- flow ----------------------------------------------------------------------------

func test_the_guided_raid_ends_into_normal_flow() -> void:
	var p := new_player_profile()
	var main := await start_main(p)
	var player: Player = main.get_node("Player")
	player.take_damage(10000.0)
	await process_frame
	check((main.get_node("Raid") as Raid).is_over() and p.tutorial_done, "dying in the guided raid finishes the tutorial")
	check(Profile.load_profile().tutorial_done, "and that is saved")
	await stop_main(main)
	var next := await start_main(Profile.load_profile())
	var lv: Level = next.get_node("Level")
	check(Array(lv.room_ids) != GUIDED_ROOMS and Level.W == RoomLayout.DEFAULT_CELLS.x * RoomChunk.W,
		"the next raid is a normal one")
	await stop_main(next)


func _key(code: Key) -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = code
	e.pressed = true
	return e


func test_debug_skip_is_gated() -> void:
	var debug := root.get_node_or_null(^"Debug")
	var was: bool = debug.enabled if debug != null else true
	var p := new_player_profile()
	var tp := TutorialPrompts.new()
	tp.setup(p)
	root.add_child(tp)
	var skips := [0]
	tp.skipped.connect(func() -> void: skips[0] += 1)
	if debug != null:
		debug.enabled = false
		check(not tp.handle_event(_key(TutorialPrompts.SKIP_KEY)) and not p.tutorial_done and skips[0] == 0,
			"release builds cannot skip the tutorial")
		debug.enabled = true
	tp.handle_event(_key(TutorialPrompts.SKIP_KEY))
	check(p.tutorial_done and Profile.load_profile().tutorial_done and skips[0] == 1 and tp.current == &"",
		"debug builds skip it: the tutorial is finished and the raid restarts as a normal one")
	if debug != null:
		debug.enabled = was
	tp.free()


func test_stash_screen_replays_the_tutorial() -> void:
	var p := new_player_profile()
	p.mark_prompt_seen(&"move")
	p.finish_tutorial()
	Profile.current = p
	var screen: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	var buttons := screen.get_children().filter(func(n: Node) -> bool: return n is Button and n.text == "Replay tutorial")
	check(buttons.size() == 1, "the stash screen has a Replay tutorial button")
	if buttons.size() == 1:
		(buttons[0] as Button).pressed.emit()
		check(not p.tutorial_done and not p.has_seen_prompt(&"move") and GuidedRaid.wanted(p),
			"Replay tutorial sets the next raid to the guided one")
		await frames(3)
		var raid := current_scene
		check(raid != null and raid.scene_file_path == "res://scenes/main.tscn"
			and Array((raid.get_node("Level") as Level).room_ids) == GUIDED_ROOMS, "and starts it")
		if raid != null:
			raid.queue_free()
	screen.queue_free()
	await frames(2)


func _hub_hints(screen: StashScreen) -> Array:
	return screen.get_children().filter(func(n: Node) -> bool: return n is Label and n.text == StashScreen.HUB_HINT)


func _open_stash() -> StashScreen:
	var screen: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	return screen


## #691: the guided raid queues a one-time stash hint; it shows once, survives no reload, and old saves never get it.
func test_hub_hint_shows_once_after_the_guided_raid() -> void:
	var p := new_player_profile()
	p.finish_tutorial(true) # the guided raid ended
	check(Profile.load_profile().hub_hint_pending, "the hint is pending after the guided raid, and saved")
	Profile.current = Profile.load_profile()
	var screen := _open_stash()
	await process_frame
	var hints := _hub_hints(screen)
	check(hints.size() == 1, "the first hub visit after the guided raid shows the hint")
	if hints.size() == 1:
		var l: Label = hints[0]
		var w := l.get_combined_minimum_size().x
		var r := Rect2(l.position, l.get_combined_minimum_size())
		check(r.end.x <= 640.0, "the hint fits the 640 px viewport (%d px wide)" % int(w))
		var hit := ""
		for b in screen.get_children().filter(func(n: Node) -> bool: return n is Button and n.visible):
			if r.intersects(Rect2(b.position, b.size)):
				hit += " " + (b as Button).text
		check(hit == "", "the hint rect %s clears every visible button (hits:%s)" % [r, hit])
	check(not Profile.load_profile().hub_hint_pending, "showing it clears the flag in the save")
	screen.queue_free()
	await process_frame
	Profile.current = Profile.load_profile() # save/load
	screen = _open_stash()
	await process_frame
	check(_hub_hints(screen).is_empty(), "it does not show again after save/load")
	screen.queue_free()
	await process_frame
	# an old save: past the tutorial, no hub_hint_pending key
	var old := new_player_profile()
	old.finish_tutorial()
	var f := FileAccess.open(TMP, FileAccess.READ)
	var data: Dictionary = JSON.parse_string(f.get_as_text())
	f.close()
	data.erase("hub_hint_pending")
	f = FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string(JSON.stringify(data))
	f.close()
	Profile.current = Profile.load_profile()
	screen = _open_stash()
	await process_frame
	check(_hub_hints(screen).is_empty(), "an old save past the tutorial never sees it")
	screen.queue_free()
	await process_frame
	# a debug skip is not a played guided raid
	var q := new_player_profile()
	q.finish_tutorial()
	check(not q.hub_hint_pending, "finishing without the guided raid (debug skip) does not queue it")
