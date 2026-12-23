extends SceneTree
## A lost connection on the result screen's stash-full step (#787), on the real ENet harness: the server disconnects a
## client whose extract did not fit; the step closes, the screen says what happened and Continue works. What did not fit
## stays on the server's profile for the next open to leave behind, as before: the client changes nothing.
## Run: godot --headless --path . -s tests/test_net_summary_disconnect.gd

const NetHarness := preload("res://tests/net_harness.gd")

var H: NetHarness


func _initialize() -> void:
	await process_frame
	H = NetHarness.new(self)
	H.arm_watchdog()
	H.loadouts["a"] = _full_stash
	H.loadouts["b"] = _full_stash
	if await H.start():
		await scenario_lost_on_the_step()
		await scenario_lost_with_a_choice_in_flight()
		scenario_lost_before_the_step()
	H.cleanup()
	print("net summary disconnect tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	H.check(cond, msg)


func _stack(id: StringName) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), 1)


## A full stash and a rifle in the loadout: extracting cannot bank the rifle.
func _full_stash(p: Profile) -> void:
	for i in 40: # 20 fit; the stash is 10x8 cells
		p.stash.auto_place(_stack(&"alien_alloy"))
	p.loadout.place(_stack(&"rifle"), Vector2i(0, 0))


## Extract `client`'s avatar on the server and wait for its stash-full step.
func _extract(client: NetRaid, id: int, who: String) -> NetServer.Peer:
	client.show_summary = true
	var p: NetServer.Peer = H.S.server.peers[id]
	p.run.end(Raid.Outcome.EXTRACTED)
	await H.wait(func() -> bool: return client.summary != null and client.summary.reconciling(), who + "'s stash-full step")
	return p


func _drop(client: NetRaid, id: int, who: String) -> void:
	H.S.multiplayer.multiplayer_peer.disconnect_peer(id)
	await H.wait(func() -> bool: return not client.summary.reconciling(), who + "'s step to close on the lost connection", 4.0)


func _rifle_still_overflow(p: NetServer.Peer) -> bool:
	return p.profile.overflow_pending and p.profile.overflow_items().size() == 1 and p.profile.stash.items().size() == 20


func _leaves(client: NetRaid, who: String) -> void:
	var left := [0]
	client.left.connect(func() -> void: left[0] += 1)
	var s := client.summary
	check(s.box.visible and not s.continue_button.disabled and s.hint.text == InputGlyphs.fill("{continue}"),
		who + ": the plain result is back with Continue on")
	s.continue_now()
	check(left[0] == 1, who + ": Continue leaves")


func scenario_lost_on_the_step() -> void:
	print("-- connection lost on the stash-full step")
	var p := await _extract(H.A, H.a_id, "A")
	await _drop(H.A, H.a_id, "A")
	var s := H.A.summary
	check(s.lost_label != null and s.lost_label.is_visible_in_tree() and s.lost_label.text == RaidSummary.LOST_OVERFLOW,
		"the screen says the connection was lost and what did not fit is left behind")
	await process_frame
	await process_frame
	var bottom := s.box.position.y + s.box.get_combined_minimum_size().y
	check(bottom <= s.continue_button.position.y, "the text ends above Continue (%d)" % bottom)
	check(_rifle_still_overflow(p), "the server's profile is as it was: nothing destroyed or duplicated")
	_leaves(H.A, "A")


func scenario_lost_with_a_choice_in_flight() -> void:
	print("-- connection lost with a discard in flight")
	var p := await _extract(H.B, H.b_id, "B")
	H.B.summary.reconcile.discard_requested.emit("stash", Vector2i(0, 0)) # sent; the server has not answered
	await _drop(H.B, H.b_id, "B")
	var s := H.B.summary
	check(s.lost_label != null and s.lost_label.text == RaidSummary.LOST_IN_FLIGHT,
		"with a choice unanswered the screen says it may not have reached the server")
	check(p.profile.overflow_pending and p.profile.overflow_items().size() == 1, "the rifle is neither lost early nor banked")
	_leaves(H.B, "B")


## The link drops before the step is shown: the profile that would open it opens nothing.
func scenario_lost_before_the_step() -> void:
	print("-- connection lost before the step is shown")
	var profile := Profile.new()
	profile.read_only = true
	profile.overflow_pending = true
	profile.loadout.place(_stack(&"rifle"), Vector2i(0, 0))
	var stats := RaidStats.new()
	stats.outcome = Raid.Outcome.EXTRACTED
	var s := RaidSummary.new()
	root.add_child(s)
	s.setup(stats)
	s.connection_lost()
	check(s.lost_label == null, "with no step there is nothing to say yet")
	s.sync_reconcile(profile)
	check(not s.reconciling() and not s.continue_button.disabled and s.lost_label != null,
		"no step opens on a lost connection; the screen says why and Continue is on")
	s.free()
