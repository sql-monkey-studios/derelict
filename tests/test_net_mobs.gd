extends SceneTree
## Server mobs (#266, #36 S4 D1: AC S4.1-S4.3 for the regular kinds; design.md "Networking", "Server mobs").
## Run: godot --headless --path . -s tests/test_net_mobs.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, the server's
## N7a outbox on and its mob roster spawned. A stays at the spawn (x 184) on the spawn room's floor, whose bottom three
## tile rows are open to x 1056 (tests/test_net_interest.gd); B walks along it. Every roster mob is parked (processing
## off) once the clients join, and each scenario wakes one gunner it places deliberately.
##   units: the protocol-7 event shapes (mob shot, namespaced GONE, acid entry, ACID cue), the packed mob entry, the body
##     entry, the 7-field snapshot, the client's N11 ordering rule per namespace, and the leak checker's mob and body
##     namespaces
##   roster: the server's regular-kind roster (kinds, count, positions) equals what single player's Main spawns for seed
##     4242, and its mob ids are 1..N in spawn order
##   noticing (S4.1): the W1 frame's flashlight bit turns a server avatar's flashlight off and on, and a gunner notices
##     only the lit avatar
##   S4.3: A kills that gunner: it is a body on the server, A's run gets the kill XP and B's does not; A saw its mob
##     entry end in a namespaced GONE and its body entry begin
##   S4.1: a gunner between A and B, both lit toward it, engages and damages the nearer one, not the first registered
##   S4.2: a gunner outside A's sight shoots B; its bullets reach A only as BULLET_ENTERs and its shots as SOUND cues,
##     and after B kills it its body stays out of A's sight: no N7a leak of the mob or the body in A's outbox or
##     received record (tests/net_harness.gd leaks() in the mob and body namespaces)
##   S4.2 (a) a gunner on A's sight boundary (some sample points in, some out): the truth and the server agree, in and
##     out; (b) the F1 muzzle rule: a hidden gunner whose muzzle is in A's sight reaches A only as BULLET_ENTERs clear of
##     its hitbox + 2 px; (c) a spitter's acid, hidden (ENTERs with the ACID kind and the spit gravity, ACID cues) and
##     seen (spawns with both); (e) a body in A's sight whose mob died out of it: the body entry, and no false leak
##   N1: a gunner moved across A's sight boundary between the step and its shot: its spawns, A's snapshots and the
##     server's record of where it stood agree
## D3 (the captain, the stalker and the surge; the stalker is forced, as Debug.force_stalker does, offline and on the
## server alike):
##   specials: the server's captain (seed 4242 has a lair) and stalker spawn as single player's do, and the server rolls
##     the same raid event
##   captain in sight: moved into A's sight it reaches A as a CAPTAIN entry and puppet, and leaves with a GONE
##   captain vents: out of A's sight, phase 2 puts out vent crawlers with mob ids and both avatars as candidates; its roar
##     reaches A and B as a map-wide cue (no position, no id), and nothing leaks the captain to A (S4.2)
##   stalker: player_sees reads every live avatar; while it is in the vents, even inside A's sight, it is in no payload
##     to A (S4.2); out of the vents and in sight A gets its STALKER entry, and slipping into the vents gets A a GONE
##   surge: a forced surge spawns, on the server, single player's crawler positions and loot seeds for the same origin,
##     as server mobs with both avatars as candidates
##   S4.2 (d): no leak of the captain's vent crawlers or the surge's crawlers while they are out of A's sight
## D4 (S4.4, S4.5, R4):
##   snapshot cut (R4): many gunners near A push its snapshot over 1200 bytes; the farthest entries are dropped (a GONE
##     for each A knew), every snapshot stays within the budget, and they re-enter once they fit
##   perf (report only): the full roster and 8 test avatars with no network, 600 real physics ticks, spread over the map
##     and clustered (holding fire next to a full swarm, extra mobs and bodies: R4's worst case); p50 and p95 tick time
##     printed, never asserted (the by-hand check is tests/perf_net_server.gd)
##   S4.5: every snapshot's var_to_bytes size, measured at NetRaid._send for the networked run and at snapshot_for for the
##     perf avatars, over every run (NetServer's size record); max, p95 and the R4 cut's drops printed; max <= 1200

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 420.0
## The perf harnesses' own watchdog (scenario_perf_report).
const PERF_WATCHDOG_SEC := 180.0
const PERF_TICKS := 600
const PERF_AVATARS := 8
## R4: one snapshot's var_to_bytes payload, at most.
const SNAPSHOT_BUDGET := 1200
## A gunner's kill XP (design.md "Risk and progression": 25).
const GUNNER_XP := 25
## B's spot on the spawn room's floor, right of A (x 184).
const B_X := 500.0
## The noticing gunner, this far right of A: outside the dark notice range (220 x 0.6 = 132 px) and inside the plain one
## (220 px).
const NOTICE_GAP := 180.0
## A gunner's notice range toward a dark flashlight (220 x 0.6, design.md "Flashlight").
const DARK_RANGE := 132.0
## S4.1: the gunner this far from the nearer avatar (the other is about 206 px away; both lit toward it: 440 px).
const NEAR_GAP := 110.0
## S4.2: the hidden gunner's x: past A's N13 rect (its right edge is A's eye x + 432 = 616), 200 px right of B.
const HIDDEN_X := 700.0
## A movement state and a combat state for unit snapshots.
const MOVE := [Vector2.ZERO, Vector2.ZERO, false, false, 0.0, false, 0.0, 0.0, 0.0, false, 0.0, false, 0.0]
const COMBAT := [100.0, 12, false, 0.0, 0, true, 1.0, 0.0, false]
## D3: a parked captain or stalker moved this far right of A, on its floor, is in A's sight.
const IN_SIGHT_GAP := 150.0
## D3: where the stalker starts its trip into the vents: on the spawn room's floor, past A's N13 rect and over 400 px
## (Stalker.PLAYER_SIGHT) from both avatars' eyes.
const STALKER_OUT_X := 1000.0
## S4.2 (a, b, e): px a gunner stands past A's sight rect edge. IN: only its left sample point (x - 5, 3 px inside the
## edge) is in A's sight. OUT: every point out (x - 5 is 1 px past), its muzzle (x - 12) in. BODY_GAP: every point out,
## its body's left point (x - 10) in.
const BOUNDARY_IN := 2.0
const BOUNDARY_OUT := 6.0
const BODY_GAP := 8.0
## N1: the moving gunner's in-sight spot, this far inside A's sight rect edge.
const SHOT_TIMING_IN := 40.0
## S4.2 (c): the seen spitter, this far right of A.
const ACID_SEEN_GAP := 200.0
## R4 cut: gunners A knows this far right of it (16 px apart), then more gunners this far right of it (4 px apart).
const CUT_FAR := 4
const CUT_FAR_X := 250.0
const CUT_NEAR := 30
const CUT_NEAR_X := 30.0
## _clear_spot: parked roster mobs within this many px of a scenario's spot are moved PARK_AWAY (far below the map).
const CLEAR_PX := 48.0
const PARK_AWAY := Vector2(0, 4000)

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
var floor_y := 0.0
## The gunners the scenarios use, in order (roster gunners first).
var _gunners: Array[Mob] = []
## Set when a scenario cannot continue; the rest are skipped.
var _abort := false
## S4.5: each run's size record: [label, NetServer.snapshot_hist, count, max, largest before the cut, snapshots cut,
## entries dropped].
var _size_runs: Array = []
## _force_stalker: Debug's [enabled, force_stalker] before it was forced.
var _saved_debug: Array = []
var _g1: Mob


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_event_units()
	test_entry_units()
	test_client_namespace_units()
	test_leak_checker_units()
	var offline: Dictionary = await _offline_roster()
	if await _start():
		check_roster(offline.regular)
		check_specials(offline)
		await scenario_noticing()
		await scenario_kill_credit()
		await scenario_nearer_of_two()
		await scenario_hidden_shooter()
		await scenario_sight_boundary()
		await scenario_muzzle_rule()
		await scenario_shot_timing()
		await scenario_acid()
		await scenario_body_of_hidden_mob()
		await scenario_captain_in_sight()
		await scenario_captain_vents()
		await scenario_stalker()
		await scenario_surge()
		await scenario_snapshot_cut()
		check(_connected(A) and _connected(B), "both clients accepted every mob entry and event and are still connected")
		check_no_client_mob_logic()
		check(H.profile_untouched(), "S2.7: the server never touched Profile.current")
		_note_sizes("networked run", S.server)
	H.cleanup()
	await scenario_perf_report(false)
	await scenario_perf_report(true)
	report_snapshot_budget()
	print("net mobs tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


# --- units ----------------------------------------------------------------------

func test_event_units() -> void:
	check(NetRaid.PROTOCOL_VERSION >= 7, "protocol 7 or later (server mobs; %d)" % NetRaid.PROTOCOL_VERSION)
	var shot := NetEvent.mob_shot(40, 9, 3, Vector2(10, 20), Vector2(-520, 0), NetEvent.PROJ_ACID, 400.0)
	check(shot == [NetEvent.BULLET_SPAWN, 40, 9, 3, 0, Vector2(10, 20), Vector2(-520, 0), NetEvent.NS_MOB, NetEvent.PROJ_ACID, 400.0]
		and NetEvent.valid(shot) and NetEvent.shooter_ns(shot) == NetEvent.NS_MOB and NetEvent.projectile_kind(shot) == NetEvent.PROJ_ACID
		and NetEvent.gravity_of(shot) == 400.0,
		"a mob's acid is [kind, tick, bullet id, mob id, 0, origin, velocity, NS_MOB, ACID, spit gravity] and valid")
	var mob_bullet := NetEvent.mob_shot(40, 10, 3, Vector2(10, 20), Vector2(-520, 0), NetEvent.PROJ_BULLET)
	check(mob_bullet == [NetEvent.BULLET_SPAWN, 40, 10, 3, 0, Vector2(10, 20), Vector2(-520, 0), NetEvent.NS_MOB, NetEvent.PROJ_BULLET]
		and NetEvent.valid(mob_bullet) and NetEvent.gravity_of(mob_bullet) == 0.0,
		"a mob's bullet is [kind, tick, bullet id, mob id, 0, origin, velocity, NS_MOB, BULLET] (no gravity) and valid")
	var own := NetEvent.bullet_spawn(40, 9, 3, 5, Vector2.ZERO, Vector2.RIGHT)
	check(own.size() == 7 and NetEvent.valid(own) and NetEvent.shooter_ns(own) == NetEvent.NS_AVATAR
		and NetEvent.projectile_kind(own) == NetEvent.PROJ_BULLET, "an avatar's spawn keeps its 7-field form (NS_AVATAR, a bullet)")
	check(NetEvent.gone(41, 3, NetEvent.NS_MOB) == [NetEvent.GONE, 41, 3, NetEvent.NS_MOB] and NetEvent.valid([NetEvent.GONE, 41, 3, NetEvent.NS_MOB])
		and NetEvent.gone(41, 2, NetEvent.NS_BODY) == [NetEvent.GONE, 41, 2, NetEvent.NS_BODY] and NetEvent.gone(41, 3) == [NetEvent.GONE, 41, 3]
		and NetEvent.gone_ns([NetEvent.GONE, 41, 2, NetEvent.NS_BODY]) == NetEvent.NS_BODY and NetEvent.gone_ns([NetEvent.GONE, 41, 3]) == NetEvent.NS_AVATAR,
		"a mob's or body's GONE carries its namespace; an avatar's keeps the 3-field form")
	var acid := NetEvent.bullet_enter(42, 9, Vector2(600, 396), Vector2(-300, 50), NetEvent.PROJ_ACID, 400.0)
	var plain := NetEvent.bullet_enter(42, 9, Vector2(600, 396), Vector2(-520, 0), NetEvent.PROJ_BULLET)
	check(acid == [NetEvent.BULLET_ENTER, 42, 9, Vector2(600, 396), Vector2(-300, 50), NetEvent.PROJ_ACID, 400.0] and NetEvent.valid(acid)
		and plain == [NetEvent.BULLET_ENTER, 42, 9, Vector2(600, 396), Vector2(-520, 0)] and NetEvent.projectile_kind(acid) == NetEvent.PROJ_ACID
		and NetEvent.gravity_of(acid) == 400.0 and NetEvent.gravity_of(plain) == 0.0,
		"acid enters view with its kind and spit gravity; a plain bullet enters in the 5-field form, whoever fired it")
	check(NetEvent.valid(NetEvent.sound(43, NetEvent.ACID, Vector2(700, 380))) and NetEvent.cue_for(NetEvent.PROJ_ACID) == NetEvent.ACID
		and NetEvent.cue_for(NetEvent.PROJ_BULLET) == NetEvent.GUNSHOT, "an unseen lob is heard as an ACID cue, a bullet as GUNSHOT")
	var roar := NetEvent.map_wide_sound(44, NetEvent.BOSS_ROAR)
	check(roar == [NetEvent.SOUND, 44, 3] and NetEvent.valid(roar),
		"D3: the captain's roar is a map-wide cue [SOUND, tick, BOSS_ROAR (3)]: no position, no entity id, and valid")
	var v := Vector2.ZERO
	var bad := [
		[NetEvent.GONE, 1, 3, NetEvent.NS_AVATAR], [NetEvent.GONE, 1, 3, 9], [NetEvent.GONE, 1, 3, "1"], [NetEvent.GONE, 1, 3.0, NetEvent.NS_MOB],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_AVATAR, NetEvent.PROJ_BULLET],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, 7], [NetEvent.BULLET_SPAWN, 1, 9, 0, 0, v, v, NetEvent.NS_MOB, 0],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB], [NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, 0.0],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_ACID],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_BULLET, 400.0],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_ACID, NAN],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_ACID, -1.0],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_ACID, 400],
		[NetEvent.BULLET_SPAWN, 1, 9, 3, 0, v, v, NetEvent.NS_MOB, NetEvent.PROJ_ACID, NetEvent.MAX_GRAVITY * 2.0],
		[NetEvent.BULLET_ENTER, 1, 9, v, v, NetEvent.PROJ_ACID], [NetEvent.BULLET_ENTER, 1, 9, v, v, NetEvent.PROJ_BULLET, 0.0],
		[NetEvent.BULLET_ENTER, 1, 9, v, v, NetEvent.PROJ_ACID, INF], [NetEvent.BULLET_ENTER, 1, 9, v, v, 9, 400.0],
		[NetEvent.BULLET_ENTER, 1, 9, v, v, 9], [NetEvent.BULLET_ENTER, 1, 9, v, v, "acid"], [NetEvent.SOUND, 1, 9, v],
		[NetEvent.SOUND, 1, NetEvent.BOSS_ROAR, v], [NetEvent.SOUND, 1, NetEvent.GUNSHOT], [NetEvent.SOUND, 1, 9],
		[NetEvent.SOUND, 1, float(NetEvent.BOSS_ROAR)],
	]
	var all_bad := true
	for e: Variant in bad:
		if NetEvent.valid(e):
			all_bad = false
			print("  accepted a malformed event: %s" % [e])
	check(all_bad, "%d malformed protocol-7 events are all refused" % bad.size())


func test_entry_units() -> void:
	# Worked example: a spitter (5) fighting (2) facing left (128) at half HP (ceil(127.5) = 128 -> 128 << 8 = 32768).
	var bits := NetMobs.pack(NetMobs.Kind.SPITTER, Mob.State.FIGHT, true, 0.5)
	var u := NetMobs.unpack(bits)
	check(bits == 32933 and int(u.kind) == NetMobs.Kind.SPITTER and int(u.anim) == Mob.State.FIGHT and float(u.facing) == -1.0
		and is_equal_approx(float(u.hp), 128.0 / 255.0), "a mob entry packs kind, anim, facing and HP in one int (32933 = %d)" % bits)
	check((NetMobs.pack(NetMobs.Kind.GUNNER, 0, false, 0.001) >> NetMobs.HP_SHIFT) == 1, "a live mob's HP byte never reads 0")
	var p := Vector2(320, 400)
	check(NetMobs.valid_entry([3, bits, p]) and NetMobs.valid_body_entry([2, NetMobs.Kind.GUNNER, p]),
		"a mob entry [id, bits, position] and a body entry [id, kind, position] are valid")
	var dead_bits := NetMobs.Kind.GUNNER | (Mob.State.DEAD << NetMobs.ANIM_SHIFT) | (200 << NetMobs.HP_SHIFT)
	var bad_mobs := [[0, bits, p], [3, bits, Vector2(NAN, 0)], [3, 0, p], [3, dead_bits, p], [3, bits, p, 1], [3.0, bits, p],
		[3, 1 << 16, p], [3, NetMobs.Kind.GUNNER, p], [3, -1, p], [3, bits, "here"]]
	var bad_bodies := [[0, NetMobs.Kind.GUNNER, p], [2, 0, p], [2, NetMobs.KIND_MAX + 1, p], [2, NetMobs.Kind.GUNNER, Vector2(0, INF)],
		[2, NetMobs.Kind.GUNNER], ["2", NetMobs.Kind.GUNNER, p]]
	var refused := true
	for e: Variant in bad_mobs:
		refused = refused and not NetMobs.valid_entry(e)
	for e: Variant in bad_bodies:
		refused = refused and not NetMobs.valid_body_entry(e)
	check(refused, "%d malformed mob and body entries are all refused" % (bad_mobs.size() + bad_bodies.size()))
	var good := [10, 0, MOVE, [], COMBAT, [[3, bits, p]], [[2, NetMobs.Kind.GUNNER, p]]]
	check(NetClient.valid_snapshot(good) and NetClient.valid_snapshot([10, 0, MOVE, [], COMBAT]),
		"a protocol-7 snapshot [.., mob entries, body entries] is valid (and the 5-field form, with no mob payload)")
	var bad_snaps := [[10, 0, MOVE, [], COMBAT, [[0, bits, p]], []], [10, 0, MOVE, [], COMBAT, [], [[2, 0, p]]],
		[10, 0, MOVE, [], COMBAT, []], [10, 0, MOVE, [], COMBAT, {}, []], [10, 0, MOVE, [], COMBAT, [], [], [], [], []]]
	var snaps_refused := true
	for s: Variant in bad_snaps:
		snaps_refused = snaps_refused and not NetClient.valid_snapshot(s)
	check(snaps_refused, "%d snapshots with a malformed mob payload are refused" % bad_snaps.size())


## N11's ordering rule per namespace on the client: a mob GONE hides that mob, an older snapshot does not bring it back,
## a newer one does, and ids in different namespaces never touch each other.
func test_client_namespace_units() -> void:
	var c := NetClient.new(null, null)
	var p := Vector2(320, 400)
	var bits := NetMobs.pack(NetMobs.Kind.GUNNER, 0, false, 1.0)
	var snap := func(t: int, mob_list: Array, body_list: Array) -> bool:
		return c.store_snapshot([t, 0, MOVE, [], COMBAT, mob_list, body_list])
	snap.call(10, [[3, bits, p]], [[3, NetMobs.Kind.GUNNER, p]])
	var listed := c.mobs.has(3) and c.bodies.has(3)
	var ok := c.store_event(NetEvent.gone(14, 3, NetEvent.NS_MOB))
	var gone_hides := not c.mobs.has(3) and c.bodies.has(3)
	snap.call(12, [[3, bits, p]], [[3, NetMobs.Kind.GUNNER, p]])
	var late_ignored := not c.mobs.has(3) and c.bodies.has(3)
	ok = ok and c.store_event(NetEvent.gone(15, 3)) # an avatar's GONE with the same number
	snap.call(16, [[3, bits, p]], [[3, NetMobs.Kind.GUNNER, p]])
	var back := c.mobs.has(3) and c.bodies.has(3)
	ok = ok and c.store_event(NetEvent.gone(17, 3, NetEvent.NS_BODY))
	var body_gone := c.mobs.has(3) and not c.bodies.has(3)
	check(ok and listed and gone_hides and late_ignored and back and body_gone and int(c.ns_gone_tick[NetEvent.NS_MOB][3]) == 14
		and int(c.ns_gone_tick[NetEvent.NS_BODY][3]) == 17 and int(c.gone_tick.get(3, -1)) == 15,
		"N11 per namespace: a mob GONE hides mob 3 (body 3 stays), a snapshot built before it does not bring it back, a later one does; an avatar GONE and a body GONE with the same number never touch mob 3")


## The leak checker in the mob and body namespaces must find each id clause (and pass ids of other namespaces), or a
## clean S4.2 would prove nothing.
func test_leak_checker_units() -> void:
	var x := 3
	var at := Vector2(500, 400)
	var truth := func(_t: int) -> Dictionary: return {"pos": at, "hitbox": Rect2(494, 370, 12, 30)}
	var bits := NetMobs.pack(NetMobs.Kind.GUNNER, 0, false, 1.0)
	var far := Vector2(100, 100)
	var snap := func(t: int, mob_list: Array, body_list: Array) -> Array:
		return [t, &"snapshot", [t, 0, [Vector2(184, 416), Vector2.ZERO], [], [], mob_list, body_list]]
	var spawn := [11, &"event", NetEvent.mob_shot(11, 9, x, Vector2(100, 380), Vector2(520, 0), NetEvent.PROJ_BULLET)]
	var mob_cases := [
		["a snapshot listing X as a mob", [snap.call(10, [[x, bits, far]], [])], true],
		["a snapshot listing another mob", [snap.call(10, [[4, bits, far]], [])], false],
		["a snapshot listing body 3 (the body namespace)", [snap.call(10, [], [[x, 1, far]])], false],
		["a mob GONE naming X", [[12, &"event", NetEvent.gone(12, x, NetEvent.NS_MOB)]], true],
		["a body GONE with X's number", [[12, &"event", NetEvent.gone(12, x, NetEvent.NS_BODY)]], false],
		["an avatar GONE with X's number", [[12, &"event", NetEvent.gone(12, x)]], false],
		["a mob spawn naming X as shooter", [spawn], true],
		["an avatar spawn with X's number as shooter", [[11, &"event", NetEvent.bullet_spawn(11, 9, x, 0, far, Vector2(520, 0))]], false],
		["the hit of X's bullet", [spawn.duplicate(true), [13, &"event", [NetEvent.BULLET_HIT, 13, 9]]], true],
		["a tick and a bullet id equal to X's number", [[3, &"event", [NetEvent.BULLET_HIT, 3, x]]], false],
		["a Vector2 inside X's hitbox", [[17, &"event", NetEvent.bullet_enter(17, 10, Vector2(497, 380), Vector2(-520, 0))]], true],
		["a Vector2 within 2 px of X", [snap.call(16, [[4, bits, at + Vector2(1.5, 0)]], [])], true],
		["a SOUND cue at X (allowed: N7)", [[18, &"event", NetEvent.sound(18, NetEvent.GUNSHOT, at)]], false],
	]
	var body_cases := [
		["a snapshot listing X as a body", [snap.call(10, [], [[x, 1, far]])], true],
		["a snapshot listing mob 3 (the mob namespace)", [snap.call(10, [[x, bits, far]], [])], false],
		["a body GONE naming X", [[12, &"event", NetEvent.gone(12, x, NetEvent.NS_BODY)]], true],
		["a mob GONE with X's number", [[12, &"event", NetEvent.gone(12, x, NetEvent.NS_MOB)]], false],
		["a body entry at X's position", [snap.call(10, [], [[5, 1, at]])], true],
	]
	var ok := true
	for group: Array in [[NetEvent.NS_MOB, mob_cases], [NetEvent.NS_BODY, body_cases]]:
		for c: Array in group[1]:
			var found := NetHarness.leaks(c[1], x, truth, 10, 20, int(group[0]))
			if (not found.is_empty()) != bool(c[2]):
				ok = false
				print("  leak checker (namespace %d) on %s: %s" % [int(group[0]), c[0], found])
	check(ok, "the N7a leak checker reports a mob's or a body's id in its own namespace (snapshot entry, GONE, mob spawn), its position, hitbox and bullets, and passes the same number in another namespace, a tick, a bullet id and a SOUND cue")


# --- roster -----------------------------------------------------------------------

## A roster's kind: the mob's class name, and "swarm" for a swarm crawler.
func _kind_name(m: Mob) -> String:
	var n: String = (m.get_script() as Script).get_global_name()
	return n + (" (swarm)" if m is Crawler and (m as Crawler).is_swarm else "")


## Debug.force_stalker on (a debug build's forced stalker, as offline's `--stalker`), saving Debug's enabled and
## force_stalker first; off puts back what was saved.
func _force_stalker(on: bool) -> void:
	var dbg := root.get_node("/root/Debug")
	if on:
		_saved_debug = [dbg.enabled, dbg.force_stalker]
		dbg.enabled = true
		dbg.force_stalker = true
	elif not _saved_debug.is_empty():
		dbg.enabled = _saved_debug[0]
		dbg.force_stalker = _saved_debug[1]
		_saved_debug = []


## What single player spawns for seed 4242: main.tscn with its level's seed set to 4242 (and no rooms avoided, the
## smuggler on, as the server builds it) before the level builds, with the stalker forced, read before any frame runs.
## No profile, so not the guided raid. {regular: [[kind, position]] in spawn order, captain: {pos, loot_seed, home,
## vents}, stalker: {pos, seed, spots}, event: [kind, trigger time]}.
func _offline_roster() -> Dictionary:
	var saved := Profile.current
	Profile.current = null
	_force_stalker(true)
	var main: Node = load("res://scenes/main.tscn").instantiate()
	main.tree_entered.connect(_set_seed.bind(main), CONNECT_ONE_SHOT)
	root.add_child(main)
	_force_stalker(false)
	var out := {"regular": [], "captain": {}, "stalker": {}, "event": []}
	for n in main.get_children():
		if n is Captain:
			var c := n as Captain
			out.captain = {"pos": c.global_position, "loot_seed": c.loot_seed, "home": c.home_rect, "vents": c.vents.duplicate(),
				"loot_root": (main.get_node("Level") as Level).loot_seed}
		elif n is Stalker:
			var s := n as Stalker
			out.stalker = {"pos": s.global_position, "seed": s.seed_value, "spots": s.spots.duplicate()}
		elif n is Mob:
			(out.regular as Array).append([_kind_name(n), (n as Mob).global_position])
	var ev: RaidEvents = (main.get_node("Raid") as Raid).events
	if ev != null:
		out.event = [ev.kind, ev.trigger_at]
	var built: int = (main.get_node("Level") as Level).layout_seed
	main.queue_free()
	await process_frame
	await process_frame
	Profile.current = saved
	check(built == SEED, "fixture: single player's Main built seed %d (got %d)" % [SEED, built])
	return out


## Single player's surge for seed 4242 with its player standing at `origin`: main.tscn built as in _offline_roster but
## never processed, its RaidEvents forced to a surge and ticked by hand past the warning. Main rolls its level's loot
## seed per raid; it is set to `loot_root` (the server's) first, so the crawlers' loot seeds compare. [position, loot
## seed] of each crawler Main spawned for it, in order.
func _offline_surge(origin: Vector2, loot_root: int) -> Array:
	var saved := Profile.current
	Profile.current = null
	var main: Node = load("res://scenes/main.tscn").instantiate()
	main.process_mode = Node.PROCESS_MODE_DISABLED
	main.tree_entered.connect(_set_seed.bind(main), CONNECT_ONE_SHOT)
	root.add_child(main)
	var raid := main.get_node("Raid") as Raid
	raid.process_mode = Node.PROCESS_MODE_DISABLED # the Raid sets itself ALWAYS; it is ticked by hand here
	(main.get_node("Player") as Player).global_position = origin
	(main.get_node("Level") as Level).loot_seed = loot_root
	var before := main.get_children()
	var out := []
	if raid.events != null:
		raid.events.force(RaidEvents.Kind.SURGE)
		raid.events.tick(0.0)
		raid.events.tick(RaidEvents.SURGE_WARNING + 0.01)
		for n in main.get_children():
			if n is Crawler and not before.has(n):
				out.append([(n as Crawler).global_position, (n as Crawler).loot_seed])
	main.queue_free()
	await process_frame
	Profile.current = saved
	return out


## Runs after Main._enter_tree (which picks a random seed) and before its Level builds.
func _set_seed(main: Node) -> void:
	var lv := main.get_node("Level") as Level
	lv.layout_seed = SEED
	lv.avoid_rooms = PackedStringArray()
	lv.smuggler = true


func check_roster(offline: Array) -> void:
	var server := []
	var ids_ok := true
	for i in H.mob_spawns.size():
		var m: Mob = H.mob_spawns[i][0]
		ids_ok = ids_ok and S.server.mobs.id_of(m) == i + 1
		if not (m is Captain or m is Stalker): # D3's kinds: check_specials
			server.append([_kind_name(m), H.mob_spawns[i][1]])
	var counts := {}
	for e: Array in offline:
		counts[e[0]] = int(counts.get(e[0], 0)) + 1
	print("INFO: seed %d regular roster offline: %d mobs %s" % [SEED, offline.size(), counts])
	var same := server.size() == offline.size()
	for i in mini(server.size(), offline.size()):
		if server[i][0] != offline[i][0] or (server[i][1] as Vector2) != (offline[i][1] as Vector2):
			same = false
			print("  roster differs at %d: server %s, offline %s" % [i, server[i], offline[i]])
	check(same and not offline.is_empty() and counts.size() >= 3,
		"roster: the server spawned single player's regular-kind roster for seed %d: %d mobs, kinds, order and positions equal" % [SEED, server.size()])
	check(ids_ok and S.server.mobs.count() == H.mob_spawns.size(),
		"every server mob (the captain and the stalker too) has an id 1..%d in its own namespace, in spawn order" % H.mob_spawns.size())


## D3: the captain and the (forced) stalker spawn on the server exactly as single player's, and the server rolls the
## raid's event from the same seed and table.
func check_specials(offline: Dictionary) -> void:
	var caps := H.mob_spawns.filter(func(e: Array) -> bool: return e[0] is Captain)
	var stalkers := H.mob_spawns.filter(func(e: Array) -> bool: return e[0] is Stalker)
	var oc: Dictionary = offline.captain
	var cap_ok := S.level.has_lair() and caps.size() == 1 and not oc.is_empty()
	if cap_ok:
		# Main rolls its level's loot seed per raid (the server's waits for S5): the captain's body seed is the same index
		# (#34: 300) into each side's own roll.
		var c: Captain = caps[0][0]
		var same := [(caps[0][1] as Vector2) == (oc.pos as Vector2), c.loot_seed == LootTable.seed_for(S.level.loot_seed, 300)
			and int(oc.loot_seed) == LootTable.seed_for(int(oc.loot_root), 300), c.home_rect == (oc.home as Rect2),
			c.vents == oc.vents and not c.vents.is_empty()]
		cap_ok = not same.has(false)
		if not cap_ok:
			print("  captain [position, loot index, lair, vents] equal: %s; server %s %d %s %s" % [same, caps[0][1], c.loot_seed, c.home_rect, c.vents])
	check(cap_ok, "D3: seed %d has a lair, and the server spawned its one captain as single player does: position %s, loot seed index, lair %s and %d vents equal"
		% [SEED, oc.get("pos"), oc.get("home"), (oc.get("vents", []) as Array).size()])
	var os: Dictionary = offline.stalker
	var st_ok := stalkers.size() == 1 and not os.is_empty()
	if st_ok:
		var s: Stalker = stalkers[0][0]
		st_ok = (stalkers[0][1] as Vector2) == (os.pos as Vector2) and s.seed_value == int(os.seed) and s.spots == os.spots and not s.spots.is_empty()
	check(st_ok, "D3: with the stalker forced (seed %d does not roll one: %s), the server spawned one stalker as single player does: position %s, seed and %d roam spots equal"
		% [SEED, Stalker.rolls(SEED), os.get("pos"), (os.get("spots", []) as Array).size()])
	var ev: Array = offline.event
	check(S.events != null and ev.size() == 2 and S.events.kind == int(ev[0]) and S.events.trigger_at == float(ev[1])
		and S.events.kind == RaidEvents.roll(SEED),
		"D3: the server rolled seed %d's raid event as single player does: %s at %.1f s" % [SEED, RaidEvents.kind_name(S.events.kind) if S.events != null else "-", S.events.trigger_at if S.events != null else -1.0])


# --- live -------------------------------------------------------------------------

func _start() -> bool:
	_force_stalker(true) # the server spawns its roster inside start_server
	var started: bool = await H.start(SEED, true, true)
	_force_stalker(false)
	S = H.S
	A = H.A
	B = H.B
	if not started:
		return false
	for e: Array in H.mob_spawns: # parked: each scenario wakes the one mob it places
		(e[0] as Mob).process_mode = Node.PROCESS_MODE_DISABLED
	a_id = H.a_id
	b_id = H.b_id
	if not await H.settle():
		return false
	floor_y = H.avatar(a_id).global_position.y
	for e: Array in H.mob_spawns:
		if _kind_name(e[0]) == "Mob":
			_gunners.append(e[0])
	print("INFO: %d roster gunners; A at %s" % [_gunners.size(), H.avatar(a_id).global_position])
	return true


## The i-th gunner for a scenario: a roster gunner, or (when the roster has too few) a new one under the server's Mobs
## node, which the server registers like any spawned mob.
func _gunner(i: int) -> Mob:
	while _gunners.size() <= i:
		var m: Mob = MobSpawner.MOB_SCENE.instantiate()
		m.process_mode = Node.PROCESS_MODE_DISABLED
		S.mobs_node.add_child(m)
		_gunners.append(m)
	return _gunners[i]


## Wake `m` on the spawn room's floor at x, facing `face`.
func _use(m: Mob, x: float, face: float) -> void:
	m.global_position = Vector2(x, floor_y - 1.0)
	m.velocity = Vector2.ZERO
	m.facing = face
	m.process_mode = Node.PROCESS_MODE_INHERIT


func _connected(r: NetRaid) -> bool:
	var mp := r.multiplayer.multiplayer_peer
	return mp != null and mp.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED and r.client != null


## One tick of `bit` pressed on client `r`'s input.
func _press(r: NetRaid, bit: int) -> void:
	r.client.input_override.buttons |= bit
	await physics_frame
	r.client.input_override.buttons &= ~bit


## A fires one shot at `at`, then waits out the pistol's cooldown (6 rounds/s).
func _a_fires_at(at: Vector2) -> void:
	var av := H.avatar(a_id)
	if av.ammo <= 0 and not av.reloading:
		await _press(A, NetInput.RELOAD_PRESSED)
		await H.wait(func() -> bool: return not av.reloading and av.ammo > 0, "A's reload", 3.0)
	A.client.input_override.aim = (at - (av.global_position + av.shoulder_local())).angle()
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	await H.ticks(12)


## Walk B (its client's input) until its server avatar passes `x`, then stop and let it come to rest.
func _walk_b_to(x: float) -> bool:
	var av := H.avatar(b_id)
	var dir := signf(x - av.global_position.x)
	B.client.input_override.move_x = dir
	var ok: bool = await H.wait(func() -> bool: return (av.global_position.x - x) * dir >= 0.0, "B to walk to x %.0f" % x)
	if not ok:
		print("  B: hp %.0f kia %s at %s velocity %s buttons %d" % [av.hp, (S.server.peers[b_id] as NetServer.Peer).kia, av.global_position, av.velocity, B.client.input_override.buttons])
	B.client.input_override.move_x = 0.0
	await H.ticks(20)
	return ok


func _outbox(id: int) -> Array:
	return (S.server.peers[id] as NetServer.Peer).outbox


func _events(c: NetClient, kind: int) -> Array:
	return c.events.filter(func(e: Array) -> bool: return int(e[0]) == kind)


## Client `c`'s namespaced GONEs for `id` in `ns`.
func _gones(c: NetClient, id: int, ns: int) -> Array:
	return _events(c, NetEvent.GONE).filter(func(e: Array) -> bool: return NetEvent.gone_ns(e) == ns and int(e[2]) == id)


## Client `c`'s mob spawn events naming mob `id`.
func _mob_spawns(c: NetClient, id: int) -> Array:
	return _events(c, NetEvent.BULLET_SPAWN).filter(func(e: Array) -> bool:
		return NetEvent.shooter_ns(e) == NetEvent.NS_MOB and int(e[3]) == id)


## The received snapshots of `c` whose list at `index` (5: mobs, 6: bodies) has an entry with `id`.
func _snaps_listing(c: NetClient, index: int, id: int) -> Array:
	return c.snapshot_log.filter(func(s: Array) -> bool:
		if s.size() <= index:
			return false
		for e: Array in s[index]:
			if int(e[0]) == id:
				return true
		return false)


## A packet-throttle statistic of the server's ENet peer for peer `id` (ENetPacketPeer.PEER_PACKET_THROTTLE: the share
## of unreliable packets ENet lets through, 0..PACKET_THROTTLE_SCALE; or its configured _DECELERATION, _ACCELERATION or
## _INTERVAL), or -1 without an ENet peer for it.
func _throttle_stat(id: int, stat: int) -> int:
	var enp := S.multiplayer.multiplayer_peer as ENetMultiplayerPeer
	var pp := enp.get_peer(id) if enp != null else null
	return int(pp.get_statistic(stat)) if pp != null else -1


func _no_mob_bullets() -> bool:
	for n in S.mobs_node.get_children():
		if n is Projectile:
			return false
	return true


## S4.1 (noticing): mobs notice a server avatar by the flashlight state the W1 frame's FLASHLIGHT_PRESSED bit toggles.
func scenario_noticing() -> void:
	print("-- noticing")
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	_g1 = _gunner(0)
	# B out of A's line of fire first: A's shots from inside B's hitbox would hit B (friendly fire, Q14).
	if not check(await _walk_b_to(B_X), "fixture: B walked right to x %.0f" % av_b.global_position.x):
		_abort = true
		return
	check(av_a.flashlight_on and av_b.flashlight_on, "fixture: both server avatars start with the flashlight on")
	A.client.input_override.aim = 0.0 # toward the gunner
	B.client.input_override.aim = PI
	_press(A, NetInput.FLASHLIGHT_PRESSED)
	await _press(B, NetInput.FLASHLIGHT_PRESSED)
	var off: bool = await H.wait(func() -> bool: return not av_a.flashlight_on and not av_b.flashlight_on, "both flashlights off")
	if not check(off, "noticing: the frame's FLASHLIGHT_PRESSED bit turned both server avatars' flashlights off"):
		_abort = true
		return
	_use(_g1, av_a.global_position.x + NOTICE_GAP, -1.0) # patrolling toward A
	await H.ticks(20)
	var d := _g1.global_position.distance_to(av_a.global_position)
	var d_b := _g1.global_position.distance_to(av_b.global_position)
	check(_g1.state == Mob.State.PATROL and d > DARK_RANGE + 10.0 and d_b > DARK_RANGE + 10.0,
		"noticing: with both flashlights off, a gunner %.0f px from A and %.0f px from B (dark notice range %.0f px) notices neither" % [d, d_b, DARK_RANGE])
	await _press(A, NetInput.FLASHLIGHT_PRESSED)
	var noticed: bool = await H.wait(func() -> bool: return _g1.state != Mob.State.PATROL, "the gunner to notice A's light", 3.0)
	check(noticed and av_a.flashlight_on and not av_b.flashlight_on and _g1.target == av_a,
		"noticing: A's flashlight turned on by the bit, pointed at it, makes the gunner notice A (state %d), not the dark B" % _g1.state)
	await _press(B, NetInput.FLASHLIGHT_PRESSED)
	await H.wait(func() -> bool: return av_b.flashlight_on, "B's flashlight back on")


## S4.3: A kills the gunner that noticed it.
func scenario_kill_credit() -> void:
	print("-- kill_credit")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var g_id := S.server.mobs.id_of(_g1)
	# #516: frames A's puppet of the gunner spends fading; its death (the body entry with the GONE) ends it at once.
	var fade_key := Vector2i(NetEvent.NS_MOB, g_id)
	var fade := {"frames": 0} # a lambda captures locals by value: share a Dictionary
	var watch_fade := func() -> void: fade.frames = int(fade.frames) + (1 if A.client.fading.has(fade_key) else 0)
	physics_frame.connect(watch_fade)
	var shots := 0
	while _g1.state != Mob.State.DEAD and shots < 20:
		await _a_fires_at(_g1.damage_center())
		shots += 1
	if not check(_g1.state == Mob.State.DEAD, "fixture: A killed gunner %d on the server (%d shots)" % [g_id, shots]):
		physics_frame.disconnect(watch_fade)
		return
	await H.ticks(12)
	var body_id := S.server.mobs.body_of(g_id)
	var body := S.server.mobs.body_node(body_id)
	check(body_id >= 1 and body is LootContainer and body.get_parent() == _g1 and (body as LootContainer).inventory != null
		and not (body as LootContainer).inventory.items().is_empty(),
		"S4.3: the dead gunner is a lootable body on the server (body id %d, holding %d stacks)"
			% [body_id, (body as LootContainer).inventory.items().size() if body is LootContainer and (body as LootContainer).inventory != null else -1])
	var run_a: RaidRun = (S.server.peers[a_id] as NetServer.Peer).run
	var run_b: RaidRun = (S.server.peers[b_id] as NetServer.Peer).run
	check(_g1.killer() == av_a and run_a.kill_xp == GUNNER_XP and run_a.stats.total_kills() == 1,
		"S4.3: the killing hit was A's, and A's run got the kill and its %d XP (kill XP %d, kills %d)" % [GUNNER_XP, run_a.kill_xp, run_a.stats.total_kills()])
	check(run_b.kill_xp == 0 and run_b.stats.total_kills() == 0, "S4.3: B's run got nothing (kill XP %d, kills %d)" % [run_b.kill_xp, run_b.stats.total_kills()])
	var gones := _gones(A.client, g_id, NetEvent.NS_MOB)
	var gone_t := int(gones[0][1]) if gones.size() == 1 else -1
	var listed := _snaps_listing(A.client, 5, g_id)
	var after := listed.filter(func(s: Array) -> bool: return int(s[0]) >= gone_t)
	var bodies := _snaps_listing(A.client, 6, body_id)
	var body_ok := not bodies.is_empty()
	var truth := H.body_truth(g_id) # a body lies where its mob is (it may still slide or fall just after death)
	for s: Array in bodies:
		for e: Array in s[6]:
			if int(e[0]) == body_id:
				var tr: Dictionary = truth.call(int(s[0]))
				body_ok = body_ok and int(e[1]) == NetMobs.Kind.GUNNER and not tr.is_empty() and (e[2] as Vector2).distance_to(tr.pos) < 0.01
	var first_body := int(bodies[0][0]) if not bodies.is_empty() else -1
	var throttle := _throttle_stat(a_id, ENetPacketPeer.PEER_PACKET_THROTTLE)
	var decel := _throttle_stat(a_id, ENetPacketPeer.PEER_PACKET_THROTTLE_DECELERATION)
	var accel := _throttle_stat(a_id, ENetPacketPeer.PEER_PACKET_THROTTLE_ACCELERATION)
	var interval := _throttle_stat(a_id, ENetPacketPeer.PEER_PACKET_THROTTLE_INTERVAL)
	check(decel == 0 and accel == NetRaid.THROTTLE_ACCELERATION and interval == NetRaid.THROTTLE_INTERVAL_MS,
		"N1: the server's ENet peer for A has the throttle off as applied: deceleration %d (0), acceleration %d, interval %d ms (ENet's defaults)"
			% [decel, accel, interval])
	check(throttle == ENetPacketPeer.PACKET_THROTTLE_SCALE,
		"N1: the server's ENet packet throttle toward A held at %d/%d through A's fire: no unreliable snapshot was dropped by the sender"
			% [throttle, ENetPacketPeer.PACKET_THROTTLE_SCALE])
	check(not listed.is_empty() and gones.size() == 1 and after.is_empty() and body_ok and first_body == gone_t
		and A.client.bodies.has(body_id) and not A.client.mobs.has(g_id),
		"S4.3: A saw the gunner's mob entry (%d snapshots), one GONE in the mob namespace at its death (tick %d), and its body entry [id, GUNNER, position] from that snapshot on (first at %d; %d snapshots, %s)"
			% [listed.size(), gone_t, first_body, bodies.size(), "positions right" if body_ok else "a wrong field"])
	await H.ticks(NetClient.INTERP_DELAY_TICKS as int + 8)
	physics_frame.disconnect(watch_fade)
	var bp: MobPuppet = A.client.body_puppets.get(body_id)
	check(not A.client.mob_puppets.has(g_id) and bp != null and bp.dead and bp.kind == NetMobs.Kind.GUNNER
		and bp.global_position.distance_to(_g1.global_position) < 2.0 and not bp.is_in_group(&"damageable"),
		"D2: after the GONE A draws no puppet for mob %d and a static dead-look body puppet for body %d at the body's position" % [g_id, body_id])
	check(int(fade.frames) <= 1 and not A.client.fading.has(fade_key),
		"#516: a death is no fade: A's gunner puppet went at once, its body entry beside it (faded %d frames, a fade is %d)"
			% [int(fade.frames), ceili(NetClient.GONE_FADE_SEC * Engine.physics_ticks_per_second)])


## D2: a client branch holds mob puppets, but no Mob and nothing that simulates: no CollisionObject2D, no physics
## processing, nothing in the damageable group.
func check_no_client_mob_logic() -> void:
	for c: NetRaid in [A, B]:
		var label := "A" if c == A else "B"
		var root := c.get_parent()
		var puppets := 0
		var bad := 0
		var stack: Array[Node] = [root]
		while not stack.is_empty():
			var n: Node = stack.pop_back()
			stack.append_array(n.get_children())
			if n is MobPuppet:
				puppets += 1
				if n.is_physics_processing() or n.is_in_group(&"damageable"):
					bad += 1
			if n is Mob or n.get_parent() is MobPuppet:
				bad += 1
		var mine := c.client.mob_puppets.size() + c.client.body_puppets.size()
		var fading := 0 # #516: a mob or body puppet fading out after its GONE is still a node in the branch
		for key: Vector2i in c.client.fading:
			fading += 1 if key.x == NetEvent.NS_MOB or key.x == NetEvent.NS_BODY else 0
		check(bad == 0 and puppets == mine + fading and mine > 0,
			"D2: %s's branch has %d mob and body puppets (%d fading), and no Mob node, collision or physics processing under them (%d violations)"
				% [label, puppets, fading, bad])


## S4.1: a gunner between A and B, both lit toward it, engages and damages the nearer avatar.
func scenario_nearer_of_two() -> void:
	print("-- nearer_of_two")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	if not check(await _walk_b_to(B_X), "fixture: B walked right to x %.0f" % av_b.global_position.x):
		_abort = true
		return
	av_a.hp = av_a.max_hp
	av_b.hp = av_b.max_hp
	A.client.input_override.aim = 0.0 # both lights point at the gunner between them
	B.client.input_override.aim = PI
	await H.ticks(6)
	var g := _gunner(1)
	var g_id := S.server.mobs.id_of(g)
	var first: Player = g.targets[0] if not g.targets.is_empty() else null
	var near := av_b if first == av_a else av_a
	var far := av_a if near == av_b else av_b
	var near_name := "A" if near == av_a else "B"
	var x := near.global_position.x + (NEAR_GAP if near == av_a else -NEAR_GAP)
	var hp_near := near.hp
	var hp_far := far.hp
	var near_c := A.client if near == av_a else B.client
	var t0 := S.server.tick
	_use(g, x, signf(near.global_position.x - x))
	await physics_frame
	var lit := true
	for p: Player in [av_a, av_b]:
		var light_at := p.global_position + p.shoulder_local()
		var reach := Mob.notice_range_for(g.notice_range, p.flashlight_on, Vector2.from_angle(p.aim_angle), g.eye_global() - light_at)
		lit = lit and reach > g.eye_global().distance_to(light_at) + 20.0
	check(first != null and g.targets.size() == 2 and lit,
		"fixture: the gunner's candidates are both avatars (first registered: %s), and both are well inside its lit notice range"
			% ("A" if first == av_a else "B"))
	var hit: bool = await H.wait(func() -> bool: return near.hp < hp_near, "the gunner to damage the nearer avatar", 8.0)
	var engaged := g.target
	g.process_mode = Node.PROCESS_MODE_DISABLED
	await H.wait(_no_mob_bullets, "the gunner's bullets to end")
	await H.ticks(6)
	var dmg := _events(near_c, NetEvent.DAMAGE).filter(func(e: Array) -> bool: return int(e[1]) >= t0)
	check(hit and engaged == near and far.hp == hp_far and is_equal_approx(near.hp, hp_near - floorf((hp_near - near.hp) / g.bullet_damage) * g.bullet_damage),
		"S4.1: the gunner engaged and damaged the nearer avatar %s (%.0f px; HP %.0f -> %.0f, %.0f per bullet), not the first registered, and the farther one kept %.0f HP"
			% [near_name, NEAR_GAP, hp_near, near.hp, g.bullet_damage, hp_far])
	check(not dmg.is_empty() and dmg.all(func(e: Array) -> bool: return e.size() == 4) and not _mob_spawns(near_c, g_id).is_empty(),
		"S4.1: %s's client got %d DAMAGE events (amount and direction only) and the gunner's shots as spawns naming mob %d"
			% [near_name, dmg.size(), g_id])
	# D2: the engaged client draws it: a puppet of the right kind at the server position (parked, so interpolation has
	# caught up), and each shot as a cosmetic bullet naming the mob, never its own.
	var pup: MobPuppet = near_c.mob_puppets.get(g_id)
	check(pup != null and pup.kind == NetMobs.Kind.GUNNER and not pup.dead and pup.global_position.distance_to(g.global_position) < 2.0,
		"D2: %s's client draws mob %d as a GUNNER puppet at its server position (off by %.2f px)"
			% [near_name, g_id, pup.global_position.distance_to(g.global_position) if pup != null else -1.0])
	var shots_drawn := near_c.cosmetic_log.filter(func(r: Dictionary) -> bool:
		return int(r.shooter_ns) == NetEvent.NS_MOB and int(r.shooter) == g_id and int(r.kind) == NetEvent.PROJ_BULLET and not bool(r.predicted))
	check(not shots_drawn.is_empty() and shots_drawn.all(func(r: Dictionary) -> bool: return bool(r.snapped) and int(r.id) > 0),
		"D2: %s's client drew %d cosmetic bullets for the gunner's shots (a mob's spawn is never the own shot)" % [near_name, shots_drawn.size()])


## S4.2: a gunner outside A's sight shoots B, then B kills it; neither the mob nor its body leaks to A.
func scenario_hidden_shooter() -> void:
	print("-- hidden_shooter")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	av_b.hp = av_b.max_hp
	B.client.input_override.aim = 0.0 # toward the gunner
	await H.ticks(6)
	var g := _gunner(2)
	var g_id := S.server.mobs.id_of(g)
	var bullets0 := S.server.bullets
	var sounds0 := A.client.sound_log.size()
	var run_b: RaidRun = (S.server.peers[b_id] as NetServer.Peer).run
	var xp_b := run_b.kill_xp
	_use(g, HIDDEN_X, -1.0)
	# A parked roster mob may have been in A's sight where it spawned: moved out of it, it gets A one GONE at the next
	# snapshot, the notice itself, before the interval opens (it cannot fire for 0.55 s: reaction and draw time).
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var opening := _gones(A.client, g_id, NetEvent.NS_MOB)
	check(opening.size() <= 1 and (opening.is_empty() or int(opening[0][1]) < t0) and S.server.bullets == bullets0,
		"fixture: the gunner, moved out of A's sight, has not fired and is known to A no more (%d GONE before tick %d)" % [opening.size(), t0])
	var seen := {"hidden": true, "ticks": 0} # a lambda captures locals by value: share a Dictionary
	var watch := func() -> void:
		var rect := NetServer.sight_rect(av_a)
		var pts := g.fog_sample_points()
		pts.append_array(NetMobs.body_points(g.global_position))
		for pt in pts:
			if rect.has_point(pt):
				seen.hidden = false
		if S.server.mob_relevant(a_id, g_id):
			seen.hidden = false
		seen.ticks = int(seen.ticks) + 1
	physics_frame.connect(watch)
	var entered := func() -> bool:
		if S.server.bullets - bullets0 < 3:
			return false
		for e: Array in _events(A.client, NetEvent.BULLET_ENTER):
			if int(e[2]) > bullets0:
				return true
		return false
	var shot: bool = await H.wait(entered, "the hidden gunner's shots (3) and a BULLET_ENTER at A", 10.0)
	g.take_damage(10000.0, Vector2.LEFT, g.damage_center(), av_b)
	await H.wait(_no_mob_bullets, "the hidden gunner's bullets to end")
	await H.ticks(12)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var body_id := S.server.mobs.body_of(g_id)
	var shots := S.server.bullets - bullets0
	check(shot and bool(seen.hidden) and g.state == Mob.State.DEAD and body_id >= 1,
		"fixture: the gunner (x %.0f, outside A's N13 rect at every one of %d ticks) fired %d shots at B, then died as body %d"
			% [g.global_position.x, int(seen.ticks), shots, body_id])
	check(run_b.kill_xp - xp_b == GUNNER_XP, "S4.3: B's killing hit credited B's run with %d XP" % GUNNER_XP)
	# B sees the gunner: its entries, its shots named, its GONE at death, its body.
	var b_spawns := _mob_spawns(B.client, g_id)
	check(not _snaps_listing(B.client, 5, g_id).is_empty() and b_spawns.size() == shots
		and b_spawns.all(func(e: Array) -> bool: return NetEvent.projectile_kind(e) == NetEvent.PROJ_BULLET)
		and _gones(B.client, g_id, NetEvent.NS_MOB).size() == 1 and not _snaps_listing(B.client, 6, body_id).is_empty(),
		"B, who sees the gunner, got its mob entries, a BULLET_SPAWN naming mob %d for each of its %d shots, one mob GONE at its death and its body entry"
			% [g_id, shots])
	# A does not: its bullets enter A's view with no shooter, and its shots are heard as cues.
	var enters := _events(A.client, NetEvent.BULLET_ENTER).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var spawns_at_a := _events(A.client, NetEvent.BULLET_SPAWN).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var cues := _events(A.client, NetEvent.SOUND).filter(func(e: Array) -> bool:
		return int(e[1]) >= t0 and int(e[1]) <= t1 and int(e[2]) == NetEvent.GUNSHOT and e.size() == 4)
	check(not enters.is_empty() and enters.all(func(e: Array) -> bool: return e.size() == 5) and spawns_at_a.is_empty(),
		"S4.2: the hidden gunner's bullets reached A only as %d BULLET_ENTERs [kind, tick, bullet id, position, velocity], never a spawn" % enters.size())
	check(cues.size() == shots and A.client.sound_log.size() - sounds0 >= shots,
		"S4.2: A heard each of the %d hidden shots as a GUNSHOT cue with no entity id (%d cues)" % [shots, cues.size()])
	for which: Array in [["the mob", NetEvent.NS_MOB, g_id, H.mob_truth(g_id)], ["its body", NetEvent.NS_BODY, body_id,
			H.body_truth(g_id)]]:
		_check_no_leaks("S4.2 (%s)" % which[0], int(which[1]), int(which[2]), which[3], t0, t1)
	print("INFO: N7a container contents: N/A in D1 (a body entry carries no contents; looting is S5)")


## The server's captain, or null.
func _captain() -> Captain:
	for e: Array in H.mob_spawns:
		if e[0] is Captain:
			return e[0]
	return null


## The server's stalker, or null.
func _stalker() -> Stalker:
	for e: Array in H.mob_spawns:
		if e[0] is Stalker:
			return e[0]
	return null


## The newest mob entry for `id` that client `c` received in a snapshot after server tick `after`, or [].
func _last_entry(c: NetClient, id: int, after: int) -> Array:
	var found := []
	for s: Array in c.snapshot_log:
		if int(s[0]) > after and s.size() > 5:
			for e: Array in s[5]:
				if int(e[0]) == id:
					found = e
	return found


## Client `c`'s map-wide BOSS_ROAR cues.
func _roars(c: NetClient) -> Array:
	return _events(c, NetEvent.SOUND).filter(func(e: Array) -> bool: return e.size() == 3 and int(e[2]) == NetEvent.BOSS_ROAR)


## The kind and position of client `c`'s newest entry for mob `id` after `after`, and of its puppet, against where the
## server mob `m` stands: true when the entry and puppet are of `kind`, live, and there.
func _drawn_as(c: NetClient, id: int, after: int, m: Mob, kind: int) -> bool:
	var e := _last_entry(c, id, after)
	var pup: MobPuppet = c.mob_puppets.get(id)
	return not e.is_empty() and int(NetMobs.unpack(int(e[1])).kind) == kind and (e[2] as Vector2).distance_to(m.global_position) < 0.01 \
		and pup != null and pup.kind == kind and not pup.dead and pup.global_position.distance_to(m.global_position) < 2.0


## D3: the captain (parked in its lair) moved into A's sight reaches A as a CAPTAIN entry and puppet; moved back, A gets
## its GONE.
func scenario_captain_in_sight() -> void:
	print("-- captain_in_sight")
	if _abort:
		return
	var c := _captain()
	if not check(c != null, "fixture: the server has a captain"):
		return
	var cid := S.server.mobs.id_of(c)
	var lair_at := c.global_position
	var t0 := S.server.tick
	c.global_position = Vector2(H.avatar(a_id).global_position.x + IN_SIGHT_GAP, floor_y - 1.0)
	var listed: bool = await H.wait(func() -> bool: return not _last_entry(A.client, cid, t0).is_empty(), "A to get the captain's entry", 3.0)
	await H.ticks(NetClient.INTERP_DELAY_TICKS as int + 8)
	check(listed and _drawn_as(A.client, cid, t0, c, NetMobs.Kind.CAPTAIN),
		"D3: the captain in A's sight reaches A as a CAPTAIN entry [id %d, bits, position] and A draws a CAPTAIN puppet there" % cid)
	var g0 := _gones(A.client, cid, NetEvent.NS_MOB).size()
	c.global_position = lair_at
	var gone: bool = await H.wait(func() -> bool: return _gones(A.client, cid, NetEvent.NS_MOB).size() > g0, "the captain's GONE at A", 3.0)
	check(gone and not A.client.mob_puppets.has(cid), "D3: back in its lair, out of A's sight, the captain gets A a GONE in the mob namespace and its puppet goes")


## D3: out of A's sight, the captain enters phase 2: its vent crawlers are server mobs with every avatar as a candidate,
## its roar reaches A and B as a map-wide cue, and nothing in A's payloads gives the captain away (S4.2).
func scenario_captain_vents() -> void:
	print("-- captain_vents")
	if _abort:
		return
	var c := _captain()
	if c == null:
		return
	var cid := S.server.mobs.id_of(c)
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var n0 := S.server.mobs.count()
	var roars_a := _roars(A.client).size()
	var roars_b := _roars(B.client).size()
	var seen := {"hidden": true, "ticks": 0, "vents": {}}
	var watch := func() -> void:
		var rect := NetServer.sight_rect(av_a)
		for pt in c.fog_sample_points():
			if rect.has_point(pt):
				seen.hidden = false
		if S.server.mob_relevant(a_id, cid):
			seen.hidden = false
		seen.ticks = int(seen.ticks) + 1
		for v: Crawler in c.vent_crawlers(): # S4.2 (d): each vent crawler, from its first tick
			var vid := S.server.mobs.id_of(v)
			if vid > 0 and (S.server.mob_relevant(a_id, vid) or _truth_points(av_a, v.fog_sample_points()).has(true)):
				seen.vents[vid] = true
	physics_frame.connect(watch)
	c.take_damage((c.hp - c.max_hp * 0.5) / (1.0 - c.soak), Vector2.LEFT, c.damage_center(), null) # to half HP: phase 2
	var phase := c.phase
	c.process_mode = Node.PROCESS_MODE_INHERIT
	var vented: bool = await H.wait(func() -> bool: return c.vent_crawlers().size() >= Captain.VENT_WAVE, "the captain's first vent wave", 3.0)
	c.process_mode = Node.PROCESS_MODE_DISABLED
	var crawlers: Array[Crawler] = c.vent_crawlers().duplicate()
	for v in crawlers:
		v.process_mode = Node.PROCESS_MODE_DISABLED
	await H.ticks(60) # a second of S4.2 interval after the roar
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var ids_ok := vented and crawlers.size() == Captain.VENT_WAVE and S.server.mobs.count() == n0 + Captain.VENT_WAVE
	for i in crawlers.size():
		var v := crawlers[i]
		var vid := S.server.mobs.id_of(v)
		ids_ok = ids_ok and vid == n0 + 1 + i and S.server.mobs.mob(vid) == v and NetMobs.kind_of(v) == NetMobs.Kind.CRAWLER \
			and v.targets.size() == 2 and v.targets.has(av_a) and v.targets.has(av_b)
	check(phase == 2 and ids_ok,
		"D3: in phase %d the captain's vents put out %d crawlers, each a server mob with the next ids (%d..%d, mob namespace), drawn as a CRAWLER, with both avatars as candidates"
			% [phase, crawlers.size(), n0 + 1, n0 + crawlers.size()])
	var new_a := _roars(A.client).slice(roars_a)
	var new_b := _roars(B.client).slice(roars_b)
	var logged := A.client.sound_log.filter(func(r: Array) -> bool: return int(r[1]) == NetEvent.BOSS_ROAR and r[2] == null)
	check(bool(seen.hidden) and new_a.size() == 1 and new_b.size() == 1 and NetEvent.valid(new_a[0]) and not logged.is_empty(),
		"D3: the captain (out of A's sight at all %d ticks) roared at phase 2, and A and B each got one map-wide cue [SOUND, tick, BOSS_ROAR], no position or id (A played it flat)"
			% int(seen.ticks))
	_check_no_leaks("S4.2 (the captain)", NetEvent.NS_MOB, cid, H.mob_truth(cid), t0, t1)
	for v in crawlers: # S4.2 (d)
		var vid := S.server.mobs.id_of(v)
		var hist: Dictionary = S.server.mobs.history.get(vid, {})
		var v0: int = hist.keys().min() if not hist.is_empty() else t1
		check(not (seen.vents as Dictionary).has(vid) and v0 < t1,
			"fixture: vent crawler %d was out of A's sight from its first recorded tick %d to %d" % [vid, v0, t1])
		_check_no_leaks("S4.2 (d) (vent crawler %d)" % vid, NetEvent.NS_MOB, vid, H.mob_truth(vid), v0, t1, false)


## D3: the stalker. Its server-side player_sees reads every live avatar; in the vents it is in no payload to A even
## inside A's sight (S4.2); out of the vents and in A's sight A gets its entry; slipping into the vents gets A a GONE.
func scenario_stalker() -> void:
	print("-- stalker")
	if _abort:
		return
	var s := _stalker()
	if not check(s != null, "fixture: the server has the forced stalker"):
		return
	var sid := S.server.mobs.id_of(s)
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var eye_a := av_a.global_position + av_a.shoulder_local()
	var eye_b := av_b.global_position + av_b.shoulder_local()
	var reach := Stalker.PLAYER_SIGHT
	# player_sees (the no-fog branch): a point only A sees, one only B sees, one neither does.
	var only_a := Vector2.INF
	for dx in range(0, 240, 8):
		var p := eye_a - Vector2(dx, 0)
		if p.distance_to(eye_b) > reach + 8.0 and S.server.point_in_sight(a_id, p):
			only_a = p
			break
	var only_b := eye_b + Vector2(250, 0)
	var neither := eye_b + Vector2(0, -2.0 * reach)
	check(only_a != Vector2.INF and only_b.distance_to(eye_a) > reach + 8.0 and s.targets.has(av_a) and s.targets.has(av_b)
		and s.player_sees(only_a) and s.player_sees(only_b) and not s.player_sees(neither),
		"D3: the server stalker's player_sees reads every live avatar's eye (a clear ray within %.0f px): it sees %s only A sees and %s only B sees, and not %s"
			% [reach, only_a, only_b, neither])
	# Into the vents: from the far end of the spawn floor, toward a noise on another storey out of everyone's sight.
	var p_out := Vector2(STALKER_OUT_X, floor_y - 1.0)
	var p_in := Vector2(av_a.global_position.x + IN_SIGHT_GAP, floor_y - 1.0)
	var rect_a := NetServer.sight_rect(av_a)
	var emerge := Vector2.INF
	for sp: Vector2 in s.spots:
		if sp.distance_to(eye_a) > reach + 32.0 and sp.distance_to(eye_b) > reach + 32.0 and absf(sp.y - floor_y) > Stalker.STOREY_DY + 8.0 \
				and not rect_a.has_point(sp) and (emerge == Vector2.INF or sp.distance_to(p_out) < emerge.distance_to(p_out)):
			emerge = sp
	if not check(emerge != Vector2.INF and p_out.distance_to(eye_a) > reach + 32.0 and p_out.distance_to(eye_b) > reach + 32.0
			and not rect_a.has_point(p_out), "fixture: the stalker starts at %s, out of A's sight and out of both avatars' reach, toward roam spot %s on another storey" % [p_out, emerge]):
		return
	s.global_position = p_out
	s.velocity = Vector2.ZERO
	s.process_mode = Node.PROCESS_MODE_INHERIT
	s.hear(emerge)
	var vented: bool = await H.wait(s.is_venting, "the stalker to slip into the vents", 3.0)
	s.global_position = p_in # in the vents, but standing in A's sight: only the venting rule keeps it from A
	var t0 := S.server.tick + 1
	var rec := {"venting": {}, "relevant": false, "in_sight": true}
	var watch := func() -> void:
		rec.venting[S.server.tick + 1] = s.is_venting() # the state the coming tick's snapshot reads
		if s.is_venting():
			if S.server.mob_relevant(a_id, sid):
				rec.relevant = true
			var any := false
			for pt in s.fog_sample_points():
				any = any or S.server.point_in_sight(a_id, pt)
			rec.in_sight = bool(rec.in_sight) and any
	physics_frame.connect(watch)
	var out: bool = await H.wait(func() -> bool: return not s.is_venting(), "the stalker to come out of the vents", 6.0)
	s.process_mode = Node.PROCESS_MODE_DISABLED
	physics_frame.disconnect(watch)
	var t1 := t0
	for t: int in rec.venting:
		if rec.venting[t]:
			t1 = maxi(t1, t)
	t1 -= 1
	check(vented and out and not bool(rec.relevant) and bool(rec.in_sight) and t1 > t0 + NetServer.SNAPSHOT_EVERY * 4,
		"D3: the stalker was in the vents at ticks %d-%d, its sight points in A's sight at every one, and mob_relevant kept it from A" % [t0, t1])
	_check_no_leaks("S4.2 (the venting stalker)", NetEvent.NS_MOB, sid, H.mob_truth(sid), t0, t1, false)
	check(s.global_position.distance_to(emerge) < 1.0 and not S.server.mob_relevant(a_id, sid),
		"D3: it came out of the vents at %s, out of A's sight" % s.global_position)
	# Out of the vents and in sight: A gets its entry.
	var t2 := S.server.tick
	s.global_position = p_in
	var listed: bool = await H.wait(func() -> bool: return not _last_entry(A.client, sid, t2).is_empty(), "A to get the stalker's entry", 3.0)
	await H.ticks(NetClient.INTERP_DELAY_TICKS as int + 8)
	check(listed and _drawn_as(A.client, sid, t2, s, NetMobs.Kind.STALKER),
		"D3: out of the vents and in A's sight, the stalker reaches A as a STALKER entry [id %d, bits, position] and A draws a STALKER puppet there" % sid)
	# Slipping into the vents in A's sight: a GONE.
	var g0 := _gones(A.client, sid, NetEvent.NS_MOB).size()
	s.mode = Stalker.Mode.VENT
	var gone: bool = await H.wait(func() -> bool: return _gones(A.client, sid, NetEvent.NS_MOB).size() > g0, "the stalker's GONE at A", 3.0)
	check(gone and not A.client.mob_puppets.has(sid), "D3: slipping into the vents in A's sight, the stalker gets A a GONE in the mob namespace and its puppet goes")
	s.mode = Stalker.Mode.PROWL
	s.global_position = emerge


## D3: a forced surge on the server spawns single player's crawlers (positions and loot seeds) for the same origin, as
## server mobs with both avatars as candidates.
func scenario_surge() -> void:
	print("-- surge")
	if _abort:
		return
	if not check(S.events != null, "fixture: the server runs the raid's events"):
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var n0 := S.server.mobs.count()
	var got := {"at": [], "origin": Vector2.INF}
	var on_surge := func(at: Array) -> void:
		got.at = at.duplicate()
		got.origin = S.surge_origin()
		for id in range(n0 + 1, S.server.mobs.count() + 1): # parked as they appear
			S.server.mobs.mob(id).process_mode = Node.PROCESS_MODE_DISABLED
	S.events.surge_spawned.connect(on_surge, CONNECT_ONE_SHOT)
	S.events.force(RaidEvents.Kind.SURGE)
	var spawned: bool = await H.wait(func() -> bool: return not (got.at as Array).is_empty(), "the server's surge", RaidEvents.SURGE_WARNING + 3.0)
	var server_side := []
	var mobs_ok := spawned
	for id in range(n0 + 1, S.server.mobs.count() + 1):
		var m := S.server.mobs.mob(id)
		mobs_ok = mobs_ok and m is Crawler and not (m as Crawler).is_swarm and m.targets.size() == 2 and m.targets.has(av_a) and m.targets.has(av_b)
		server_side.append([m.global_position, (m as Crawler).loot_seed if m is Crawler else -1])
	var offline: Array = await _offline_surge(got.origin, S.level.loot_seed)
	var positions := []
	for e: Array in offline:
		positions.append(e[0])
	print("INFO: surge around %s: server %s, offline %s" % [got.origin, server_side, offline])
	check(spawned and offline.size() == RaidEvents.SURGE_COUNT and server_side == offline and got.at == positions,
		"D3: a forced surge spawned %d crawlers on the server at single player's positions with its loot seeds, for the same origin %s"
			% [server_side.size(), got.origin])
	check(mobs_ok and S.server.mobs.count() == n0 + RaidEvents.SURGE_COUNT,
		"D3: the surge's crawlers are server mobs (ids %d..%d, mob namespace) with both avatars as candidates" % [n0 + 1, S.server.mobs.count()])
	# S4.2 (d): the surge's spots are out of sight of the first live avatar only; each crawler out of A's sight leaks nothing.
	var recs := {}
	var watches := []
	for id in range(n0 + 1, S.server.mobs.count() + 1):
		recs[id] = {"hidden": true, "ticks": 0}
		watches.append(_hidden_watch(id, recs[id]))
		physics_frame.connect(watches[-1])
	await H.ticks(45)
	for w: Callable in watches:
		physics_frame.disconnect(w)
	var t1 := S.server.tick
	var hidden_ids := []
	for id: int in recs:
		if bool(recs[id].hidden):
			hidden_ids.append(id)
	check(not hidden_ids.is_empty(), "fixture: %d of the %d surge crawlers stayed out of A's sight (origin %s: the first live avatar's)"
		% [hidden_ids.size(), recs.size(), got.origin])
	for id: int in hidden_ids:
		var hist: Dictionary = S.server.mobs.history.get(id, {})
		var v0: int = hist.keys().min() if not hist.is_empty() else t1
		_check_no_leaks("S4.2 (d) (surge crawler %d)" % id, NetEvent.NS_MOB, id, H.mob_truth(id), v0, t1, false)


## Is `pt` in `av`'s sight by the N13 rule itself (the ground truth the server's point_in_sight must agree with, read
## afresh rather than from the server's per-snapshot eye cache)? Inside the sight rect around its shoulder eye, and the
## segment from that eye to `pt` clear of LineOfSight.MASK.
func _truth_sees(av: Player, pt: Vector2) -> bool:
	if not NetServer.sight_rect(av).has_point(pt):
		return false
	var q := PhysicsRayQueryParameters2D.create(av.global_position + av.shoulder_local(), pt, LineOfSight.MASK)
	return av.get_world_2d().direct_space_state.intersect_ray(q).is_empty()


## _truth_sees for each of `pts`, in order.
func _truth_points(av: Player, pts: PackedVector2Array) -> Array:
	var out := []
	for pt in pts:
		out.append(_truth_sees(av, pt))
	return out


## Moves every other live roster mob standing within CLEAR_PX of x `x` on the spawn room's floor PARK_AWAY, so a
## scenario's mob at A's sight boundary overlaps nothing A sees (a visible mob standing inside a hidden one's hitbox would
## put a position there in A's payloads: a false leak).
func _clear_spot(x: float, keep: Mob) -> void:
	for e: Array in H.mob_spawns:
		var m: Mob = e[0]
		if m != keep and is_instance_valid(m) and m.state != Mob.State.DEAD and absf(m.global_position.x - x) < CLEAR_PX \
				and absf(m.global_position.y - floor_y) < CLEAR_PX:
			print("  moved roster mob %d away from x %.0f (it stood at %s)" % [S.server.mobs.id_of(m), x, m.global_position])
			m.global_position += PARK_AWAY


## A new gunner under the server's Mobs node (registered like any spawned mob), parked at `at`.
func _parked_gunner(at: Vector2) -> Mob:
	var m: Mob = MobSpawner.MOB_SCENE.instantiate()
	m.process_mode = Node.PROCESS_MODE_DISABLED
	S.mobs_node.add_child(m)
	m.global_position = at
	return m


## A watch for an S4.2 interval: each physics frame it records whether mob `id` (live: its sample points; `body_too`:
## also its body's points) was anywhere in A's sight by the truth (_truth_sees) or by the server (mob_relevant). Connect
## it to physics_frame; `rec.hidden` stays true while neither ever saw it.
func _hidden_watch(id: int, rec: Dictionary, body_too := false) -> Callable:
	var av_a := H.avatar(a_id)
	return func() -> void:
		var m := S.server.mobs.mob(id)
		if m == null:
			return
		var pts := PackedVector2Array()
		if m.state != Mob.State.DEAD:
			pts = m.fog_sample_points()
		if body_too:
			pts.append_array(NetMobs.body_points(m.global_position))
		if _truth_points(av_a, pts).has(true) or S.server.mob_relevant(a_id, id):
			rec.hidden = false
		rec.ticks = int(rec.ticks) + 1


## S4.2 (a): a gunner on A's sight boundary, some sample points in A's sight and some out: the server agrees with the
## truth that it is relevant and A gets its entry; moved a few px further, every point is out, the server agrees, A gets
## a GONE, and nothing leaks it.
func scenario_sight_boundary() -> void:
	print("-- sight_boundary")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	A.client.input_override.aim = 0.0
	await H.ticks(6)
	var g := _gunner(3)
	var gid := S.server.mobs.id_of(g)
	var edge := NetServer.sight_rect(av_a).end.x
	_clear_spot(edge, g)
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t_in := S.server.tick
	_use(g, edge + BOUNDARY_IN, -1.0)
	g.process_mode = Node.PROCESS_MODE_DISABLED
	var listed: bool = await H.wait(func() -> bool: return not _last_entry(A.client, gid, t_in).is_empty(),
		"A to list the gunner on its sight boundary", 3.0)
	var truth := _truth_points(av_a, g.fog_sample_points())
	check(truth.has(true) and truth.has(false),
		"fixture: at x %.1f, %.0f px past A's sight rect edge (x %.1f), the gunner's sample points are part in, part out of A's sight: %s"
			% [g.global_position.x, BOUNDARY_IN, edge, truth])
	check(listed and S.server.mob_relevant(a_id, gid),
		"S4.2 (a): one sample point in A's sight (truth) makes the gunner relevant on the server (mob_relevant), and A got its entry")
	var g0 := _gones(A.client, gid, NetEvent.NS_MOB).size()
	g.global_position.x = edge + BOUNDARY_OUT
	var gone: bool = await H.wait(func() -> bool: return _gones(A.client, gid, NetEvent.NS_MOB).size() > g0,
		"the boundary gunner's GONE at A", 3.0)
	var gones := _gones(A.client, gid, NetEvent.NS_MOB)
	var t0 := int(gones[-1][1]) + 1 if gone else S.server.tick
	var rec := {"agree": true, "out": true, "ticks": 0}
	var watch := func() -> void:
		var tr := _truth_points(av_a, g.fog_sample_points())
		rec.out = bool(rec.out) and not tr.has(true)
		rec.agree = bool(rec.agree) and S.server.mob_relevant(a_id, gid) == tr.has(true)
		rec.ticks = int(rec.ticks) + 1
	physics_frame.connect(watch)
	await H.ticks(45)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	check(gone and bool(rec.out) and bool(rec.agree),
		"S4.2 (a): %.0f px past the edge every sample point is out of A's sight (truth) at all %d ticks, the server agrees (not relevant), and A got one GONE in the mob namespace"
			% [BOUNDARY_OUT, int(rec.ticks)])
	_check_no_leaks("S4.2 (a mob just past A's sight boundary)", NetEvent.NS_MOB, gid, H.mob_truth(gid), t0, t1, false)


## S4.2 (b), the F1 muzzle rule for a mob: a gunner just past A's sight boundary, whose muzzle (12 px ahead of its
## shoulder) is inside A's sight, shoots B. Its bullets reach A only as BULLET_ENTERs, none within its hitbox + 2 px, the
## first once clear of it; nothing leaks it.
func scenario_muzzle_rule() -> void:
	print("-- muzzle_rule")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	av_b.hp = av_b.max_hp
	B.client.input_override.aim = 0.0 # lit toward the gunner
	await H.ticks(6)
	var g := _gunner(4)
	var gid := S.server.mobs.id_of(g)
	var rect := NetServer.sight_rect(av_a)
	_clear_spot(rect.end.x, g)
	var bullets0 := S.server.bullets
	_use(g, rect.end.x + BOUNDARY_OUT, -1.0)
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var rec := {"hidden": true, "ticks": 0}
	var watch := _hidden_watch(gid, rec)
	physics_frame.connect(watch)
	var entered := func() -> bool:
		if S.server.bullets - bullets0 < 3:
			return false
		for e: Array in _events(A.client, NetEvent.BULLET_ENTER):
			if int(e[2]) > bullets0:
				return true
		return false
	var shot: bool = await H.wait(entered, "the boundary gunner's shots (3) and a BULLET_ENTER at A", 10.0)
	g.process_mode = Node.PROCESS_MODE_DISABLED
	await H.wait(_no_mob_bullets, "the boundary gunner's bullets to end")
	await H.ticks(6)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var spawns_b := _mob_spawns(B.client, gid).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var muzzles_in := spawns_b.filter(func(e: Array) -> bool: return rect.has_point(e[5]))
	check(shot and bool(rec.hidden) and not spawns_b.is_empty() and muzzles_in.size() == spawns_b.size(),
		"fixture: the gunner (every sample point out of A's sight at all %d ticks) fired %d shots, each from a muzzle inside A's sight rect (first at %s)"
			% [int(rec.ticks), spawns_b.size(), spawns_b[0][5] if not spawns_b.is_empty() else null])
	var truth := H.mob_truth(gid)
	var enters := _events(A.client, NetEvent.BULLET_ENTER).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var clear := not enters.is_empty()
	var nearest := INF
	for e: Array in enters:
		for t: int in [int(e[1]) - 1, int(e[1])]:
			var tr: Dictionary = truth.call(t)
			if tr.is_empty() or tr.has("dead"):
				clear = false
				continue
			var box: Rect2 = (tr.hitbox as Rect2).grow(NetServer.MUZZLE_MARGIN)
			clear = clear and not box.has_point(e[3])
			nearest = minf(nearest, (e[3] as Vector2).distance_to(tr.pos))
	var spawns_a := _events(A.client, NetEvent.BULLET_SPAWN).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	check(clear and spawns_a.is_empty(),
		"S4.2 (b) F1: the hidden gunner's bullets reached A as %d BULLET_ENTERs and no spawn, none within its hitbox + %.0f px (nearest %.1f px from its position)"
			% [enters.size(), NetServer.MUZZLE_MARGIN, nearest])
	_check_no_leaks("S4.2 (b) (a hidden gunner firing into A's sight)", NetEvent.NS_MOB, gid, truth, t0, t1)


## N1 fixture: each physics frame, after NetRaid's step and before the gunner's own _physics_process (the gunner is given
## a later processing priority), moves the gunner to the next of `spots` (round robin), as a mob that moves before it
## fires would. Three spots, so shots a whole number of frames apart still land on different ones.
class Mover extends Node:
	var m: Mob
	var spots: Array[Vector2] = []
	var i := 0

	func _physics_process(_delta: float) -> void:
		if is_instance_valid(m):
			i = (i + 1) % spots.size()
			m.global_position = spots[i]


## N1: a gunner that moves across A's sight boundary between the server's step and its own shot (every frame, by Mover)
## fires at B. Its spawn goes to A exactly when the server's record of where it stood at the spawn's tick (the truth) is
## in A's sight, and each snapshot lists it exactly when that record is: truth, snapshots and spawns agree.
func scenario_shot_timing() -> void:
	print("-- shot_timing")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	av_b.hp = av_b.max_hp
	B.client.input_override.aim = 0.0
	await H.ticks(6)
	var g := _gunner(5)
	var gid := S.server.mobs.id_of(g)
	var edge := NetServer.sight_rect(av_a).end.x
	var inside := Vector2(edge - SHOT_TIMING_IN, floor_y - 1.0)
	var outside := Vector2(edge + BOUNDARY_OUT, floor_y - 1.0)
	_clear_spot(edge, g)
	var mover := Mover.new()
	mover.m = g
	mover.spots = [outside, inside, inside]
	g.process_physics_priority = 1
	S.mobs_node.add_child(mover)
	var bullets0 := S.server.bullets
	_use(g, outside.x, -1.0)
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var fired: bool = await H.wait(func() -> bool: return S.server.bullets - bullets0 >= 4, "the moving gunner's shots (4)", 10.0)
	g.process_mode = Node.PROCESS_MODE_DISABLED
	mover.queue_free()
	g.process_physics_priority = 0
	await H.wait(_no_mob_bullets, "the moving gunner's bullets to end")
	await H.ticks(6)
	var t1 := S.server.tick
	g.global_position = outside
	var truth := H.mob_truth(gid)
	var seen_at := func(t: int) -> int: # 1: the truth at t is in A's sight, 0: out, -1: no truth
		var tr: Dictionary = truth.call(t)
		if tr.is_empty() or tr.has("dead"):
			return -1
		return 1 if _truth_points(av_a, Mob.fog_points_at(tr.pos)).has(true) else 0
	var spawns_b := _mob_spawns(B.client, gid).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var a_spawned := {}
	for e: Array in _mob_spawns(A.client, gid):
		a_spawned[int(e[2])] = int(e[1])
	var bad_spawns := []
	var both := [0, 0]
	for e: Array in spawns_b:
		var s: int = seen_at.call(int(e[1]))
		if s >= 0:
			both[s] += 1
		if s < 0 or (s == 1) != a_spawned.has(int(e[2])) or (a_spawned.has(int(e[2])) and a_spawned[int(e[2])] != int(e[1])):
			bad_spawns.append([int(e[2]), int(e[1]), s, a_spawned.get(int(e[2]), -1)])
	var bad_snaps := []
	var snaps := 0
	for s: Array in A.client.snapshot_log:
		var t := int(s[0])
		if t < t0 or t > t1:
			continue
		snaps += 1
		var listed := false
		for e: Array in s[5]:
			listed = listed or int(e[0]) == gid
		if int(seen_at.call(t)) != (1 if listed else 0):
			bad_snaps.append(t)
	for b: Array in bad_spawns.slice(0, 6):
		print("  shot timing: bullet %d stamped %d, truth in A's sight %d, A's spawn stamped %d" % b)
	check(fired and spawns_b.size() >= 4 and both[0] > 0 and both[1] > 0,
		"fixture: the gunner, moved across A's sight boundary every frame before it fires, fired %d shots: %d stamped where it stood in A's sight, %d out of it"
			% [spawns_b.size(), both[1], both[0]])
	check(bad_spawns.is_empty() and bad_snaps.is_empty() and snaps > 0,
		"N1: every one of its shots reached A as a spawn exactly when the server's record of where it stood at the spawn's tick is in A's sight, and each of A's %d snapshots listed it exactly then (%d spawns, %d snapshots disagree)"
			% [snaps, bad_spawns.size(), bad_snaps.size()])


## S4.2 (c), acid in a networked run: a spitter out of A's sight lobs acid at B (its globs reach A as BULLET_ENTERs of
## kind ACID with the spit gravity, its lobs as ACID cues, and nothing leaks it); in A's sight its lob reaches A as a
## spawn naming it, of kind ACID with the spit gravity, and A's client draws the glob under that gravity.
func scenario_acid() -> void:
	print("-- acid")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	av_a.hp = av_a.max_hp
	av_b.hp = av_b.max_hp
	A.client.input_override.aim = 0.0
	B.client.input_override.aim = 0.0 # lit toward the spitter
	await H.ticks(6)
	var sp: Spitter = MobSpawner.SPITTER_SCENE.instantiate()
	sp.process_mode = Node.PROCESS_MODE_DISABLED
	S.mobs_node.add_child(sp)
	var sid := S.server.mobs.id_of(sp)
	var g_acid := sp.spit_gravity
	var bullets0 := S.server.bullets
	var cosmetics0 := A.client.cosmetic_log.size()
	_use(sp, HIDDEN_X, -1.0)
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var rec := {"hidden": true, "ticks": 0}
	var watch := _hidden_watch(sid, rec)
	physics_frame.connect(watch)
	var acid_in := func() -> bool:
		for e: Array in _events(A.client, NetEvent.BULLET_ENTER):
			if int(e[2]) > bullets0 and NetEvent.projectile_kind(e) == NetEvent.PROJ_ACID:
				return true
		return false
	var entered: bool = await H.wait(acid_in, "a hidden spitter's glob to enter A's sight", 12.0)
	sp.process_mode = Node.PROCESS_MODE_DISABLED
	await H.wait(_no_mob_bullets, "the hidden spitter's globs to end")
	await H.ticks(6)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var lobs := _mob_spawns(B.client, sid).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	check(entered and bool(rec.hidden) and not lobs.is_empty(),
		"fixture: the spitter (x %.0f, out of A's sight at all %d ticks) lobbed %d globs at B" % [sp.global_position.x, int(rec.ticks), lobs.size()])
	var enters := _events(A.client, NetEvent.BULLET_ENTER).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var spawns_a := _events(A.client, NetEvent.BULLET_SPAWN).filter(func(e: Array) -> bool: return int(e[2]) > bullets0)
	var cues := _events(A.client, NetEvent.SOUND).filter(func(e: Array) -> bool:
		return int(e[1]) >= t0 and int(e[1]) <= t1 and int(e[2]) == NetEvent.ACID and e.size() == 4)
	var drawn := A.client.cosmetic_log.slice(cosmetics0).filter(func(r: Dictionary) -> bool:
		return bool(r.entered) and int(r.kind) == NetEvent.PROJ_ACID and is_equal_approx(float(r.gravity), g_acid))
	var acid_entry := func(e: Array) -> bool:
		return e.size() == 7 and NetEvent.valid(e) and NetEvent.projectile_kind(e) == NetEvent.PROJ_ACID \
			and is_equal_approx(NetEvent.gravity_of(e), g_acid)
	check(not enters.is_empty() and spawns_a.is_empty() and enters.all(acid_entry) and not drawn.is_empty(),
		"S4.2 (c): the hidden spitter's globs reached A only as %d BULLET_ENTERs [.., ACID, gravity %.0f], never a spawn, and A drew them under that gravity"
			% [enters.size(), g_acid])
	check(cues.size() == lobs.size() and cues.all(func(e: Array) -> bool: return NetEvent.valid(e)),
		"S4.2 (c): A heard each of the %d hidden lobs as a positional ACID cue with no entity id (%d cues)" % [lobs.size(), cues.size()])
	_check_no_leaks("S4.2 (c) (a hidden spitter's acid)", NetEvent.NS_MOB, sid, H.mob_truth(sid), t0, t1)
	# In A's sight: a spawn naming it.
	var bullets1 := S.server.bullets
	cosmetics0 = A.client.cosmetic_log.size()
	_use(sp, av_a.global_position.x + ACID_SEEN_GAP, -1.0)
	var spawned := func() -> bool:
		return _mob_spawns(A.client, sid).any(func(e: Array) -> bool: return int(e[2]) > bullets1)
	var seen: bool = await H.wait(spawned, "a seen spitter's lob to reach A as a spawn", 12.0)
	sp.process_mode = Node.PROCESS_MODE_DISABLED
	await H.wait(_no_mob_bullets, "the seen spitter's globs to end")
	await H.ticks(6)
	var shots := _mob_spawns(A.client, sid).filter(func(e: Array) -> bool: return int(e[2]) > bullets1)
	var acid_drawn := func(r: Dictionary) -> bool:
		return int(r.shooter_ns) == NetEvent.NS_MOB and int(r.shooter) == sid and int(r.kind) == NetEvent.PROJ_ACID \
			and is_equal_approx(float(r.gravity), g_acid)
	var drawn_seen := A.client.cosmetic_log.slice(cosmetics0).filter(acid_drawn)
	var acid_spawn := func(e: Array) -> bool:
		return e.size() == 10 and NetEvent.valid(e) and NetEvent.projectile_kind(e) == NetEvent.PROJ_ACID \
			and is_equal_approx(NetEvent.gravity_of(e), g_acid)
	check(seen and not shots.is_empty() and shots.all(acid_spawn) and not drawn_seen.is_empty(),
		"S4.2 (c): in A's sight the spitter's %d lobs reached A as spawns [.., mob %d, 0, origin, velocity, NS_MOB, ACID, gravity %.0f], drawn under that gravity"
			% [shots.size(), sid, g_acid])
	av_a.hp = av_a.max_hp
	av_b.hp = av_b.max_hp
	sp.queue_free() # gone from every snapshot: a GONE to whoever knew it


## S4.2 (e): a gunner just past A's sight boundary dies there (B's kill); its body, wider than it, has a point in A's
## sight. A gets the body entry and never the mob, and the leak check in the mob namespace reads the body's position as
## the body's (a dead mob is a body, not a hidden mob): no false leak.
func scenario_body_of_hidden_mob() -> void:
	print("-- body_of_hidden_mob")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	await H.ticks(6)
	var g := _gunner(6)
	var gid := S.server.mobs.id_of(g)
	var edge := NetServer.sight_rect(av_a).end.x
	_clear_spot(edge, g)
	_use(g, edge + BODY_GAP, -1.0)
	g.process_mode = Node.PROCESS_MODE_DISABLED
	await H.ticks(NetServer.SNAPSHOT_EVERY + 1)
	var t0 := S.server.tick
	var rec := {"hidden": true, "ticks": 0}
	var watch := _hidden_watch(gid, rec)
	physics_frame.connect(watch)
	await H.ticks(9)
	g.take_damage(10000.0, Vector2.LEFT, g.damage_center(), H.avatar(b_id))
	var body_id := S.server.mobs.body_of(gid)
	var t_dead := S.server.tick
	var body_listed := func() -> bool:
		return _snaps_listing(A.client, 6, body_id).any(func(s: Array) -> bool: return int(s[0]) > t_dead)
	var listed: bool = await H.wait(body_listed, "A to list the hidden gunner's body", 3.0)
	await H.ticks(12)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var body := S.server.mobs.body_node(body_id)
	var body_seen := body != null and _truth_points(av_a, NetMobs.body_points(body.global_position)).has(true)
	check(g.state == Mob.State.DEAD and body_id >= 1 and bool(rec.hidden) and body_seen,
		"fixture: the gunner (x %.1f, out of A's sight at all %d ticks it lived) died as body %d, one of whose points is in A's sight"
			% [g.global_position.x, int(rec.ticks), body_id])
	var mob_listed := _snaps_listing(A.client, 5, gid).filter(func(s: Array) -> bool: return int(s[0]) >= t0)
	var mob_gones := _gones(A.client, gid, NetEvent.NS_MOB).filter(func(e: Array) -> bool: return int(e[1]) >= t0)
	check(listed and A.client.bodies.has(body_id) and mob_listed.is_empty() and mob_gones.is_empty(),
		"S4.2 (e): A got body %d's entry, and never the mob's entry or a GONE for it" % body_id)
	_check_no_leaks("S4.2 (e) (a mob that died out of A's sight, its body in it)", NetEvent.NS_MOB, gid, H.mob_truth(gid), t0, t1,
		false)


## R4: A's snapshot over the budget drops the mob and body entries farthest from A first. Gunners A knows, a little
## way off, are dropped (each gets A a GONE in the mob namespace) when many nearer ones arrive; every snapshot stays
## within the budget and lists the nearest; once the near ones are gone, the far ones fit again and re-enter as from a
## re-sighting (the client's N11 ordering rule takes them back).
func scenario_snapshot_cut() -> void:
	print("-- snapshot_cut")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var ax := av_a.global_position.x
	var far: Array[int] = []
	for i in CUT_FAR:
		far.append(S.server.mobs.id_of(_parked_gunner(Vector2(ax + CUT_FAR_X + i * 16.0, floor_y - 1.0))))
	var t_far := S.server.tick
	var far_listed := func() -> bool:
		return far.all(func(id: int) -> bool: return not _last_entry(A.client, id, t_far).is_empty())
	var known: bool = await H.wait(far_listed, "A to list the far gunners", 3.0)
	var drops0 := S.server.snapshot_drops
	var t_near := S.server.tick
	var near: Array[Mob] = []
	for i in CUT_NEAR:
		near.append(_parked_gunner(Vector2(ax + CUT_NEAR_X + i * 4.0, floor_y - 1.0)))
	var gone_since := func(id: int) -> bool:
		return _gones(A.client, id, NetEvent.NS_MOB).any(func(e: Array) -> bool: return int(e[1]) > t_near)
	var far_gone := func() -> bool:
		return far.all(gone_since)
	var dropped: bool = await H.wait(far_gone, "a mob GONE at A for each far gunner", 3.0)
	await H.ticks(NetServer.SNAPSHOT_EVERY * 3)
	var cut := []
	for e: Array in _outbox(a_id):
		if e[1] == &"snapshot" and int(e[0]) > t_near:
			cut.append(e[2])
	var biggest := 0
	for snap: Array in cut:
		biggest = maxi(biggest, var_to_bytes(snap).size())
	var newest: Array = cut[-1] if not cut.is_empty() else []
	var listed := {}
	var listed_far := 0.0
	for li: int in [5, 6]:
		for e: Array in (newest[li] if not newest.is_empty() else []):
			listed[[li, int(e[0])]] = true
			listed_far = maxf(listed_far, av_a.global_position.distance_to(e[2]))
	var left_near := INF # the nearest relevant entry the cut left out
	for id in range(1, S.server.mobs.count() + 1):
		var m := S.server.mobs.mob(id)
		if m == null:
			continue
		if m.state != Mob.State.DEAD and S.server.mob_relevant(a_id, id) and not listed.has([5, id]):
			left_near = minf(left_near, av_a.global_position.distance_to(m.global_position))
		var bid := S.server.mobs.body_of(id)
		if bid > 0 and S.server.body_relevant(a_id, bid) and not listed.has([6, bid]):
			left_near = minf(left_near, av_a.global_position.distance_to(S.server.mobs.body_node(bid).global_position))
	check(known and not cut.is_empty() and biggest <= SNAPSHOT_BUDGET and S.server.snapshot_drops > drops0 and left_near < INF,
		"R4: with %d more gunners near A, A's %d snapshots since stay within the %d-byte budget (largest %d), %d entries dropped"
			% [CUT_NEAR, cut.size(), SNAPSHOT_BUDGET, biggest, S.server.snapshot_drops - drops0])
	check(dropped and listed_far <= left_near and far.all(func(id: int) -> bool: return not A.client.mobs.has(id)),
		"R4: the cut keeps the nearest (farthest listed %.1f px, nearest left out %.1f px): each far gunner A knew got A a GONE in the mob namespace and left its client"
			% [listed_far, left_near])
	var t_free := S.server.tick
	for m in near:
		m.queue_free()
	var far_back := func() -> bool:
		return far.all(func(id: int) -> bool: return A.client.mobs.has(id))
	var back: bool = await H.wait(far_back, "the far gunners back at A", 3.0)
	await H.ticks(NetClient.INTERP_DELAY_TICKS as int + 8)
	var drawn_again := func(id: int) -> bool:
		return not _last_entry(A.client, id, t_free).is_empty() and A.client.mob_puppets.has(id)
	check(back and far.all(drawn_again),
		"R4: once the near gunners went, the far ones fit again and re-entered A's snapshots after their GONE, as a re-sighting: A's client lists and draws them again")


func _check_no_leaks(label: String, ns: int, x_id: int, truth: Callable, t0: int, t1: int, need_events := true) -> void:
	var sent_all := _outbox(a_id)
	var got_all := NetHarness.received_record(A.client)
	var sent := 0
	var sent_events := 0
	for e: Array in sent_all:
		if int(e[0]) >= t0 and int(e[0]) <= t1:
			sent += 1
			sent_events += 1 if e[1] == &"event" else 0
	var found := NetHarness.leaks(sent_all, x_id, truth, t0, t1, ns)
	for line: String in found.slice(0, 10):
		print("  leak: %s" % line)
	if not found.is_empty(): # what the first snapshot in the interval listed, to name the entity a leak line points at
		for e: Array in sent_all:
			if e[1] == &"snapshot" and int(e[0]) >= t0 and int(e[0]) <= t1:
				print("  snapshot %d: puppets %s, mobs %s, bodies %s" % [int(e[0]), e[2][3], e[2][5], e[2][6]])
				break
	check(sent >= (t1 - t0) / NetServer.SNAPSHOT_EVERY and (sent_events > 0 or not need_events) and found.is_empty(),
		"%s: no N7a leak in A's outbox, ticks %d-%d (%d payloads, %d events checked; %d leaks)" % [label, t0, t1, sent, sent_events, found.size()])
	var got_in := 0
	for e: Array in got_all:
		if int(e[0]) >= t0 and int(e[0]) <= t1:
			got_in += 1
	var found_got := NetHarness.leaks(got_all, x_id, truth, t0, t1, ns)
	for line: String in found_got.slice(0, 10):
		print("  leak received: %s" % line)
	check(got_in >= (t1 - t0) / NetServer.SNAPSHOT_EVERY / 2 and found_got.is_empty(),
		"%s: no N7a leak in what A's client received, ticks %d-%d (%d snapshots and events; %d leaks)" % [label, t0, t1, got_in, found_got.size()])


## S4.5: keep server `sv`'s size record for the run `label` (every snapshot it sent at NetRaid._send, or built for a
## test avatar) and print it.
func _note_sizes(label: String, sv: NetServer) -> void:
	_size_runs.append([label, sv.snapshot_hist.duplicate(), sv.snapshot_count, sv.snapshot_max, sv.snapshot_uncut_max,
		sv.snapshots_cut, sv.snapshot_drops])
	print("INFO: S4.5 [%s] snapshot bytes max %d, p95 %d over %d snapshots (largest before the R4 cut %d; %d snapshots cut, %d entries dropped)"
		% [label, sv.snapshot_max, NetServer.size_percentile(sv.snapshot_hist, sv.snapshot_count, 0.95), sv.snapshot_count,
			sv.snapshot_uncut_max, sv.snapshots_cut, sv.snapshot_drops])


## S4.4 (report only): the full roster and 8 test avatars with no network, 600 server ticks, in one of the two perf
## scenarios (NetHarness.perf_start: spread over the map, or `clustered`: side by side and holding fire next to a full
## swarm, extra mobs and bodies, R4's worst case); the p50 and p95 of wall time per tick (the whole physics frame, and
## the net server logic alone). Never fails on the numbers: only that it ran. The by-hand check with a threshold is
## tests/perf_net_server.gd. Its snapshots feed S4.5 (_note_sizes).
func scenario_perf_report(clustered: bool) -> void:
	var label := "clustered, holding fire" if clustered else "spread"
	var P := NetHarness.new(self)
	P.arm_watchdog(PERF_WATCHDOG_SEC)
	if P.perf_start(PERF_AVATARS, SEED, clustered):
		var r: Dictionary = await P.perf_run(PERF_TICKS, clustered)
		var sv := P.S.server
		var mobs := sv.mobs.count()
		var bodies := 0
		for id in range(1, mobs + 1):
			bodies += 1 if sv.mobs.body_of(id) > 0 else 0
		print("INFO: S4.4 [%s] server tick (whole physics frame) p50 %.3f ms, p95 %.3f ms, max %.3f ms over %d ticks (%d avatars, %d mobs, %d bodies, %d bullets fired)" % [
			label, NetHarness.percentile(r.whole, 0.5), NetHarness.percentile(r.whole, 0.95), NetHarness.percentile(r.whole, 1.0),
			r.whole.size(), sv.peers.size(), mobs, bodies, sv.bullets])
		print("INFO: S4.4 [%s] net server logic only (events, step, snapshots) p50 %.3f ms, p95 %.3f ms" % [
			label, NetHarness.percentile(r.ms, 0.5), NetHarness.percentile(r.ms, 0.95)])
		print("INFO: S4.4 [%s] mean %.1f mob and body entries per snapshot (%d snapshots)" % [label, r.relevant, r.snaps])
		_note_sizes("S4.4 " + label, sv)
		var roster := P.mob_spawns.size()
		var shape_ok := mobs == roster if not clustered \
			else mobs == roster + RoomLayout.SWARM_MAX and bodies >= NetHarness.CLUSTER_BODIES and sv.bullets > 0
		check(r.ticks == PERF_TICKS and sv.peers.size() == PERF_AVATARS and roster > 0 and shape_ok and int(r.snaps) > 0,
			"S4.4 [%s]: %d ticks ran with %d avatars (no network) and the full %d-mob roster%s" % [label, r.ticks, sv.peers.size(),
				roster, (", %d swarm crawlers, %d bodies, %d bullets" % [RoomLayout.SWARM_MAX, bodies, sv.bullets]) if clustered else ""])
	P.cleanup()
	await process_frame
	H.failures += P.failures
	H.checks += P.checks


## S4.5: the largest and p95 snapshot over every run (the networked scenarios and both perf scenarios), against the R4
## budget: every run's largest within it, and where a snapshot would have gone over (the clustered worst case), the R4
## cut dropped entries to keep it within.
func report_snapshot_budget() -> void:
	var hist := PackedInt32Array()
	hist.resize(NetServer.SIZE_BUCKETS + 1)
	var count := 0
	var biggest := 0
	var drops := 0
	var runs_ok := not _size_runs.is_empty()
	var cut_ok := true
	var worst_uncut := 0
	for run: Array in _size_runs:
		var h: PackedInt32Array = run[1]
		for i in h.size():
			hist[i] += h[i]
		count += int(run[2])
		biggest = maxi(biggest, int(run[3]))
		worst_uncut = maxi(worst_uncut, int(run[4]))
		drops += int(run[6])
		runs_ok = runs_ok and int(run[2]) > 0 and int(run[3]) <= SNAPSHOT_BUDGET
		if int(run[4]) > SNAPSHOT_BUDGET:
			cut_ok = cut_ok and int(run[5]) > 0 and int(run[6]) > 0
	print("INFO: S4.5 snapshot bytes max %d, p95 %d (budget %d) over %d snapshots in %d runs; largest before the R4 cut %d, %d entries dropped"
		% [biggest, NetServer.size_percentile(hist, count, 0.95), SNAPSHOT_BUDGET, count, _size_runs.size(), worst_uncut, drops])
	check(runs_ok and cut_ok,
		"S4.5: every snapshot of every run (%d measured at NetRaid._send or snapshot_for) is within the %d-byte R4 budget (max %d)%s"
			% [count, SNAPSHOT_BUDGET, biggest, (", the worst case kept within it by the R4 cut (%d entries dropped)" % drops)
				if worst_uncut > SNAPSHOT_BUDGET else ", no cut needed"])
