extends SceneTree
## Interest management (#265, #36 S3; design.md "Networking" N6, N7, N7a, N11, N13).
## Run: godot --headless --path . -s tests/test_net_interest.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1) with the server's N7a outbox
## on. Seed 4242: A stays at the spawn (x 184) on the spawn room's floor; B walks right along that floor, whose bottom
## three tile rows are open to x 1056. The test computes sight itself with FogOfWar.compute_sight from the shoulder over
## the N13 rect written out here (864 x 584 centred on the eye) against the server's physics space. That polygon is the
## ground truth: the server casts one segment per point instead (N7), and every scenario below checks it against the
## polygon.
##   units: GONE / BULLET_ENTER / SOUND shapes, the N13 rect, and the N7a leak checker catching every clause
##   scoped sight (#380, O8): a scope on the gun in A's hand, on the server's own copy, grows A's N13 rect by the scope's
##     look-ahead (160 for 80): B just past A's unscoped rect becomes relevant and A draws it; B's own rect stays the
##     base; with the scoped gun gone, A's rect is the base again
##   ray rule: at the spawn and with the wall up, the server's point_in_sight and relevant agree with the fog polygon at
##     every point of a grid over A's N13 rect and a little past it, and for B placed along its row
##   S3.1: a solid box in the server's world walls B off from A; while hidden B moves and shoots; no payload in A's outbox
##     and nothing A's client received names or places B (every N7a clause, tests/net_harness.gd leaks())
##   S3.2: B walks out of A's sight (past the N13 rect): one GONE, and A has no B puppet; B walks back: the first snapshot
##     built once A can see B lists it, and A draws B
##   S3.3: a snapshot built before the GONE, held back and delivered after it, does not bring B back; one built after B
##     re-enters sight does
##   S3.4: a shot by the unseen B reaches A as a BULLET_ENTER (no shooter id, no seq) where it enters A's sight; no spawn
##   S3.5: A hears B's unseen shots as SOUND cues with no entity id; B's hit on A tells A the amount and direction only
##   muzzle entry (N6, N7a): a bullet still within its hidden shooter's hitbox + 2 px enters nobody's sight; the first
##     BULLET_ENTER is at the first position clear of that margin, on the spawn's timeline
##   third-party end (N6): a third client C sees A fire at B, hidden from C; C gets a BULLET_DESPAWN where the bullet
##     leaves its sight and no hit, and hears the visible shot
##   KIA viewer (N7): C dies; it keeps its own snapshots, gets a GONE for A at its next one, and nothing else
##   disconnect (#268, Q23): B disconnects and its avatar stays (no GONE); killed, it leaves the raid, and A gets one
##     GONE for it and drops the puppet at once

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const DT := NetHarness.DT
## N13 written out: the 640x360 view grown by VIEW_GROW (32) and the camera look-ahead (80) on each side.
const N13_SIZE := Vector2(864, 584)
## The wall: one tile column from the spawn room's ceiling (y 304) to its floor (y 416), between A (x 184) and B.
const WALL := Rect2(320, 304, 16, 112)
## B's spots: behind the wall but well inside A's N13 rect, and past the rect's right edge (A's eye x + 432 = 616).
const B_HIDDEN_X := 440.0
const B_FAR_X := 700.0
## B walks back in until here (inside A's sight, past the point it re-entered).
const B_BACK_X := 540.0
## A's N13 rect's right edge at the spawn (A's eye x 184 + 432).
const A_RECT_RIGHT_X := 616.0
## Muzzle scenario: B's shoulder this far past A's N13 rect, with a muzzle this short (inside B's own hitbox + 2 px).
const SHOULDER_PAST_EDGE := 3.0
const SHORT_MUZZLE := 4.0
## The margin around a hidden shooter's hitbox inside which its bullet enters nobody's sight (N6, N7a).
const MUZZLE_MARGIN := 2.0
## This test runs longer than the harness's default watchdog.
const WATCHDOG_SEC := 150.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
## The third client (joined for the third-party and KIA scenarios).
var C: NetRaid
var a_id := 0
var b_id := 0
var c_id := 0
var _los: LineOfSight
var _wall: StaticBody2D
## Set when a scenario cannot continue; the rest are skipped (and counted as failures by the check that set it).
var _abort := false
## The server tick of the GONE that ended the walk-out (S3.2).
var _gone_out := -1


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	test_event_units()
	test_leak_checker_units()
	if await _start():
		check_n13_rect()
		await scenario_scoped_sight()
		await scenario_hidden_behind_wall()
		await scenario_walk_out_and_late_snapshot()
		await scenario_unseen_shot()
		await scenario_muzzle_entry()
		await scenario_third_party_end()
		await scenario_kia_viewer()
		await scenario_walk_back_in()
		await scenario_disconnect_gone()
	H.cleanup()
	print("net interest tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


# --- units ----------------------------------------------------------------------

func test_event_units() -> void:
	var gone := NetEvent.gone(40, 7)
	check(gone == [NetEvent.GONE, 40, 7] and NetEvent.valid(gone), "a GONE is [kind, tick, entity id] and valid")
	var enter := NetEvent.bullet_enter(41, 3, Vector2(600, 396), Vector2(-900, 0))
	check(enter == [NetEvent.BULLET_ENTER, 41, 3, Vector2(600, 396), Vector2(-900, 0)] and NetEvent.valid(enter),
		"a BULLET_ENTER is [kind, tick, bullet id, position, velocity]: no shooter id, no seq")
	var sound := NetEvent.sound(42, NetEvent.GUNSHOT, Vector2(700, 380))
	check(sound == [NetEvent.SOUND, 42, NetEvent.GUNSHOT, Vector2(700, 380)] and NetEvent.valid(sound),
		"a SOUND is [kind, tick, cue, position]: no entity id")
	var bad := [
		[NetEvent.GONE, 1], [NetEvent.GONE, 1, 7.0], [NetEvent.GONE, 1, 7, 8],
		[NetEvent.BULLET_ENTER, 1, 3, Vector2.ZERO], [NetEvent.BULLET_ENTER, 1, 3, 9, 4, Vector2.ZERO, Vector2.ZERO],
		[NetEvent.BULLET_ENTER, 1, 3, Vector2(INF, 0), Vector2.ZERO], [NetEvent.BULLET_ENTER, 1, "3", Vector2.ZERO, Vector2.ZERO],
		[NetEvent.SOUND, 1, 99, Vector2.ZERO], [NetEvent.SOUND, 1, NetEvent.GUNSHOT, Vector2.ZERO, 7],
		[NetEvent.SOUND, 1, NetEvent.GUNSHOT, "here"], [NetEvent.SOUND, 1, NetEvent.GUNSHOT, Vector2(0, NAN)],
	]
	var all_bad := true
	for e: Variant in bad:
		if NetEvent.valid(e):
			all_bad = false
			print("  accepted a malformed event: %s" % [e])
	check(all_bad, "%d malformed GONE / BULLET_ENTER / SOUND events are all refused" % bad.size())
	check(NetRaid.PROTOCOL_VERSION >= 6, "protocol 6 or later (S3 events and sight-filtered snapshots; %d)" % NetRaid.PROTOCOL_VERSION)


## The checker must find a leak of every clause (and pass a clean record), or a clean S3.1 would prove nothing.
func test_leak_checker_units() -> void:
	var x := 987654321
	var at := Vector2(500, 400)
	var truth := func(_t: int) -> Dictionary: return {"pos": at, "hitbox": Rect2(495, 372, 10, 28)}
	var own := [Vector2(100, 400), Vector2.ZERO]
	var spawn := [11, &"event", [NetEvent.BULLET_SPAWN, 11, 9, x, 3, Vector2(100, 380), Vector2(900, 0)]]
	var early_spawn := [5, &"event", [NetEvent.BULLET_SPAWN, 5, 8, x, 2, Vector2(100, 380), Vector2(900, 0)]]
	var cases := [
		["a snapshot listing X", [[10, &"snapshot", [10, 0, own, [[x, Vector2(0, 0), false, false, 1.0, 0.0, true, false]], []]]], true],
		["a spawn naming X as shooter", [spawn], true],
		["a GONE naming X", [[12, &"event", [NetEvent.GONE, 12, x]]], true],
		["the hit of X's bullet", [spawn.duplicate(true), [13, &"event", [NetEvent.BULLET_HIT, 13, 9]]], true],
		["a damage event with a source field", [[14, &"event", [NetEvent.DAMAGE, 14, 18.0, Vector2.LEFT, 5]]], true],
		["X's id in any field", [[15, &"profile", {"seen": x}]], true],
		["a Vector2 within 2 px of X", [[16, &"snapshot", [16, 0, [Vector2(501.5, 400), Vector2.ZERO], [], []]]], true],
		["a Vector2 inside X's hitbox", [[17, &"event", [NetEvent.BULLET_ENTER, 17, 10, Vector2(497, 380), Vector2(-900, 0)]]], true],
		["a SOUND cue at X (allowed: N7)", [[18, &"event", [NetEvent.SOUND, 18, NetEvent.GUNSHOT, at]]], false],
		["a damage event of amount and direction", [[19, &"event", [NetEvent.DAMAGE, 19, 18.0, Vector2.LEFT]]], false],
		["a GONE naming X outside the interval", [[30, &"event", [NetEvent.GONE, 30, x]]], false],
		["the hit of a bullet X fired before the interval (X seen then)", [early_spawn, [13, &"event", [NetEvent.BULLET_HIT, 13, 8]]], false],
		["a Vector2i at X", [[20, &"event", [99, 20, Vector2i(500, 400)]]], true],
		["a Rect2 with a corner at X", [[20, &"event", [99, 20, Rect2(500, 400, 32, 32)]]], true],
		["a Rect2 far from X", [[20, &"event", [99, 20, Rect2(100, 100, 32, 32)]]], false],
		["a PackedVector2Array holding X", [[20, &"profile", PackedVector2Array([Vector2(10, 10), at])]], true],
		["a PackedFloat32Array pair at X", [[20, &"profile", PackedFloat32Array([1.0, 500.0, 400.0])]], true],
		["a PackedFloat64Array pair at X", [[20, &"profile", PackedFloat64Array([500.0, 400.0])]], true],
		["a PackedFloat32Array far from X", [[20, &"profile", PackedFloat32Array([10.0, 20.0, 30.0])]], false],
		["a PackedInt32Array holding X's id", [[20, &"profile", PackedInt32Array([1, x])]], true],
		["a PackedInt64Array holding X's id", [[20, &"profile", PackedInt64Array([x, 2])]], true],
		["two float fields at X", [[20, &"profile", [7, 500.0, 400.0]]], true],
	]
	var ok := true
	for c: Array in cases:
		var found := NetHarness.leaks(c[1], x, truth, 10, 20)
		if (not found.is_empty()) != bool(c[2]):
			ok = false
			print("  leak checker on %s: %s" % [c[0], found])
	var blind := NetHarness.leaks([[16, &"snapshot", [16, 0, own, [], []]]], x, func(_t: int) -> Dictionary: return {}, 10, 20)
	check(ok and not blind.is_empty(), "the N7a leak checker reports a leak of each clause (id, position, hitbox, attacker; and an unknown truth) in every leaf type (Vector2i, Rect2, packed arrays, float pairs), and passes a SOUND cue, a bare damage event and the end of a bullet X fired while seen")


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


## A's sight polygon computed by the test: the fog's pure rule from the shoulder over the N13 rect written out above,
## against the server's physics space. The wall is not a tile, so its corners go in as the fog passes a closed door's.
func _sight_of(id: int) -> PackedVector2Array:
	var av := H.avatar(id)
	var eye := av.global_position + av.shoulder_local()
	if _los == null:
		_los = LineOfSight.new(S.level)
	var wall_corners := PackedVector2Array()
	if _wall != null:
		wall_corners = PackedVector2Array([WALL.position, Vector2(WALL.end.x, WALL.position.y), WALL.end,
			Vector2(WALL.position.x, WALL.end.y)])
	return FogOfWar.compute_sight(_los, S.level.get_world_2d().direct_space_state, eye, Rect2(eye - N13_SIZE / 2.0, N13_SIZE),
		wall_corners)


func _in_sight(poly: PackedVector2Array, p: Vector2) -> bool:
	return poly.size() >= 3 and Geometry2D.is_point_in_polygon(p, poly)


## May `viewer` see `entity` (its shoulder or body centre in the viewer's sight)?
func _sees(viewer: int, entity: int) -> bool:
	var poly := _sight_of(viewer)
	var av := H.avatar(entity)
	return _in_sight(poly, av.global_position + av.shoulder_local()) or _in_sight(poly, av.damage_center())


func _events(c: NetClient, kind: int) -> Array:
	var out := []
	for e: Array in c.events:
		if int(e[0]) == kind:
			out.append(e)
	return out


func _gones(c: NetClient, id: int) -> Array:
	var out := []
	for e: Array in _events(c, NetEvent.GONE):
		if int(e[2]) == id:
			out.append(e)
	return out


func _lists(s: Array, id: int) -> bool:
	for entry: Array in s[3]:
		if int(entry[0]) == id:
			return true
	return false


func _no_bullets() -> bool:
	for n in S.avatars_node.get_children():
		if n is Projectile:
			return false
	return true


## Walk B (its client's input) until its server avatar passes `x`, then stop and let it come to rest.
func _walk_b_to(x: float) -> bool:
	var av := H.avatar(b_id)
	var dir := signf(x - av.global_position.x)
	B.client.input_override.move_x = dir
	var ok: bool = await H.wait(func() -> bool: return (av.global_position.x - x) * dir >= 0.0, "B to walk to x %.0f" % x)
	B.client.input_override.move_x = 0.0
	await H.ticks(20)
	return ok


## B fires one shot at `aim` (one tick of fire pressed), then waits out the pistol's cooldown.
func _b_fires(aim: float) -> void:
	B.client.input_override.aim = aim
	B.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	B.client.input_override.buttons = 0
	await H.ticks(15)


func _outbox(id: int) -> Array:
	return (S.server.peers[id] as NetServer.Peer).outbox


## `entries` without the one GONE naming B at tick `t` (the GONE that opens a hidden interval is the notice itself, not
## a leak): [the rest, whether exactly one was dropped].
func _without_gone(entries: Array, t: int) -> Array:
	var out := []
	var dropped := 0
	for e: Array in entries:
		var pl: Variant = e[2]
		if dropped == 0 and int(e[0]) == t and e[1] == &"event" and pl is Array and int(pl[0]) == NetEvent.GONE \
				and int(pl[2]) == b_id:
			dropped += 1
			continue
		out.append(e)
	return [out, dropped == 1]


## Run the N7a leak checker for B on `viewer`'s outbox and its client's received record over [t0, t1] (A by default),
## with counts so a pass is not vacuous. `gone_at_t0`: the interval opens at a GONE for B at t0, the one record
## exempted.
func _check_no_leaks(label: String, t0: int, t1: int, gone_at_t0 := false, viewer := -1, client: NetClient = null) -> void:
	if viewer < 0:
		viewer = a_id
		client = A.client
	var truth := H.avatar_truth(b_id)
	var sent_all := _outbox(viewer)
	var got_all := NetHarness.received_record(client)
	if gone_at_t0:
		var s_ex: Array = _without_gone(sent_all, t0)
		var g_ex: Array = _without_gone(got_all, t0)
		check(bool(s_ex[1]) and bool(g_ex[1]), "%s: the interval opens at the GONE for B (tick %d), sent and received; that one is exempt" % [label, t0])
		sent_all = s_ex[0]
		got_all = g_ex[0]
	var sent := 0
	var sent_events := 0
	for e: Array in sent_all:
		if int(e[0]) >= t0 and int(e[0]) <= t1:
			sent += 1
			sent_events += 1 if e[1] == &"event" else 0
	var found := NetHarness.leaks(sent_all, b_id, truth, t0, t1)
	for line: String in found.slice(0, 10):
		print("  leak: %s" % line)
	check(sent >= (t1 - t0) / NetServer.SNAPSHOT_EVERY and sent_events > 0 and found.is_empty(),
		"%s: no N7a leak of B in the viewer's outbox, ticks %d-%d (%d payloads, %d events checked; %d leaks)" % [label, t0, t1, sent, sent_events, found.size()])
	var got_in := 0
	for e: Array in got_all:
		if int(e[0]) >= t0 and int(e[0]) <= t1:
			got_in += 1
	var found_got := NetHarness.leaks(got_all, b_id, truth, t0, t1)
	for line: String in found_got.slice(0, 10):
		print("  leak received: %s" % line)
	check(got_in >= (t1 - t0) / NetServer.SNAPSHOT_EVERY / 2 and found_got.is_empty(),
		"%s: no N7a leak of B in what the viewer's client received, ticks %d-%d (%d snapshots and events; %d leaks)" % [label, t0, t1, got_in, found_got.size()])


## The BULLET_SPAWN of bullet `bid` in `shooter`'s outbox (the shooter always gets its own), or [].
func _spawn_event(shooter: int, bid: int) -> Array:
	for e: Array in _outbox(shooter):
		if e[1] == &"event" and int(e[2][0]) == NetEvent.BULLET_SPAWN and int(e[2][2]) == bid:
			return e[2]
	return []


## Client `c`'s events of `kind` for bullet `bid`.
func _bullet_events(c: NetClient, kind: int, bid: int) -> Array:
	return _events(c, kind).filter(func(e: Array) -> bool: return int(e[2]) == bid)


## A bullet's server position at tick `t` on its spawn's timeline: the spawn's origin at the spawn tick, then one
## velocity step per tick.
func _bullet_at(spawn: Array, t: int) -> Vector2:
	return (spawn[5] as Vector2) + (spawn[6] as Vector2) * float(t - int(spawn[1])) * DT


## `av`'s hitbox now, read from its collision shape.
func _hitbox(av: Player) -> Rect2:
	var cs := av.get_node("CollisionShape2D") as CollisionShape2D
	var size: Vector2 = (cs.shape as RectangleShape2D).size
	return Rect2(cs.global_position - size / 2.0, size)


func check_n13_rect() -> void:
	var av := H.avatar(a_id)
	var eye := av.global_position + av.shoulder_local()
	var cam := GameCamera.new()
	var look_ahead := cam.max_look_ahead
	cam.free()
	check(NetServer.sight_rect(av) == Rect2(eye - Vector2(432, 292), Vector2(864, 584)) and look_ahead == NetServer.LOOK_AHEAD
		and NetServer.SIGHT_GROW == FogOfWar.VIEW_GROW + look_ahead,
		"N13: the server's sight rect is 640x360 grown by 32 + 80 px on each side, centred on the shoulder eye (%s)" % NetServer.sight_rect(av))
	check(A.client.puppets.has(b_id) and B.client.puppets.has(a_id) and _sees(a_id, b_id),
		"fixture: at the spawn A and B see each other and draw each other")
	_check_ray_rule_agrees("at the spawn", a_id, b_id)


## #380 (O8): the server grows A's N13 rect for the scope on the gun in A's hand, read from the server's own copy of A's
## bag (the test puts a scoped SMG there; A's input selects it). B, 40 px past A's unscoped rect on the open floor, is
## then relevant to A and drawn by A; B's own rect (its pistol) stays the base. With the scoped gun gone it is hidden
## again. B goes back to the spawn afterwards.
func scenario_scoped_sight() -> void:
	print("-- scoped sight (#380)")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var b_home := av_b.global_position
	var bare := NetServer.sight_rect(av_a)
	av_b.global_position = Vector2(bare.end.x + 40.0, b_home.y)
	av_b.velocity = Vector2.ZERO
	await H.wait(func() -> bool: return not A.client.puppets.has(b_id), "A to drop B past its unscoped rect")
	check(not S.server.relevant(a_id, b_id) and not A.client.puppets.has(b_id),
		"fixture: B, 40 px past A's unscoped rect, is not relevant to A and A does not draw it")
	var smg := ItemStack.new(ItemRegistry.get_def(&"smg"))
	smg.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	check(av_a.inventory.auto_place(smg), "fixture: a scoped SMG in A's server bag")
	A.client.input_override.slot = 1 # the kit's pistol, then the SMG
	await H.wait(func() -> bool: return av_a.gun != null and av_a.gun.id == &"smg", "A's scoped SMG in hand on the server")
	await H.wait(func() -> bool: return A.client.puppets.has(b_id), "A to draw B with the scope")
	var eye := av_a.global_position + av_a.shoulder_local()
	check(NetServer.sight_rect(av_a) == Rect2(eye - Vector2(512, 372), Vector2(1024, 744)) and S.server.relevant(a_id, b_id)
		and A.client.puppets.has(b_id),
		"scoped: A's rect is 640x360 grown by 32 + 160 px on each side (%s); B is relevant to A and A draws it"
		% NetServer.sight_rect(av_a))
	check(NetServer.sight_rect(av_b).size == N13_SIZE, "scoped: B's own rect (no scope in hand) stays %s" % N13_SIZE)
	av_a.inventory.remove(smg)
	A.client.input_override.slot = 0
	await H.wait(func() -> bool: return not A.client.puppets.has(b_id), "A to drop B once the scope is gone")
	check(av_a.gun.id == &"pistol" and NetServer.sight_rect(av_a).size == N13_SIZE and not S.server.relevant(a_id, b_id),
		"with the scoped gun gone A's rect is the base again and B is not relevant")
	av_b.global_position = b_home
	av_b.velocity = Vector2.ZERO
	await H.settle()


## N7: the server's ray rule against the fog polygon (the ground truth). Every point of a grid over `viewer`'s N13 rect
## and 28 px past it (off the tile lines) must get the same answer from NetServer.point_in_sight, and `entity`, placed at
## each grid column on its own row, the same answer from NetServer.relevant. `entity` is put back where it was before any
## frame passes. `viewer` must be at rest (the server reads its eye once per snapshot tick).
func _check_ray_rule_agrees(label: String, viewer: int, entity: int) -> void:
	var poly := _sight_of(viewer)
	var av := H.avatar(viewer)
	var eye := av.global_position + av.shoulder_local()
	var points := 0
	var inside := 0
	var off := []
	for i in range(-20, 21):
		for j in range(-14, 15):
			var p := eye + Vector2(i * 23.0 + 0.37, j * 23.0 + 0.37)
			var truth := _in_sight(poly, p)
			points += 1
			inside += 1 if truth else 0
			if S.server.point_in_sight(viewer, p) != truth:
				off.append(p)
	check(off.is_empty() and inside > 0 and inside < points,
		"N7 (%s): the server's segment cast agrees with the fog polygon at all %d grid points (%d in sight; disagree at %s)"
			% [label, points, inside, off])
	var e := H.avatar(entity)
	var home := e.global_position
	var placed := 0
	var seen := 0
	var wrong := []
	for i in range(-20, 21):
		e.global_position = Vector2(eye.x + i * 23.0 + 0.37, home.y)
		var truth := _in_sight(poly, e.global_position + e.shoulder_local()) or _in_sight(poly, e.damage_center())
		placed += 1
		seen += 1 if truth else 0
		if S.server.relevant(viewer, entity) != truth:
			wrong.append(e.global_position)
	e.global_position = home
	check(wrong.is_empty() and seen > 0 and seen < placed,
		"N7 (%s): relevant() agrees with the fog polygon for the entity at all %d places on its row (%d relevant; disagree at %s)"
			% [label, placed, seen, wrong])


## S3.1 (and S3.5's sound half): a wall between A and B; B moves and shoots while hidden.
func scenario_hidden_behind_wall() -> void:
	print("-- hidden_behind_wall")
	if not check(await _walk_b_to(B_HIDDEN_X), "fixture: B walked right to x %.1f" % H.avatar(b_id).global_position.x):
		_abort = true
		return
	check(_sees(a_id, b_id) and A.client.puppets.has(b_id), "fixture: before the wall A sees B at x %.0f and draws it" % H.avatar(b_id).global_position.x)
	var g0 := _gones(A.client, b_id).size()
	_wall = StaticBody2D.new()
	_wall.collision_layer = Layers.WORLD
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = WALL.size
	shape.shape = box
	_wall.add_child(shape)
	S.level.add_child(_wall)
	_wall.global_position = WALL.get_center()
	if not await H.wait(func() -> bool: return _gones(A.client, b_id).size() > g0, "A's GONE for B behind the wall"):
		_abort = true
		return
	check(not A.client.puppets.has(b_id), "S3.2: the GONE removed A's B puppet at once (wall)")
	var fade_key := Vector2i(NetEvent.NS_AVATAR, b_id)
	var faded: Variant = A.client.fading[fade_key].node if A.client.fading.has(fade_key) else null
	check(is_instance_valid(faded) and not (faded as Node).is_queued_for_deletion(),
		"#516: its node fades out instead of vanishing (no longer live: no entry reaches it)")
	_check_ray_rule_agrees("the wall up", a_id, b_id)
	var t0: int = int(_gones(A.client, b_id)[-1][1]) # the GONE's own tick opens the interval (that GONE is exempt)
	var seen := {"hidden": true} # a lambda captures locals by value: share a Dictionary
	var watch := func() -> void: seen.hidden = bool(seen.hidden) and not _sees(a_id, b_id)
	physics_frame.connect(watch)
	var bullets0 := S.server.bullets
	var sounds0 := A.client.sound_log.size()
	B.client.input_override.move_x = 1.0
	await H.ticks(20)
	check(not A.client.fading.has(fade_key) and (not is_instance_valid(faded) or (faded as Node).is_queued_for_deletion()),
		"#516: 20 ticks on, the fade (%.2f s) is over and B's node is gone" % NetClient.GONE_FADE_SEC)
	B.client.input_override.move_x = -1.0
	await H.ticks(20)
	B.client.input_override.move_x = 0.0
	await H.ticks(5)
	for aim: float in [PI, 0.0, PI]: # at A (into the wall), away, at A
		await _b_fires(aim)
	await H.wait(_no_bullets, "B's bullets to end")
	await H.ticks(6)
	physics_frame.disconnect(watch)
	var t1 := S.server.tick
	var b_shots := S.server.bullets - bullets0
	var bx := H.avatar(b_id).global_position.x
	check(bool(seen.hidden) and bx > WALL.end.x + 5.0, "fixture: the wall hid B from A at every tick of the interval (B at x %.0f)" % bx)
	check(b_shots == 3, "fixture: B fired 3 shots while hidden (%d)" % b_shots)
	_check_no_leaks("S3.1", t0, t1, true)
	print("INFO: N7a container and door clauses: N/A in S3 (the networked raid sends no container or door payload until S5)")
	# S3.5 (sound half): one SOUND cue per hidden shot, at the shot's muzzle, with no entity id.
	var origins := {}
	for e: Array in _outbox(b_id):
		if e[1] == &"event" and int(e[2][0]) == NetEvent.BULLET_SPAWN and int(e[2][3]) == b_id and int(e[2][2]) > bullets0:
			origins[int(e[2][1])] = e[2][5]
	var cues := 0
	var cues_ok := true
	for e: Array in _events(A.client, NetEvent.SOUND):
		if int(e[1]) < t0 or int(e[1]) > t1:
			continue
		cues += 1
		cues_ok = cues_ok and e.size() == 4 and int(e[2]) == NetEvent.GUNSHOT and origins.has(int(e[1])) \
			and (e[3] as Vector2).distance_to(origins[int(e[1])]) < 0.01 and not e.has(b_id)
	check(cues == 3 and cues_ok and origins.size() == 3,
		"S3.5: A heard each of B's 3 hidden shots as a SOUND cue [kind, tick, GUNSHOT, muzzle] with no entity id (%d cues)" % cues)
	check(A.client.sound_log.size() - sounds0 == 3, "S3.5: A's client played the 3 cues positionally (Sfx.play_at)")
	var spawns_at_a := 0
	for e: Array in _events(A.client, NetEvent.BULLET_SPAWN):
		spawns_at_a += 1 if int(e[3]) == b_id else 0
	check(spawns_at_a == 0 and _events(A.client, NetEvent.BULLET_ENTER).is_empty(),
		"S3.1: none of B's walled-off bullets reached A (no spawn, no entry)")
	_wall.queue_free()
	_wall = null
	await H.wait(func() -> bool: return A.client.puppets.has(b_id), "A to draw B again once the wall is gone")


## S3.2 (leaving) and S3.3: B walks out of A's sight while A's snapshots are held back; the GONE comes first, then the
## held snapshots built before it are delivered and must not bring B back.
func scenario_walk_out_and_late_snapshot() -> void:
	print("-- walk_out_and_late_snapshot")
	if _abort:
		return
	A.client.hold_snapshots = true
	A.client.held.clear()
	var g0 := _gones(A.client, b_id).size()
	var av := H.avatar(b_id)
	B.client.input_override.move_x = 1.0
	var gone_seen: bool = await H.wait(func() -> bool: return _gones(A.client, b_id).size() > g0, "A's GONE for B walking out")
	var puppet_at_gone := A.client.puppets.has(b_id)
	await H.wait(func() -> bool: return av.global_position.x >= B_FAR_X, "B to walk to x %.0f" % B_FAR_X)
	B.client.input_override.move_x = 0.0
	if not gone_seen:
		A.client.hold_snapshots = false
		_abort = true
		return
	var gone: Array = _gones(A.client, b_id)[-1]
	_gone_out = int(gone[1])
	check(_gones(A.client, b_id).size() == g0 + 1 and not puppet_at_gone,
		"S3.2: B left A's sight: one GONE (tick %d), and A has no B puppet from that moment" % _gone_out)
	var bx_at_gone: Vector2 = H.avatar_truth(b_id).call(_gone_out).get("pos", Vector2.ZERO)
	check(bx_at_gone.x > A_RECT_RIGHT_X - 20.0, "fixture: B was at the N13 rect's edge when the GONE went (x %.1f)" % bx_at_gone.x)
	await H.ticks(10)
	check(not A.client.puppets.has(b_id), "S3.2: A still has no B puppet after the GONE")
	# S3.3: the snapshots built before the GONE that still list B, delivered after it.
	var late := []
	var rest := []
	for s: Array in A.client.held:
		if int(s[0]) < _gone_out:
			if _lists(s, b_id) and int(s[0]) > A.client.newest_tick:
				late.append(s)
		else:
			rest.append(s)
	A.client.hold_snapshots = false
	A.client.held.clear()
	if not check(not late.is_empty(), "fixture: %d held snapshots built before the GONE list B and are newer than A's newest (%d)" % [late.size(), A.client.newest_tick]):
		return
	for s: Array in late:
		A._on_snapshot(s)
	var newest_after := A.client.newest_tick
	var back := false
	for i in 12:
		await physics_frame
		back = back or A.client.puppets.has(b_id)
	check(newest_after == int(late[-1][0]) and not back, "S3.3: %d snapshots built before the GONE (ticks %d-%d), delivered after it, were applied (A's newest became %d) and did not bring B's puppet back"
		% [late.size(), int(late[0][0]), int(late[-1][0]), newest_after])
	for s: Array in rest:
		A._on_snapshot(s)
	await H.ticks(6)
	check(not A.client.puppets.has(b_id), "S3.2: B, out of A's sight, is still not drawn once the snapshots flow again")


## S3.4 and S3.5: B, outside A's sight rect, shoots A.
func scenario_unseen_shot() -> void:
	print("-- unseen_shot")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	await H.ticks(10)
	check(not _sees(a_id, b_id) and av_a.global_position.distance_to(av_b.global_position) < Sfx.MAX_DISTANCE,
		"fixture: B (x %.0f) is outside A's sight and within %.0f px of A" % [av_b.global_position.x, Sfx.MAX_DISTANCE])
	var t0 := S.server.tick
	var hp0 := av_a.hp
	var bullets0 := S.server.bullets
	var a_pos := av_a.global_position
	var aim := (av_a.damage_center() - (av_b.global_position + av_b.shoulder_local())).angle()
	B.client.input_override.aim = aim
	B.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	B.client.input_override.buttons = 0
	if not await H.wait(func() -> bool: return S.server.bullets > bullets0, "B's shot on the server"):
		return
	var bid := bullets0 + 1
	var entered := func() -> bool:
		for e: Array in _events(A.client, NetEvent.BULLET_ENTER):
			if int(e[2]) == bid:
				return true
		return false
	await H.wait(entered, "A's BULLET_ENTER for B's bullet")
	await H.wait(func() -> bool: return av_a.hp < hp0, "B's bullet to hit A on the server")
	await H.wait(func() -> bool: return _events(A.client, NetEvent.DAMAGE).size() > 0 and _no_bullets(), "A's damage event")
	await H.ticks(6)
	var t1 := S.server.tick
	# S3.4: no spawn for that bullet at A; one entry, with no shooter id or seq, inside A's sight, one tick past its edge.
	var spawn_at_a := 0
	for e: Array in _outbox(a_id):
		if e[1] == &"event" and int(e[2][0]) == NetEvent.BULLET_SPAWN and int(e[2][2]) == bid:
			spawn_at_a += 1
	var enters := []
	for e: Array in _events(A.client, NetEvent.BULLET_ENTER):
		if int(e[2]) == bid:
			enters.append(e)
	check(spawn_at_a == 0 and _events(A.client, NetEvent.BULLET_SPAWN).filter(func(e: Array) -> bool: return int(e[2]) == bid).is_empty(),
		"S3.4: no BULLET_SPAWN for B's bullet %d was sent to or reached A" % bid)
	if not check(enters.size() == 1, "S3.4: A got exactly one BULLET_ENTER for it (%d)" % enters.size()):
		return
	var en: Array = enters[0]
	var pos: Vector2 = en[3]
	var vel: Vector2 = en[4]
	var poly := _sight_of(a_id)
	check(en.size() == 5 and not en.has(b_id) and typeof(en[3]) == TYPE_VECTOR2 and typeof(en[4]) == TYPE_VECTOR2 and av_a.global_position == a_pos,
		"S3.4: the entry is [kind, tick, bullet id, position, velocity]: no shooter id, no seq (A did not move: %s)" % [en])
	check(_in_sight(poly, pos) and not _in_sight(poly, pos - vel * DT) and pos.distance_to(av_b.global_position) > 100.0,
		"S3.4: it enters at %s, inside A's sight, one tick past the edge (from %s; B at %s)" % [pos, pos - vel * DT, av_b.global_position])
	var sp := _spawn_event(b_id, bid)
	check(not sp.is_empty() and sp[6] == vel and pos.distance_to(_bullet_at(sp, int(en[1]))) < 0.01,
		"F2: the entry's position is the bullet's at the entry's tick on the spawn's timeline (spawn %s; entry tick %d at %s)"
		% [sp.slice(1, 2) + sp.slice(5, 6) if not sp.is_empty() else [], int(en[1]), pos])
	var rec := {}
	for r: Dictionary in A.client.cosmetic_log:
		if int(r.id) == bid:
			rec = r
	check(not rec.is_empty() and bool(rec.entered) and int(rec.shooter) == -1 and not bool(rec.predicted)
		and (rec.origin as Vector2).distance_to(pos + vel * float(rec.late) * DT) < 0.01 and int(rec.late) <= 6
		and bool(rec.removed) and rec.removed_by == "end",
		"S3.4: A's client drew it from the entry point (fast-forwarded %s ticks), with no shooter, until the hit event" % rec.get("late", "?"))
	# S3.5: the hit tells A the amount and direction only.
	var dmg := []
	for e: Array in _events(A.client, NetEvent.DAMAGE):
		if int(e[1]) >= t0:
			dmg.append(e)
	var gun_damage := av_b.gun.damage
	check(dmg.size() == 1 and (dmg[0] as Array).size() == 4 and is_equal_approx(float(dmg[0][2]), gun_damage)
		and (dmg[0][3] as Vector2).x < 0.0 and is_equal_approx(av_a.hp, hp0 - gun_damage),
		"S3.5: B's hit on A: A's HP %.0f -> %.0f, and A got one DAMAGE [kind, tick, %.0f, direction %s], nothing else" % [hp0, av_a.hp, gun_damage, dmg[0][3] if dmg.size() > 0 else null])
	var cue := false
	for e: Array in _events(A.client, NetEvent.SOUND):
		cue = cue or (int(e[1]) >= t0 and e.size() == 4 and not e.has(b_id))
	check(cue, "S3.5: A heard the shot as a SOUND cue with no entity id")
	_check_no_leaks("S3.4/S3.5 (B outside the rect, shooting A)", _gone_out + 1, t1)


## N6 / N7a (F1): B, hidden just past A's N13 rect, fires at A with its muzzle inside its own hitbox + 2 px (a short
## muzzle stands in for a steep aim). The bullet enters A's sight only once clear of that margin.
func scenario_muzzle_entry() -> void:
	print("-- muzzle_entry")
	if _abort:
		return
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var md0 := av_b.muzzle_distance
	av_b.muzzle_distance = SHORT_MUZZLE
	av_b.global_position = Vector2(NetServer.sight_rect(av_a).end.x + SHOULDER_PAST_EDGE, av_b.global_position.y)
	await H.ticks(10)
	var t0 := S.server.tick
	var margin := _hitbox(av_b).grow(MUZZLE_MARGIN)
	var muzzle := av_b.global_position + av_b.shoulder_local() + Vector2.LEFT * av_b.muzzle_distance
	if check(not _sees(a_id, b_id) and _in_sight(_sight_of(a_id), muzzle) and margin.has_point(muzzle),
			"fixture: B (shoulder x %.1f) is outside A's sight; its muzzle %s, aimed at A, is inside A's sight and inside B's hitbox + 2 px %s"
			% [av_b.global_position.x, muzzle, margin]):
		var bullets0 := S.server.bullets
		await _b_fires(PI)
		await H.wait(_no_bullets, "B's muzzle shot to end")
		await H.ticks(6)
		var t1 := S.server.tick
		var bid := bullets0 + 1
		var sp := _spawn_event(b_id, bid)
		var truth := H.avatar_truth(b_id)
		var sent := 0
		var near := 0
		for e: Array in _outbox(a_id):
			if e[1] == &"event" and int(e[2][0]) == NetEvent.BULLET_ENTER and int(e[2][2]) == bid:
				sent += 1
				var tr: Dictionary = truth.call(int(e[2][1]))
				if tr.is_empty() or (tr.hitbox as Rect2).grow(MUZZLE_MARGIN).has_point(e[2][3]):
					near += 1
		check(S.server.bullets - bullets0 == 1 and not sp.is_empty() and margin.has_point(sp[5]) and near == 0,
			"F1: no BULLET_ENTER of B's bullet %d went to A within B's hitbox + 2 px (its muzzle %s is inside; %d entries, %d near)"
			% [bid, sp[5] if not sp.is_empty() else null, sent, near])
		var enters := _bullet_events(A.client, NetEvent.BULLET_ENTER, bid)
		var ok := enters.size() == 1 and sent == 1
		if ok:
			var en: Array = enters[0]
			var at: Vector2 = en[3]
			var prev := _bullet_at(sp, int(en[1]) - 1)
			var poly := _sight_of(a_id)
			ok = at.distance_to(_bullet_at(sp, int(en[1]))) < 0.01 and not margin.has_point(at) and _in_sight(poly, at) \
				and (margin.has_point(prev) or not _in_sight(poly, prev))
		check(ok, "F1: A got one BULLET_ENTER, at the first position clear of the margin, on the spawn's timeline (%s)" % [enters])
		_check_no_leaks("F1 (B's muzzle inside its own hitbox, B past A's rect)", t0, t1)
	av_b.muzzle_distance = md0
	av_b.global_position = Vector2(B_FAR_X, av_b.global_position.y)
	await H.ticks(10)


## N6 (F4, F9): a third client C, crouched at the spawn under A's line of fire, sees A shoot B, who is hidden from C. C
## gets the spawn, one BULLET_DESPAWN where the bullet leaves its sight and no hit, and plays the visible shot.
func scenario_third_party_end() -> void:
	print("-- third_party_end")
	if _abort:
		return
	C = H.branch("C")
	if not check(C.start_client("127.0.0.1", H.port) == OK, "client C starts"):
		_abort = true
		return
	if not await H.wait(func() -> bool: return C.client != null and S.server.peers.has(C.my_id), "C to join"):
		_abort = true
		return
	c_id = C.my_id
	C.client.input_override.buttons = NetInput.DOWN_HELD # crouched: A's shots pass over C
	var av_a := H.avatar(a_id)
	var av_b := H.avatar(b_id)
	var av_c := H.avatar(c_id)
	if not await H.wait(func() -> bool: return av_c.crouching and C.client.puppets.has(a_id), "C to crouch at the spawn and draw A"):
		_abort = true
		return
	await H.ticks(10)
	var t_join := int(_outbox(c_id)[0][0])
	check(_sees(c_id, a_id) and not _sees(c_id, b_id),
		"fixture: C (x %.0f, crouched) sees A and not B (x %.0f)" % [av_c.global_position.x, av_b.global_position.x])
	var bullets0 := S.server.bullets
	var hp_b := av_b.hp
	var sounds0 := C.client.sound_log.size()
	A.client.input_override.aim = (av_b.damage_center() - (av_a.global_position + av_a.shoulder_local())).angle()
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	await H.wait(func() -> bool: return av_b.hp < hp_b, "A's bullet to hit B on the server")
	await H.wait(_no_bullets, "A's bullet to end")
	await H.ticks(6)
	var t1 := S.server.tick
	var bid := bullets0 + 1
	var sp := _spawn_event(a_id, bid)
	var b_hits := _bullet_events(B.client, NetEvent.BULLET_HIT, bid)
	if not check(S.server.bullets - bullets0 == 1 and not sp.is_empty() and b_hits.size() == 1
			and _bullet_events(C.client, NetEvent.BULLET_SPAWN, bid).size() == 1,
			"fixture: A's one bullet %d hit B (B got the hit), and C, who sees A, got its spawn" % bid):
		return
	var despawns := _bullet_events(C.client, NetEvent.BULLET_DESPAWN, bid)
	var hits := _bullet_events(C.client, NetEvent.BULLET_HIT, bid)
	var poly_c := _sight_of(c_id)
	var td := int(despawns[0][1]) if despawns.size() == 1 else -1
	var left_view := td > 0 and not _in_sight(poly_c, _bullet_at(sp, td)) and _in_sight(poly_c, _bullet_at(sp, td - 1)) \
		and td < int(b_hits[0][1])
	check(hits.is_empty() and despawns.size() == 1 and left_view,
		"F4: C got no hit for bullet %d and one BULLET_DESPAWN where it left C's sight (tick %d, at %s; the hit on B at tick %d)"
		% [bid, td, _bullet_at(sp, td), int(b_hits[0][1])])
	check(_bullet_events(A.client, NetEvent.BULLET_HIT, bid).is_empty() and _bullet_events(A.client, NetEvent.BULLET_DESPAWN, bid).size() == 1,
		"F4: the shooter A, who cannot see B either, got a despawn and no hit")
	var heard := false
	for r: Array in C.client.sound_log.slice(sounds0):
		heard = heard or (int(r[1]) == NetEvent.GUNSHOT and (r[2] as Vector2).distance_to(sp[5]) < 0.01)
	check(heard, "F9: C, who saw A fire, played the shot at its origin %s" % sp[5])
	_check_no_leaks("F4 (C; B hidden from C since it joined)", t_join, t1, false, c_id, C.client)


## N7 (F7): C is killed in action. A KIA viewer is relevant to itself only: it keeps its own snapshots, gets a GONE for
## A at its next one, and no other avatar, spawn, entry or sound cue.
func scenario_kia_viewer() -> void:
	print("-- kia_viewer")
	if _abort or C == null or C.client == null:
		return
	var p_c: NetServer.Peer = S.server.peers[c_id]
	var av_c := p_c.avatar
	check(C.client.puppets.has(a_id), "fixture: C draws A before it dies")
	var g0 := _gones(C.client, a_id).size()
	var ga0 := _gones(A.client, c_id).size()
	av_c.take_damage(av_c.hp + 1000.0, Vector2.LEFT, av_c.damage_center())
	if not check(p_c.kia, "fixture: C is killed in action (server tick %d)" % p_c.kia_tick):
		return
	var kt := p_c.kia_tick
	await H.wait(func() -> bool: return _gones(C.client, a_id).size() > g0, "the dead C's GONE for A")
	var bullets0 := S.server.bullets
	A.client.input_override.aim = PI # into the spawn room's left wall
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	await H.ticks(15)
	await _b_fires(PI) # from out of C's sight toward A: it enters the sight C had
	await H.wait(_no_bullets, "A's and B's bullets to end")
	await H.ticks(6)
	var t1 := S.server.tick
	var gone_t := int(_gones(C.client, a_id)[-1][1]) if _gones(C.client, a_id).size() > g0 else -1
	check(_gones(C.client, a_id).size() == g0 + 1 and gone_t > kt and gone_t <= kt + NetServer.SNAPSHOT_EVERY
		and not C.client.puppets.has(a_id),
		"F7: the dead C got one GONE for A at its next snapshot (tick %d; KIA at %d) and no longer draws A" % [gone_t, kt])
	var snaps := 0
	var others := 0
	var extra := []
	var own_lethal := 0 # C's own killing hit is sent just after its DEATH (#814), stamped with the death's tick
	for e: Array in _outbox(c_id):
		if e[1] == &"event" and int(e[2][0]) == NetEvent.DAMAGE and int(e[2][1]) == kt:
			own_lethal += 1
			continue
		if int(e[0]) <= kt:
			continue
		if e[1] == &"snapshot":
			snaps += 1
			others += (e[2][3] as Array).size()
		elif e[1] == &"event" and not [NetEvent.DEATH, NetEvent.GONE].has(int(e[2][0])):
			extra.append(e[2])
	check(S.server.bullets - bullets0 == 2 and snaps >= (t1 - kt) / NetServer.SNAPSHOT_EVERY - 1 and others == 0 and extra.is_empty(),
		"F7: since its death C got %d own snapshots listing no other avatar and, while A and B fired %d shots, no spawn, entry or sound cue (%s)"
		% [snaps, S.server.bullets - bullets0, extra])
	check(own_lethal == 1, "F7: the dead C was told its own killing hit once (%d)" % own_lethal)
	check(_gones(A.client, c_id).size() == ga0 + 1, "a KIA avatar is nobody's: A got a GONE for the dead C")


## S3.2 (entering) and S3.3 (re-adding): B walks back toward A; the first snapshot built once A can see B lists it.
func scenario_walk_back_in() -> void:
	print("-- walk_back_in")
	if _abort:
		return
	var av := H.avatar(b_id)
	var entry := {"tick": -1} # a lambda captures locals by value: share a Dictionary
	var watch := func() -> void:
		if int(entry.tick) < 0 and _sees(a_id, b_id):
			entry.tick = S.server.tick
	physics_frame.connect(watch)
	B.client.input_override.move_x = -1.0
	await H.wait(func() -> bool: return av.global_position.x <= B_BACK_X, "B to walk back to x %.0f" % B_BACK_X)
	B.client.input_override.move_x = 0.0
	await H.wait(func() -> bool: return A.client.puppets.has(b_id), "A to draw B again")
	physics_frame.disconnect(watch)
	var t_in := int(entry.tick)
	if not check(t_in > _gone_out, "fixture: A's sight (test-computed) reached B at tick %d" % t_in):
		return
	var first := -1
	var first_lists := false
	for e: Array in _outbox(a_id):
		if e[1] == &"snapshot" and int(e[0]) >= t_in:
			first = int(e[0])
			first_lists = _lists(e[2], b_id)
			break
	check(first_lists and first - t_in < NetServer.SNAPSHOT_EVERY,
		"S3.2: B entered A's sight at tick %d; the first snapshot after it (tick %d) lists B" % [t_in, first])
	var received := false
	for s: Array in A.client.snapshot_log:
		received = received or (int(s[0]) == first and _lists(s, b_id))
	check(received and first > _gone_out and A.client.puppets.has(b_id),
		"S3.3: that snapshot (built after the GONE at %d) reached A and re-created B's puppet" % _gone_out)


## A peer that disconnects mid-raid stays in it (#268, Q23); once its avatar leaves the raid (killed), it is gone for
## everyone who could see it.
func scenario_disconnect_gone() -> void:
	print("-- disconnect_gone")
	if _abort:
		return
	var g0 := _gones(A.client, b_id).size()
	B.set_physics_process(false)
	B.set_process(false)
	B.multiplayer.multiplayer_peer.close()
	await H.wait(func() -> bool: return (S.server.peers[b_id] as NetServer.Peer).disconnected, "the server to see B's disconnect")
	await H.ticks(30)
	check(_gones(A.client, b_id).size() == g0 and A.client.puppets.has(b_id) and S.server.peers.has(b_id),
		"Q23 (#268): B's disconnect sends no GONE; its avatar stays in the raid and A still draws it")
	var av_b := H.avatar(b_id)
	av_b.take_damage(1.0e6, Vector2.LEFT, av_b.global_position, null)
	await H.wait(func() -> bool: return _gones(A.client, b_id).size() > g0, "A's GONE for the killed B")
	var at_once := not A.client.puppets.has(b_id)
	await H.wait(func() -> bool: return not S.server.peers.has(b_id), "B's result to close its peer")
	check(_gones(A.client, b_id).size() == g0 + 1 and at_once and not S.server.peers.has(b_id),
		"GONE on leaving the raid: B's left-behind avatar killed, A got one GONE for it and dropped the puppet at once")
	check(_gones(A.client, b_id).size() == 5,
		"one GONE per time B left A's sight (past the unscoped rect and again once the scope went, #380; wall, walk-out, its death): %d"
		% _gones(A.client, b_id).size())
