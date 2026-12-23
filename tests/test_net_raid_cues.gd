extends SceneTree
## The surge screech and supply-drop beacon on the wire (#494, design.md "Networking" N11, protocol 19).
## Run: godot --headless --path . -s tests/test_net_raid_cues.gd
## Units: the BEACON shape and validity, the SCREECH cue's forms, the client's cue table, the protocol number, and
## RaidEvents.make_beacon (offline's light, now shared with the client).
## In process on tests/net_harness.gd (a server and real ENet clients), one server per scenario:
##   S1 screech: every live client hears one map-wide SCREECH at the surge trigger, before any crawler spawns; a late
##     joiner hears none
##   S2 live beacon: every live client gets one BEACON with the crate's position and the sound, builds the light
##   S3 late join and reattach: the beacon with no sound; a raid with no drop sends none
##   S4 persistence: the client's light outlives the server's crate being emptied, as offline's does
##   S5 a malformed BEACON and a SOUND with an unknown cue are refused
##   S6 a second BEACON (a debug forced second drop) moves the one light and plays no sound

const NetHarness := preload("res://tests/net_harness.gd")
const Kind := RaidEvents.Kind
const SEED := NetHarness.SEED
const SUPPLY_SEED := 10
const WATCHDOG_SEC := 240.0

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
	await scenario_screech()
	await scenario_beacon()
	await scenario_late()
	await scenario_second_beacon()
	await scenario_malformed()
	print("net raid cues tests: %d checks, %d failed" % [_checks, _failures])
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


## A fresh harness and server on `seed_value` (with mobs when `mobs`); false when it did not start.
func _start(seed_value: int, mobs := false) -> bool:
	H = NetHarness.new(self)
	H.raid_duration = 600.0
	var ok: bool = await H.start(seed_value, true, mobs)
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


## The server's record of peer `id`.
func _peer(id: int) -> NetServer.Peer:
	return S.server.peers.get(id)


## A client logged in as `login` (a new branch named `branch_name`).
func _login(branch_name: String, login: String) -> NetRaid:
	var r := H.branch(branch_name)
	r.config["dev_login"] = login
	r.start_client("127.0.0.1", H.port)
	return r


## The BEACON events client `r` has received, oldest first.
func _beacons_in(r: NetRaid) -> Array:
	var out := []
	for ev: Array in r.client.events:
		if int(ev[0]) == NetEvent.BEACON:
			out.append(ev)
	return out


## How many map-wide SCREECH sounds client `r` has heard (a logged cue with a null position).
func _screeches(r: NetRaid) -> int:
	var n := 0
	for rec: Array in r.client.sound_log:
		if int(rec[1]) == NetEvent.SCREECH and rec[2] == null:
			n += 1
	return n


## True when client `r`'s link to the server is gone.
func _dropped(r: NetRaid) -> bool:
	return r.multiplayer.multiplayer_peer == null \
		or r.multiplayer.multiplayer_peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED


## The mobs the server holds now.
func _mob_count() -> int:
	return S.mobs_node.get_child_count()


# --- units ------------------------------------------------------------------------------------------------------------

func test_units() -> void:
	print("-- units")
	var at := Vector2(120.5, -40.0)
	check(NetEvent.BEACON == 17, "U1: BEACON is event kind 17")
	check(NetEvent.beacon(9, at, true) == [17, 9, at, true], "U1: beacon encodes [17, tick, at, sound]")
	check(NetEvent.valid(NetEvent.beacon(1, at, true)) and NetEvent.valid(NetEvent.beacon(1, at, false)),
		"U1: valid accepts either sound bool")
	for bad: Array in [[17, 1, [1.0, 2.0], true], [17, 1, 5, true], [17, 1, "x", true],
			[17, 1, Vector2(INF, 0), true], [17, 1, Vector2(0, NAN), false], [17, 1, at, 1], [17, 1, at, "true"],
			[17, 1, at, null], [17, 1, at], [17, 1, at, true, 0], [17, 1]]:
		check(not NetEvent.valid(bad), "U1: malformed %s is refused" % [bad])
	check(NetEvent.SCREECH == 5 and NetEvent.CUES.has(NetEvent.SCREECH) and NetEvent.MAP_WIDE_CUES.has(NetEvent.SCREECH)
			and not NetEvent.POSITIONAL_CUES.has(NetEvent.SCREECH), "U2: SCREECH is a map-wide cue only")
	check(NetEvent.valid(NetEvent.map_wide_sound(1, NetEvent.SCREECH)), "U2: the map-wide SOUND with SCREECH is valid")
	check(not NetEvent.valid([NetEvent.SOUND, 1, NetEvent.SCREECH, Vector2.ZERO]),
		"U2: a positional SOUND with SCREECH is refused")
	check(not NetEvent.valid([NetEvent.SOUND, 1, 99]) and not NetEvent.valid([NetEvent.SOUND, 1, 99, Vector2.ZERO]),
		"U2: an unknown cue int is refused in both forms")
	check(NetClient.CUE_SOUNDS[NetEvent.SCREECH] == &"crawler_screech", "U3: SCREECH plays crawler_screech")
	var c := NetClient.new(null, null)
	check(c.beacon_at == Vector2.INF and not c.store_event([17, 1, 5, true]) and c.beacon_at == Vector2.INF,
		"U3: no beacon until a valid one arrives")
	check(NetRaid.PROTOCOL_VERSION >= 19,
		"U4: protocol 19 or later (the BEACON event and SCREECH cue; %d)" % NetRaid.PROTOCOL_VERSION)
	var root := Node2D.new()
	get_root().add_child(root)
	var light := RaidEvents.make_beacon(root, Vector2(100, 50))
	check(light.get_parent() == root and light.global_position == Vector2(100, 42)
			and light.color == RaidEvents.BEACON_COLOR and light.energy == 1.0 and light.texture != null,
		"U5: make_beacon builds offline's light: BEACON_COLOR, energy 1, 8 px above the crate")
	root.queue_free()


# --- scenarios --------------------------------------------------------------------------------------------------------

func scenario_screech() -> void:
	print("-- S1 the surge screech")
	if not await _start(SEED, true):
		_end()
		return
	check(S.mobs_node != null and _mob_count() > 0, "precondition: the server has mobs")
	check(_screeches(A) == 0, "precondition: A has heard no screech")
	var mobs0 := _mob_count()
	S.events.force(Kind.SURGE)
	await H.wait(func() -> bool: return S.events.triggered, "the surge to trigger on the server")
	check(S.events.triggered and S.events.kind == Kind.SURGE, "precondition: the surge triggered on the server")
	await H.wait(func() -> bool: return _screeches(A) > 0 and _screeches(B) > 0, "both clients to hear the screech")
	check(_mob_count() == mobs0, "S1: no surge crawler has spawned yet (%d mobs)" % _mob_count())
	await H.ticks(10)
	check(_screeches(A) == 1 and _screeches(B) == 1, "S1: each client heard exactly one map-wide SCREECH")
	await H.wait(func() -> bool: return _mob_count() > mobs0, "the crawlers to spawn", 15.0)
	check(_mob_count() > mobs0, "S1: the crawlers spawned after the warning (%d mobs)" % _mob_count())
	var c := _login("C", "t_c")
	await H.wait(func() -> bool: return c.client != null and c.my_id != 0, "C's raid_info")
	await H.ticks(20)
	check(_screeches(c) == 0, "S1: a client that joins after the screech hears none")
	_end()


func scenario_beacon() -> void:
	print("-- S2 the live beacon, S4 persistence")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	check(A.client_beacon == null and B.client_beacon == null, "precondition: no client has a beacon")
	S.events.force(Kind.SUPPLY)
	await H.wait(func() -> bool: return S.events.supply_crate != null, "the server's supply crate")
	var crate: LootContainer = S.events.supply_crate
	check(crate != null and S.events.triggered, "precondition: the drop triggered on the server")
	await H.wait(func() -> bool: return A.client.beacon_at != Vector2.INF and B.client.beacon_at != Vector2.INF,
		"both clients to get the beacon")
	await H.ticks(10)
	var at := crate.global_position
	for r: NetRaid in [A, B]:
		var evs := _beacons_in(r)
		check(evs.size() == 1 and evs[0][2] == at and evs[0][3] == true,
			"S2: one BEACON at the crate with the sound (%s)" % [evs])
		check(r.client.beacon_at == at, "S2: the client keeps the beacon's position")
		var l := r.client_beacon
		check(l != null and l.get_parent() == r.level and l.global_position == at + RaidEvents.BEACON_OFFSET
				and l.color == RaidEvents.BEACON_COLOR, "S2: the light is in the client's level above the crate")
		check(r.client.beacon_sound_log.size() == 1 and r.client.beacon_sound_log[0][1] == at,
			"S2: one beacon sound is recorded, at the crate")
	var light_a := A.client_beacon
	for s in crate.inventory.items():
		crate.inventory.remove(s)
	check(crate.inventory.items().is_empty(), "precondition: the server's crate is emptied")
	await H.ticks(120)
	check(is_instance_valid(light_a) and A.client_beacon == light_a and light_a.is_inside_tree(),
		"S4: A's light is still there after the crate is emptied and more ticks")
	check(_beacons_in(A).size() == 1, "S4: and no second beacon came")
	_end()


func scenario_late() -> void:
	print("-- S3 late join, reattach, no drop")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	S.events.force(Kind.SUPPLY)
	await H.wait(func() -> bool: return S.events.supply_crate != null, "the server's supply crate")
	var at: Vector2 = S.events.supply_crate.global_position
	check(S.events.triggered, "precondition: the drop happened before C joins")
	var c := _login("C", "t_c")
	await H.wait(func() -> bool: return c.client != null and c.my_id != 0, "C's raid_info")
	await H.wait(func() -> bool: return c.client.beacon_at != Vector2.INF, "C to learn the beacon", 5.0)
	var evs := _beacons_in(c)
	check(evs.size() == 1 and evs[0][2] == at and evs[0][3] == false, "S3: C got one BEACON with no sound (%s)" % [evs])
	check(c.client_beacon != null and c.client_beacon.global_position == at + RaidEvents.BEACON_OFFSET,
		"S3: C built the light")
	check(c.client.beacon_sound_log.is_empty(), "S3: and recorded no beacon sound")
	var b_id := H.b_id
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return _peer(b_id).disconnected, "B's disconnect on the server")
	var b2 := _login("B2", "t_b")
	await H.wait(func() -> bool: return b2.client != null and not _peer(b_id).disconnected, "B2 to reattach")
	check(b2.my_id == b_id, "precondition: B2 holds B's entity id")
	await H.wait(func() -> bool: return b2.client.beacon_at != Vector2.INF, "B2 to learn the beacon", 5.0)
	var evs2 := _beacons_in(b2)
	check(evs2.size() == 1 and evs2[0][2] == at and evs2[0][3] == false,
		"S3: the reattach got one BEACON with no sound (%s)" % [evs2])
	check(b2.client_beacon != null and b2.client.beacon_sound_log.is_empty(),
		"S3: it built the light and recorded no sound")
	_end()

	if not await _start(SEED):
		_end()
		return
	check(S.events.supply_crate == null, "precondition: no drop has happened")
	var d := _login("D", "t_d")
	await H.wait(func() -> bool: return d.client != null and d.my_id != 0, "D's raid_info")
	await H.ticks(30)
	check(_beacons_in(d).is_empty() and d.client.beacon_at == Vector2.INF and d.client_beacon == null,
		"S3: a join with no drop gets no BEACON and builds no light")
	_end()


func scenario_second_beacon() -> void:
	print("-- S6 a second BEACON moves the one light")
	if not await _start(SUPPLY_SEED):
		_end()
		return
	S.events.force(Kind.SUPPLY)
	await H.wait(func() -> bool: return S.events.supply_crate != null and A.client.beacon_at != Vector2.INF,
		"A to get the first beacon")
	var at: Vector2 = A.client.beacon_at
	var light := A.client_beacon
	var sounds: int = A.client.beacon_sound_log.size()
	var moved := at + Vector2(16, 0)
	S._send(H.a_id, &"event", NetEvent.beacon(S.server.tick, moved, false))
	await H.wait(func() -> bool: return _beacons_in(A).size() >= 2, "A to receive a second BEACON")
	check(light != null and A.client_beacon == light, "S6: the same light instance is kept")
	check(A.client_beacon.global_position == moved + RaidEvents.BEACON_OFFSET, "S6: the light moved to the new position")
	var lights := 0
	for child in A.level.get_children():
		if child is PointLight2D and (child as PointLight2D).color == RaidEvents.BEACON_COLOR:
			lights += 1
	check(lights == 1, "S6: exactly one beacon light is in the level (%d)" % lights)
	check(A.client.beacon_sound_log.size() == sounds, "S6: the second carried no sound, so none was recorded")
	check(A.client.beacon_at == moved, "S6: the client keeps the new position")
	_end()


func scenario_malformed() -> void:
	print("-- S5 malformed events are refused")
	if not await _start(SEED):
		_end()
		return
	var received := A.client.events_received
	check(not _dropped(A), "precondition: A is connected")
	S._send(H.a_id, &"event", [NetEvent.BEACON, S.server.tick, "not a vector", true])
	await H.wait(func() -> bool: return _dropped(A), "A to drop the malformed BEACON's link")
	check(A.client.beacon_at == Vector2.INF and A.client.events_received == received and A.client_beacon == null,
		"S5: the bad BEACON was not applied or counted")
	received = B.client.events_received
	check(not _dropped(B), "precondition: B is connected")
	S._send(H.b_id, &"event", [NetEvent.SOUND, S.server.tick, 99])
	await H.wait(func() -> bool: return _dropped(B), "B to drop the unknown cue's link")
	check(B.client.events_received == received and B.client.sound_log.is_empty(),
		"S5: the unknown cue was not applied or counted")
	check(not B.client.store_event([NetEvent.SOUND, 1, 99]) and not B.client.store_event([17, 1, Vector2.ZERO, 1]),
		"S5: store_event itself refuses both, which is what makes NetRaid disconnect")
	_end()
