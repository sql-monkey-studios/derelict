extends SceneTree
## Networked combat, server and client halves (D1, D2; #264, #36 S2; design.md "Networking" N3b, N6, N7a, N11, N12, N15,
## Q14, Q18).
## Run: godot --headless --path . -s tests/test_net_combat.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), with the server's N7a
## outbox on and every printed line captured:
##   units: N11 event shapes, the client's event log and combat own-state checks, the N12 roll, the N15 kit's bag
##   kit (N15): every server avatar spawns with the pistol kit (no default SMG), 250 credits and an empty pouch
##   S2.4: an aim forged to cancel the UNSALTED roll still gets the salted spread
##   S2.3: damage/HP/kill-shaped input, client calls of _net_event, an out-of-range slot change nothing
##   S2.1: A shoots B: B's server HP falls by the gun's damage per hit; both clients got every bullet's spawn event
##   D2: client A drew each bullet (predicted, then snapped to the server's origin + fast-forward), client B drew it from
##   the spawn event, cosmetic bullets change no HP, an unconfirmed predicted bullet is gone after 0.5 s, the HUD reads own state
##   S2.2: B dies at 0 HP: KIA, out of play, still connected, a body holding the kit minus the pouch
##   S2.3: a fire flood (fire pressed every tick) never beats fire_rate, ammo never goes below 0, reloads take their time
##   S2.4: the salt is in no outbox payload of any kind and in no captured output line
##   S2.7: the sentinel Profile.current is unchanged, and no script a server instantiates names it (code, not comments)
## S2.5 is tests/test_net.gd passing on the same harness.

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const DT := NetHarness.DT
## Up and to the left: away from B (who stands to A's right), so these shots hit nobody.
const AWAY := -PI * 0.75

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
var _out: OutputCapture
## Outbox payloads scanned for the salt, leaks found, and the payload kinds seen.
var _scanned := 0
var _leaks := 0
var _kinds := {}
## Payloads already scanned (the ring keeps them across scans): peer, tick, kind and a hash of the bytes.
var _seen := {}
## Bullet ids of the a_shoots_b hits (the forged-aim shots are not among them).
var _hit_ids: Array = []


## Every line the engine logs (print and errors), so the salt can be searched for in the output too.
class OutputCapture extends Logger:
	var lines := PackedStringArray()
	var _lock := Mutex.new()

	func _log_message(message: String, _error: bool) -> void:
		_lock.lock()
		lines.append(message)
		_lock.unlock()

	func text() -> String:
		_lock.lock()
		var t := "\n".join(lines)
		_lock.unlock()
		return t


func _initialize() -> void:
	_out = OutputCapture.new()
	OS.add_logger(_out)
	H = NetHarness.new(self)
	H.arm_watchdog()
	await process_frame
	test_event_units()
	test_client_checks_units()
	test_spread_roll_units()
	test_kit_units()
	if await _start():
		check_kit_on_spawn()
		_scan_outboxes() # the join payloads (raid_info, profile) leave the 10 s outbox before the end
		await move_b_apart()
		await scenario_forged_aim_still_spreads()
		_scan_outboxes() # after every scenario: the 600-tick outbox ring would age payloads out unscanned
		await scenario_forged_traffic()
		_scan_outboxes()
		await scenario_out_of_range_slot()
		_scan_outboxes()
		await scenario_a_shoots_b()
		_scan_outboxes()
		scenario_cosmetic_bullets()
		await scenario_unconfirmed_bullet()
		_scan_outboxes()
		scenario_hud()
		await scenario_b_dies()
		_scan_outboxes()
		await scenario_fire_flood()
		_scan_outboxes()
		check_salt_never_leaves()
	check_profile_untouched()
	H.cleanup()
	OS.remove_logger(_out)
	print("net combat tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


# --- units ----------------------------------------------------------------------

func test_event_units() -> void:
	var spawn := NetEvent.bullet_spawn(10, 3, 2, 77, Vector2(1, 2), Vector2(900, 0))
	check(spawn == [NetEvent.BULLET_SPAWN, 10, 3, 2, 77, Vector2(1, 2), Vector2(900, 0)] and NetEvent.valid(spawn),
		"a bullet spawn event is [kind, tick, bullet id, shooter, seq, origin, velocity] and valid")
	check(NetEvent.bullet_end(11, 3, true) == [NetEvent.BULLET_HIT, 11, 3]
		and NetEvent.bullet_end(11, 3, false) == [NetEvent.BULLET_DESPAWN, 11, 3], "a bullet's end is a hit or a despawn")
	var dmg := NetEvent.damage(12, 18.0, Vector2.LEFT)
	check(dmg.size() == 4 and NetEvent.valid(dmg), "a damage event carries the amount and direction only (no attacker)")
	check(NetEvent.valid(NetEvent.death(13)) and NetEvent.death(13).size() == 2, "a death event is [kind, tick]")
	var bad := [
		"x", [], [NetEvent.DEATH], [NetEvent.DEATH, 1.0], [99, 1], [NetEvent.DEATH, 1, 5],
		[NetEvent.BULLET_SPAWN, 1, 3, 2, 77, Vector2(1, 2)],
		[NetEvent.BULLET_SPAWN, 1, "3", 2, 77, Vector2(1, 2), Vector2.ZERO],
		[NetEvent.BULLET_SPAWN, 1, 3, 2, 77, Vector2(NAN, 2), Vector2.ZERO],
		[NetEvent.BULLET_HIT, 1], [NetEvent.BULLET_DESPAWN, 1, 2.0],
		[NetEvent.DAMAGE, 1, NAN, Vector2.ZERO], [NetEvent.DAMAGE, 1, -5.0, Vector2.ZERO],
		[NetEvent.DAMAGE, 1, 18.0, Vector2.ZERO, 7], [NetEvent.DAMAGE, 1, 18.0, "left"],
	]
	var all_bad := true
	for e: Variant in bad:
		if NetEvent.valid(e):
			all_bad = false
			print("  accepted a malformed event: %s" % [e])
	check(all_bad, "%d malformed events are all refused (shape, types, finite numbers, known kind)" % bad.size())


func test_client_checks_units() -> void:
	var c := NetClient.new(null, null)
	check(not c.store_event([NetEvent.DAMAGE, 1, "x", Vector2.ZERO]) and c.events.is_empty() and c.events_received == 0,
		"the client refuses a malformed event and keeps nothing (NetRaid disconnects on it)")
	check(c.store_event(NetEvent.death(5)) and c.events.size() == 1, "the client keeps a well-formed event")
	for i in NetClient.MAX_EVENTS + 50:
		c.store_event(NetEvent.bullet_end(i, i, false))
	check(c.events.size() == NetClient.MAX_EVENTS and c.events_received == NetClient.MAX_EVENTS + 51,
		"the received-event log is bounded at %d" % NetClient.MAX_EVENTS)
	var move := [Vector2.ZERO, Vector2.ZERO, true, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, true, 0.25]
	check(NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, false]]), "a snapshot with the combat own-state is valid")
	check(not NetClient.valid_snapshot([1, 0, move, []]) and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, 0, 0.0, 0, true, 1.0, 0.0, false]])
		and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0.0, true, 1.0, 0.0, false]])
		and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0, 1, 1.0, 0.0, false]]) and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, 1]]) and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0]]) and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0, true]])
		and not NetClient.valid_snapshot([1, 0, move, [], [100.0, 12, false, 0.0, 0, true, "x", 0.0, false]]),
		"a snapshot without the own-state, or with a mistyped field in it, is malformed")


func test_spread_roll_units() -> void:
	var salt := PackedByteArray()
	for i in 16:
		salt.append(i * 11 + 3)
	var r := NetServer.spread_roll(SEED, salt, 2, 100)
	check(r >= 0.0 and r < 1.0 and r == NetServer.spread_roll(SEED, salt, 2, 100), "the N12 roll is in [0, 1) and repeatable")
	var other_salt := salt.duplicate()
	other_salt[0] ^= 1
	check(r != NetServer.spread_roll(SEED, other_salt, 2, 100) and r != NetServer.spread_roll(SEED, PackedByteArray(), 2, 100),
		"the roll changes with the salt")
	check(r != NetServer.spread_roll(SEED, salt, 2, 101) and r != NetServer.spread_roll(SEED, salt, 3, 100)
		and r != NetServer.spread_roll(SEED + 1, salt, 2, 100), "the roll changes with seq, peer id and raid seed")
	var srv_a := NetServer.new(null)
	var srv_b := NetServer.new(null)
	check(srv_a._salt.size() == 16 and srv_a._salt != srv_b._salt, "each server draws its own 16-byte salt")


func test_kit_units() -> void:
	var inv := NetServer.kit_inventory()
	check(_contents(inv) == {&"pistol": 1, &"ammo": 36, &"bandage": 1} and inv.items().size() == 3,
		"the N15 bag: a pistol, 36 rounds (3 pistol magazines of 12) in one ammo stack, one bandage (%s)" % _contents(inv))


# --- live -----------------------------------------------------------------------

func _start() -> bool:
	var started: bool = await H.start(SEED, true)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	a_id = H.a_id
	b_id = H.b_id
	return await H.settle()


func check_kit_on_spawn() -> void:
	for id: int in [a_id, b_id]:
		var p: NetServer.Peer = S.server.peers[id]
		var av := p.avatar
		check(av.guns.size() == 1 and av.gun.id == &"pistol" and av.ammo == 12,
			"N15: peer %d's server avatar holds only the pistol, magazine full (no default SMG)" % id)
		check(_contents(av.inventory) == {&"pistol": 1, &"ammo": 36, &"bandage": 1}, "N15: peer %d carries the kit's bag" % id)
		check(p.pouch.items().is_empty() and not ("credits" in p),
			"N15: peer %d has an empty pouch, and no per-avatar credits (#268: the smuggler is paid from the server profile)" % id)
		check(av.shot_hit_mask == Projectile.HIT_MASK | Layers.PLAYER, "PvP: peer %d's bullets hit players too" % id)
		var me: NetClient = A.client if id == a_id else B.client
		check(av.weight > 0.0 and is_equal_approx(me.local.weight, av.weight),
			"peer %d's client predicts at the kit's weight from the snapshot (%.4f, server %.4f)" % [id, me.local.weight, av.weight])


## B walks right, off A's shoulder, so a shot from A only hits B when aimed at it.
func move_b_apart() -> void:
	B.client.input_override.move_x = 1.0
	await H.ticks(30)
	B.client.input_override.move_x = 0.0
	await H.ticks(30)
	var gap := H.avatar(b_id).global_position.x - H.avatar(a_id).global_position.x
	check(gap >= 30.0, "fixture: B stands %.1f px right of A" % gap)


## Fire one shot from A at `aim` and wait for the server's spawn event to reach A. Returns the event, or [] on timeout.
func _shoot(aim: float) -> Array:
	await physics_frame
	var before := S.server.bullets
	A.client.input_override.aim = aim
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	var found := []
	var got := func() -> bool:
		for e: Array in A.client.events:
			if e[0] == NetEvent.BULLET_SPAWN and e[3] == a_id and e[2] > before:
				found.append(e)
				return true
		return false
	await H.wait(got, "A's spawn event")
	return found[0] if not found.is_empty() else []


func _no_bullets() -> bool:
	for n in S.avatars_node.get_children():
		if n is Projectile:
			return false
	return true


func _count(c: NetClient, kind: int, bullet_id := -1) -> int:
	var n := 0
	for e: Array in c.events:
		if e[0] == kind and (bullet_id < 0 or e[2] == bullet_id):
			n += 1
	return n


## S2.4 (second half): A forges, for each shot, the aim that would cancel the spread if the roll were the UNSALTED hash
## of (seed, peer, seq). The server's direction still differs from the forged aim by the SALTED roll.
func scenario_forged_aim_still_spreads() -> void:
	print("-- forged_aim_still_spreads")
	var av := H.avatar(a_id)
	var spread := av.gun.spread_deg
	check(av.is_on_floor() and not av.crouching and spread == 1.0, "fixture: A stands on the floor, pistol spread 1 degree")
	var misses: Array[float] = []
	for k in 3:
		await H.ticks(15) # past the pistol's 1/6 s cooldown
		await physics_frame
		var seq := A.client.seq + 1
		var unsalted := deg_to_rad(lerpf(-spread, spread, NetServer.spread_roll(SEED, PackedByteArray(), a_id, seq)))
		var forged := wrapf(AWAY - unsalted, -PI, PI)
		A.client.input_override.aim = forged
		A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
		await physics_frame
		A.client.input_override.buttons = 0
		var ev := []
		var got := func() -> bool:
			for e: Array in A.client.events:
				if e[0] == NetEvent.BULLET_SPAWN and e[3] == a_id and e[4] >= seq:
					ev.append(e)
					return true
			return false
		if not await H.wait(got, "the forged-aim shot %d" % k):
			return
		var e: Array = ev[0]
		var dir := (e[6] as Vector2).angle()
		var delta := angle_difference(forged, dir)
		var salted := deg_to_rad(lerpf(-spread, spread, NetServer.spread_roll(SEED, S.server._salt, a_id, e[4])))
		check(e[4] == seq, "shot %d fired on the forged frame (seq %d, event seq %d)" % [k, seq, e[4]])
		check(absf(delta - salted) < 1e-4 and absf(delta) <= deg_to_rad(spread) + 1e-6,
			"shot %d: the server's direction is the forged aim plus the salted roll (%.6f rad, salted %.6f rad)" % [k, delta, salted])
		misses.append(absf(angle_difference(AWAY, dir)))
	check(misses.size() == 3 and misses.max() > 1e-4,
		"the unsalted cancel fails: the shots miss the intended line by up to %.6f rad" % (misses.max() if not misses.is_empty() else 0.0))


## S2.3: a damage/HP/kill-shaped message through the input RPC, and _net_event called by clients, change nothing.
func scenario_forged_traffic() -> void:
	print("-- forged_traffic")
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	await H.wait(_no_bullets, "the earlier shots' bullets to end") # their despawn events are real events
	await H.ticks(10)
	A.client.pause_sending = true
	await H.ticks(6) # A's in-flight packets land
	var hp_a := av_a.hp
	var hp_b := av_b.hp
	var rej0 := S.server.rejected
	A._net_input.rpc_id(1, {"damage": 999.0, "target": b_id})
	A._net_input.rpc_id(1, [[1, 0.0, 0.0, 0, 0.0, 0, 999.0]]) # a v3 frame with a "damage" field added
	A._net_input.rpc_id(1, ["kill", b_id])
	A._net_input.rpc_id(1, [{"hp": 0.0, "peer": b_id}])
	A._net_input.rpc_id(1, [[1, 0.0, 0.0, 0, 0.0, "hp=0"]]) # a string where the slot goes
	var b_events := B.client.events_received
	var a_events := A.client.events_received
	A._net_event.rpc_id(1, NetEvent.death(S.server.tick)) # a client calling the authority event RPC on the server
	A._net_event.rpc_id(b_id, NetEvent.damage(S.server.tick, 999.0, Vector2.LEFT)) # ... on another client (relay is off)
	B._net_event.rpc_id(1, NetEvent.damage(S.server.tick, 999.0, Vector2.LEFT))
	await H.ticks(30)
	_check_rpc_config()
	check(S.server.rejected - rej0 == 5, "five damage/HP/kill-shaped input packets rejected (%d)" % (S.server.rejected - rej0))
	check(av_a.hp == hp_a and av_b.hp == hp_b and not S.server.peers[a_id].kia and not S.server.peers[b_id].kia,
		"no HP changed and nobody died (A %.0f, B %.0f)" % [av_a.hp, av_b.hp])
	check(B.client.events_received == b_events and A.client.events_received == a_events,
		"the engine dropped every client-sent _net_event: no client logged one")
	check(A.client != null and B.client != null and S.server.peers.has(a_id) and S.server.peers.has(b_id)
		and A.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
		and B.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED,
		"both clients stay connected")
	A.client.pause_sending = false


## S2.3: the engine's RPC table of the NetRaid node: _net_input is the only any_peer method, the rest are authority.
func _check_rpc_config() -> void:
	var rpcs: Dictionary = {}
	var node_cfg: Variant = (A.get_script() as Script).get_rpc_config() # the @rpc annotations (the node config is for rpc_config() calls)
	if node_cfg is Dictionary:
		rpcs = node_cfg
	var ok := rpcs.size() == 5
	for name: StringName in [&"_net_event", &"_net_snapshot", &"_net_raid_info", &"_net_profile"]:
		ok = ok and rpcs.has(name) and rpcs[name].rpc_mode == MultiplayerAPI.RPC_MODE_AUTHORITY
	ok = ok and rpcs.has(&"_net_input") and rpcs[&"_net_input"].rpc_mode == MultiplayerAPI.RPC_MODE_ANY_PEER
	check(ok, "the RPC config of NetRaid: _net_input is the only any_peer method; _net_event, _net_snapshot, _net_raid_info and _net_profile are authority (%s)" % [rpcs.keys()])


## S2.3: a slot past the weapon slots is clamped (and with one gun selects nothing); a non-int slot was rejected above.
func scenario_out_of_range_slot() -> void:
	print("-- out_of_range_slot")
	var av := H.avatar(a_id)
	for bad_slot: int in [99, -7]:
		A.client.input_override.slot = bad_slot
		await H.ticks(20)
		check(av.slot == 0 and av.gun != null and av.gun.id == &"pistol" and not av.switching and av.guns.size() == 1,
			"slot %d: A still holds the pistol in slot 0" % bad_slot)
	A.client.input_override.slot = 0
	await H.ticks(5)


## The aim from A's shoulder to B's body centre, on the server.
func _aim_at_b() -> float:
	var av_a := H.avatar(a_id)
	var from := av_a.global_position + av_a.shoulder_local()
	return (H.avatar(b_id).damage_center() - from).angle()


## Shoot B once and wait for the hit to land on the server. Returns the bullet id, or -1.
func _hit_b() -> int:
	var av_b := H.avatar(b_id)
	var hp0 := av_b.hp
	await H.ticks(15)
	var ev := await _shoot(_aim_at_b())
	if ev.is_empty():
		return -1
	await H.wait(func() -> bool: return av_b.hp < hp0, "B's server HP to fall")
	var bullet_id: int = ev[2]
	var both_hit := func() -> bool:
		return _count(A.client, NetEvent.BULLET_HIT, bullet_id) > 0 and _count(B.client, NetEvent.BULLET_HIT, bullet_id) > 0
	await H.wait(both_hit, "both clients to get the hit event")
	return bullet_id


## S2.1 (server half): A shoots B three times.
func scenario_a_shoots_b() -> void:
	print("-- a_shoots_b")
	var av_b := H.avatar(b_id)
	var dmg := H.avatar(a_id).gun.damage
	check(dmg == 18.0 and av_b.hp == 100.0, "fixture: pistol damage 18, B at 100 HP")
	var b_damage0 := _count(B.client, NetEvent.DAMAGE)
	var a_damage0 := _count(A.client, NetEvent.DAMAGE)
	for k in 3:
		var bullet_id := await _hit_b()
		_hit_ids.append(bullet_id)
		check(bullet_id > 0 and av_b.hp == 100.0 - dmg * (k + 1),
			"hit %d: B's server HP is %.1f (100 - %d x %.0f)" % [k + 1, av_b.hp, k + 1, dmg])
		check(_count(A.client, NetEvent.BULLET_SPAWN, bullet_id) == 1 and _count(B.client, NetEvent.BULLET_SPAWN, bullet_id) == 1,
			"hit %d: bullet %d's spawn event reached both A's and B's received logs" % [k + 1, bullet_id])
	var b_damage: Array = []
	for e: Array in B.client.events:
		if e[0] == NetEvent.DAMAGE:
			b_damage.append(e)
	b_damage = b_damage.slice(b_damage0)
	var amounts_ok := b_damage.size() == 3
	for e: Array in b_damage:
		amounts_ok = amounts_ok and is_equal_approx(float(e[2]), dmg) and (e[3] as Vector2).x > 0.0
	check(amounts_ok, "B (the victim) got 3 damage events of %.0f from its left, with no attacker field" % dmg)
	check(_count(A.client, NetEvent.DAMAGE) == a_damage0, "A (the shooter) got no damage event")


## The cosmetic record of client `c` for server bullet `bullet_id`, or {}.
func _record(c: NetClient, bullet_id: int) -> Dictionary:
	for r: Dictionary in c.cosmetic_log:
		if int(r.id) == bullet_id:
			return r
	return {}


## D2 / S2.1 (cosmetic half) and S2.4 (snap): every bullet A fired at B was drawn by A (predicted, snapped to the server's
## origin plus the fast-forward, within 0.01 px and 0.001 rad) and by B from the spawn event.
func scenario_cosmetic_bullets() -> void:
	print("-- cosmetic_bullets")
	var matched := 0
	var a_ok := true
	var b_ok := true
	var ended_ok := true
	for e: Array in A.client.events:
		if e[0] != NetEvent.BULLET_SPAWN or e[3] != a_id:
			continue
		if not _hit_ids.has(e[2]):
			continue
		var ra := _record(A.client, e[2])
		var rb := _record(B.client, e[2])
		if ra.is_empty() or rb.is_empty():
			continue
		matched += 1
		var late_a: int = ra.late
		var late_b: int = rb.late
		var want_a: Vector2 = (e[5] as Vector2) + (e[6] as Vector2) * float(late_a) * DT
		var want_b: Vector2 = (e[5] as Vector2) + (e[6] as Vector2) * float(late_b) * DT
		# Independent bounds: localhost lateness is 0..6 ticks, and un-fast-forwarding the snap lands on the event's origin.
		var back_a: Vector2 = (ra.snap_origin as Vector2) - (e[6] as Vector2) * float(late_a) * DT
		var back_b: Vector2 = (rb.origin as Vector2) - (e[6] as Vector2) * float(late_b) * DT
		a_ok = a_ok and bool(ra.predicted) and bool(ra.snapped) and int(ra.seq) == int(e[4]) 			and late_a >= 0 and late_a <= 6 and back_a.distance_to(e[5]) <= 0.01 			and (ra.snap_origin as Vector2).distance_to(want_a) <= 0.01 			and absf(angle_difference((ra.snap_dir as Vector2).angle(), (e[6] as Vector2).angle())) <= 0.001
		b_ok = b_ok and not bool(rb.predicted) and int(rb.shooter) == a_id 			and late_b >= 0 and late_b <= 6 and back_b.distance_to(e[5]) <= 0.01 			and (rb.origin as Vector2).distance_to(want_b) <= 0.01 			and absf(angle_difference((rb.dir as Vector2).angle(), (e[6] as Vector2).angle())) <= 0.001
		if _count(A.client, NetEvent.BULLET_HIT, e[2]) + _count(A.client, NetEvent.BULLET_DESPAWN, e[2]) > 0:
			ended_ok = ended_ok and bool(ra.removed) and ra.removed_by == "end"
		if _count(B.client, NetEvent.BULLET_HIT, e[2]) + _count(B.client, NetEvent.BULLET_DESPAWN, e[2]) > 0:
			ended_ok = ended_ok and bool(rb.removed) and rb.removed_by == "end"
	check(matched >= 3, "S2.1: A and B both drew at least 3 of A's bullets (%d)" % matched)
	check(a_ok, "S2.4: A's cosmetic bullets were predicted with their seq, then snapped to the server's origin + fast-forward (0.01 px, 0.001 rad)")
	check(b_ok, "S2.1: B drew A's bullets from the spawn event at the event's origin + fast-forward and direction")
	check(ended_ok, "removal: a hit or despawn event removed the cosmetic bullet on both clients")
	var harmless := H.avatar(a_id).hp == 100.0 and H.avatar(b_id).hp == 100.0 - 3.0 * H.avatar(a_id).gun.damage
	for c: NetClient in [A.client, B.client]:
		for n in c.raid.avatars_node.get_children():
			harmless = harmless and not (n is Projectile)
			if n is CosmeticBullet:
				harmless = harmless and not n.has_method("take_damage") and n.get("hit_mask") == null
	check(harmless, "cosmetic bullets are harmless: B's server HP fell only by the 3 server hits, A's is untouched, no client draws a Projectile")


## D2: a predicted bullet the server never confirms (A's frames are not sent) is removed after 0.5 s.
func scenario_unconfirmed_bullet() -> void:
	print("-- unconfirmed_bullet")
	await H.ticks(20)
	var n0 := A.client.cosmetic_log.size()
	var bullets0 := S.server.bullets
	A.client.pause_sending = true
	A.client.input_override.aim = AWAY
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	await physics_frame
	A.client.input_override.buttons = 0
	check(A.client.cosmetic_log.size() > n0, "a predicted cosmetic bullet is drawn at once, before any server confirmation")
	var rec: Dictionary = A.client.cosmetic_log[-1]
	check(not bool(rec.snapped) and bool(rec.predicted), "the drawn bullet is predicted and unsnapped")
	await H.ticks(25)
	check(not bool(rec.removed), "it is still drawn at 0.4 s")
	await H.ticks(15)
	check(bool(rec.removed) and rec.removed_by == "unconfirmed", "it is gone after 0.5 s with no confirmation (%s)" % rec.removed_by)
	check(S.server.bullets == bullets0, "the server saw no shot")
	A.client.pause_sending = false
	await H.ticks(10)


## D2: the snapshot's own state drives the avatar's hp/ammo, and a client with a display binds the bars to it.
func scenario_hud() -> void:
	print("-- hud")
	var av_b := H.avatar(b_id)
	check(is_equal_approx(B.client.local.hp, av_b.hp) and B.client.local.hp < 100.0, "B's local avatar HP is the server's (%.1f)" % B.client.local.hp)
	var av_a := H.avatar(a_id)
	check(A.client.local.ammo == av_a.ammo or A.client.local.ammo == av_a.ammo - 1, "A's local ammo follows the server's (%d vs %d)" % [A.client.local.ammo, av_a.ammo])
	check(A.hud == null and B.hud == null and S.hud == null, "no HUD nodes on the server or in a headless client")
	A.build_hud()
	var bound := A.hud != null
	var kinds := 0
	if bound:
		for n in A.hud.get_children():
			if (n is HealthBar or n is WeaponBar) and n.player == A.client.local:
				kinds += 1
	check(bound and kinds == 2, "a client asked for a HUD gets a HealthBar and a WeaponBar bound to its local avatar")
	check(S.hud == null and B.hud == null, "the server and the other client still have no HUD")


## S2.2: A keeps shooting until B is at 0 HP.
func scenario_b_dies() -> void:
	print("-- b_dies")
	var p: NetServer.Peer = S.server.peers[b_id]
	var av_b := p.avatar
	# #516: frames A's puppet of B spends fading; its death (the player body with the GONE) ends it at once.
	var fade_key := Vector2i(NetEvent.NS_AVATAR, b_id)
	var fade := {"frames": 0} # a lambda captures locals by value: share a Dictionary
	var watch_fade := func() -> void: fade.frames = int(fade.frames) + (1 if A.client.fading.has(fade_key) else 0)
	physics_frame.connect(watch_fade)
	for k in 4:
		if p.kia:
			break
		await _hit_b()
	check(av_b.hp == 0.0 and p.kia, "B is at 0 HP and killed in action (HP %.1f)" % av_b.hp)
	if not p.kia:
		physics_frame.disconnect(watch_fade)
		return
	await H.wait(func() -> bool: return _count(B.client, NetEvent.DEATH) == 1, "B's death event")
	check(_count(B.client, NetEvent.DEATH) == 1 and _count(A.client, NetEvent.DEATH) == 0, "the death event went to B only")
	var spot := av_b.global_position
	var body := p.body
	check(body != null and is_instance_valid(body) and body.is_inside_tree() and S.is_ancestor_of(body)
		and body.kind == LootContainer.Kind.PLAYER_BODY and body.global_position.distance_to(spot) < 0.5,
		"a player body (LootContainer) lies on the server where B died")
	if body != null:
		check(_contents(body.inventory) == {&"pistol": 1, &"ammo": 36, &"bandage": 1} and body.inventory.items().size() == 3,
			"the body holds B's kit: pistol, 36 rounds, bandage (%s)" % _contents(body.inventory))
	check(p.pouch.items().is_empty() and _contents(av_b.inventory).is_empty(), "the pouch stayed out of the body (Q18)")
	check(not av_b.is_in_group(&"damageable") and av_b.collision_layer == 0, "B's avatar is no longer damageable or solid")
	# Out of play: B's input moves nothing, A's snapshots stop listing B, B stays connected and keeps getting its own.
	var b_tick := B.client.newest_tick
	B.client.input_override.move_x = 1.0
	await H.ticks(30)
	B.client.input_override.move_x = 0.0
	check(av_b.global_position.distance_to(spot) < 0.01, "B's avatar is not stepped any more (moved %.3f px)" % av_b.global_position.distance_to(spot))
	var listed := 0
	var after := 0
	for e: Array in (S.server.peers[a_id] as NetServer.Peer).outbox:
		if e[1] == &"snapshot" and int(e[0]) > p.kia_tick:
			after += 1
			for entry: Array in e[2][3]:
				if entry[0] == b_id:
					listed += 1
	check(after > 0 and listed == 0, "none of A's %d snapshots since the death lists B" % after)
	await H.wait(func() -> bool: return not A.client.puppets.has(b_id), "A's puppet of the dead B to go")
	await H.ticks(3)
	physics_frame.disconnect(watch_fade)
	check(int(fade.frames) <= 1 and not A.client.fading.has(fade_key),
		"#516: a death is no fade: A's puppet of the dead B went at once, its player body where it fell (faded %d frames, a fade is %d)"
			% [int(fade.frames), ceili(NetClient.GONE_FADE_SEC * Engine.physics_ticks_per_second)])
	check(S.server.peers.has(b_id) and B.client != null and B.client.newest_tick > b_tick
		and B.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
		and B.client.own_combat.size() == Player.COMBAT_STATE_FIELDS and float(B.client.own_combat[0]) == 0.0,
		"B stays connected and keeps getting snapshots, its own state at 0 HP")
	var avatars := 0
	for n in S.avatars_node.get_children():
		if n is Player:
			avatars += 1
	check(p.kia and av_b.hp == 0.0 and not p.in_raid and avatars == 2, "B does not respawn, and its KIA result was applied (#268)")


## S2.3: A presses fire every tick (fire held on every other tick, so every other tick is a new pull of the semi-auto
## pistol): shots never come faster than fire_rate, the magazine never goes below 0, each reload takes its full time.
func scenario_fire_flood() -> void:
	print("-- fire_flood")
	var av := H.avatar(a_id)
	var gun := av.gun
	await H.wait(func() -> bool: return not av.reloading and not av.switching, "A ready to fire")
	await H.ticks(15)
	var mag0 := av.ammo
	var reserve0 := av.reserve_ammo()
	var before := S.server.bullets
	A.client.input_override.aim = AWAY
	var min_ammo := 1 << 30
	var min_seen := 1 << 30
	var n := 300
	for i in n:
		await physics_frame
		A.client.input_override.buttons = NetInput.FIRE_PRESSED | (NetInput.FIRE_HELD if i % 2 == 0 else 0)
		min_ammo = mini(min_ammo, av.ammo)
		if A.client.own_combat.size() == Player.COMBAT_STATE_FIELDS:
			min_seen = mini(min_seen, int(A.client.own_combat[1]))
	A.client.input_override.buttons = 0
	await H.ticks(10)
	var shots: Array[int] = []
	for e: Array in (S.server.peers[a_id] as NetServer.Peer).outbox:
		if e[1] == &"event" and e[2][0] == NetEvent.BULLET_SPAWN and e[2][3] == a_id and e[2][2] > before:
			shots.append(int(e[2][1]))
	var min_gap := 1 << 30
	for i in range(1, shots.size()):
		min_gap = mini(min_gap, shots[i] - shots[i - 1])
	check(shots.size() > mag0 and shots.size() < n / 2, "fixture: %d presses fired %d shots, past the first magazine (%d)"
		% [n / 2, shots.size(), mag0])
	check(min_gap * DT >= 1.0 / gun.fire_rate - 1e-6 and shots.size() <= int(n * DT * gun.fire_rate) + 1,
		"shots never closer than 1/fire_rate (%.3f s): closest %d ticks, %d shots in %d ticks" % [1.0 / gun.fire_rate, min_gap, shots.size(), n])
	check(min_ammo >= 0 and min_seen >= 0 and min_seen < 1 << 30, "the magazine never went below 0 (server %d, own-state %d)" % [min_ammo, min_seen])
	check(shots.size() == (mag0 - av.ammo) + (reserve0 - av.reserve_ammo()),
		"every shot came out of the carried ammo (%d shots = magazine %d -> %d, plus %d reloaded from the reserve)"
		% [shots.size(), mag0, av.ammo, reserve0 - av.reserve_ammo()])
	var reload_ticks := gun.reload_time / DT - 1e-6
	var empties := [mag0 - 1]
	if shots.size() > mag0 + gun.magazine_size:
		empties.append(mag0 + gun.magazine_size - 1)
	for idx: int in empties:
		if idx >= 0 and idx + 1 < shots.size():
			var gap := shots[idx + 1] - shots[idx]
			check(gap >= reload_ticks, "the magazine emptied at shot %d: the next shot came %d ticks later (reload %.0f ticks)"
				% [idx + 1, gap, gun.reload_time / DT])


# --- leaks and the profile --------------------------------------------------------

## Text forms of the salt to search for: hex (both cases), base64 and the printed array.
func _salt_forms(salt: PackedByteArray) -> PackedStringArray:
	return PackedStringArray([salt.hex_encode(), salt.hex_encode().to_upper(), Marshalls.raw_to_base64(salt), str(salt),
		str(Array(salt))])


func _has_bytes(hay: PackedByteArray, needle: PackedByteArray) -> bool:
	var at := hay.find(needle[0])
	while at >= 0 and at + needle.size() <= hay.size():
		if hay.slice(at, at + needle.size()) == needle:
			return true
		at = hay.find(needle[0], at + 1)
	return false


## Every leaf of a payload, depth first.
func _leaves(v: Variant, out: Array) -> void:
	if v is Array:
		for x: Variant in v:
			_leaves(x, out)
	elif v is Dictionary:
		for k: Variant in v:
			_leaves(k, out)
			_leaves(v[k], out)
	else:
		out.append(v)


## Search every outbox payload (deep copies, every kind) for the salt: as raw bytes in its serialised form and in any
## byte-array leaf, and in text form in its printed form and in any string leaf.
func _scan_outboxes() -> void:
	var salt: PackedByteArray = S.server._salt
	var forms := _salt_forms(salt)
	for p: NetServer.Peer in S.server.peers.values():
		for e: Array in p.outbox:
			var key := "%d|%d|%s|%d" % [p.id, e[0], e[1], var_to_bytes(e[2]).hex_encode().hash()]
			if _seen.has(key):
				continue
			_seen[key] = true
			_scanned += 1
			_kinds[e[1]] = true
			var leak := _has_bytes(var_to_bytes(e[2]), salt)
			var text := var_to_str(e[2])
			var leaves := []
			_leaves(e[2], leaves)
			for leaf: Variant in leaves:
				if leaf is PackedByteArray and _has_bytes(leaf, salt):
					leak = true
				elif leaf is String or leaf is StringName:
					text += "\n" + str(leaf)
			for f in forms:
				leak = leak or text.contains(f)
			if leak:
				_leaks += 1
				print("  salt found in a %s payload at tick %d" % [e[1], e[0]])


func check_salt_never_leaves() -> void:
	var salt: PackedByteArray = S.server._salt
	check(_kinds.has(&"snapshot") and _kinds.has(&"event") and _kinds.has(&"raid_info") and _kinds.has(&"profile"),
		"the outbox recorded every payload kind (%s)" % [_kinds.keys()])
	check(_scanned > 300 and _leaks == 0, "S2.4: the salt is in none of %d outbox payloads (%d found)" % [_scanned, _leaks])
	var out := _out.text()
	var in_output := 0
	for f in _salt_forms(salt):
		if out.contains(f):
			in_output += 1
	check(_out.lines.size() > 50 and in_output == 0, "S2.4: the salt is in none of %d captured output lines" % _out.lines.size())


func check_profile_untouched() -> void:
	check(H.profile_untouched(), "S2.7: the sentinel Profile.current is the same, unchanged profile after the server ran")
	var named := []
	var files := 0
	var paths: Array[String] = []
	for dir in ["net", "inventory", "weapons"]:
		for f in DirAccess.get_files_at("res://scripts/" + dir):
			if f.ends_with(".gd"):
				paths.append("res://scripts/%s/%s" % [dir, f])
	for f in ["player", "projectile", "level", "loot/loot_container", "fx/combat_feedback"]:
		paths.append("res://scripts/%s.gd" % f)
	for path in paths:
		files += 1
		for line in FileAccess.get_file_as_string(path).split("
"):
			if line.get_slice("#", 0).contains("Profile.current"): # code, not comments
				named.append(path)
				break
	check(files >= 20 and named.is_empty(), "S2.7: none of the %d scripts a server instantiates names Profile.current %s" % [files, named])


## {item id: total count} of an inventory.
func _contents(inv: Inventory) -> Dictionary:
	var d := {}
	if inv == null:
		return d
	for s in inv.items():
		d[s.def.id] = int(d.get(s.def.id, 0)) + s.count
	return d
