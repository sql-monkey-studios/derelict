extends SceneTree
## The blackout raid event on the wire (#457, design.md "Networking" N11 BLACKOUT, protocol 18).
## Run: godot --headless --path . -s tests/test_net_blackout.gd
## Units: the BLACKOUT shape and validity, the client's state and signal, the protocol number, the two new announcement
## lines and the standing line during a blackout.
## In process on tests/net_harness.gd (a server and real ENet clients), one server, in order:
##   N1 baseline: nothing is dark and no client has a RaidEvents (a client never decides the blackout)
##   N2 start: one BLACKOUT true to every live peer; A's lights go out and its drone drops
##   N3 a repeated force sends no second event
##   N4 a client's POWER intent away from the switch does not end it
##   N5 a late joiner starts dark; N6 a reattach starts dark
##   N7 the power switch ends it: one false to the live peers, none to the held one, no stale true on its reattach
##   N8 a natural end, and a second blackout
##   N9 a stale-protocol client is refused; N10 a malformed BLACKOUT disconnects its client

const NetHarness := preload("res://tests/net_harness.gd")
const Line := RaidEvents.Line
const Kind := RaidEvents.Kind
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 180.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var _checks := 0
var _failures := 0


func _initialize() -> void:
	await process_frame
	var dog := create_timer(WATCHDOG_SEC, true, false, true) # units run before H exists, so not H.arm_watchdog
	dog.timeout.connect(func() -> void:
		print("FAIL: watchdog (%d s)" % WATCHDOG_SEC)
		if H != null:
			H.cleanup()
		quit(1))
	test_units()
	H = NetHarness.new(self)
	if await H.start(SEED, true):
		S = H.S
		A = H.A
		B = H.B
		await scenarios()
	H.cleanup()
	_checks += H.checks
	_failures += H.failures
	print("net blackout tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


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


func _peer(id: int) -> NetServer.Peer:
	return S.server.peers.get(id)


func _login(branch_name: String, login: String) -> NetRaid:
	var r := H.branch(branch_name)
	r.config["dev_login"] = login
	r.start_client("127.0.0.1", H.port)
	return r


## The BLACKOUT events with value `on` in peer `id`'s outbox at or after server tick `mark`.
func _bo_out(id: int, on: bool, mark := 0) -> int:
	var n := 0
	for rec: Array in _peer(id).outbox:
		var ev: Array = rec[2] if rec[1] == &"event" else []
		if int(rec[0]) >= mark and not ev.is_empty() and int(ev[0]) == NetEvent.BLACKOUT and bool(ev[2]) == on:
			n += 1
	return n


## The ANNOUNCE line ids in peer `id`'s outbox at or after server tick `mark`.
func _lines_out(id: int, mark := 0) -> Array:
	var out := []
	for rec: Array in _peer(id).outbox:
		var ev: Array = rec[2] if rec[1] == &"event" else []
		if int(rec[0]) >= mark and not ev.is_empty() and int(ev[0]) == NetEvent.ANNOUNCE:
			out.append(int(ev[2]))
	return out


## The BLACKOUT events a client has received.
func _bo_in(r: NetRaid) -> int:
	var n := 0
	for ev: Array in r.client.events:
		if int(ev[0]) == NetEvent.BLACKOUT:
			n += 1
	return n


func _lines_in(r: NetRaid) -> Array:
	var out := []
	for ev: Array in r.client.events:
		if int(ev[0]) == NetEvent.ANNOUNCE:
			out.append(int(ev[2]))
	return out


func _lights(r: NetRaid) -> Array:
	return r.tint.get_meta("lights")


func _all_lights(r: NetRaid, visible: bool) -> bool:
	var ls := _lights(r)
	if ls.is_empty():
		return false
	for l: Node2D in ls:
		if is_instance_valid(l) and l.visible != visible:
			return false
	return true


func _present(r: NetRaid) -> void:
	r.build_hud()
	r.build_fog()
	r.build_presentation()


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	check(NetEvent.BLACKOUT == 16, "U1: BLACKOUT is event kind 16")
	check(NetEvent.blackout(9, true) == [16, 9, true], "U1: blackout encodes [16, tick, on]")
	check(NetEvent.valid(NetEvent.blackout(1, true)) and NetEvent.valid(NetEvent.blackout(1, false)),
		"U1: valid accepts on and off")
	for bad: Array in [[16, 1, 1], [16, 0, 0], [16, 1, "true"], [16, 1, null], [16, 0, Vector2.ZERO], [16, 1.0, true],
			[16, 1], [16, 1, true, 0]]:
		check(not NetEvent.valid(bad), "U1: malformed %s is refused" % [bad])
	var c := NetClient.new(null, null)
	check(not c.store_event([16, 0, 1]) and not c.blackout and c.events_received == 0,
		"U2: a malformed event changes nothing")
	var fired := []
	c.blackout_changed.connect(func(on: bool) -> void: fired.append(on))
	check(c.store_event(NetEvent.blackout(1, true)) and c.blackout and fired == [true],
		"U2: on sets the state and signals once")
	c.store_event(NetEvent.blackout(2, true))
	check(fired == [true], "U2: a repeated on does not signal again")
	c.store_event(NetEvent.blackout(3, false))
	check(not c.blackout and fired == [true, false], "U2: off clears it and signals once")
	check(NetRaid.PROTOCOL_VERSION >= 18,
		"U3: protocol 18 or later (the BLACKOUT event; %d)" % NetRaid.PROTOCOL_VERSION)
	check(RaidEvents.line_text(Line.BLACKOUT) == "BLACKOUT: the emergency lights are down. Find the power switch.",
		"U4: the blackout trigger line keeps its offline text")
	check(RaidEvents.line_text(Line.POWER_RESTORED) == "POWER RESTORED", "U4: POWER RESTORED keeps its offline text")
	check(NetEvent.valid(NetEvent.announce(1, Line.BLACKOUT))
			and NetEvent.valid(NetEvent.announce(1, Line.POWER_RESTORED)),
		"U4: both new line ids are valid ANNOUNCEs")
	var ev := RaidEvents.new()
	ev.force(Kind.BLACKOUT)
	check(ev.standing_line() == Line.ROLL_BLACKOUT, "U5: before the trigger the standing line is the roll line")
	ev.tick(0.1)
	check(ev.blackout_left > 0.0 and ev.standing_line() == Line.BLACKOUT,
		"U5: during the blackout the standing line is the blackout trigger line")
	ev.restore_power()
	check(ev.standing_line() == 0, "U5: after the power comes back the event is over: no standing line (#507)")
	ev.free()


# --- scenarios --------------------------------------------------------------------------------------------------------

func scenarios() -> void:
	var a_id := H.a_id
	var b_id := H.b_id
	var sw := S.rules.power_switch
	_present(A)
	await H.ticks(2)

	print("-- N1 baseline")
	check(_lights(A).size() > 0 and _all_lights(A, true), "N1: A's emergency lights are all visible")
	check(not A.ambience.blackout and not A.client.blackout and not B.client.blackout, "N1: nothing is dark")
	check(A.events == null and B.events == null, "N1: a client has no RaidEvents")
	await H.ticks(60)
	check(not A.client.blackout and not B.client.blackout and _all_lights(A, true), "N1: nothing changed by itself")

	print("-- N2 start")
	await H.ticks(2)
	var mark2 := S.server.tick
	S.events.force(Kind.BLACKOUT)
	await H.wait(func() -> bool: return A.client.blackout and B.client.blackout, "both clients to go dark")
	await H.ticks(5)
	check(S.events.blackout_left > 0.0, "N2: the server's blackout is running")
	check(_bo_out(a_id, true, mark2) == 1 and _bo_out(b_id, true, mark2) == 1 and _bo_out(a_id, false, mark2) == 0,
		"N2: one BLACKOUT true in each peer's outbox")
	check(_bo_in(A) == 1 and _bo_in(B) == 1, "N2: each client received exactly one")
	check(_all_lights(A, false) and A.ambience.blackout, "N2: A's lights are hidden and its drone dropped")
	check(_lines_out(a_id, mark2) == [int(Line.ROLL_BLACKOUT), int(Line.BLACKOUT)]
		and _lines_out(b_id, mark2) == [int(Line.ROLL_BLACKOUT), int(Line.BLACKOUT)],
		"N2: each live client was announced the roll line and the blackout line (%s)" % [_lines_out(a_id, mark2)])

	print("-- N3 no duplicate")
	S.events.force(Kind.BLACKOUT)
	await H.ticks(10)
	check(_bo_out(a_id, true, mark2) == 1 and _bo_out(b_id, true, mark2) == 1 and _bo_in(A) == 1,
		"N3: a repeated start sends no second event")

	print("-- N4 the client cannot end it")
	var avatar_a := H.avatar(a_id)
	check(not sw.overlaps_body(avatar_a), "N4: fixture: A's avatar is away from the switch")
	var rej0 := int(_peer(a_id).raid_rejected.get(RaidIntents.REACH, 0))
	A.send_raid_intent({"action": RaidIntents.POWER})
	await H.wait(func() -> bool: return int(_peer(a_id).raid_rejected.get(RaidIntents.REACH, 0)) > rej0,
		"the POWER intent's REACH rejection")
	await H.ticks(30)
	check(S.events.blackout_left > 0.0 and A.client.blackout and _all_lights(A, false),
		"N4: the blackout and A's dark lights are unchanged")

	print("-- N5 late joiner")
	var C := _login("C", "t_c")
	await H.wait(func() -> bool: return C.client != null and C.my_id != 0, "C's raid_info")
	var c_id := C.my_id
	await H.wait(func() -> bool: return C.client.blackout, "C to learn the blackout", 5.0)
	var info_i := -1
	var bo_i := -1
	var outbox_c: Array = _peer(c_id).outbox
	for i in outbox_c.size():
		if outbox_c[i][1] == &"raid_info":
			info_i = i
		var ev: Variant = outbox_c[i][2]
		if outbox_c[i][1] == &"event" and ev is Array and int(ev[0]) == NetEvent.BLACKOUT:
			bo_i = i
	check(_bo_out(c_id, true) == 1 and info_i >= 0 and bo_i > info_i, "N5: C was sent one true, after its raid_info")
	_present(C)
	check(_all_lights(C, false) and C.ambience.blackout, "N5: a presentation built mid-blackout starts dark")
	check(_lines_in(C) == [int(Line.BLACKOUT)], "N5: C's first entry was told the blackout line (%s)" % [_lines_in(C)])

	print("-- N6 reattach")
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return _peer(b_id).disconnected, "B's disconnect on the server")
	var B2 := _login("B2", "t_b")
	await H.wait(func() -> bool: return B2.client != null and not _peer(b_id).disconnected, "B2 to reattach")
	check(B2.my_id == b_id, "N6: B2 holds B's entity id")
	await H.wait(func() -> bool: return B2.client.blackout, "B2 to learn the blackout", 5.0)
	var outbox_b: Array = _peer(b_id).outbox
	var last_info := -1
	for i in outbox_b.size():
		if outbox_b[i][1] == &"raid_info":
			last_info = i
	var after := 0
	for i in range(maxi(last_info, 0), outbox_b.size()):
		var bev: Variant = outbox_b[i][2]
		if outbox_b[i][1] == &"event" and bev is Array and int(bev[0]) == NetEvent.BLACKOUT and bool(bev[2]):
			after += 1
	check(last_info >= 0 and after == 1, "N6: the reattach was sent one true, after its raid_info")
	check(_lines_in(B2).is_empty(), "N6: a reattach is sent no announcement")

	print("-- N6b held across the end")
	B2.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return _peer(b_id).disconnected, "B2's disconnect on the server")

	print("-- N7 the power switch ends it")
	var placed := false
	for s in [1.0, -1.0]:
		avatar_a.global_position = sw.global_position + Vector2(s * 14.0, 0)
		avatar_a.velocity = Vector2.ZERO
		await H.ticks(12)
		if sw.overlaps_body(avatar_a):
			placed = true
			break
	check(placed, "N7: fixture: A's avatar is at the switch")
	var mark7 := S.server.tick
	A.send_raid_intent({"action": RaidIntents.POWER})
	await H.wait(func() -> bool: return sw.is_on and not A.client.blackout and not C.client.blackout,
		"the switch to end the blackout")
	await H.ticks(5)
	check(S.events.blackout_left == 0.0, "N7: the server's blackout is over")
	check(_bo_out(a_id, false, mark7) == 1 and _bo_out(c_id, false, mark7) == 1, "N7: one false to each live peer")
	check(_bo_out(b_id, false, mark7) == 0, "N7: none to the held peer")
	check(_all_lights(A, true) and _all_lights(C, true) and not A.ambience.blackout and not C.ambience.blackout,
		"N7: A's and C's lights are back and their drone restored")
	check(_lines_out(a_id, mark7) == [int(Line.POWER_RESTORED)]
			and _lines_out(c_id, mark7) == [int(Line.POWER_RESTORED)],
		"N7: each live client got exactly one POWER RESTORED (%s)" % [_lines_out(a_id, mark7)])
	var B3 := _login("B3", "t_b")
	await H.wait(func() -> bool: return B3.client != null and not _peer(b_id).disconnected, "B3 to reattach")
	await H.ticks(10)
	check(not B3.client.blackout and _bo_in(B3) == 0 and _lines_in(B3).is_empty(),
		"N7: a peer held across the end gets no stale true and no announcement")

	print("-- N8 natural end")
	var mark8 := S.server.tick
	S.events.force(Kind.BLACKOUT)
	await H.wait(func() -> bool: return A.client.blackout and C.client.blackout and B3.client.blackout,
		"all three to go dark again")
	check(_bo_out(a_id, true, mark8) == 1 and _bo_out(c_id, true, mark8) == 1 and _bo_out(b_id, true, mark8) == 1,
		"N8: one true each for the second blackout")
	var mark8b := S.server.tick
	S.events.blackout_left = 0.5
	await H.wait(func() -> bool: return not A.client.blackout and not C.client.blackout and not B3.client.blackout,
		"all three to turn light")
	check(_bo_out(a_id, false, mark8b) == 1 and _bo_out(c_id, false, mark8b) == 1
			and _bo_out(b_id, false, mark8b) == 1,
		"N8: one false each at the natural end")
	check(_all_lights(A, true) and not A.ambience.blackout, "N8: A's lights are visible again")

	print("-- N9 stale protocol")
	var peers0 := S.server.peers.size()
	var D := H.branch("D")
	D.hello_version = NetRaid.PROTOCOL_VERSION - 1
	D.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return D.connected, "the stale client to connect", 5.0)
	await H.ticks(45)
	check(S.server.peers.size() == peers0 and D.client == null,
		"N9: a protocol %d hello is refused: no peer, no raid_info" % D.hello_version)

	print("-- N10 malformed on the wire")
	check(not C.client.blackout, "N10: precondition: C is light before the malformed event")
	var c_received := C.client.events_received
	S._send(c_id, &"event", [NetEvent.BLACKOUT, S.server.tick, 1])
	var dropped: bool = await H.wait(func() -> bool:
		return C.multiplayer.multiplayer_peer == null \
			or C.multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED,
		"C to drop the malformed event's link")
	check(dropped and not C.client.blackout and C.client.events_received == c_received,
		"N10: C refused the malformed BLACKOUT (not applied, not stored) and disconnected")
