extends SceneTree
## The end of a raid waits for a player choosing what to keep (#810): the server keeps the last player out connected
## while its stash is full, ends RESULT_GRACE_SEC after the last choice, and never waits past reconcile_max_sec.
## Run: godot --headless --path . -s tests/test_net_raid_end_choice.gd
## In process on tests/net_harness.gd; the requested exit code is NetRaid.requested_exit (a harness server never quits).

const NetHarness := preload("res://tests/net_harness.gd")
const GRACE := NetRaid.RESULT_GRACE_SEC
## Longer than a raid that waits for nobody takes to end, disconnect its peers and ask to quit.
const PAST_END := GRACE + NetRaid.REJECT_GRACE_SEC + 1.0

var H: NetHarness


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(120.0)
	await process_frame
	await scenario_choose()
	H.cleanup()
	await scenario_limit()
	H.cleanup()
	await scenario_nothing_to_choose()
	H.cleanup()
	await scenario_chooser_leaves()
	H.cleanup()
	print("net raid end choice tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


func _bandages() -> ItemStack:
	var def := ItemRegistry.get_def(&"bandage")
	return ItemStack.new(def, def.stack_limit())


## Player `who`'s server profile: a full stash and two loadout stacks an extract cannot bank. Returns its path.
func _full_stash(who: String) -> String:
	var p := Profile.new()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	p.path = "%s/dev_t_%s.json" % [NetHarness.PROFILE_DIR, who]
	while p.stash.auto_place(_bandages()):
		pass
	p.loadout.auto_place(_bandages())
	p.loadout.auto_place(_bandages())
	check(p.save(), "fixture: %s has a full stash" % who)
	return p.path


## A playtest-like server (restarts when done) that really ends its raid.
func _server() -> NetRaid:
	var s := H.branch("S")
	s.profiles.dir = NetHarness.PROFILE_DIR
	s.spawn_mobs = false
	s.test_ends = true
	s.config.merge({"restart_when_done": true}, true)
	for attempt in 2:
		H.port = randi_range(20000, 45000)
		if s.start_server("127.0.0.1", H.port, NetHarness.SEED) == OK:
			break
	return s


func _join(who: String) -> NetRaid:
	var c := H.branch(who)
	c.show_summary = true
	c.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return c.client != null, "%s to join" % who)
	return c


func _peer(s: NetRaid, who: String) -> NetServer.Peer:
	for p: NetServer.Peer in s.server.peers.values():
		if p.player_id == "dev_t_" + who:
			return p
	return null


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await physics_frame


func _ended(s: NetRaid) -> bool:
	return s.requested_exit != -1


## The last player out keeps one stack, leaves the other, and only then the raid ends.
func scenario_choose() -> void:
	print("-- the last player out chooses")
	var path := _full_stash("a")
	var s := _server()
	var a := await _join("A")
	var b := await _join("B")
	if a.client == null or b.client == null:
		return
	_peer(s, "b").run.end(Raid.Outcome.EXTRACTED)
	_peer(s, "a").run.end(Raid.Outcome.EXTRACTED)
	if not await H.wait(func() -> bool: return a.summary != null and a.summary.reconciling(), "A's stash-full step"):
		return
	check(s.raid_over, "the raid is finished")
	var head := a.summary.reconcile_head.text
	check(head.contains("within 3 minutes"), "the step tells the player the limit (%s)" % head)
	await _sleep(PAST_END)
	check(not _ended(s) and s.multiplayer.get_peers().size() == 2 and a.summary.reconciling(),
		"past the old limit the server is up, both are connected and A can still choose")
	var p := _peer(s, "a").profile
	var stacks := p.stash.items().size()
	a.summary.on_discard.call("stash", p.stash.items()[0].pos)
	await H.wait(func() -> bool: return p.stash.items().size() == stacks - 1, "the discard")
	a.summary.on_keep.call("loadout", p.loadout.items()[0].pos)
	await H.wait(func() -> bool: return p.stash.items().size() == stacks, "the keep")
	await _sleep(PAST_END)
	check(not _ended(s), "one stack is still unchosen: the server still waits")
	var t0 := Time.get_ticks_msec()
	a.summary.on_leave_all.call()
	await H.wait(func() -> bool: return _ended(s), "the server to end", PAST_END + 1.0)
	var took := (Time.get_ticks_msec() - t0) / 1000.0
	check(took >= GRACE * 0.9 and took <= PAST_END, "it ends %.1f s after the last choice" % took)
	check(s.requested_exit == NetRaid.RESTART_EXIT, "and asks for the next raid")
	check(not a.summary.reconciling() and a.summary.lost_label == null and not a.summary.continue_button.disabled,
		"A saw its choice answered, not a lost connection")
	var filed := Profile.load_profile(path)
	check(not filed.overflow_pending and filed.stash.items().size() == stacks and filed.loadout.items().is_empty(),
		"the kept stack is in A's saved stash, and nothing is left pending")


## A player who does nothing cannot hold the server up for ever.
func scenario_limit() -> void:
	print("-- the limit")
	check(NetInstance.RECONCILE_MAX_SEC == 180.0, "the limit is 3 minutes, as in a raid joined by docking")
	var path := _full_stash("a")
	var s := _server()
	s.reconcile_max_sec = 4.0
	var a := await _join("A")
	if a.client == null:
		return
	var t0 := Time.get_ticks_msec()
	_peer(s, "a").run.end(Raid.Outcome.EXTRACTED)
	await H.wait(func() -> bool: return _ended(s), "the server to end", 8.0)
	var took := (Time.get_ticks_msec() - t0) / 1000.0
	check(took >= 3.8 and took <= 6.0, "with nothing chosen it ends at the limit (%.1f s, limit 4)" % took)
	await H.wait(func() -> bool: return a.summary != null and a.summary.lost_label != null, "A to be told")
	check(not a.summary.reconciling() and not a.summary.continue_button.disabled, "A's step closes and Continue works")
	var next := Profile.load_profile(path)
	check(next.overflow_pending, "its file still says the choice is pending")
	next.read_only = true
	next.resolve_abandoned_raid()
	check(next.loadout.items().is_empty(), "and its next open leaves the overflow behind")


func scenario_nothing_to_choose() -> void:
	print("-- nobody has to choose")
	var s := _server()
	var a := await _join("A")
	if a.client == null:
		return
	var t0 := Time.get_ticks_msec()
	_peer(s, "a").run.end(Raid.Outcome.EXTRACTED)
	await H.wait(func() -> bool: return _ended(s), "the server to end", PAST_END + 2.0)
	var took := (Time.get_ticks_msec() - t0) / 1000.0
	check(took >= GRACE * 0.9 and took <= PAST_END, "the raid ends as fast as before (%.1f s)" % took)


func scenario_chooser_leaves() -> void:
	print("-- the choosing player leaves")
	_full_stash("a")
	var s := _server()
	var a := await _join("A")
	var b := await _join("B")
	if a.client == null or b.client == null:
		return
	_peer(s, "b").run.end(Raid.Outcome.EXTRACTED)
	_peer(s, "a").run.end(Raid.Outcome.EXTRACTED)
	await H.wait(func() -> bool: return a.summary != null and a.summary.reconciling(), "A's stash-full step")
	await _sleep(PAST_END)
	check(not _ended(s), "the server waits for A")
	a.multiplayer.multiplayer_peer.close()
	a.multiplayer.multiplayer_peer = null
	await H.wait(func() -> bool: return _ended(s), "the server to end", PAST_END + 2.0)
	check(s.requested_exit == NetRaid.RESTART_EXIT, "A is gone, so it ends, and B's next raid is asked for")
