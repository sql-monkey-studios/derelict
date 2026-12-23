extends SceneTree
## Headless game-flow tests (#40). Run: godot --headless --path . -s tests/test_flow.gd
## Saves to a temp path, never the real user://profile.json. Exits 1 on any failed check.

const TMP := "user://test_flow_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	test_boot_routing()
	test_boot_net_decision()
	test_flag_round_trips_and_defaults_false()
	test_abandoned_raid_is_a_death()
	test_flag_cleared_on_extract()
	test_flag_cleared_on_death()
	test_normal_boot_changes_nothing()
	test_undock_hint_flag_round_trips()
	await test_hub_no_raid_start()
	await test_stash_open_issues_no_kit()
	await test_dev_join_issues_kit()
	_cleanup()
	print("flow tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func count_id(inv: Inventory, id: StringName) -> int:
	var n := 0
	for s in inv.items():
		if s.def.id == id:
			n += s.count
	return n


func test_boot_routing() -> void:
	check(Boot.route(true) == "res://scenes/space_map.tscn", "saved profile with the tutorial done boots into space")
	check(Boot.route(true, false) == "res://scenes/stash_screen.tscn", "saved profile with the tutorial pending boots to the stash screen")
	check(Boot.route(false) == "res://scenes/main.tscn", "first launch goes straight into a raid")
	check(Boot.profile_path_for("headless") == "user://profile_headless.json", "headless runs use their own profile, never the player's")
	check(Boot.profile_path_for("macOS") == Profile.save_path, "windowed runs keep the normal profile path")


## #636 (#197): bad launch flags never take single-player down, but a dedicated --server with bad flags exits loud.
## Inputs come from NetLaunch.parse so they track its dictionary shape.
func test_boot_net_decision() -> void:
	var bad_server := NetLaunch.parse(PackedStringArray(["--server", "--port", "0"]), false)
	check(bad_server.mode == NetLaunch.Mode.SERVER and bad_server.error != "", "setup: bad server flags parse as SERVER with an error")
	check(Boot.net_decision(bad_server) == "exit", "a dedicated server with bad flags exits")
	var bad_client := NetLaunch.parse(PackedStringArray(["--connect", "host", "--port", "0"]), false)
	check(bad_client.mode == NetLaunch.Mode.CLIENT and bad_client.error != "", "setup: bad client flags parse as CLIENT with an error")
	check(Boot.net_decision(bad_client) == "offline", "a client with bad flags falls back to offline")
	var bad_offline := NetLaunch.parse(PackedStringArray(["--port", "0"]), false)
	check(bad_offline.mode == NetLaunch.Mode.OFFLINE and bad_offline.error != "", "setup: bad flags without a mode parse as OFFLINE with an error")
	check(Boot.net_decision(bad_offline) == "offline", "offline with bad flags stays offline")
	var offline := NetLaunch.parse(PackedStringArray([]), false)
	check(offline.error == "" and Boot.net_decision(offline) == "offline", "no flags start single-player")
	var server := NetLaunch.parse(PackedStringArray(["--server"]), false)
	check(server.error == "" and Boot.net_decision(server) == "net", "a good --server starts the net raid")
	var client := NetLaunch.parse(PackedStringArray(["--connect", "host"]), false)
	check(client.error == "" and Boot.net_decision(client) == "net", "a good --connect starts the net raid")


func test_flag_round_trips_and_defaults_false() -> void:
	_cleanup()
	var p := Profile.new()
	check(not p.raid_in_progress, "new profile has no raid in progress")
	p.mark_raid_started()
	check(Profile.load_profile().raid_in_progress, "raid in progress is saved")
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string('{"version":1,"stash":[],"loadout":[],"pouch":[]}')
	f.close()
	check(not Profile.load_profile().raid_in_progress, "a v1 file without the flag loads as false")


func test_abandoned_raid_is_a_death() -> void:
	_cleanup()
	var p := Profile.new()
	p.stash.place(stack(&"scrap"), Vector2i(0, 0))
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.pouch.place(stack(&"medkit"), Vector2i(0, 0))
	p.mark_raid_started() # ...then the window is closed
	var next := Profile.load_profile() # next launch
	check(next.resolve_abandoned_raid(), "an in-progress raid is resolved on the next launch")
	check(next.loadout.items().is_empty(), "abandoned raid loses the loadout")
	check(count_id(next.pouch, &"medkit") == 1, "abandoned raid keeps the pouch")
	check(count_id(next.stash, &"scrap") == 1, "abandoned raid keeps the stash")
	var again := Profile.load_profile()
	check(not again.raid_in_progress and again.loadout.items().is_empty(), "resolution was saved and cleared the flag")
	check(not again.resolve_abandoned_raid(), "a second boot resolves nothing")


func test_flag_cleared_on_extract() -> void:
	_cleanup()
	var p := Profile.new()
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.mark_raid_started()
	p.apply_extract()
	check(not Profile.load_profile().raid_in_progress, "extract clears the flag in the same save")
	check(count_id(Profile.load_profile().stash, &"rifle") == 1, "extract still banks the loot")


func test_flag_cleared_on_death() -> void:
	_cleanup()
	var p := Profile.new()
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.mark_raid_started()
	p.apply_death()
	var q := Profile.load_profile()
	check(not q.raid_in_progress and q.loadout.items().is_empty(), "death clears the flag and the loadout in one save")


func test_normal_boot_changes_nothing() -> void:
	_cleanup()
	var p := Profile.new()
	p.loadout.place(stack(&"rifle"), Vector2i(0, 0))
	p.save()
	var q := Profile.load_profile()
	check(not q.resolve_abandoned_raid() and count_id(q.loadout, &"rifle") == 1, "no raid in progress leaves the loadout alone")


func test_undock_hint_flag_round_trips() -> void:
	_cleanup()
	var p := Profile.new()
	check(not p.undock_hint_seen, "a new profile has not seen the first-undock hint (#203)")
	p.mark_undock_hint_seen()
	check(Profile.load_profile().undock_hint_seen, "the hint flag is saved the moment it is marked")
	var f := FileAccess.open(TMP, FileAccess.WRITE)
	f.store_string('{"version":1,"stash":[],"loadout":[],"pouch":[]}')
	f.close()
	check(not Profile.load_profile().undock_hint_seen, "a save from before the hint loads as unseen")


class SpyStash extends StashScreen:
	var raids := 0

	func _enter_raid() -> void:
		raids += 1


## Runs the real _enter_raid (kit logic) but only counts the scene change.
class KitStash extends StashScreen:
	var loads := 0

	func _load_raid_scene() -> void:
		loads += 1


## #408: opening the stash issues no kit and starts no cooldown; the kit comes with the raid start, once.
func test_stash_open_issues_no_kit() -> void:
	var saved_profile := Profile.current
	var p := Profile.new()
	p.tutorial_done = false # the guided raid starts from the stash, so Start Raid is allowed
	Profile.current = p
	var s := KitStash.new()
	s.debug_gate_override = 0
	root.add_child(s)
	await process_frame
	check(p.scav_ready_at == 0.0 and p.loadout.items().is_empty() and not p.free_kit_issued, "opening the stash: cooldown 0, no kit")
	check(s._notice.text.is_empty(), "opening the stash shows no free-kit notice")
	s.start_raid()
	check(s.loads == 1 and not p.loadout.items().is_empty() and p.scav_ready_at > 0.0, "raid start issues the kit and starts the cooldown")
	var kit_ids := p.loadout.items().map(func(i: ItemStack) -> StringName: return i.def.id)
	var ready_at := p.scav_ready_at
	s.start_raid()
	check(s.loads == 2 and p.loadout.items().map(func(i: ItemStack) -> StringName: return i.def.id) == kit_ids and p.scav_ready_at == ready_at,
		"a second start with the kit in hand issues nothing and keeps the cooldown")
	s.queue_free()
	Profile.current = saved_profile


## #408: the dev-join raid is a raid start too; it must issue the kit and start the cooldown.
func test_dev_join_issues_kit() -> void:
	var saved_profile := Profile.current
	var p := Profile.new()
	p.tutorial_done = false
	Profile.current = p
	var went := []
	var s := KitStash.new()
	s.debug_gate_override = 0
	s.dev_join_override = -1
	s.dev_join_changer = func(path: String) -> void: went.append(path)
	root.add_child(s)
	await process_frame
	check(p.loadout.items().is_empty() and p.scav_ready_at == 0.0, "dev join: nothing issued before the join")
	s.join_dev_server()
	check(went.size() == 1, "dev join: the scene change ran")
	check(not p.loadout.items().is_empty() and p.scav_ready_at > 0.0, "dev join issues the kit and starts the cooldown")
	NetLaunch.pending = {}
	s.queue_free()
	Profile.current = saved_profile


func _enter_event(code: Key) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	return ev


func _spy_stash(tutorial_done: bool, gate: int) -> SpyStash:
	Profile.current = Profile.new()
	Profile.current.tutorial_done = tutorial_done
	var s := SpyStash.new()
	s.debug_gate_override = gate
	root.add_child(s)
	return s


func _stash_button(s: Control, text: String) -> Button:
	return s.get_children().filter(func(n: Node) -> bool: return n is Button and n.text == text)[0]


## #199: past the tutorial (gate off) Enter and the button start no raid and Undock shows; the guided first raid and
## the debug gate still start one. The gate is pinned per screen, so this holds in debug builds too.
func test_hub_no_raid_start() -> void:
	check(not StashScreen.raid_start_allowed(true, false), "past the tutorial, release build: no direct raid start")
	check(StashScreen.raid_start_allowed(false, false), "guided first raid still starts from the stash")
	check(StashScreen.raid_start_allowed(true, true), "debug still starts a raid")
	var saved_profile := Profile.current
	var s := _spy_stash(true, 0)
	await process_frame
	var undock := _stash_button(s, "Undock")
	check(undock.is_visible_in_tree() and undock.size.x > 0 and undock.pressed.is_connected(s.undock_to_space),
		"past the tutorial: Undock is shown, sized and wired to undock_to_space")
	var armor := s._pad_nav.filter(func(c: Control) -> bool: return c is StashScreen.ArmorSlotView)
	check(armor[0].get_node(armor[0].get_focus_neighbor(SIDE_BOTTOM)) == undock, "pad focus goes down to Undock, not the hidden button")
	check(undock in s._pad_nav, "Undock joins the pad focus set while Start Raid is hidden")
	check(not _stash_button(s, "Start Raid").visible, "past the tutorial: Start Raid button is hidden")
	s._unhandled_key_input(_enter_event(KEY_ENTER))
	s._unhandled_key_input(_enter_event(KEY_KP_ENTER))
	s.start_raid()
	check(s.raids == 0, "past the tutorial: Enter, KP Enter and start_raid start no raid")
	s.queue_free()
	var g := _spy_stash(false, 0)
	await process_frame
	check(_stash_button(g, "Start Raid").visible, "guided first raid: Start Raid button is shown")
	g._unhandled_key_input(_enter_event(KEY_ENTER))
	check(g.raids == 1, "guided first raid: Enter starts the raid")
	g.queue_free()
	var d := _spy_stash(true, 1)
	await process_frame
	check(_stash_button(d, "Start Raid").visible, "debug gate on: Start Raid button is shown past the tutorial")
	d._unhandled_key_input(_enter_event(KEY_ENTER))
	check(d.raids == 1, "debug gate on: Enter starts the raid")
	d.queue_free()
	var r := _spy_stash(false, 0) # the route changes: the guided raid ends, the button goes away
	await process_frame
	Profile.current.tutorial_done = true
	r.refresh_raid_ui()
	check(not _stash_button(r, "Start Raid").visible, "refresh_raid_ui hides Start Raid once the tutorial is done")
	r.queue_free()
	Profile.current = saved_profile # do not leak the test profile
