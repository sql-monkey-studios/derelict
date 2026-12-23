extends SceneTree
## The raid event announcement on the wire (#493, design.md "Networking" N11 ANNOUNCE).
## Run: godot --headless --path . -s tests/test_net_announce.gd
## Units: the ANNOUNCE shape and its validity, the line-id text table against the offline texts, protocol 17.
## In process on tests/net_harness.gd (a server and real ENet clients), one server per scenario:
##   a live trigger line reaches every peer in the raid once; the line counts down and a later one replaces it
##   a first entry gets the raid's standing line (breach, rolled event, none)
##   a late joiner is not replayed a trigger line
##   a held (disconnected) avatar is sent no line while the others still are
##   a blackout sends its roll line and then its trigger line (#457)
##   an unknown id is refused, and the refused event is not applied
##   a reattach (#363) gets nothing

const NetHarness := preload("res://tests/net_harness.gd")
const Kind := RaidEvents.Kind
const Line := RaidEvents.Line
const BREACH_SEED := 4
const SUPPLY_SEED := 10
const NO_EVENT_SEED := 4242
const WATCHDOG_SEC := 150.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var _checks := 0
var _failures := 0


func _initialize() -> void:
	await process_frame
	var dog := create_timer(WATCHDOG_SEC, true, false, true)
	dog.timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % WATCHDOG_SEC)
		if H != null:
			H.cleanup()
		quit(1))
	test_units()
	test_text_table()
	await scenario_live_and_timing()
	await scenario_standing_breach()
	await scenario_standing_rolled()
	await scenario_standing_after_fired()
	await scenario_standing_none()
	await scenario_blackout()
	await scenario_liveness()
	await scenario_malformed()
	await scenario_reattach()
	print("net announce tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


## A check that works with or without a harness: the units run before any server exists, so it keeps its own counter.
func check(ok: bool, what: String) -> void:
	if H != null:
		H.check(ok, what)
		return
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


## A fresh harness and server on `seed_value` (`capture` keeps each peer's outbox); false when it did not start.
func _start(seed_value: int, duration := 600.0, capture := false) -> bool:
	H = NetHarness.new(self)
	H.raid_duration = duration
	var ok: bool = await H.start(seed_value, capture)
	S = H.S
	A = H.A
	B = H.B
	return ok


## Tear the harness down, folding its counts into this file's.
func _end() -> void:
	H.cleanup()
	_checks += H.checks
	_failures += H.failures
	H = null


## The line ids `r`'s client has been sent, in order.
func _lines(r: NetRaid) -> Array:
	var out := []
	for ev: Array in r.client.events:
		if int(ev[0]) == NetEvent.ANNOUNCE:
			out.append(int(ev[2]))
	return out


## A new client `login` in the raid, as branch `branch_name`.
func _join(branch_name: String, login: String) -> NetRaid:
	var r := H.branch(branch_name)
	r.config["dev_login"] = login
	r.start_client("127.0.0.1", H.port)
	return r


## True before `r`'s client exists or has had any line.
func _client_lines_empty(r: NetRaid) -> bool:
	return r.client == null or _lines(r).is_empty()


## Every line id.
func _all_ids() -> Array:
	return [Line.ROLL_BLACKOUT, Line.ROLL_SURGE, Line.ROLL_BREACH, Line.ROLL_SUPPLY, Line.SURGE, Line.BREACH,
		Line.SUPPLY, Line.BLACKOUT, Line.POWER_RESTORED]


# --- units --------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	check(NetEvent.ANNOUNCE == 15, "ANNOUNCE is event kind 15")
	check(NetEvent.announce(77, Line.SURGE) == [15, 77, int(Line.SURGE)], "announce encodes [15, tick, line id]")
	for id: int in _all_ids():
		check(NetEvent.valid(NetEvent.announce(5, id)), "valid accepts line id %d" % id)
	check(not NetEvent.valid([15, 5, 0]), "an id of 0 (no line) is refused")
	check(not NetEvent.valid([15, 5, 99]), "an unknown id is refused")
	check(not NetEvent.valid([15, 5, -1]), "a negative id is refused")
	check(not NetEvent.valid([15, 5, "SURGE"]), "a text id is refused")
	check(not NetEvent.valid([15, 5, 1.0]), "a float id is refused")
	check(not NetEvent.valid([15, 5]), "a missing id is refused")
	check(not NetEvent.valid([15, 5, int(Line.SURGE), 0]), "an extra field is refused")
	check(NetRaid.PROTOCOL_VERSION >= 17, "protocol 17 or later (the ANNOUNCE event; %d)" % NetRaid.PROTOCOL_VERSION)


func test_text_table() -> void:
	print("-- text table")
	check(RaidEvents.line_text(Line.ROLL_BLACKOUT) == "EVENT: Blackout", "roll line, blackout")
	check(RaidEvents.line_text(Line.ROLL_SURGE) == "EVENT: Infestation surge", "roll line, surge")
	check(RaidEvents.line_text(Line.ROLL_BREACH) == "EVENT: Hull breach", "roll line, breach")
	check(RaidEvents.line_text(Line.ROLL_SUPPLY) == "EVENT: Supply drop", "roll line, supply")
	check(RaidEvents.line_text(Line.SURGE) == "INFESTATION SURGE: something is coming.", "surge line")
	check(RaidEvents.line_text(Line.SUPPLY) == "SUPPLY DROP: a beacon marks a crate somewhere far away.",
		"supply line")
	check(RaidEvents.line_text(Line.BREACH, "GROUND EAST")
		== "HULL BREACH: GROUND EAST is sealed. Find another way out.",
		"breach line formats the zone name")
	# The offline simulation shows the same strings.
	var ev := RaidEvents.new()
	var shown: Array[String] = []
	ev.announced.connect(func(t: String) -> void: shown.append(t))
	ev.force(Kind.SURGE)
	check(shown == ["EVENT: Infestation surge"] and ev.announcement == "EVENT: Infestation surge",
		"offline force() shows the roll line text from the table")
	ev.free()
	# #507: standing_line() across the event table, offline.
	var sv := RaidEvents.new()
	sv.force(Kind.SURGE)
	check(sv.standing_line() == Line.ROLL_SURGE, "standing: surge before it fires is the roll line")
	sv.triggered = true
	check(sv.standing_line() == 0, "standing: surge after it fired is nothing")
	sv.free()
	var sp := RaidEvents.new()
	sp.force(Kind.SUPPLY)
	check(sp.standing_line() == Line.ROLL_SUPPLY, "standing: supply before the drop is the roll line")
	sp.triggered = true
	check(sp.standing_line() == 0, "standing: supply fired with no crate is nothing")
	sp.supply_crate = LootContainer.new()
	check(sp.standing_line() == Line.SUPPLY, "standing: supply with its crate in the raid is Line.SUPPLY")
	sp.supply_crate.free()
	check(sp.standing_line() == 0, "standing: supply once the crate is gone is nothing")
	sp.free()
	var bl := RaidEvents.new()
	bl.force(Kind.BLACKOUT)
	bl.triggered = true
	check(bl.standing_line() == 0, "standing: blackout that has ended is nothing")
	bl.free()
	var br := RaidEvents.new()
	br.force(Kind.BREACH)
	check(br.standing_line() == Line.ROLL_BREACH, "standing: breach with no sealed zone is the roll line (unchanged)")
	br.free()


# --- live line and timing -----------------------------------------------------

func scenario_live_and_timing() -> void:
	print("-- live trigger line, countdown, replace")
	if not await _start(NO_EVENT_SEED):
		_end()
		return
	check(S.events != null and S.events.kind == Kind.NONE, "precondition: the raid rolled no event")
	check(A.client != null and B.client != null and S.server.peers.size() == 2,
		"precondition: both clients are in the raid")
	check(_lines(A).is_empty() and _lines(B).is_empty(), "precondition: neither client has had a line")
	S.events.force(Kind.SURGE)
	await H.wait(func() -> bool: return _lines(A).size() >= 2 and _lines(B).size() >= 2,
		"both clients' roll and surge lines")
	await H.ticks(10)
	check(S.events.kind == Kind.SURGE and S.events.triggered, "the server fired the surge")
	var want := [int(Line.ROLL_SURGE), int(Line.SURGE)]
	check(_lines(A) == want and _lines(B) == want,
		"each client got exactly one ANNOUNCE per server line, in order (%s, %s)" % [_lines(A), _lines(B)])
	for r: NetRaid in [A, B]:
		check(r.client.shown_text() == "INFESTATION SURGE: something is coming.",
			"the client's HUD state holds the surge text")
	# Countdown: ticked in the client tick.
	check(A.client.announcement_left <= RaidEvents.ANNOUNCE_TIME and A.client.announcement_left > 0.0,
		"the countdown is running (%.2f s)" % A.client.announcement_left)
	await H.ticks(200)
	var mid := A.client.announcement_left
	check(mid > 0.0 and mid < RaidEvents.ANNOUNCE_TIME - 2.0,
		"after ~3 s of ticks the countdown has fallen (%.2f s)" % mid)
	# A later line replaces it and restarts the timer.
	check(A.client.store_event(NetEvent.announce(S.server.tick, Line.SUPPLY)), "a later line is accepted")
	check(A.client.shown_text() == RaidEvents.line_text(Line.SUPPLY), "it replaced the first line")
	check(A.client.announcement_left > mid + 2.0 and A.client.announcement_left <= RaidEvents.ANNOUNCE_TIME,
		"and restarted the timer (%.2f s)" % A.client.announcement_left)
	# It clears after ANNOUNCE_TIME of client ticks.
	await H.wait(func() -> bool: return A.client.announcement_left <= 0.0, "the line to time out", 12.0)
	check(A.client.shown_text() == "", "after ANNOUNCE_TIME the line is cleared")
	# The net HUD draws the same state.
	A.build_hud()
	check(A.raid_hud != null and not A.raid_hud.announcement_shown(), "the net HUD shows nothing once cleared")
	A.client.store_event(NetEvent.announce(S.server.tick, Line.SURGE))
	check(A.raid_hud.announcement_shown(), "the net HUD shows a fresh line")
	# A late joiner is not replayed the surge line that already fired.
	var C := _join("C", "t_c")
	await H.wait(func() -> bool: return C.client != null and C.client.snapshots_seen > 0, "C to join")
	await H.ticks(30)
	check(_lines(C).is_empty() and C.client.shown_text() == "",
		"a late joiner after the surge fired gets nothing: not the surge line, and no stale roll line (#507) (%s)" % [_lines(C)])
	_end()


# --- standing line on first entry ---------------------------------------------

func scenario_standing_breach() -> void:
	print("-- standing line: breach")
	if not await _start(BREACH_SEED):
		_end()
		return
	check(S.events.kind == Kind.BREACH and S.events.breached_zone != null, "precondition: the raid is a sealed breach")
	var C := _join("C", "t_c")
	await H.wait(func() -> bool: return not _client_lines_empty(C), "C's standing line")
	check(C.client_breach >= 0, "precondition: C derived a breached zone")
	var zone_name: String = C.client_zones[C.client_breach].zone_name
	check(_lines(C) == [int(Line.BREACH)], "C got exactly the breach line (%s)" % [_lines(C)])
	check(C.client.shown_text() == "HULL BREACH: %s is sealed. Find another way out." % zone_name,
		"C shows the breach line with its own breached zone's name (%s)" % zone_name)
	check(zone_name == S.events.breached_zone.zone_name, "and it is the server's sealed zone")
	_end()


func scenario_standing_rolled() -> void:
	print("-- standing line: rolled event")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	check(S.events.kind == Kind.SUPPLY and not S.events.triggered, "precondition: a supply raid, not yet dropped")
	var C := _join("C", "t_c")
	await H.wait(func() -> bool: return not _client_lines_empty(C), "C's standing line")
	check(_lines(C) == [int(Line.ROLL_SUPPLY)] and C.client.shown_text() == "EVENT: Supply drop",
		"C shows EVENT: Supply drop (%s)" % [_lines(C)])
	_end()


func scenario_standing_after_fired() -> void:
	print("-- standing line: supply crate in the raid, surge over (#507)")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	S.events.force(Kind.SUPPLY)
	await H.wait(func() -> bool: return S.events.triggered and is_instance_valid(S.events.supply_crate),
		"the supply drop to fire")
	await H.ticks(10)
	var C := _join("C", "t_c")
	await H.wait(func() -> bool: return not _client_lines_empty(C), "C's standing line")
	await H.ticks(30)
	check(_lines(C) == [int(Line.SUPPLY)],
		"a first entry after the drop, crate in the raid, gets exactly Line.SUPPLY (%s)" % [_lines(C)])
	check(C.client.shown_text() == RaidEvents.line_text(Line.SUPPLY), "C shows the supply line")
	_end()
	if not await _start(NO_EVENT_SEED):
		_end()
		return
	S.events.force(Kind.SURGE)
	await H.wait(func() -> bool: return S.events.triggered, "the surge to fire")
	await H.ticks(10)
	var D := _join("D", "t_d")
	await H.wait(func() -> bool: return D.client != null and D.client.snapshots_seen > 0, "D to be in the raid")
	await H.ticks(40)
	check(_lines(D).is_empty() and D.client.shown_text() == "", "a first entry after the surge fired gets no ANNOUNCE")
	_end()


func scenario_standing_none() -> void:
	print("-- standing line: eventless raid")
	if not await _start(NO_EVENT_SEED):
		_end()
		return
	check(S.events.kind == Kind.NONE, "precondition: the raid rolled no event")
	var C := _join("C", "t_c")
	await H.wait(func() -> bool: return C.client != null and C.client.snapshots_seen > 0, "C to be in the raid")
	await H.ticks(40)
	check(_lines(C).is_empty() and C.client.shown_text() == "", "C was sent nothing and shows nothing")
	_end()


# --- blackout, liveness, malformed ----------------------------------------------------------------

## B (a held avatar) is sent nothing; A still is. force(SURGE) sends the roll line and the surge line.
func scenario_liveness() -> void:
	print("-- a disconnected avatar is sent no line")
	if not await _start(NO_EVENT_SEED, 600.0, true):
		_end()
		return
	var pb: NetServer.Peer = S.server.peers[H.b_id]
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pb.disconnected, "B's disconnect on the server")
	S.events.force(Kind.SURGE)
	await H.wait(func() -> bool: return _lines(A).size() >= 2, "A's roll and surge lines")
	await H.ticks(10)
	var want := [int(Line.ROLL_SURGE), int(Line.SURGE)]
	check(_lines(A) == want, "A, still live, got both lines (%s)" % [_lines(A)])
	check(_sent_ids(H.a_id) == want, "A's outbox holds both ANNOUNCEs (%s)" % [_sent_ids(H.a_id)])
	check(_sent_ids(H.b_id).is_empty(), "B's peer was sent no ANNOUNCE (%s)" % [_sent_ids(H.b_id)])
	_end()


## The ANNOUNCE line ids the server sent the peer `id` (needs capture).
func _sent_ids(id: int) -> Array:
	var out := []
	for rec: Array in (S.server.peers[id] as NetServer.Peer).outbox:
		if rec[1] == &"event" and int(rec[2][0]) == NetEvent.ANNOUNCE:
			out.append(int(rec[2][2]))
	return out


func scenario_blackout() -> void:
	print("-- a blackout announces its roll and then its trigger line")
	if not await _start(NO_EVENT_SEED):
		_end()
		return
	S.events.force(Kind.BLACKOUT)
	await H.wait(func() -> bool: return _lines(A).size() >= 1 and _lines(B).size() >= 1, "both clients' roll line")
	await H.ticks(30)
	check(S.events.kind == Kind.BLACKOUT and S.events.triggered, "the server's blackout has triggered")
	var want := [int(Line.ROLL_BLACKOUT), int(Line.BLACKOUT)]
	check(_lines(A) == want and _lines(B) == want,
		"each client got exactly the roll line then the trigger line (%s, %s)" % [_lines(A), _lines(B)])
	_end()


## A raid with a standing line, so the line on screen would change if the bad event were applied.
func scenario_malformed() -> void:
	print("-- an unknown id is refused")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	await H.wait(func() -> bool: return A.client != null and not _client_lines_empty(A), "A's standing line")
	check(_lines(A) == [int(Line.ROLL_SUPPLY)] and A.client.shown_text() == "EVENT: Supply drop",
		"precondition: A shows EVENT: Supply drop")
	check(A.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"precondition: A is connected")
	var client := A.client
	var received := client.events_received
	S._send(H.a_id, &"event", [NetEvent.ANNOUNCE, S.server.tick, 99])
	await H.wait(func() -> bool:
		return A.multiplayer.multiplayer_peer == null \
			or A.multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED,
		"A to drop the malformed event's link")
	check(not _lines(A).has(99) and _lines(A) == [int(Line.ROLL_SUPPLY)],
		"the event with id 99 was not kept (%s)" % [_lines(A)])
	check(client.events_received == received, "and it was not counted as received (%d)" % client.events_received)
	check(client.shown_text() == "EVENT: Supply drop", "the line on screen is unchanged: the bad one was refused")
	check(not client.store_event([NetEvent.ANNOUNCE, 1, 99]) and not _lines(A).has(99),
		"store_event itself refuses it, which is what makes NetRaid disconnect with NET: malformed event")
	_end()


# --- reattach -----------------------------------------------------------------

func scenario_reattach() -> void:
	print("-- a reattach (#363) gets no announcement")
	if not await _start(BREACH_SEED):
		_end()
		return
	check(S.events.kind == Kind.BREACH, "precondition: a breach raid, which has a standing line")
	await H.wait(func() -> bool: return not _client_lines_empty(A), "A's first-entry line")
	check(_lines(A) == [int(Line.BREACH)], "precondition: A got the standing line on first entry")
	var pa: NetServer.Peer = S.server.peers[H.a_id]
	A.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pa.disconnected, "A's disconnect on the server")
	var A2 := _join("A2", "t_a")
	await H.wait(func() -> bool: return A2.client != null and not pa.disconnected and A2.profile != null,
		"A2 to be reattached")
	check(A2.my_id == H.a_id, "precondition: A2 took over the same avatar")
	await H.wait(func() -> bool: return A2.client.snapshots_seen > 0, "A2's snapshots")
	await H.ticks(30)
	check(_lines(A2).is_empty() and A2.client.shown_text() == "", "the reattach was sent no ANNOUNCE")
	_end()
