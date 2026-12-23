extends SceneTree
## Reconnect to a held avatar (#363, design.md "Disconnect (the Q23 record; reconnect, #363)").
## Run: godot --headless --path . -s tests/test_net_reconnect.gd
## In-process on tests/net_harness.gd: a server branch and client branches over real ENet on 127.0.0.1. Scenarios:
##   units: the window boundary (U1), `_reattachable` (U2), the N12 roll across a reattach (U3)
##   R1: A drops and logs in again inside the window: same avatar, hp, bag, loan, position; raid_info, snapshots, OWN and
##     the profile arrive; its input moves the avatar (the seq reset); B saw no GONE
##   R2: a different login gets its own avatar; the held one is untouched
##   R3: a second drop opens a new window; the old transport id maps to nothing
##   R4: a second login while the link is live is refused in_use
##   R5: after the window the login is refused played and the avatar stays held
##   R6: after death the login is refused played
##   R7: ENet reissuing a held avatar's id to a first join is refused in_use and touches nothing
##   R8: a held avatar logging in after the clock ran out, or the raid ended, is refused raid_over (not played) (#485)

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 120.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	if await H.start(SEED, true):
		S = H.S
		A = H.A
		B = H.B
		await _run(scenario_reattach)
		await _run(scenario_other_login)
		await _run(scenario_second_window)
		await _run(scenario_double_login)
		await _run(scenario_after_window)
		await _run(scenario_after_death)
		await _run(scenario_id_reuse)
		await _run(scenario_raid_over)
	H.cleanup()
	print("net reconnect tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## Runs one scenario, then puts back the shared server state it may have changed (rules clock, raid_over, physics
## processing), whether or not its waits and checks passed, so a failure cannot leave the server frozen for the next (#500).
func _run(scenario: Callable) -> void:
	var left := S.rules.time_left
	var over := S.raid_over
	var ticking := S.is_physics_processing()
	await scenario.call()
	S.rules.time_left = left
	S.raid_over = over
	S.set_physics_process(ticking)


func _peer(id: int) -> NetServer.Peer:
	return S.server.peers.get(id)


func _window_ticks() -> int:
	return int(NetRaid.RECONNECT_WINDOW_SEC * Engine.physics_ticks_per_second)


func _uids(inv: Inventory) -> Array:
	var out: Array = []
	for s in inv.items():
		out.append(s.uid)
	out.sort()
	return out


func _armor_uids(av: Player) -> Array:
	var out: Array = []
	if av.armor != null:
		for s in av.armor.pieces():
			out.append(s.uid)
	out.sort()
	return out


func _login(branch_name: String, login: String) -> NetRaid:
	var r := H.branch(branch_name)
	r.config["dev_login"] = login
	r.start_client("127.0.0.1", H.port)
	return r


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	var raid := NetRaid.new()
	raid.server = NetServer.new(raid)
	var w := _window_ticks()
	var p := NetServer.Peer.new()
	p.run = RaidRun.new()
	p.disconnected = true
	p.disconnected_tick = 1000
	raid.server.tick = 1000 + w
	check(raid._reattachable(p), "U1: reattachable on the last tick of the window (T + W)")
	raid.server.tick = 1000 + w + 1
	check(not raid._reattachable(p), "U1: not reattachable one tick later")
	raid.server.tick = 1000
	check(raid._reattachable(p), "U2: a fresh held peer is reattachable")
	p.kia = true
	check(not raid._reattachable(p), "U2: not when KIA")
	p.kia = false
	p.extracted = true
	check(not raid._reattachable(p), "U2: not when extracted")
	p.extracted = false
	p.in_raid = false
	check(not raid._reattachable(p), "U2: not when no longer in the raid")
	p.in_raid = true
	p.disconnected = false
	check(not raid._reattachable(p), "U2: not when not held")
	p.disconnected = true
	check(raid._reattachable(p), "U2: reattachable again once restored")
	# U3: N12 across a reattach
	var srv := raid.server
	srv.raid_seed = 77
	srv.add_peer(5, null, false)
	var pe: NetServer.Peer = srv.peers[5]
	pe.highest_received = 9
	pe.current_seq = 4
	var before := srv._spread_offset(10.0, 5)
	srv.reattach(5, 41)
	pe.current_seq = 4
	var after := srv._spread_offset(10.0, 5)
	check(pe.roll_base == 9 and not is_equal_approx(before, after), "U3: roll_base grows by the old highest seq; the roll at the same seq differs")
	check(is_equal_approx(after, lerpf(-10.0, 10.0, NetServer.spread_roll(77, srv._salt, 5, 9 + 4))), "U3: the roll is spread_roll(roll_base + seq)")
	pe.highest_received = 3
	srv.reattach(5, 42)
	check(pe.roll_base == 12 and pe.net_id == 42 and srv.entity_of(41) == 0 and srv.entity_of(42) == 5 and pe.held.seq == 0,
		"U3: roll_base accumulates; the link table follows; the held input restarts at seq 0")
	# A stale net_id must not wipe another avatar's live link when a reattach erases the old one.
	srv.add_peer(7, null, false)
	srv.add_peer(8, null, false)
	(srv.peers[8] as NetServer.Peer).net_id = 7 # as if ENet had reissued 7 to avatar 8's old link
	srv.reattach(8, 99)
	check(srv.entity_of(7) == 7 and srv.entity_of(99) == 8, "U4: reattach keeps another avatar's live link under a reissued transport id")
	# U5 (#485): the old session's throttle and history state does not carry into the reattached one.
	srv.add_peer(9, null, false)
	var pt: NetServer.Peer = srv.peers[9]
	pt.intent_window = 33
	pt.intent_count = 17
	pt.raid_window = 33
	pt.raid_count = NetServer.MAX_RAID_INTENTS_PER_SECOND
	pt.history = {10: Vector2.ONE, 11: Vector2.ONE}
	pt.over_ticks = 5
	pt.repeated_ticks = 4
	srv.reattach(9, 50)
	check(pt.intent_window == -1 and pt.intent_count == 0 and pt.raid_window == -1 and pt.raid_count == 0,
		"U5: the intent and raid-intent throttle windows restart on a reattach")
	check(pt.history.is_empty() and pt.over_ticks == 0 and pt.repeated_ticks == 0,
		"U5: the position history and the over/repeated tick counters restart on a reattach")
	raid.free()


# --- scenarios --------------------------------------------------------------------------------------------------------

func scenario_reattach() -> void:
	print("-- R1 reattach inside the window")
	var pa := _peer(H.a_id)
	var av := pa.avatar
	var spot := av.global_position + Vector2(48, 0)
	av.global_position = spot
	av.velocity = Vector2.ZERO
	await H.ticks(12)
	av.take_damage(23.0, Vector2.LEFT, av.global_position, null)
	var hp := av.hp
	var stack := ItemStack.new(ItemRegistry.get_def(&"ammo"), 7)
	av.inventory.auto_place(stack)
	var bag := _uids(av.inventory)
	var armor := _armor_uids(av)
	var pouch := _uids(pa.pouch)
	var loaned := pa.loaned.duplicate(true)
	var loaner := pa.loaner.duplicate(true)
	var profile := pa.profile
	var children := S.avatars_node.get_child_count()
	var peers0 := S.server.peers.size()
	var a_id := H.a_id
	var old_net := pa.net_id
	var pos := av.global_position
	await H.wait(func() -> bool: return B.client.puppets.has(a_id), "B to draw A")
	var b_gone0 := _gone_count(a_id)
	A.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pa.disconnected, "A's disconnect on the server")
	check(S.server.entity_of(old_net) == 0, "R1: the dropped link maps to nothing at once")
	var A2 := _login("A2", "t_a")
	await H.wait(func() -> bool: return A2.client != null and not pa.disconnected and A2.profile != null, "A2 to be reattached")
	check(A2.login_error == "" and A2.my_id == a_id, "R1: A2 is told its entity id (the same as before)")
	check(S.server.peers.size() == peers0 and S.avatars_node.get_child_count() == children and _peer(a_id) == pa and pa.avatar == av,
		"R1: no new peer or avatar was made")
	check(is_equal_approx(av.hp, hp) and _uids(av.inventory) == bag and _armor_uids(av) == armor
		and _uids(pa.pouch) == pouch and pa.loaned == loaned and pa.loaner == loaner,
		"R1: hp, bag, armor, pouch and the loan records are unchanged")
	check(av.global_position.distance_to(pos) < 0.5, "R1: the avatar is where it was")
	check(pa.profile == profile and pa.in_raid and not pa.run.is_over() and not pa.run.progress_frozen
		and pa.remote and not pa.disconnected and pa.net_id != old_net and S.server.entity_of(pa.net_id) == a_id,
		"R1: the same open profile and run; remote and unfrozen; the link table points at the new transport id")
	await H.wait(func() -> bool: return A2.client.snapshots_seen > 0 and A2.client.own_tick >= 0, "A2's snapshots and own state")
	check(A2.client.bag != null and _uids(A2.client.bag) == bag, "R1: the first OWN A2 gets mirrors the bag (the dirty reset)")
	check(A2.profile != null and A2.profile.credits == profile.credits, "R1: A2 got the profile push")
	var x0 := av.global_position.x
	A2.client.input_override.move_x = 1.0
	await H.ticks(30)
	check(av.global_position.x > x0 + 1.0, "R1: A2's input moves the server avatar (the seq reset took)")
	A2.client.input_override.move_x = 0.0
	check(_gone_count(a_id) == b_gone0 and B.client.puppets.has(a_id), "R1: B never got a GONE for A across the drop and reattach")
	_a2 = A2


var _a2: NetRaid


func _gone_count(entity: int) -> int:
	var n := 0
	var pb := _peer(H.b_id)
	for e: Array in pb.outbox:
		if e[1] == &"event" and e[2] is Array and (e[2] as Array).size() == 3 and int(e[2][0]) == NetEvent.GONE and int(e[2][2]) == entity:
			n += 1
	return n


func scenario_other_login() -> void:
	print("-- R2 identity comes from the login only")
	var a_id := H.a_id
	var pa := _peer(a_id)
	_a2.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pa.disconnected, "A's second drop")
	await H.ticks(40)
	var at := pa.avatar.global_position
	var peers0 := S.server.peers.size()
	var X := _login("X", "t_x")
	await H.wait(func() -> bool: return X.client != null and X.my_id != 0, "X to join")
	check(X.my_id != a_id and S.server.peers.size() == peers0 + 1 and pa.disconnected and pa.avatar.global_position.distance_to(at) < 0.5,
		"R2: another login gets a new avatar; A's held avatar is untouched")
	check(NetRaid.decode_hello(NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, "tok")).size() == 4, "R2: the hello has the same 4 fields (none names an avatar)")
	X.multiplayer.multiplayer_peer.close()
	await H.ticks(10)


func scenario_second_window() -> void:
	print("-- R3 a second drop opens a new window")
	var a_id := H.a_id
	var pa := _peer(a_id)
	check(pa.disconnected and pa.net_id == 0, "R3: a held avatar has no transport id (#485)")
	var A3 := _login("A3", "t_a")
	await H.wait(func() -> bool: return A3.client != null and not pa.disconnected and A3.profile != null, "A3 to be reattached")
	check(A3.my_id == a_id and pa.net_id != 0 and S.server.entity_of(pa.net_id) == a_id,
		"R3: A3 reattached to the same avatar; its transport id maps to it")
	_a2 = A3


func scenario_double_login() -> void:
	print("-- R4 double login")
	var a_id := H.a_id
	var pa := _peer(a_id)
	var net := pa.net_id
	var A4 := _login("A4", "t_a")
	await H.wait(func() -> bool: return A4.login_error != "", "A4 to be refused")
	check(A4.login_error == "in_use" and A4.client == null and not pa.disconnected and pa.net_id == net and S.server.entity_of(net) == a_id,
		"R4: a second login while the link is live is refused in_use; A3 keeps its link")
	H.free_branch(A4)


func scenario_after_window() -> void:
	print("-- R5 after the window")
	var b_id := H.b_id
	var pb := _peer(b_id)
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pb.disconnected, "B's disconnect")
	pb.disconnected_tick -= _window_ticks() + 1
	var B2 := _login("B2", "t_b")
	await H.wait(func() -> bool: return B2.login_error != "", "B2 to be refused")
	check(B2.login_error == "played" and B2.client == null and B2.profile == null, "R5: after the window the login is refused played, with no raid_info and no profile")
	check(pb.disconnected and pb.avatar.is_inside_tree() and pb.avatar.is_in_group(&"damageable") and not pb.run.is_over(),
		"R5: the avatar stays held, in the world and damageable, its run open")
	H.free_branch(B2)


func scenario_after_death() -> void:
	print("-- R6 after death")
	var C := _login("C", "t_c")
	await H.wait(func() -> bool: return C.client != null and C.profile != null, "C to join")
	var c_id := C.my_id
	var pc := _peer(c_id)
	C.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pc.disconnected, "C's disconnect")
	pc.avatar.take_damage(1.0e6, Vector2.LEFT, pc.avatar.global_position, null)
	await H.wait(func() -> bool: return not S.server.peers.has(c_id), "C's KIA result to settle and its peer to go")
	var C2 := _login("C2", "t_c")
	await H.wait(func() -> bool: return C2.login_error != "", "C2 to be refused")
	check(C2.login_error == "played" and C2.client == null, "R6: a login after the avatar died and settled is refused played")
	H.free_branch(C2)


func scenario_id_reuse() -> void:
	print("-- R7 ENet reissues a held avatar's id")
	var a_id := H.a_id
	var pa := _peer(a_id)
	_a2.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return pa.disconnected, "A's third drop")
	var avatar := pa.avatar
	var peers0 := S.server.peers.size()
	var refused0 := S.refused
	var pid := "t_r7"
	S._unaccepted[a_id] = 0.0 # as _on_peer_connected would for a new transport peer that happened to get this id
	S._on_peer_packet(a_id, NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, S.config.get("token", ""), NetAuth.KIND_DEV, pid.to_utf8_buffer()))
	# #485: no live transport link sits behind a_id (the drop already happened), so the refusal is neither counted nor logged.
	check(S.refused == refused0 and S.server.peers.size() == peers0 and _peer(a_id) == pa and pa.avatar == avatar and pa.disconnected,
		"R7: a first join under a held avatar's id is refused with nothing to tell; not counted; the held Peer and its avatar are untouched")
	# The reattach path has the same guard: a login for the held A arriving on a transport id that is another avatar's id.
	var b_id := H.b_id
	var pb := _peer(b_id)
	S._unaccepted[b_id] = 0.0
	refused0 = S.refused
	S._on_peer_packet(b_id, NetRaid.encode_hello(NetRaid.PROTOCOL_VERSION, S.config.get("token", ""), NetAuth.KIND_DEV, "t_a".to_utf8_buffer()))
	check(S.refused == refused0 and pa.disconnected and pa.net_id != b_id and _peer(b_id) == pb and S.server.entity_of(b_id) != a_id,
		"R7: a held avatar's login on another avatar's (dropped) transport id is refused (in_use), not counted, and neither avatar is touched")


func scenario_raid_over() -> void:
	print("-- R8 a held avatar logging in after the clock ran out or the raid ended (#485)")
	var a_id := H.a_id
	var pa := _peer(a_id)
	check(pa.disconnected and pa.net_id == 0 and S._reattachable(pa), "R8: A is held, inside its window, with no transport id")
	S.set_physics_process(false) # no server tick between the clock or flag and the login (a tick would settle the held run)
	var refused0 := S.refused
	var left := S.rules.time_left
	S.rules.time_left = 0.0
	var A5 := _login("A5", "t_a")
	await H.wait(func() -> bool: return A5.login_error != "", "A5 to be refused")
	S.rules.time_left = left
	check(S.refused == refused0 + 1 and A5.login_error == "raid_over" and A5.client == null and A5.profile == null,
		"R8: the clock has run out: the held avatar's login is refused raid_over, not played")
	check(pa.disconnected and pa.net_id == 0 and _peer(a_id) == pa, "R8: the held avatar is untouched by the refusal")
	H.free_branch(A5)
	S.raid_over = true
	var A6 := _login("A6", "t_a")
	await H.wait(func() -> bool: return A6.login_error != "", "A6 to be refused")
	S.raid_over = false
	check(A6.login_error == "raid_over" and A6.client == null and A6.profile == null,
		"R8: the raid is over: the held avatar's login is refused raid_over, not played")
	check(pa.disconnected and pa.net_id == 0 and _peer(a_id) == pa, "R8: the held avatar is still untouched")
	H.free_branch(A6)
	S.set_physics_process(true)
