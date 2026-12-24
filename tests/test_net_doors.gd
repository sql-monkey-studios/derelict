extends SceneTree
## Networked doors (#267 D2, #36 S5: S5.5, and S5.6's door clause; design.md "Networking", "Server doors").
## Run: godot --headless --path . -s tests/test_net_doors.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, the server's
## N7a outbox on, no mobs. The test moves server avatars directly (the server is the authority on positions; each client
## is corrected by reconciliation) and picks one of the server's own spawned doors with open floor on both sides.
##   units: the door entry (NetDoors: [uid, state, position], malformed ones refused), the 9-field snapshot, the door
##     namespace's GONE, protocol 9 or later, a client door node driven by the server's state, a server door's state,
##     and the leak checker's door clause
##   spawn: the server and each client build the level's doors and vault door exactly where offline places them
##   S5.5: A, in reach, opens then closes the door through the real intent channel; B, walking into the doorway on the
##     server, is blocked; the server's point_in_sight across the closed door is false for both at once, and each
##     client's fog hides the far side (it showed it while the door was open)
##   S5.6 (doors): with B out of sight, A closes the door: B's outbox and received record hold no entry, GONE or state of
##     it, and B's own door node keeps the last state it saw (open)
##   S5.5 (reconcile): B comes to the door it last saw open with its snapshots held back (the S3.3 hook: the closed state
##     reaches it only after it got there, as when a door comes into sight within a round trip): B's client predicts open
##     and walks through, the server blocks it, and the normal N4 reconciliation corrects B to the server's position
##   forged: DOOR intents out of reach, naming an unknown id, and closing the vault door are rejected, counted by reason,
##     and change no door (the vault door's refusal and the door sounds are tests/test_net_loot_ui.gd's, D3)

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 180.0
## A spot counts as far from the door when its x is this far off: past the N13 sight rect's half width (320 + 112).
const FAR_X := 520.0
## Px of open floor each side of the door must have (A stands at -A_OFF, B at +B_OFF).
const SIDE := 64.0
const A_OFF := 20.0
const B_OFF := 40.0
## An id no door has.
const NO_DOOR := 987654321

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
## The server door the scenarios use, and B's far spot (out of its sight).
var door: Door
var far_spot := Vector2.ZERO


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_units()
	if await _start():
		check_spawn()
		if await _pick_door():
			await scenario_close()
			await scenario_hidden_and_reconcile()
			await scenario_forged()
	H.cleanup()
	print("net door tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	var e := [12, NetDoors.CLOSED, Vector2(100, 200)]
	check(NetDoors.valid_entry(e) and NetDoors.valid_entry([12, NetDoors.BROKEN, Vector2(1, 2)]),
		"a door entry is [uid, state, position]")
	var bad := [[0, NetDoors.OPEN, Vector2.ZERO], [12, 5, Vector2.ZERO], [12, -1, Vector2.ZERO], [12, 1.0, Vector2.ZERO],
		[12, NetDoors.OPEN], [12, NetDoors.OPEN, Vector2(INF, 0)], [12, NetDoors.OPEN, [1, 2]], "12"]
	var refused := true
	for b: Variant in bad:
		refused = refused and not NetDoors.valid_entry(b)
	check(refused, "malformed door entries are refused (%d shapes)" % bad.size())
	var move := [Vector2.ZERO, Vector2.ZERO, true, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, false, 0.0]
	var snap := [10, 1, move, [], [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, false], [], [], [], [e]]
	check(NetClient.valid_snapshot(snap) and NetClient.valid_snapshot(snap.slice(0, 8))
		and not NetClient.valid_snapshot(snap.slice(0, 8) + [[[12, 9, Vector2.ZERO]]]),
		"the protocol-9 snapshot carries door entries (index 8), each checked; the 8-field form is still read")
	check(NetEvent.valid(NetEvent.gone(3, 12, NetEvent.NS_DOOR)), "a GONE in the door namespace is valid")
	check(NetRaid.PROTOCOL_VERSION >= 9, "protocol 9 or later (networked doors: a new snapshot field; %d)" % NetRaid.PROTOCOL_VERSION)

	# A client's door node follows the server's state: the collision only changes with it, never by its own slide.
	var d := Door.new()
	root.add_child(d)
	NetDoors.apply(d, NetDoors.OPEN)
	var open_ok := d.collision_layer == 0 and d.is_open and d.target_open and d.net_driven and d.sight_corners().is_empty()
	NetDoors.apply(d, NetDoors.CLOSING)
	var closing_ok := d.collision_layer == 0 and not d.target_open
	NetDoors.apply(d, NetDoors.CLOSED)
	var closed_ok := d.collision_layer == Layers.WORLD and not d.is_open and d.sight_corners().size() == 4
	NetDoors.apply(d, NetDoors.OPENING)
	var opening_ok := d.collision_layer == Layers.WORLD and d.target_open
	NetDoors.apply(d, NetDoors.BROKEN)
	var broken_ok := d.collision_layer == 0 and d.broken and NetDoors.state_of(d) == NetDoors.BROKEN
	check(open_ok and closing_ok and closed_ok and opening_ok and broken_ok,
		"a client door's collision follows the server's state (open %s, closing %s, closed %s, opening %s, broken %s)"
		% [open_ok, closing_ok, closed_ok, opening_ok, broken_ok])
	d.free()
	var srv := Door.new()
	var states := [NetDoors.state_of(srv)]
	srv.target_open = true
	states.append(NetDoors.state_of(srv))
	srv.is_open = true
	states.append(NetDoors.state_of(srv))
	srv.target_open = false
	states.append(NetDoors.state_of(srv))
	check(states == [NetDoors.CLOSED, NetDoors.OPENING, NetDoors.OPEN, NetDoors.CLOSING],
		"a server door's state reads closed, opening, open, closing (%s)" % [states])
	srv.free()

	var x := 12
	var none := func(_t: int) -> Dictionary: return {}
	var cases := [
		["a door entry for X", [[10, &"snapshot", snap]], true],
		["a GONE for X", [[10, &"event", NetEvent.gone(10, x, NetEvent.NS_DOOR)]], true],
		["another door's entry", [[10, &"snapshot", snap.slice(0, 8) + [[[13, NetDoors.OPEN, Vector2(900, 200)]]]]], false],
		["a container GONE with X's number", [[10, &"event", NetEvent.gone(10, x, NetEvent.NS_CONTAINER)]], false],
		["X's position in another payload (a door's place is the shared level's)",
			[[10, &"event", NetEvent.bullet_enter(10, 5, Vector2(100, 200), Vector2(300, 0))]], false],
	]
	for c: Array in cases:
		var found := NetHarness.leaks(c[1], x, none, 0, 20, NetEvent.NS_DOOR)
		check(found.is_empty() != bool(c[2]), "leak checker (door namespace): %s -> %s %s" % [c[0], "leak" if c[2] else "clean", found])


# --- spawn -------------------------------------------------------------------------------------------------------------

func _start() -> bool:
	H.open_doors = false # the doors as the level spawns them: closed
	var started: bool = await H.start(SEED, true)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	return true


func check_spawn() -> void:
	print("-- the level's doors on the server and each client")
	var want := S.level.door_spawns.size() + (1 if S.level.has_vault() else 0)
	check(S.doors.size() == want and want > 0, "the server spawned the level's doors and vault door (%d of %d)" % [S.doors.size(), want])
	var placed := true
	for d: Door in S.doors:
		placed = placed and d.is_inside_tree() and S.level.is_ancestor_of(d) and not d.is_open and not d.net_driven
	check(placed, "every server door is in the server's level, closed, and simulated (not net-driven)")
	for c: NetRaid in [A, B]:
		var same := c.doors.size() == S.doors.size()
		for i in mini(c.doors.size(), S.doors.size()):
			same = same and c.doors[i].global_position == S.doors[i].global_position \
				and (c.doors[i] is VaultDoor) == (S.doors[i] is VaultDoor) and c.doors[i].net_driven \
				and c.doors[i].get_world_2d() == c.level.get_world_2d()
		check(same, "client %s built the same doors at the same places, in its own world, driven by the server" % c.name)


## A server door (not the vault's) with SIDE px of open floor on each side, and a far spot (a crate's) out of its sight.
func _pick_door() -> bool:
	await physics_frame
	var space := S.level.get_world_2d().direct_space_state
	for d: Door in S.doors:
		if not (d is VaultDoor) and _side_free(space, d, -1.0) and _side_free(space, d, 1.0):
			door = d
			break
	check(door != null, "fixture: a door with open floor on both sides")
	if door == null:
		return false
	for c in S.level.get_children():
		if c is LootContainer and absf((c as LootContainer).global_position.x - door.global_position.x) > FAR_X:
			far_spot = (c as LootContainer).global_position
			break
	check(far_spot != Vector2.ZERO, "fixture: a far spot (a crate) more than %d px off the door" % int(FAR_X))
	return far_spot != Vector2.ZERO


## True when SIDE px beside `d` on side `dir` are clear of solid tiles and other doors at body height, with floor under.
func _side_free(space: PhysicsDirectSpaceState2D, d: Door, dir: float) -> bool:
	var q := PhysicsShapeQueryParameters2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(SIDE, 40.0)
	q.shape = box
	var x0 := d.global_position.x + dir * (Door.SIZE.x / 2.0 + 1.0 + SIDE / 2.0)
	q.transform = Transform2D(0.0, Vector2(x0, d.global_position.y - 22.0))
	q.collision_mask = Layers.WORLD
	q.exclude = [d.get_rid()]
	if not space.intersect_shape(q, 1).is_empty():
		return false
	var fq := PhysicsPointQueryParameters2D.new()
	fq.collision_mask = Layers.WORLD | Layers.PLATFORM
	for x: float in [x0 - SIDE / 2.0 + 2.0, x0, x0 + SIDE / 2.0 - 2.0]:
		fq.position = Vector2(x, d.global_position.y + 4.0)
		if space.intersect_point(fq, 1).is_empty():
			return false
	return true


# --- S5.5 --------------------------------------------------------------------------------------------------------------

func scenario_close() -> void:
	print("-- S5.5 A closes a door: it blocks B on the server and both clients' sight")
	var u := door.uid
	var at := door.global_position
	await _place(a_id, at + Vector2(-A_OFF, 0))
	await _place(b_id, at + Vector2(B_OFF, 0))
	await H.wait(func() -> bool: return A.client.doors.has(u) and B.client.doors.has(u), "the door's entity to reach A and B")
	var e: Array = A.client.doors.get(u, [])
	check(not e.is_empty() and int(e[1]) == NetDoors.CLOSED and e[2] == at,
		"in sight, A gets the door's entry: its server id, closed, at its feet (%s)" % [e])
	# A opens it through the real intent channel, naming the door by the id its entry carries.
	A.send_raid_intent({"action": RaidIntents.DOOR, "door": int(e[0]) if not e.is_empty() else u, "open": true})
	await H.wait(func() -> bool: return door.is_open, "the server door to open")
	await H.wait(func() -> bool: return _seen_state(A, u) == NetDoors.OPEN and _seen_state(B, u) == NetDoors.OPEN,
		"both clients to see it open")
	check(_local(A).collision_layer == 0 and _local(B).collision_layer == 0, "open: neither client's door node collides")
	A.build_fog()
	B.build_fog()
	var p_right := door.centre_global() + Vector2(B_OFF, 0) # B's side, seen from A
	var p_left := door.centre_global() + Vector2(-B_OFF, 0) # A's side, seen from B
	await H.ticks(4)
	check(S.server.point_in_sight(a_id, p_right) and S.server.point_in_sight(b_id, p_left)
		and A.fog.is_point_visible(p_right) and B.fog.is_point_visible(p_left),
		"control: through the open door each sees the far side (server sight and client fog)")
	var applied0 := _peer(a_id).raid_applied
	A.send_raid_intent({"action": RaidIntents.DOOR, "door": u, "open": false})
	await H.wait(func() -> bool: return not door.is_open and not door.target_open and door.collision_layer == Layers.WORLD,
		"the server door to close")
	check(_peer(a_id).raid_applied == applied0 + 1, "A's close intent was applied on the server")
	check(not S.server.point_in_sight(a_id, p_right) and not S.server.point_in_sight(b_id, p_left),
		"S5.5: the server's point_in_sight across the closed door is false for A and for B at once")
	await H.wait(func() -> bool: return _seen_state(A, u) == NetDoors.CLOSED and _seen_state(B, u) == NetDoors.CLOSED,
		"both clients to see it closed")
	await H.ticks(4)
	check(_local(A).collision_layer == Layers.WORLD and _local(B).collision_layer == Layers.WORLD,
		"closed: both clients' door nodes collide (their prediction meets it)")
	check(not A.fog.is_point_visible(p_right) and not B.fog.is_point_visible(p_left),
		"S5.5: each client's fog hides the far side of the closed door")
	# B walks left into the doorway.
	var stop := at.x + Door.SIZE.x / 2.0 + _half_width(H.avatar(b_id))
	var min_x := INF
	B.client.input_override.move_x = -1.0
	for i in 40:
		await physics_frame
		min_x = minf(min_x, H.avatar(b_id).global_position.x)
	B.client.input_override.move_x = 0.0
	await H.ticks(12)
	check(min_x >= stop - 0.5, "S5.5: on the server B walking into the doorway is blocked (x %.2f, the door face %.2f)" % [min_x, stop])
	check(B.client.local.global_position.distance_to(H.avatar(b_id).global_position) < 0.5,
		"B saw it closed, so its prediction stopped at the door too (client %s, server %s)"
		% [B.client.local.global_position, H.avatar(b_id).global_position])


# --- S5.6 and the S5.5 reconciliation --------------------------------------------------------------------------------

func scenario_hidden_and_reconcile() -> void:
	print("-- S5.6 a door changing out of B's sight; S5.5 B corrected by reconciliation")
	var u := door.uid
	var at := door.global_position
	A.send_raid_intent({"action": RaidIntents.DOOR, "door": u, "open": true})
	await H.wait(func() -> bool: return door.is_open and _seen_state(B, u) == NetDoors.OPEN, "B to see the door open")
	await _place(b_id, far_spot)
	await H.wait(func() -> bool: return not B.client.doors.has(u), "the door's GONE to reach B")
	var gone := _peer(b_id).outbox.any(func(r: Array) -> bool:
		return r[1] == &"event" and int(r[2][0]) == NetEvent.GONE and NetEvent.gone_ns(r[2]) == NetEvent.NS_DOOR \
			and int(r[2][2]) == u)
	check(gone, "B got one GONE in the door namespace as the door left its sight")
	await H.ticks(2)
	var t0 := S.server.tick
	check(not S.server.door_relevant(b_id, door), "truth: B cannot see the door")
	A.send_raid_intent({"action": RaidIntents.DOOR, "door": u, "open": false})
	var hidden := true
	var closed := func() -> bool:
		hidden = hidden and not S.server.door_relevant(b_id, door)
		return not door.is_open and not door.target_open
	await H.wait(closed, "the server door to close")
	for i in 10:
		await physics_frame
		hidden = hidden and not S.server.door_relevant(b_id, door)
	var t1 := S.server.tick
	check(hidden, "truth: B saw the door at no tick of the interval")
	var a_saw := _peer(a_id).outbox.any(func(r: Array) -> bool:
		return r[1] == &"snapshot" and int(r[0]) >= t0 and (r[2] as Array).size() > 8 \
			and (r[2][8] as Array).any(func(de: Array) -> bool: return int(de[0]) == u and int(de[1]) == NetDoors.CLOSED))
	check(a_saw, "sanity: A, in sight, was sent the door's closed state in the interval")
	var none := func(_t: int) -> Dictionary: return {}
	var out_leaks := NetHarness.leaks(_peer(b_id).outbox, u, none, t0, t1, NetEvent.NS_DOOR)
	var rec_leaks := NetHarness.leaks(NetHarness.received_record(B.client), u, none, t0, t1, NetEvent.NS_DOOR)
	check(out_leaks.is_empty(), "S5.6: no state of the door in B's outbox while out of sight (%s)" % [out_leaks])
	check(rec_leaks.is_empty(), "S5.6: no state of the door in B's received record while out of sight (%s)" % [rec_leaks])
	check(_local(B).collision_layer == 0 and _local(B).is_open,
		"B's own door node keeps the last state it saw: open (stale; the server's is closed)")

	# B comes back to the door with its snapshots held back: it is moved there on the server and on its client alike (as
	# if it had walked there), at rest, then walks left into the door it last saw open.
	B.client.hold_snapshots = true
	await H.ticks(2) # any snapshot stored before the hold is reconciled
	var spot := at + Vector2(B_OFF, 0)
	var av := H.avatar(b_id)
	av.global_position = spot
	av.velocity = Vector2.ZERO
	B.client.local.set_move_state(av.get_move_state())
	await H.ticks(15)
	var c0 := B.client.corrections
	var stop := at.x + Door.SIZE.x / 2.0 + _half_width(av)
	var through := at.x - Door.SIZE.x / 2.0 - _half_width(B.client.local)
	var server_min := INF
	var client_min := INF
	B.client.input_override.move_x = -1.0
	for i in 45:
		await physics_frame
		server_min = minf(server_min, av.global_position.x)
		client_min = minf(client_min, B.client.local.global_position.x)
	B.client.input_override.move_x = 0.0
	await H.ticks(6)
	check(client_min < through, "S5.5: B's client predicts the door open and walks through it (x %.2f past %.2f)" % [client_min, through])
	check(server_min >= stop - 0.5, "S5.5: the server blocks B at the closed door (x %.2f, the face %.2f)" % [server_min, stop])
	check(B.client.corrections == c0 and _local(B).collision_layer == 0, "nothing corrected B while its snapshots were held")
	B.client.hold_snapshots = false
	var held: Array = B.client.held.duplicate()
	B.client.held.clear()
	for s: Variant in held:
		B._on_snapshot(s)
	await H.ticks(12)
	check(B.client.corrections > c0, "S5.5: the server's movement result corrected B (N4 reconciliation: %d corrections)"
		% (B.client.corrections - c0))
	check(_seen_state(B, u) == NetDoors.CLOSED and _local(B).collision_layer == Layers.WORLD,
		"in sight again, B's door node takes the server's closed state")
	var last: Array = B.client.reconcile_log[-1] if not B.client.reconcile_log.is_empty() else []
	check(B.client.local.global_position.distance_to(av.global_position) < 0.5 and not last.is_empty() and bool(last[2]),
		"S5.5: B's final position matches the server's (client %s, server %s), and its prediction matches again"
		% [B.client.local.global_position, av.global_position])


# --- forged DOOR intents ---------------------------------------------------------------------------------------------

func scenario_forged() -> void:
	print("-- forged DOOR intents")
	await _place(a_id, door.global_position + Vector2(-A_OFF, 0))
	await _forge({"action": RaidIntents.DOOR, "door": NO_DOOR, "open": true}, RaidIntents.UNKNOWN, "an unknown door id")
	await _place(a_id, far_spot)
	await _forge({"action": RaidIntents.DOOR, "door": door.uid, "open": true}, RaidIntents.REACH, "a door out of reach")
	var vault: VaultDoor = null
	for d: Door in S.doors:
		if d is VaultDoor:
			vault = d
	check(vault != null, "fixture: the level has a vault door")
	if vault == null:
		return
	var space := S.level.get_world_2d().direct_space_state
	var side := -1.0 if _side_free(space, vault, -1.0) else 1.0
	await _place(a_id, vault.global_position + Vector2(side * 14.0, 0))
	check(vault.in_reach(H.avatar(a_id).global_position, S.level.get_world_2d()) and vault.is_locked(),
		"fixture: A stands in reach of the locked vault door")
	await _forge({"action": RaidIntents.DOOR, "door": vault.uid, "open": false}, RaidIntents.STATE,
		"closing the vault door (open only)")
	check(vault.is_locked() and not vault.target_open, "the vault door stays locked")
	check(A.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"A stays connected (the server rejects, it does not trust or crash)")


## Send `intent` to the server's packet handler for A: rejected for `why`, counted, and no door changed.
func _forge(intent: Dictionary, why: StringName, what: String) -> void:
	var pa := _peer(a_id)
	var n0 := int(pa.raid_rejected.get(why, 0))
	var applied0 := pa.raid_applied
	var before := _door_states()
	S._on_peer_packet(a_id, NetIntent.encode_raid(intent))
	await physics_frame
	await H.ticks(2)
	check(int(pa.raid_rejected.get(why, 0)) == n0 + 1 and pa.raid_applied == applied0 and _door_states() == before,
		"forged: %s is rejected (%s), counted, and changes no door" % [what, why])


# --- helpers -----------------------------------------------------------------------------------------------------------

func _peer(id: int) -> NetServer.Peer:
	return S.server.peers[id]


## Put `id`'s server avatar at `at` (feet), at rest, and let the clients follow.
func _place(id: int, at: Vector2) -> void:
	var av := H.avatar(id)
	av.global_position = at
	av.velocity = Vector2.ZERO
	await H.ticks(12)


## The state client `c` last received for door `u` while in sight (-1 when it is not in sight).
func _seen_state(c: NetRaid, u: int) -> int:
	var e: Array = c.client.doors.get(u, [])
	return int(e[1]) if not e.is_empty() else -1


## Client `c`'s own node for the scenario door (same place as the server's).
func _local(c: NetRaid) -> Door:
	return c.local_door_at(door.global_position)


func _half_width(p: Player) -> float:
	var cs := p.get_node("CollisionShape2D") as CollisionShape2D
	return ((cs.shape as RectangleShape2D).size.x) / 2.0


## Every server door's state (NetDoors) and vault lock, so a forged intent that moved one shows.
func _door_states() -> Array:
	var out := []
	for d: Door in S.doors:
		out.append([d.uid, NetDoors.state_of(d), (d as VaultDoor).is_locked() if d is VaultDoor else false])
	return out
