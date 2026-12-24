extends SceneTree
## #516 (#154 H4): a puppet whose GONE says its entity left sight fades out instead of vanishing (NetClient units).
## Run: godot --headless --path . -s tests/test_net_gone_fade.gd
## A real NetClient (a PREDICTED local avatar, a NetRaid outside the tree that only spawns puppet nodes into a unit
## world) is fed hand-built snapshots and events and ticked once per physics frame:
##   fade: an avatar's, a mob's and a body's alpha fall from 1 to 0 over NetClient.GONE_FADE_SEC and the node then goes;
##   its position never changes, it is in no live table and a bullet path through it strikes nothing
##   re-sighting: a snapshot built before the GONE leaves the fade running (N11); a newer one brings the same node
##   back at full alpha and the live position (avatar, mob, body)
##   at once: a death (the mob's body entry, the avatar's player-body container, in either arrival order), this
##   avatar's own death (either order) or result, and an extract still remove the puppet at once

const PLAYER_SCENE := preload("res://scenes/player.tscn")
## Well-formed combat own-states (Player.combat_state): alive, and at 0 HP.
const ALIVE := [100.0, 12, false, 0.0, 0, false, 1.0, 0.0, false]
const DEAD := [0.0, 12, false, 0.0, 0, false, 1.0, 0.0, false]
const PEER := 7
const MOB := 3
## An extract zone for the unit level, far from every other position used here.
const EXTRACT := Rect2(1000, 300, 64, 64)

var _checks := 0
var _failures := 0
var _vp: SubViewport
var _raid: NetRaid
var _local: Player
var _dt := 1.0 / 60.0


func _initialize() -> void:
	create_timer(120.0, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (120 s)")
		quit(1))
	await process_frame
	_dt = 1.0 / Engine.physics_ticks_per_second
	_build_world()
	await physics_frame
	await test_avatar_fade()
	await test_mob_and_body_fade()
	await test_resighting()
	await test_mob_resighting()
	await test_deaths_at_once()
	await test_viewer_dead_and_result()
	await test_extract_at_once()
	_raid.free()
	_vp.queue_free()
	await process_frame
	print("net gone fade tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)
	return ok


## A unit world (own World2D, a fixed level), a PREDICTED local avatar, and a NetRaid outside the tree whose
## spawn_puppet / spawn_mob_puppet add nodes to the world's avatars node.
func _build_world() -> void:
	_vp = SubViewport.new()
	_vp.world_2d = World2D.new()
	_vp.size = Vector2i(640, 360)
	root.add_child(_vp)
	var lv := Level.fixed()
	_vp.add_child(lv)
	lv.extracts.clear()
	lv.extracts.append({"rect": EXTRACT, "kind": "open", "name": "Test exit"})
	_local = PLAYER_SCENE.instantiate() as Player
	_local.net_role = Player.NetRole.PREDICTED
	_vp.add_child(_local)
	_local.set_level(lv)
	_local.global_position = lv.player_spawn
	var avatars := Node2D.new()
	_vp.add_child(avatars)
	_raid = NetRaid.new()
	_raid.level = lv
	_raid.avatars_node = avatars
	_raid.my_id = 1


func _client() -> NetClient:
	var c := NetClient.new(_raid, _local)
	c.pause_sending = true
	c.input_override = NetInput.new()
	return c


## Apply snapshot `t` (acking the newest frame, so nothing replays) with these puppet, mob, body and container entries.
func _snap(c: NetClient, t: int, avatars: Array = [], mobs: Array = [], bodies: Array = [], boxes: Array = [],
		combat: Array = ALIVE) -> void:
	var state: Array = c.predicted.get(c.seq, _local.get_move_state())
	var ok := c.store_snapshot([t, c.seq, state, avatars, combat, mobs, bodies, boxes, []])
	if not ok:
		check(false, "fixture: snapshot %d is well-formed" % t)


static func _avatar(at: Vector2) -> Array:
	return [PEER, at, false, false, 1.0, 0.0, true, true, false]


static func _mob(id: int, at: Vector2) -> Array:
	return [id, NetMobs.pack(NetMobs.Kind.GUNNER, 0, false, 1.0), at]


func _tick(c: NetClient, n := 1) -> void:
	for i in n:
		await physics_frame
		c.tick(_dt)


func _event(c: NetClient, ev: Array) -> void:
	if not c.store_event(ev):
		check(false, "fixture: event %s is well-formed" % [ev])


## Ticks a fade lasts: alpha reaches 0 within this many client ticks (one more for rounding).
func _fade_ticks() -> int:
	return int(ceil(NetClient.GONE_FADE_SEC / _dt))


## A node gone from the world: freed, or queued for deletion.
static func _removed(n: Variant) -> bool:
	return not is_instance_valid(n) or (n as Node).is_queued_for_deletion()


## Tick through a fade with snapshots that no longer list the entity (one every 3 ticks, from tick `t`), recording the
## node's alpha and position each tick. Returns {alphas, moved (max px from `at`), ticks (until it went), removed}.
func _watch_fade(c: NetClient, key: Vector2i, node: Node2D, at: Vector2, t: int) -> Dictionary:
	var alphas: Array[float] = []
	var moved := 0.0
	var ticks := 0
	for i in _fade_ticks() + 3:
		if i % 3 == 0:
			_snap(c, t + i)
		await _tick(c)
		if not c.fading.has(key):
			ticks = i + 1
			break
		alphas.append(node.modulate.a)
		moved = maxf(moved, node.global_position.distance_to(at))
	return {"alphas": alphas, "moved": moved, "ticks": ticks, "removed": _removed(node) and not c.fading.has(key)}


## Alphas strictly falling, each within a tick's step of the linear ramp 1 - n * dt / GONE_FADE_SEC.
func _linear_fall(alphas: Array[float]) -> bool:
	var prev := 1.0
	for i in alphas.size():
		var want := 1.0 - float(i + 1) * _dt / NetClient.GONE_FADE_SEC
		if alphas[i] >= prev or absf(alphas[i] - want) > 0.001:
			return false
		prev = alphas[i]
	return true


func test_avatar_fade() -> void:
	print("-- avatar fade")
	var c := _client()
	var key := Vector2i(NetEvent.NS_AVATAR, PEER)
	var p0 := Vector2(400, 400)
	_snap(c, 100, [_avatar(p0)])
	await _tick(c)
	_snap(c, 103, [_avatar(p0 + Vector2(6, 0))])
	await _tick(c, 3)
	_snap(c, 106, [_avatar(p0 + Vector2(12, 0))])
	await _tick(c, 3)
	var node: Player = c.puppets.get(PEER)
	if not check(node != null and node.modulate.a == 1.0, "fixture: A draws the peer's puppet at full alpha"):
		return
	var at := node.global_position
	check(c._struck_body(at + Vector2(-40, -12), at + Vector2(40, -12)),
		"fixture: that bullet path strikes the live puppet")
	_event(c, NetEvent.gone(107, PEER))
	check(not c.puppets.has(PEER) and c.fading.has(key) and is_instance_valid(node) and node.modulate.a == 1.0
		and node.global_position == at,
		"GONE: the puppet leaves the live table at once but its node stays, at full alpha, where it was drawn (%s)" % at)
	var through := not c._struck_body(at + Vector2(-40, -12), at + Vector2(40, -12))
	check(through, "a bullet path through the fading puppet strikes nothing (no hit marker)")
	var w := await _watch_fade(c, key, node, at, 109)
	var alphas: Array[float] = w.alphas
	check(_linear_fall(alphas) and alphas.size() >= _fade_ticks() - 1 and alphas[-1] < 0.1,
		"its alpha falls linearly from 1 to 0 over %.2f s, one step per tick (%s)" % [NetClient.GONE_FADE_SEC, alphas])
	check(float(w.moved) == 0.0, "its position never changes during the fade (moved %.3f px)" % float(w.moved))
	check(bool(w.removed) and int(w.ticks) >= _fade_ticks() and int(w.ticks) <= _fade_ticks() + 1,
		"then it is removed, %d ticks after the GONE (fade %d ticks)" % [int(w.ticks), _fade_ticks()])
	check(not c.puppets.has(PEER), "no live puppet came back without a newer snapshot entry")


func test_mob_and_body_fade() -> void:
	print("-- mob and body fade")
	var c := _client()
	var pm := Vector2(420, 380)
	var pb := Vector2(300, 400)
	_snap(c, 200, [], [_mob(MOB, pm)], [[5, NetMobs.Kind.CRAWLER, pb]])
	await _tick(c, 3)
	_snap(c, 203, [], [_mob(MOB, pm + Vector2(4, 0))], [[5, NetMobs.Kind.CRAWLER, pb]])
	await _tick(c, 3)
	var mob: MobPuppet = c.mob_puppets.get(MOB)
	var body: MobPuppet = c.body_puppets.get(5)
	if not check(mob != null and body != null, "fixture: A draws mob %d and body 5" % MOB):
		return
	var at := mob.global_position
	check(c._struck_body(at + Vector2(-40, -8), at + Vector2(40, -8)), "fixture: that bullet path strikes the live mob")
	var key := Vector2i(NetEvent.NS_MOB, MOB)
	_event(c, NetEvent.gone(204, MOB, NetEvent.NS_MOB))
	check(not c.mob_puppets.has(MOB) and c.fading.has(key) and mob.modulate.a == 1.0 and not mob.is_queued_for_deletion(),
		"mob GONE: the mob puppet leaves the live table and starts fading at full alpha")
	var through := not c._struck_body(at + Vector2(-40, -8), at + Vector2(40, -8))
	check(through, "a bullet path through the fading mob strikes nothing")
	var w := await _watch_fade(c, key, mob, at, 206)
	check(_linear_fall(w.alphas) and float(w.moved) == 0.0 and bool(w.removed)
		and int(w.ticks) >= _fade_ticks() and int(w.ticks) <= _fade_ticks() + 1,
		"the mob puppet fades from 1 to 0 frozen in place and is then removed (%d ticks, %s)" % [int(w.ticks), w.alphas])
	# The body: still listed in the snapshots above (they listed no body, so it already went: re-list it first).
	if body != null and is_instance_valid(body) and not body.is_queued_for_deletion():
		check(false, "fixture: the body puppet went with its entry")
	_snap(c, 230, [], [], [[5, NetMobs.Kind.CRAWLER, pb]])
	await _tick(c)
	body = c.body_puppets.get(5)
	if not check(body != null, "fixture: body 5 drawn again"):
		return
	var bkey := Vector2i(NetEvent.NS_BODY, 5)
	_event(c, NetEvent.gone(231, 5, NetEvent.NS_BODY))
	check(not c.body_puppets.has(5) and c.fading.has(bkey) and body.modulate.a == 1.0,
		"body GONE: the body puppet leaves the live table and starts fading at full alpha")
	var wb := await _watch_fade(c, bkey, body, pb, 233)
	check(_linear_fall(wb.alphas) and float(wb.moved) == 0.0 and bool(wb.removed),
		"the body puppet fades from 1 to 0 where it lay and is then removed (%d ticks)" % int(wb.ticks))


func test_resighting() -> void:
	print("-- re-sighting")
	var c := _client()
	var key := Vector2i(NetEvent.NS_AVATAR, PEER)
	var p0 := Vector2(400, 400)
	_snap(c, 300, [_avatar(p0)])
	await _tick(c, 3)
	_snap(c, 303, [_avatar(p0)])
	await _tick(c, 3)
	var node: Player = c.puppets.get(PEER)
	if not check(node != null, "fixture: A draws the peer"):
		return
	var at := node.global_position
	_event(c, NetEvent.gone(306, PEER))
	await _tick(c, 3)
	var a0 := node.modulate.a
	# Built before the GONE (tick 305 <= 306), delivered after it: newer than A's newest, but ignored (N11).
	_snap(c, 305, [_avatar(p0 + Vector2(30, 0))])
	await _tick(c, 2)
	check(c.newest_tick == 305 and not c.puppets.has(PEER) and c.fading.has(key) and node.global_position == at
		and node.modulate.a < a0,
		"a snapshot built before the GONE (305 <= 306) brings nothing back: the fade runs on, frozen at %s (alpha %.2f)"
			% [at, node.modulate.a])
	var p1 := p0 + Vector2(48, 0)
	_snap(c, 309, [_avatar(p1)])
	await _tick(c)
	check(c.puppets.get(PEER) == node and not c.fading.has(key) and node.modulate.a == 1.0
		and node.global_position == p1 and not node.is_queued_for_deletion(),
		("a snapshot newer than the GONE (309) cancels the fade: the same node is live again at full alpha and the live"
			+ " position %s (%s)") % [p1, node.global_position])
	await _tick(c, _fade_ticks() + 2)
	check(c.puppets.get(PEER) == node and is_instance_valid(node) and node.modulate.a == 1.0,
		"the restored puppet stays (no leftover fade removes it)")


func test_mob_resighting() -> void:
	print("-- mob re-sighting")
	var c := _client()
	var pm := Vector2(420, 380)
	_snap(c, 400, [], [_mob(MOB, pm)])
	await _tick(c, 3)
	var mob: MobPuppet = c.mob_puppets.get(MOB)
	if not check(mob != null, "fixture: A draws the mob"):
		return
	_event(c, NetEvent.gone(402, MOB, NetEvent.NS_MOB))
	_snap(c, 401, [], [_mob(MOB, pm + Vector2(20, 0))]) # built before the GONE: ignored
	await _tick(c, 3)
	check(not c.mob_puppets.has(MOB) and c.fading.has(Vector2i(NetEvent.NS_MOB, MOB)) and mob.modulate.a < 1.0,
		"a mob snapshot built before its GONE leaves it fading")
	var p1 := pm + Vector2(32, 0)
	_snap(c, 404, [], [_mob(MOB, p1)])
	await _tick(c)
	check(c.mob_puppets.get(MOB) == mob and not c.fading.has(Vector2i(NetEvent.NS_MOB, MOB)) and mob.modulate.a == 1.0
		and mob.global_position == p1,
		"a newer mob entry brings the same mob node back at full alpha and the live position (%s)" % mob.global_position)
	# A body: the same rule in the body namespace.
	var pb := Vector2(300, 400)
	_snap(c, 410, [], [_mob(MOB, p1)], [[8, NetMobs.Kind.CRAWLER, pb]])
	await _tick(c, 3)
	var body: MobPuppet = c.body_puppets.get(8)
	if not check(body != null, "fixture: A draws body 8"):
		return
	_event(c, NetEvent.gone(412, 8, NetEvent.NS_BODY))
	_snap(c, 411, [], [_mob(MOB, p1)], [[8, NetMobs.Kind.CRAWLER, pb]]) # built before the GONE: ignored
	await _tick(c, 3)
	var bkey := Vector2i(NetEvent.NS_BODY, 8)
	check(not c.body_puppets.has(8) and c.fading.has(bkey) and body.modulate.a < 1.0,
		"a body snapshot built before its GONE leaves it fading")
	_snap(c, 414, [], [_mob(MOB, p1)], [[8, NetMobs.Kind.CRAWLER, pb]])
	await _tick(c)
	check(c.body_puppets.get(8) == body and not c.fading.has(bkey) and body.modulate.a == 1.0 and body.global_position == pb,
		"a newer body entry brings the same body node back at full alpha where it lies")


func test_deaths_at_once() -> void:
	print("-- deaths at once")
	var c := _client()
	var pm := Vector2(420, 380)
	# Mob death, GONE first (the reliable event before the snapshot of the same tick): the fade starts, then the snapshot
	# that begins its body entry where it stood ends it.
	_snap(c, 500, [], [_mob(MOB, pm)])
	await _tick(c, 3)
	var mob: MobPuppet = c.mob_puppets.get(MOB)
	_event(c, NetEvent.gone(503, MOB, NetEvent.NS_MOB))
	var faded_first := c.fading.has(Vector2i(NetEvent.NS_MOB, MOB))
	_snap(c, 503, [], [], [[9, NetMobs.Kind.GUNNER, pm + Vector2(3, 0)]])
	check(mob != null and faded_first and not c.fading.has(Vector2i(NetEvent.NS_MOB, MOB)) and _removed(mob),
		"mob death (GONE, then the snapshot with its new body entry where it stood): the puppet goes at once, no fade")
	# Mob death, snapshot first: the GONE finds the body already there.
	_snap(c, 506, [], [_mob(4, pm + Vector2(60, 0))], [[9, NetMobs.Kind.GUNNER, pm]])
	await _tick(c, 3)
	var mob4: MobPuppet = c.mob_puppets.get(4)
	_snap(c, 509, [], [], [[9, NetMobs.Kind.GUNNER, pm], [10, NetMobs.Kind.GUNNER, pm + Vector2(60, 2)]])
	_event(c, NetEvent.gone(509, 4, NetEvent.NS_MOB))
	check(mob4 != null and not c.fading.has(Vector2i(NetEvent.NS_MOB, 4)) and _removed(mob4),
		"mob death (the snapshot with its new body first, then the GONE): the puppet goes at once, no fade")
	# A new body somewhere else does not make a mob that left sight a death.
	_snap(c, 512, [], [_mob(6, pm)], [[9, NetMobs.Kind.GUNNER, pm]])
	await _tick(c, 3)
	_event(c, NetEvent.gone(515, 6, NetEvent.NS_MOB))
	_snap(c, 515, [], [], [[9, NetMobs.Kind.GUNNER, pm], [11, NetMobs.Kind.GUNNER, pm + Vector2(200, 0)]])
	check(c.fading.has(Vector2i(NetEvent.NS_MOB, 6)),
		"a new body %d px away (another mob's) leaves a mob that left sight fading" % 200)
	# An old body already in sight at the GONE is not this mob's death either.
	_snap(c, 518, [], [_mob(12, pm + Vector2(0, -40))], [[9, NetMobs.Kind.GUNNER, pm]])
	await _tick(c, 3)
	_event(c, NetEvent.gone(521, 12, NetEvent.NS_MOB))
	_snap(c, 521, [], [], [[9, NetMobs.Kind.GUNNER, pm]])
	check(c.fading.has(Vector2i(NetEvent.NS_MOB, 12)), "a body seen before the GONE (not new) leaves the mob fading")
	# Avatar KIA: its player body container lies where it fell, first listed in the GONE's snapshot.
	var pa := Vector2(380, 400)
	_snap(c, 530, [_avatar(pa)])
	await _tick(c, 3)
	var node: Player = c.puppets.get(PEER)
	_event(c, NetEvent.gone(533, PEER))
	_snap(c, 533, [], [], [], [[77, LootContainer.Kind.PLAYER_BODY, (node.global_position if node != null else pa), 3]])
	check(node != null and not c.fading.has(Vector2i(NetEvent.NS_AVATAR, PEER)) and _removed(node),
		"avatar KIA (GONE, then its new player body container where it stood): the puppet goes at once, no fade")
	# Avatar KIA, snapshot first: the GONE finds the new body already there.
	_snap(c, 534, [_avatar(pa + Vector2(30, 0))])
	await _tick(c, 3)
	node = c.puppets.get(PEER)
	var at_k := node.global_position if node != null else pa
	_snap(c, 535, [], [], [], [[79, LootContainer.Kind.PLAYER_BODY, at_k, 3]])
	_event(c, NetEvent.gone(535, PEER))
	check(node != null and not c.fading.has(Vector2i(NetEvent.NS_AVATAR, PEER)) and _removed(node),
		"avatar KIA (the snapshot with its new player body first, then the GONE): the puppet goes at once, no fade")
	# A crate (not a body) appearing there is no death.
	_snap(c, 536, [_avatar(pa)])
	await _tick(c, 3)
	node = c.puppets.get(PEER)
	_event(c, NetEvent.gone(539, PEER))
	_snap(c, 539, [], [], [], [[78, LootContainer.Kind.CRATE, node.global_position if node != null else pa, 3]])
	check(node != null and c.fading.has(Vector2i(NetEvent.NS_AVATAR, PEER)),
		"a crate entering sight where the avatar stood is no death: it fades")
	await _tick(c, _fade_ticks() + 2)


func test_viewer_dead_and_result() -> void:
	print("-- own death and result")
	var c := _client()
	var pa := Vector2(380, 400)
	_snap(c, 600, [_avatar(pa)], [_mob(MOB, pa + Vector2(50, 0))])
	await _tick(c, 3)
	var node: Player = c.puppets.get(PEER)
	var mob: MobPuppet = c.mob_puppets.get(MOB)
	# A KIA viewer's next snapshot GONEs everyone it knew; its own state there is at 0 HP.
	_event(c, NetEvent.gone(603, PEER))
	_event(c, NetEvent.gone(603, MOB, NetEvent.NS_MOB))
	var faded := c.fading.size() == 2
	_snap(c, 603, [], [], [], [], DEAD)
	check(faded and c.fading.is_empty() and _removed(node) and _removed(mob),
		"this avatar dead (its snapshot at 0 HP): every fade ends at once")
	# Snapshot first: a GONE after this avatar's 0 HP snapshot removes at once.
	var c0 := _client()
	_snap(c0, 650, [_avatar(pa)])
	await _tick(c0, 3)
	var n0: Player = c0.puppets.get(PEER)
	_snap(c0, 653, [], [], [], [], DEAD)
	_event(c0, NetEvent.gone(653, PEER))
	check(n0 != null and c0.fading.is_empty() and _removed(n0),
		"this avatar dead first (its 0 HP snapshot, then the GONE): the puppet goes at once")
	var c2 := _client()
	_snap(c2, 700, [_avatar(pa)])
	await _tick(c2, 3)
	var n2: Player = c2.puppets.get(PEER)
	_event(c2, NetEvent.gone(702, PEER))
	var running := c2.fading.has(Vector2i(NetEvent.NS_AVATAR, PEER))
	var st := RaidStats.new()
	st.finish(Raid.Outcome.EXTRACTED, 120, 0, 3)
	_event(c2, NetEvent.result(703, st))
	check(running and c2.fading.is_empty() and _removed(n2), "this avatar's raid result ends a running fade at once")
	_snap(c2, 706, [_avatar(pa)])
	await _tick(c2, 3)
	var n3: Player = c2.puppets.get(PEER)
	_event(c2, NetEvent.gone(709, PEER))
	check(n3 != null and c2.fading.is_empty() and _removed(n3), "after this avatar's raid result a GONE removes at once")


func test_extract_at_once() -> void:
	print("-- extract at once")
	var c := _client()
	var inside := EXTRACT.get_center() + Vector2(0, 8)
	_snap(c, 800, [_avatar(inside)])
	await _tick(c, 3)
	var node: Player = c.puppets.get(PEER)
	_event(c, NetEvent.gone(803, PEER))
	check(node != null and c.fading.is_empty() and _removed(node),
		"an avatar whose GONE finds it standing in an extract zone (it extracted) goes at once")
	var outside := EXTRACT.position + Vector2(-60, 40)
	_snap(c, 806, [_avatar(outside)])
	await _tick(c, 3)
	node = c.puppets.get(PEER)
	_event(c, NetEvent.gone(809, PEER))
	check(node != null and c.fading.has(Vector2i(NetEvent.NS_AVATAR, PEER)), "one outside every extract zone fades")
	await _tick(c, _fade_ticks() + 2)
