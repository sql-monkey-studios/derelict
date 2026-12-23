extends SceneTree
## The client side of the networked raid rules (#268 D2, #36 S6; design.md "Networking", "Raid rules and results").
## Run: godot --headless --path . -s tests/test_net_raid_client.gd
## In process on tests/net_harness.gd (server S and clients over real ENet on 127.0.0.1), seed 4242, a 40 s raid.
## A has a real loadout (a rifle) and 400 credits; B has the empty-loadout kit.
##   clock: A's client got the server's remaining raid time and counts it down; a late joiner (C) starts at the server's
##     clock, not at the full duration; a raid_info without the clock is malformed; the HUD widget shows it
##   extract progress: A stands in an open zone on the server: its client mirrors the zone and the progress counting up,
##     the HUD bar shows, and it clears when A leaves the zone
##   interact: E with the power switch in reach sends POWER and the server flips it; E in the smuggler's zone sends PAY
##     with the 1-based zone index (the server's Raid.zones order) and the server opens the zone and takes the fee
##   result: A's extract opens the single-player result screen (RaidSummary) from the server's RESULT, EXTRACTED; its
##     Continue disconnects the client cleanly, with no local profile write

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const RAID_SEC := 40.0
const A_CREDITS := 400

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var C: NetRaid
var a_id := 0


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(120.0)
	await process_frame
	test_units()
	H.loadouts["a"] = _fixture_a
	H.raid_duration = RAID_SEC
	if await H.start(SEED, false):
		S = H.S
		A = H.A
		B = H.B
		a_id = H.a_id
		await scenario_clock()
		await scenario_progress()
		await scenario_smuggler_hud()
		await scenario_interact()
		await scenario_result()
	H.cleanup()
	print("net raid client tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


func _fixture_a(p: Profile) -> void:
	p.credits = A_CREDITS
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"rifle")))


func test_units() -> void:
	print("-- units")
	check(NetRaid.PROTOCOL_VERSION >= 12, "protocol 12 or later (the client's clock and extract progress; %d)" % NetRaid.PROTOCOL_VERSION)
	var ev := NetEvent.raid_state(5, 31.5, 2.25, 8.0, "GROUND EAST", "open")
	check(NetEvent.valid(ev) and int(ev[0]) == NetEvent.RAID_STATE, "a raid state event is a valid event")
	var bad := [
		ev.slice(0, 6), ev.slice(0, 2) + [-1.0] + ev.slice(3), ev.slice(0, 2) + [NAN] + ev.slice(3),
		ev.slice(0, 3) + [1] + ev.slice(4), ev.slice(0, 5) + [7] + ev.slice(6), ev.slice(0, 6) + ["x".repeat(300)],
	]
	var refused := true
	for b: Array in bad:
		refused = refused and not NetEvent.valid(b)
	check(refused, "malformed raid state events (short, negative, NaN, int for float, number for text, long text) are refused")
	var info := [NetRaid.PROTOCOL_VERSION, 1, 2, 3, PackedStringArray(), "", 12.5, PackedStringArray()]
	check(NetRaid._valid_raid_info(info) and not NetRaid._valid_raid_info(info.slice(0, 6))
		and not NetRaid._valid_raid_info(info.slice(0, 6) + [-1.0, PackedStringArray()]) and not NetRaid._valid_raid_info(info.slice(0, 6) + [5, PackedStringArray()])
		and not NetRaid._valid_raid_info(info.slice(0, 7)) and not NetRaid._valid_raid_info(info.slice(0, 7) + [[1]]),
		"a raid_info needs the clock: a finite non-negative float as its seventh field")


# --- clock ------------------------------------------------------------------------------------------------------------

func scenario_clock() -> void:
	print("-- clock")
	await H.ticks(120)
	var t0 := A.client.time_left
	var server_left := S.rules.time_left
	check(t0 >= 0.0 and t0 < RAID_SEC and absf(t0 - server_left) < 3.0,
		"A's client holds the server's remaining time (%.1f s; the server says %.1f s)" % [t0, server_left])
	await H.ticks(60)
	var t1 := A.client.time_left
	check(t1 < t0 - 0.5 and absf(t1 - S.rules.time_left) < 3.0,
		"A's client counts the clock down between updates (%.1f -> %.1f s; the server says %.1f s)" % [t0, t1, S.rules.time_left])
	C = H.branch("C")
	C.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return C.client != null, "the late joiner C")
	if C.client != null:
		check(C.client.time_left > 0.0 and C.client.time_left < RAID_SEC - 2.0 and absf(C.client.time_left - S.rules.time_left) < 3.0,
			"a late joiner starts at the server's clock (%.1f s), not the full %.0f s" % [C.client.time_left, RAID_SEC])
	A.build_hud()
	check(A.raid_hud != null and A.raid_hud.clock_shown() and not A.raid_hud.extract_shown(),
		"A's HUD shows the clock, and no extract bar outside a zone")


# --- own extract progress ---------------------------------------------------------------------------------------------

func scenario_progress() -> void:
	print("-- own extract progress")
	var zi := _zone_index("open")
	var z: ExtractZone = S.rules.zones[zi - 1]
	var pa: NetServer.Peer = S.server.peers[a_id]
	var av_a := H.avatar(a_id)
	check(A.client.zone_name == "" and A.client.extract_progress == 0.0, "outside a zone A's client shows no extract progress")
	await _place(a_id, _feet_in(z))
	await H.wait(func() -> bool: return A.client.zone_name == z.zone_name and A.client.extract_progress > 0.0,
		"A's client to mirror the extract progress")
	var p0 := A.client.extract_progress
	await H.ticks(40)
	var p1 := A.client.extract_progress
	check(A.client.zone_name == z.zone_name and A.client.zone_kind == "open" and p1 > p0 and p1 < A.client.extract_time
		and absf(p1 - pa.run.extract_progress) < 1.5,
		"A's client mirrors its own extract progress counting up in %s (%.2f -> %.2f s; the server's run says %.2f s)" % [
			z.zone_name, p0, p1, pa.run.extract_progress])
	check(A.raid_hud.extract_shown() and A.client.extract_fraction() > 0.0 and A.client.extract_fraction() < 1.0,
		"A's HUD shows the extract bar (%.0f%%)" % (A.client.extract_fraction() * 100.0))
	await _place(a_id, S.level.player_spawn)
	await H.wait(func() -> bool: return A.client.zone_name == "", "the client to clear its extract progress")
	check(A.client.zone_name == "" and not A.raid_hud.extract_shown() and not pa.run.is_over() and av_a.is_inside_tree(),
		"leaving the zone clears the bar; the raid goes on")


# --- smuggler HUD (#319) ----------------------------------------------------------------------------------------------

func scenario_smuggler_hud() -> void:
	print("-- HUD: the instant smuggler has no timed bar (#319)")
	var c := A.client
	var saved := [c.time_left, c.extract_progress, c.extract_time, c.zone_name, c.zone_kind]
	c.set_raid_state(30.0, 1.0, 8.0, "SMUGGLER EAST", "smuggler")
	check(c.extract_seconds() == 0.0 and c.extract_fraction() == 0.0 and not A.raid_hud.extract_shown(),
		"a paid smuggler: no extract duration, no bar, no countdown on the client (%.2f s, %.0f%%)" % [c.extract_seconds(), c.extract_fraction() * 100.0])
	c.set_raid_state(30.0, 2.0, 8.0, "GROUND EAST", "open")
	check(is_equal_approx(c.extract_seconds(), 8.0) and is_equal_approx(c.extract_fraction(), 0.25) and A.raid_hud.extract_shown(),
		"a regular extract still shows the 8 s bar (%.1f s, %.0f%%)" % [c.extract_seconds(), c.extract_fraction() * 100.0])
	c.set_raid_state(saved[0], saved[1], saved[2], saved[3], saved[4])


# --- interact -------------------------------------------------------------------------------------------------------

func scenario_interact() -> void:
	print("-- interact: POWER and PAY")
	A.build_loot_ui()
	check(A.client.rule_intent().is_empty(), "away from the switch and the zones the client has nothing to ask")
	var sw := S.rules.power_switch
	await _place(a_id, sw.global_position)
	await H.wait(func() -> bool: return A.client.local.global_position.distance_to(sw.global_position) < 6.0, "A's client at the switch")
	check(A.client.rule_intent() == {"action": RaidIntents.POWER}, "at the switch the interact key proposes POWER, with no fields (%s)" % [A.client.rule_intent()])
	var n0 := int(S.server.peers[a_id].raid_applied)
	check(A.looting.interact() and not sw.is_on, "E sends the intent; the switch is not flipped locally or yet")
	await H.wait(func() -> bool: return sw.is_on, "the server to flip the power switch")
	check(sw.is_on and int(S.server.peers[a_id].raid_applied) == n0 + 1, "the server validated and applied POWER: the switch is on")
	# PAY at the smuggler's zone.
	var si := _zone_index("smuggler")
	var zs: ExtractZone = S.rules.zones[si - 1]
	var pa: NetServer.Peer = S.server.peers[a_id]
	await _place(a_id, _feet_in(zs))
	await H.wait(func() -> bool: return zs.has_player(H.avatar(a_id)) and A.client.local.global_position.distance_to(H.avatar(a_id).global_position) < 6.0,
		"A in the smuggler zone on both sides")
	var intent: Dictionary = A.client.rule_intent()
	check(intent == {"action": RaidIntents.PAY, "zone": si}, "in the smuggler's zone the interact key proposes PAY with the 1-based zone index %d (%s)" % [si, intent])
	var credits0 := pa.profile.credits
	A.show_summary = true # the smuggler exit is instant (#310): the result can land right after the payment, so open the screen from here
	check(not zs.is_open and A.looting.interact(), "E sends PAY (the zone is still closed)")
	await H.wait(func() -> bool: return zs.is_open, "the server to open the smuggler zone")
	check(zs.is_open and pa.profile.credits == credits0 - ExtractZone.SMUGGLER_FEE,
		"the server applied PAY: the zone is open and the fee came off the server profile (%d -> %d)" % [credits0, pa.profile.credits])


# --- result ---------------------------------------------------------------------------------------------------------

func scenario_result() -> void:
	print("-- result screen and continue")
	A.show_summary = true # already set at the payment (the instant smuggler exit, #310); kept so this scenario stands alone
	var peer_stub := H.profile_untouched()
	var t0 := Time.get_ticks_msec()
	await H.wait(func() -> bool: return A.summary != null, "the result screen (A extracts in the smuggler zone)", 25.0)
	print("  result screen %.1f s after the payment" % ((Time.get_ticks_msec() - t0) / 1000.0))
	var st := A.client.result
	check(st != null and st.outcome == Raid.Outcome.EXTRACTED and A.client.results_received == 1,
		"A's client received its own EXTRACTED result")
	check(A.summary != null and A.summary.is_inside_tree() and st != null
		and (A.summary.box.get_child(0) as Label).text == st.title() and "EXTRACT" in st.title().to_upper(),
		"the single-player result screen is open on the server's result (\"%s\")" % [st.title() if st != null else ""])
	check(not A.raid_hud.clock_shown(), "the raid clock is gone from A's HUD once its result is in")
	var left := [0]
	A.left.connect(func() -> void: left[0] += 1)
	A.summary.continue_now()
	check(left[0] == 1 and A.multiplayer.multiplayer_peer == null, "Continue disconnects the client cleanly and leaves once")
	A.summary.continue_now()
	check(left[0] == 1, "Continue is one-shot")
	check(peer_stub and H.profile_untouched(), "no local profile write: the client's own Profile.current is untouched")
	var saved: NetServer.Peer = S.server.peers.get(a_id)
	check(saved == null or not saved.in_raid, "the server already resolved A's raid (its profile was saved there)")


# --- helpers ------------------------------------------------------------------------------------------------------------

func _zone_index(kind: String) -> int:
	for i in S.rules.zones.size():
		var z: ExtractZone = S.rules.zones[i]
		if z.kind == kind and not z.breached:
			return i + 1
	return 0


func _feet_in(z: ExtractZone) -> Vector2:
	return z.global_position + Vector2(z.size.x / 2.0, z.size.y - 1.0)


func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)
