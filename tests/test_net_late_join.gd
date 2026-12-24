extends SceneTree
## Late joiners (#802, plan 81 C4.1-C4.3, C4.5, C4.6; decisions L8 and L13; design.md "Networking", "Late joiners").
## Run: godot --headless --path . -s tests/test_net_late_join.gd
## In process on tests/net_harness.gd (server S and clients over real ENet on 127.0.0.1), seed 4242, the server's mobs
## spawned (the roster is frozen), its doors closed, its N7a outbox on. A joins alone and changes the world: in view of
## the spawn it loots a crate, a roster gunner is killed and it opens a door; far below the level, on bare floors this
## test adds to the server's world ("arenas", ARENA_GAP apart, so no sound of one reaches another), every way of going
## on edge and every way of staying calm is played. Thirty seconds of raid later B joins, and twenty after that B dies.
##   C4.1 B's first snapshots show the crate without A's stack, the mob as a body and the door open; B's CONTENTS lack
##        A's stack; the clock B is given is the server's clock at the tick of its join
##   C4.2 every container, body, door and mob reads the same before and after B's join
##   C4.3 the marks, as B finds them: marked and not marked, and the scavenger's notice range 1.25x toward B
##   C4.5 a crate and a mob out of B's sight are in nothing sent to B at its join (the N7a checker)
##   C4.6 B's elapsed counts from its join; offline, on a generated map with the lair, 5 s of raid report 5 s

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const DT := NetHarness.DT
const WATCHDOG_SEC := 240.0
## The arenas: floor tops at ARENA_Y, the n-th from x ARENA_X + n * ARENA_GAP, ARENA_W wide, walled at both ends.
const ARENA_X := 4000.0
const ARENA_Y := 6000.0
const ARENA_GAP := 1400.0
const ARENA_W := 600.0
## The spawn-view fixtures of seed 4242 (spawn at (184, 416), all on the spawn room's floor) and two out of its sight
## (past the right edge of the N13 rect, x 616).
const CRATE_AT := Vector2(312, 416)
const DOOR_AT := Vector2(504, 416)
const MOB_AT := Vector2(360, 416)
const FAR_CRATE_AT := Vector2(840, 240)
const FAR_MOB_AT := Vector2(856, 128)
## Two more doors, opened and broken by a mob.
const MOB_OPENED_DOOR_AT := Vector2(456, 272)
const MOB_BROKEN_DOOR_AT := Vector2(1016, 560)
## The scavenger's notice range toward a dark flashlight is 220 * 0.6 = 132 px, on edge 1.25x that = 165 px (L13).
const BEYOND_ON_EDGE := 180.0
const WITHIN_ON_EDGE := 150.0
const JOIN_AFTER_TICKS := 30 * 60
const B_PLAYS_SEC := 20.0

var H: NetHarness
var S: NetRaid
var A: NetRaid
var B: NetRaid
var a_id := 0
var b_id := 0
var sink := ResultSink.new()
## What A changed in view of the spawn.
var near_crate: LootContainer
var taken_uid := 0
var killed: Mob
var door: Door
## The C4.3 mobs: what the check calls it -> the mob.
var marked := {}
var unmarked := {}
var scavenger: Mob
## The server's clock as it stood after each of its ticks (server tick -> seconds left), sampled between ticks.
var clock_at := {}


class ResultSink extends RaidResultSink:
	var got := {}

	func receive(player_id: String, stats: RaidStats) -> void:
		got[player_id] = stats


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	if await _start() and await changes_in_view():
		await changes_on_edge()
		await late_join()
	check_offline_elapsed()
	H.cleanup()
	print("net late join tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _start() -> bool:
	H.open_doors = false
	if not await H.start(SEED, true, true, false):
		return false
	S = H.S
	A = H.A
	a_id = H.a_id
	S.result_sink = sink
	for e: Array in H.mob_spawns:
		(e[0] as Mob).process_mode = Node.PROCESS_MODE_DISABLED
	physics_frame.connect(func() -> void:
		if is_instance_valid(S) and S.server != null and S.rules != null:
			clock_at[S.server.tick] = S.rules.time_left)
	return true


# --- what A changes in view of the spawn (C4.1) -------------------------------------------------------------------------

func changes_in_view() -> bool:
	print("-- A loots a crate, a mob dies and A opens a door, in view of the spawn")
	near_crate = _crate(CRATE_AT)
	door = _door(DOOR_AT)
	killed = _roster(MOB_AT)
	if not check(near_crate != null and door != null and killed != null and not door.is_open
			and not near_crate.inventory.items().is_empty(), "fixture: a filled crate, a closed door and a mob by the spawn"):
		return false
	_place(a_id, CRATE_AT + Vector2(14, 0))
	await H.ticks(5)
	A.send_raid_intent({"action": RaidIntents.OPEN, "container": near_crate.uid})
	if not await H.wait(func() -> bool: return A.client.contents_id == near_crate.uid, "A's open crate"):
		return false
	taken_uid = near_crate.inventory.items()[0].uid
	A.send_raid_intent({"action": RaidIntents.TRANSFER, "item": taken_uid, "from": RaidIntents.GRID_CONTAINER})
	await H.wait(func() -> bool: return A.client.bag.with_uid(taken_uid).size() == 1, "A's take")
	check(near_crate.inventory.with_uid(taken_uid).is_empty(), "fixture: A took a stack from the crate")
	A.send_raid_intent({"action": RaidIntents.CLOSE})
	killed.take_damage(1.0e6, Vector2.LEFT, killed.damage_center(), H.avatar(a_id))
	check(killed.state == Mob.State.DEAD, "fixture: the mob is dead")
	var by_door := _spawn(MobSpawner.MOB_SCENE, DOOR_AT + Vector2(56, 0), true)
	marked["a mob near a door A opened"] = by_door
	_place(a_id, DOOR_AT + Vector2(-16, 0))
	await H.ticks(5)
	check(not by_door.stirred, "fixture: the mob by the door is calm before A opens it")
	A.send_raid_intent({"action": RaidIntents.DOOR, "door": door.uid, "open": true})
	var opened: bool = await H.wait(func() -> bool: return door.is_open, "A to open the door")
	check(by_door.hp == by_door.max_hp, "fixture: the mob by the door was not hurt: only the door can mark it")
	return opened


# --- every way of going on edge, and of staying calm (C4.3) -------------------------------------------------------------

func changes_on_edge() -> void:
	print("-- shots, hits, doors, a grenade, a pack, a moth, the captain; footsteps, melee noise, the stalker")
	for i in 10:
		var x0 := _arena_x(i)
		_solid(Rect2(x0, ARENA_Y, ARENA_W, 16))
		_solid(Rect2(x0, ARENA_Y - 100.0, 16, 100))
		_solid(Rect2(x0 + ARENA_W - 16.0, ARENA_Y - 100.0, 16, 100))
	await _heard_shot(0)
	var hurt := _spawn(MobSpawner.MOB_SCENE, _at(1, 200.0), true)
	check(not hurt.stirred, "fixture: the gunner is calm before A hurts it")
	hurt.hp = hurt.max_hp * 0.2 # it retreats rather than fights, so only the damage trigger can mark it
	hurt.take_damage(5.0, Vector2.RIGHT, hurt.damage_center(), H.avatar(a_id))
	check(hurt.state == Mob.State.RETREAT, "fixture: the hurt gunner retreats, never having fought")
	marked["a gunner A hurt"] = hurt
	var by_grenade := _spawn(MobSpawner.MOB_SCENE, _at(2, 250.0), true)
	check(not by_grenade.stirred, "fixture: the mob by the grenade is calm before it goes off")
	Grenade.explode(S.mobs_node, _at(2, 100.0) + Vector2(0, -8))
	check(by_grenade.hp == by_grenade.max_hp, "fixture: the grenade did not hurt it: only the bang can mark it")
	marked["a mob near a grenade"] = by_grenade
	_mob_doors()
	await _pack(3)
	await _moth(4)
	await _footsteps(5)
	await _melee_noise(6)
	var stalker := _spawn(MobSpawner.STALKER_SCENE, _at(7, 200.0), true)
	stalker.take_damage(5.0, Vector2.RIGHT, stalker.damage_center(), H.avatar(a_id))
	check((stalker as Stalker).is_staggered(), "fixture: the stalker was hit (it staggers; its HP never changes)")
	unmarked["the stalker after a hit"] = stalker
	unmarked["a mob that heard nothing"] = _spawn(MobSpawner.MOB_SCENE, _at(8, 200.0), false)
	await _park_a()
	await _captain_call()


## A fires away from a scavenger behind a wall: it hears, goes ALERT and cannot see A.
func _heard_shot(arena: int) -> void:
	_solid(Rect2(_arena_x(arena) + 90.0, ARENA_Y - 100.0, 16, 100))
	_place(a_id, _at(arena, 50.0))
	scavenger = _spawn(MobSpawner.SCAV_SCENE, _at(arena, 200.0), false)
	scavenger.patrol_speed = 0.0 # it stands where the distances below are measured from
	await H.ticks(10)
	check(not scavenger.stirred and scavenger.state == Mob.State.PATROL, "fixture: the scavenger starts calm")
	A.client.input_override.aim = PI
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	await H.wait(func() -> bool: return scavenger.stirred, "the scavenger to hear A's shot", 3.0)
	check(scavenger.state == Mob.State.ALERT, "C4.3: the scavenger that heard A's shot went ALERT")
	marked["a scavenger that heard A's shots"] = scavenger


func _mob_doors() -> void:
	var opened := _door(MOB_OPENED_DOOR_AT)
	var broken := _door(MOB_BROKEN_DOOR_AT)
	var opener := _spawn(MobSpawner.MOB_SCENE, _at(9, 500.0), true)
	var by_opened := _spawn(MobSpawner.MOB_SCENE, MOB_OPENED_DOOR_AT + Vector2(-56, 0), true)
	var by_broken := _spawn(MobSpawner.MOB_SCENE, MOB_BROKEN_DOOR_AT + Vector2(56, 0), true)
	opened.open(opener)
	broken.break_open(opener)
	check(by_opened.state == Mob.State.ALERT and by_broken.state == Mob.State.ALERT,
		"fixture: the mobs by the doors another mob opened and broke heard them")
	unmarked["a mob near a door another mob opened"] = by_opened
	unmarked["a mob near a door another mob broke"] = by_broken


## A two-crawler pack: the first sees A; the second, behind a wall from A, joins through the pack alert.
func _pack(arena: int) -> void:
	_solid(Rect2(_arena_x(arena) + 180.0, ARENA_Y - 100.0, 16, 100))
	_place(a_id, _at(arena, 40.0))
	A.client.input_override.aim = 0.0
	await H.ticks(5)
	var pack := Crawler.spawn_swarm(MobSpawner.CRAWLER_SCENE, S.mobs_node, _at(arena, 120.0), 2, H.avatar(a_id),
		S.level.loot_seed, 900)
	pack[1].global_position = _at(arena, 250.0)
	await H.wait(func() -> bool: return pack[0].state == Mob.State.FIGHT, "the first crawler to fight", 3.0)
	for c in pack:
		c.process_mode = Node.PROCESS_MODE_DISABLED
	check(pack[1].state == Mob.State.FIGHT, "fixture: the packmate behind the wall joined the fight")
	marked["a crawler that entered FIGHT"] = pack[0]
	marked["its packmate that joined it"] = pack[1]


func _moth(arena: int) -> void:
	_place(a_id, _at(arena, 160.0))
	await H.ticks(5)
	var moth := _spawn(MobSpawner.MOTH_SCENE, _at(arena, 200.0) + Vector2(0, -80), false)
	await H.wait(func() -> bool: return (moth as VentMoth).phase == VentMoth.Phase.SWOOP, "the moth to swoop", 5.0)
	moth.process_mode = Node.PROCESS_MODE_DISABLED
	marked["a vent moth that swooped"] = moth


## A runs up to a wall with a gunner behind it: footsteps only.
func _footsteps(arena: int) -> void:
	_solid(Rect2(_arena_x(arena) + 140.0, ARENA_Y - 100.0, 16, 100))
	_place(a_id, _at(arena, 40.0))
	await H.ticks(10)
	var gunner := _spawn(MobSpawner.MOB_SCENE, _at(arena, 180.0), false)
	await H.ticks(3)
	A.client.input_override.move_x = 1.0
	var heard: bool = await H.wait(func() -> bool: return gunner.state == Mob.State.ALERT, "the gunner to hear footsteps", 3.0)
	A.client.input_override.move_x = 0.0
	check(heard, "fixture: the gunner behind the wall heard A's footsteps")
	gunner.process_mode = Node.PROCESS_MODE_DISABLED
	unmarked["a gunner that heard only footsteps"] = gunner


## A swings at the air with a gunner behind a thin wall at its back: melee noise only.
func _melee_noise(arena: int) -> void:
	_solid(Rect2(_arena_x(arena) + 278.0, ARENA_Y - 100.0, 8, 100))
	_place(a_id, _at(arena, 296.0))
	A.client.input_override.aim = 0.0
	await H.ticks(10)
	var gunner := _spawn(MobSpawner.MOB_SCENE, _at(arena, 262.0), false)
	await H.ticks(3)
	check(gunner.state == Mob.State.PATROL, "fixture: the gunner behind A has heard nothing yet")
	A.client.input_override.buttons = NetInput.MELEE_PRESSED
	await physics_frame
	A.client.input_override.buttons = 0
	var heard: bool = await H.wait(func() -> bool: return gunner.state == Mob.State.ALERT, "the gunner to hear the swing", 3.0)
	check(heard, "fixture: the gunner behind the wall heard A's swing")
	gunner.process_mode = Node.PROCESS_MODE_DISABLED
	unmarked["a gunner that heard only melee noise"] = gunner


func _park_a() -> void:
	A.client.input_override.aim = 0.0
	_place(a_id, _at(9, 100.0))
	await H.ticks(5)


## The captain at half HP calls its vent crawlers; A, far off, is out of their sight.
func _captain_call() -> void:
	var captain: Captain = null
	for e: Array in H.mob_spawns:
		if e[0] is Captain:
			captain = e[0]
	if not check(captain != null, "fixture: the server has a captain"):
		return
	captain.take_damage((captain.hp - captain.max_hp * 0.5) / (1.0 - captain.soak), Vector2.LEFT, captain.damage_center(), null)
	captain.process_mode = Node.PROCESS_MODE_INHERIT
	await H.wait(func() -> bool: return captain.vent_crawlers().size() >= Captain.VENT_WAVE, "the captain's vent wave", 3.0)
	captain.process_mode = Node.PROCESS_MODE_DISABLED
	var crawlers := captain.vent_crawlers()
	for i in crawlers.size():
		crawlers[i].process_mode = Node.PROCESS_MODE_DISABLED
		check(crawlers[i].state != Mob.State.FIGHT, "fixture: vent crawler %d has not fought: only the call can mark it" % (i + 1))
		marked["vent crawler %d the captain called" % (i + 1)] = crawlers[i]


# --- B joins (C4.1, C4.2, C4.3, C4.5, C4.6) -----------------------------------------------------------------------------

func late_join() -> void:
	print("-- thirty seconds later B joins")
	await H.ticks(JOIN_AFTER_TICKS)
	check(scavenger.stirred and scavenger.state == Mob.State.PATROL,
		"C4.3: thirty seconds on, the scavenger is back in PATROL and still on edge")
	scavenger.process_mode = Node.PROCESS_MODE_DISABLED
	var nothing: Mob = unmarked["a mob that heard nothing"]
	nothing.process_mode = Node.PROCESS_MODE_DISABLED
	var before := _world_state()
	B = H.branch("B")
	var told := [-1.0] # B's clock the moment its client is built, before it has counted a tick
	B.level_ready.connect(func() -> void: told[0] = B.client.time_left)
	check(B.start_client("127.0.0.1", H.port) == OK, "B starts")
	if not await H.wait(func() -> bool: return B.client != null and S.server.peers.has(B.my_id), "B to join"):
		return
	b_id = B.my_id
	# The two clocks are compared for the same server tick (B's first outbox record is its raid_info): read at the same
	# moment, B's trails the server's by the delivery delay.
	var sent: Array = (S.server.peers[b_id] as NetServer.Peer).outbox[0]
	check(sent[1] == &"raid_info" and clock_at.has(int(sent[0])), "fixture: the server's clock at the tick of B's join")
	var joined_clock: float = clock_at.get(int(sent[0]), 0.0)
	check(S.rules.raid_duration - joined_clock >= JOIN_AFTER_TICKS * DT, "fixture: B joins at least 30 s into the raid")
	check(absf(float(told[0]) - joined_clock) <= DT + 0.001,
		"C4.1: B's clock is the server's within one tick (%.3f and %.3f)" % [told[0], joined_clock])
	await H.wait(func() -> bool: return B.client.snapshot_log.size() >= 3, "B's first snapshots")
	await H.ticks(30)
	var after := _world_state()
	check(before == after, "C4.2: B's join changed no container, body, door or mob (%d of them)" % before.size())
	if before != after:
		for i in maxi(before.size(), after.size()):
			if i >= before.size() or i >= after.size() or before[i] != after[i]:
				print("  before %s after %s" % [before.slice(i, i + 1), after.slice(i, i + 1)])
				break
	check_first_snapshots()
	check_no_leak_at_join()
	check_marks()
	await check_contents()
	await check_notice_range()
	await check_elapsed(joined_clock)


func check_first_snapshots() -> void:
	var snap: Array = B.client.snapshot_log[0]
	var crate := _entry(snap[7], near_crate.uid)
	check(not crate.is_empty() and int(crate[3]) == near_crate.inventory.items().size(),
		"C4.1: B's first snapshot shows the crate with the stacks A left (%s)" % [crate])
	var mob_id := S.server.mobs.id_of(killed)
	var body_id: int = S.server.mobs.body_of(mob_id)
	check(body_id > 0 and not _entry(snap[6], body_id).is_empty() and _entry(snap[5], mob_id).is_empty(),
		"C4.1: B's first snapshot shows the dead mob as a body, not a mob")
	var d := _entry(snap[8], door.uid)
	check(not d.is_empty() and int(d[1]) == NetDoors.OPEN, "C4.1: B's first snapshot shows the door open (%s)" % [d])


func check_contents() -> void:
	_place(b_id, CRATE_AT + Vector2(14, 0))
	await H.ticks(10)
	B.send_raid_intent({"action": RaidIntents.OPEN, "container": near_crate.uid})
	await H.wait(func() -> bool: return B.client.contents_id == near_crate.uid, "B's open crate")
	check(B.client.contents != null and B.client.contents.with_uid(taken_uid).is_empty()
		and B.client.contents.items().size() == near_crate.inventory.items().size(),
		"C4.1: B's CONTENTS show the crate without A's stack")
	B.send_raid_intent({"action": RaidIntents.CLOSE})


func check_no_leak_at_join() -> void:
	var out: Array = (S.server.peers[b_id] as NetServer.Peer).outbox
	var t0 := int(out[0][0])
	var t1 := t0 + 30
	var snaps := out.filter(func(e: Array) -> bool: return e[1] == &"snapshot" and int(e[0]) <= t1).size()
	var far_crate := _crate(FAR_CRATE_AT)
	var far_mob := _roster(FAR_MOB_AT)
	if not check(far_crate != null and far_mob != null and snaps >= 5, "fixture: a crate and a mob out of B's sight, %d snapshots" % snaps):
		return
	var seen := NetHarness.leaks(out, near_crate.uid, NetHarness.container_truth(near_crate), t0, t1, NetEvent.NS_CONTAINER)
	check(not seen.is_empty(), "control: the checker finds the crate B does see")
	var found := NetHarness.leaks(out, far_crate.uid, NetHarness.container_truth(far_crate), t0, t1, NetEvent.NS_CONTAINER)
	check(found.is_empty(), "C4.5: nothing sent to B at its join names or places the unseen crate %s" % [found.slice(0, 3)])
	var near_mob: Mob = marked["a mob near a door A opened"]
	var near_id := S.server.mobs.id_of(near_mob)
	seen = NetHarness.leaks(out, near_id, H.mob_truth(near_id), t0, t1, NetEvent.NS_MOB)
	check(not seen.is_empty(), "control: the checker finds the mob B does see")
	var id := S.server.mobs.id_of(far_mob)
	found = NetHarness.leaks(out, id, H.mob_truth(id), t0, t1, NetEvent.NS_MOB)
	check(found.is_empty(), "C4.5: nothing sent to B at its join names or places the unseen mob %s" % [found.slice(0, 3)])


func check_marks() -> void:
	check(marked.size() == 7 + Captain.VENT_WAVE and unmarked.size() == 6,
		"fixture: every case of C4.3 is there (%d marked, %d not)" % [marked.size(), unmarked.size()])
	for m: Mob in marked.values() + unmarked.values():
		if not m.stir_enabled:
			check(false, "fixture: the rule is on for every mob of the cases")
	for what: String in marked:
		var m: Mob = marked[what]
		check(m.stirred, "C4.3 marked when B arrives: %s" % what)
	for what: String in unmarked:
		var m: Mob = unmarked[what]
		check(not m.stirred, "C4.3 not marked when B arrives: %s" % what)


## B stands, flashlight off, just beyond the on-edge range of the calmed scavenger, then just inside it.
func check_notice_range() -> void:
	H.avatar(b_id).flashlight_on = false
	_place(b_id, scavenger.global_position + Vector2(BEYOND_ON_EDGE, 0))
	await H.ticks(10)
	scavenger.process_mode = Node.PROCESS_MODE_INHERIT
	await H.ticks(20)
	check(scavenger.state == Mob.State.PATROL, "C4.3: the scavenger does not notice B %d px off" % int(BEYOND_ON_EDGE))
	_place(b_id, scavenger.global_position + Vector2(WITHIN_ON_EDGE, 0))
	var noticed: bool = await H.wait(func() -> bool: return scavenger.state != Mob.State.PATROL, "the scavenger to notice B", 2.0)
	check(noticed and scavenger.target == H.avatar(b_id),
		"C4.3: it notices B %d px off, beyond its normal 132 px (dark flashlight)" % int(WITHIN_ON_EDGE))
	scavenger.process_mode = Node.PROCESS_MODE_DISABLED


func check_elapsed(joined_clock: float) -> void:
	await H.wait(func() -> bool: return S.rules.time_left <= joined_clock - B_PLAYS_SEC, "twenty seconds of B's run", 120.0)
	var id := NetAuth.dev_player_id("t_b")
	H.avatar(b_id).take_damage(1.0e6, Vector2.LEFT)
	if not await H.wait(func() -> bool: return sink.got.has(id) and B.client.result != null, "B's result"):
		return
	var st: RaidStats = sink.got[id]
	check(absf(st.elapsed - B_PLAYS_SEC) <= DT + 0.001, "C4.6: B's elapsed counts from its join (%.3f s)" % st.elapsed)
	check(absf(B.client.result.elapsed - st.elapsed) <= 0.001, "C4.6: B's RESULT carries it (%.3f s)" % B.client.result.elapsed)


## C4.6 offline, where no run stores a join clock: the generated map raises the clock to 1800 s after the run's setup.
func check_offline_elapsed() -> void:
	print("-- offline, on a generated map with the lair")
	var root_node := Node2D.new()
	var level := Level.new()
	level.name = "Level"
	var player: Player = preload("res://scenes/player.tscn").instantiate()
	player.name = "Player"
	var raid := Raid.new()
	raid.name = "Raid"
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	root_node.add_child(level)
	root_node.add_child(player)
	root_node.add_child(raid)
	root.add_child(root_node)
	check(level.has_lair() and raid.time_left == 1800.0, "fixture: an offline raid of 1800 s")
	raid.step(5.0)
	raid.run.end(Raid.Outcome.MIA)
	check(absf(raid.run.stats.elapsed - 5.0) <= 0.001, "C4.6: offline, a run ended after 5 s reports 5 s (%.3f s)" % raid.run.stats.elapsed)
	paused = false
	root_node.queue_free()


# --- helpers ------------------------------------------------------------------------------------------------------------

func _arena_x(n: int) -> float:
	return ARENA_X + n * ARENA_GAP


## The floor spot `dx` px into arena `n`.
func _at(n: int, dx: float) -> Vector2:
	return Vector2(_arena_x(n) + dx, ARENA_Y)


## A solid box in the server's world only.
func _solid(rect: Rect2) -> void:
	var body := StaticBody2D.new()
	body.collision_layer = Layers.WORLD
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = rect.size
	shape.shape = box
	body.add_child(shape)
	S.level.add_child(body)
	body.global_position = rect.get_center()


## A server mob of the test's own, as the raid's are (stirrable, on the wire); `frozen` ones never tick.
func _spawn(scene: PackedScene, at: Vector2, frozen: bool) -> Mob:
	var m: Mob = scene.instantiate()
	if frozen:
		m.process_mode = Node.PROCESS_MODE_DISABLED
	S.mobs_node.add_child(m)
	m.global_position = at
	return m


## Moves a server avatar (the server decides positions; its client is corrected).
func _place(id: int, at: Vector2) -> void:
	var p := H.avatar(id)
	p.global_position = at
	p.velocity = Vector2.ZERO


func _crate(at: Vector2) -> LootContainer:
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).global_position == at:
			return c
	return null


func _door(at: Vector2) -> Door:
	for d: Door in S.doors:
		if d.global_position == at:
			return d
	return null


func _roster(at: Vector2) -> Mob:
	for e: Array in H.mob_spawns:
		if (e[1] as Vector2) == at:
			return e[0]
	return null


## The entry of a snapshot list with id `id`, or [].
func _entry(list: Array, id: int) -> Array:
	for e: Array in list:
		if int(e[0]) == id:
			return e
	return []


## Every container (bodies' loot too), door and mob of the server's world, in tree order.
func _world_state() -> Array:
	var out := []
	for n in S.find_children("*", "", true, false):
		if n is LootContainer:
			var c := n as LootContainer
			var stacks := []
			for s in c.inventory.items():
				stacks.append([s.uid, s.count])
			out.append(["container", c.uid, c.kind, c.global_position, stacks])
		elif n is Door:
			out.append(["door", (n as Door).uid, NetDoors.state_of(n)])
		elif n is Mob:
			var m := n as Mob
			out.append(["mob", S.server.mobs.id_of(m), m.state, m.hp, m.global_position, m.stirred])
	return out
