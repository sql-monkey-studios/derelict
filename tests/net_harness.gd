extends RefCounted
## The in-process networked raid harness (#154 N9, extracted for #264): SubViewport branches (server S, clients A and
## B, and any extra client), each with its own World2D (separate physics) and its own SceneMultiplayer, joined over real
## ENet on 127.0.0.1 at a random port (20000-45000, one retry). Not a test itself (no test_ prefix, so run_all.sh never
## runs it alone); tests/test_net.gd, tests/test_net_combat.gd, tests/test_net_interest.gd, tests/test_net_fog.gd,
## tests/test_net_capacity.gd and tests/test_net_mobs.gd drive it, and the by-hand tests/perf_net_server.gd uses its
## perf setup (perf_start, perf_run). It also holds the reusable N7a leak checker (leaks, with avatar_truth and
## received_record: #265 S3, for S4 and S5 too; #266 adds mob and body namespaces, mob_truth and body_truth;
## tests/test_net_mobs.gd starts the server with its mobs):
##   var H := NetHarness.new(self)   # self: the test's SceneTree
##   H.arm_watchdog()                # FAIL: after WATCHDOG_SEC, every peer cleaned up, quit(1)
##   if await H.start(): ...         # server + A + B joined and settled
##   H.cleanup()                     # on every exit path
## Rules kept from slice 1: Engine.max_physics_steps_per_frame = 1 (the multiplayer poll runs between every two ticks),
## a timeout on every await (wait), the harness never reads the global Input (clients run on input_override).
## S2.7: before the server starts, Profile.current is set to a read-only sentinel profile; profile_untouched() says
## whether it is still that same, unchanged object. Shared static state: Level.W/H, RoomLibrary, Sfx, CombatFeedback,
## MouseCapture, the autoloads and Profile.current are shared by every branch; every branch uses the same seed.
## Server profiles (#267: an avatar is armed from its server profile's loadout): start() points the server's
## ProfileStore at PROFILE_DIR (emptied first) and gives A and B fresh in-memory profiles, so an empty loadout (the N15
## pistol kit) unless `loadouts` names a fixture for "a" or "b" (a Callable(Profile) that fills it before the client
## joins). Any other branch's profile is a fresh file in PROFILE_DIR.
## Doors (#267 D2: the server and each client build the level's doors, closed, as offline): with `open_doors` (the
## default) start() opens every server door but the vault's before it returns, and waits until each client's door
## entries show it, so the scenarios written before doors were networked (a level without doors) keep their geometry:
## an open door neither collides nor blocks sight. It slides them open silently (no toggle: no sound, no mob hears it).
## tests/test_net_doors.gd turns it off.
## Loot (#267 R1): a real server rolls its loot seed per raid; start() pins it to `loot_seed` (0 by default, so every
## scenario keeps the loot it was written against) unless a test sets -1.

const SEED := 4242
const WATCHDOG_SEC := 60.0
const NET_TIMEOUT_SEC := 10.0
const DT := 1.0 / 60.0
## The sentinel profile's credits: a value no real profile starts with.
const SENTINEL_CREDITS := 987654
## The clustered perf scenario (perf_start `clustered`: N7, and R4's worst case): px between two avatars standing side
## by side, roster mobs moved in beside them, how many of those are killed first (bodies), and the aim the avatars hold
## fire at in perf_run (up and to the right: over each other's heads, across everyone's sight).
const CLUSTER_GAP := 24.0
const CLUSTER_EXTRA := 12
const CLUSTER_BODIES := 4
const CLUSTER_AIM := -1.2
## #267: where the harness server keeps the profiles of branches other than A and B (emptied by start and cleanup).
## This process's own profile dir (#512): per process, so no other test (or a leftover from an aborted run) shares it, and
## set on the server before it starts, so the avoid-rooms union it reads at start (ProfileStore.known_last_rooms) never
## sees the shared user://server_profiles.
static var PROFILE_DIR := "user://test_net_harness_profiles_%d" % OS.get_process_id()

var tree: SceneTree
var checks := 0
var failures := 0
var branches: Array[SubViewport] = []
var raids: Array[NetRaid] = []
var S: NetRaid
var A: NetRaid
var B: NetRaid
var port := 0
var a_id := 0
var b_id := 0
var sentinel: Profile
var _sentinel_text := ""
## The server's mobs as start() found them right after the server started (#266): [Mob, spawn position], spawn order.
var mob_spawns: Array = []
## #267: branch name ("a", "b") -> Callable(Profile) filling that player's server profile before it joins.
var loadouts := {}
## #267 D2: start() opens the server's doors (all but the vault door) for the scenarios that predate networked doors.
var open_doors := true
## #267 R1: the loot seed start() and perf_start() pin on the server (NetRaid.test_loot_seed, a debug-only hook): 0, the
## loot every scenario written before the server rolled its own; -1 lets the server roll, as a real server does.
var loot_seed := 0
## #268: the raid length start() sets on the server (NetRaid.test_raid_duration, a debug-only hook); 0 keeps the level's.
var raid_duration := 0.0
## #269: the server's mobs never target an avatar (NetRaid.test_mob_ignore_peers, a debug-only hook), like --net-mob-ignore-peers.
var mob_ignore_peers := false


func _init(t: SceneTree) -> void:
	tree = t
	Engine.max_physics_steps_per_frame = 1


func check(ok: bool, what: String) -> void:
	checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		failures += 1
		print("FAIL: %s" % what)


## After WATCHDOG_SEC: print FAIL, clean every peer up and quit(1).
func arm_watchdog(sec := WATCHDOG_SEC) -> void:
	tree.create_timer(sec, true, false, true).timeout.connect(func() -> void:
		print("FAIL: watchdog (%.0f s)" % sec)
		cleanup()
		tree.quit(1))


## A branch: its own SubViewport, World2D and SceneMultiplayer, holding one NetRaid (not started) that accepts dev logins
## (as a server) or logs in as dev "t_<name>" (as a client), and gives its client a neutral input_override on join.
func branch(branch_name: String) -> NetRaid:
	var vp := SubViewport.new()
	vp.name = branch_name
	vp.world_2d = World2D.new()
	vp.size = Vector2i(640, 360)
	tree.root.add_child(vp)
	branches.append(vp)
	tree.set_multiplayer(SceneMultiplayer.new(), vp.get_path())
	var raid := NetRaid.new()
	raid.standalone = false
	raid.config = NetLaunch.parse(PackedStringArray(), false)
	raid.config["allow_dev_login"] = true # #156: the harness server accepts dev logins
	raid.config["dev_login"] = "t_" + branch_name.to_lower()
	vp.add_child(raid)
	raid.level_ready.connect(func() -> void: raid.client.input_override = NetInput.new())
	raids.append(raid)
	return raid


## Wait (one physics frame at a time) until `cond` holds; false, counted as a failure, after `timeout` seconds.
func wait(cond: Callable, what: String, timeout := NET_TIMEOUT_SEC) -> bool:
	var until := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() > until:
			print("FAIL: timed out waiting for %s" % what)
			failures += 1
			return false
		await tree.physics_frame
	return true


func ticks(n: int) -> void:
	for i in n:
		await tree.physics_frame


## Start the server (on a random port, one retry) and clients A and B, and wait for both to join. `capture` turns on the
## server's N7a outbox before anything is sent. `mobs` (#266) lets the server spawn the level's mob roster, as a real
## server does; the avatar-only tests (S2, S3) leave it off. Sets the sentinel profile first (S2.7). `with_b` false joins
## A alone and leaves B null (#802: the test joins its own B later); settle() needs both.
func start(seed_value := SEED, capture := false, mobs := false, with_b := true) -> bool:
	sentinel = Profile.new()
	sentinel.credits = SENTINEL_CREDITS
	sentinel.read_only = true # a save() on it would write nothing
	_sentinel_text = var_to_str(sentinel.to_dict())
	Profile.current = sentinel
	S = branch("S")
	S.profiles.dir = PROFILE_DIR # before start_server: that reads the dir for the avoid list
	_wipe_profiles()
	S.capture_outbox = capture
	S.spawn_mobs = mobs
	S.test_loot_seed = loot_seed
	S.test_raid_duration = raid_duration
	S.test_mob_ignore_peers = mob_ignore_peers
	var p := 0
	for attempt in 2:
		p = randi_range(20000, 45000)
		if S.start_server("127.0.0.1", p, seed_value) == OK:
			break
		p = 0
	port = p
	mob_spawns.clear()
	if port != 0 and S.mobs_node != null: # the roster where it spawned, before any frame moves it
		for m in S.mobs_node.get_children():
			if m is Mob:
				mob_spawns.append([m, (m as Mob).global_position])
	check(port != 0, "server binds 127.0.0.1 on a random port")
	if port == 0:
		return false
	check((S.multiplayer as SceneMultiplayer).server_relay == false, "server_relay is off on the server")
	if open_doors:
		for d: Door in S.doors:
			if not (d is VaultDoor):
				d.target_open = true # the server's own slide opens it (_finish_slide), with no sound and no mob alerted
	for who in ["a", "b"]:
		var prof := S.profiles.open(NetAuth.dev_player_id("t_" + who), false) # in memory only; the join finds it cached
		if loadouts.has(who):
			(loadouts[who] as Callable).call(prof)
	A = branch("A")
	var joining: Array[NetRaid] = [A]
	if with_b:
		B = branch("B")
		joining.append(B)
	var started := true
	for c in joining:
		started = c.start_client("127.0.0.1", port) == OK and started
	check(started, "clients start")
	if not await wait(func() -> bool: return joining.all(func(c: NetRaid) -> bool: return c.client != null), "the clients to join"):
		return false
	a_id = A.my_id
	if with_b:
		b_id = B.my_id
	if open_doors and not await wait(_doors_settled, "the server's doors open, as each client sees them"):
		return false
	return true


## open_doors: every server door but the vault's is open, and each client's door entries (the doors in its sight) say
## what the server's doors say.
func _doors_settled() -> bool:
	var states := {}
	for d: Door in S.doors:
		if not (d is VaultDoor) and not d.is_open:
			return false
		states[d.uid] = NetDoors.state_of(d)
	for raid: NetRaid in [A, B]:
		if raid == null:
			continue
		var c := raid.client
		for e: Array in c.doors.values():
			if int(e[1]) != int(states.get(int(e[0]), -1)):
				return false
	return true


## The S4.4 / S4.5 perf setup (#266 D4), shared by tests/test_net_mobs.gd (report only) and tests/perf_net_server.gd (the
## by-hand check): one server with the level's full mob roster as rolled (nothing forced) and `avatars` test avatars
## with no network behind them (remote = false, ids 101..). Spread (the default): each avatar stands beside a roster mob
## picked evenly through the spawn order, so the mobs are spread over the map. `clustered` (N7, and R4's worst case):
## the avatars stand side by side in the spawn room (CLUSTER_GAP apart), all in each other's sight, next to a full swarm
## (RoomLayout.SWARM_MAX new swarm crawlers) and CLUSTER_EXTRA roster mobs moved in beside it, the first CLUSTER_BODIES
## of which the first avatar kills at once, so their bodies lie there too. The raid's own ticking is off: perf_run
## drives events and NetServer.step. Leaves Profile.current alone (no peer ever joins). No clients: A and B stay null.
func perf_start(avatars := 8, seed_value := SEED, clustered := false) -> bool:
	S = branch("S")
	S.spawn_mobs = true
	S.test_loot_seed = loot_seed
	var p := 0
	for attempt in 2:
		p = randi_range(20000, 45000)
		if S.start_server("127.0.0.1", p, seed_value) == OK:
			break
		p = 0
	port = p
	check(port != 0, "perf server binds 127.0.0.1 on a random port")
	if port == 0:
		return false
	S.set_physics_process(false)
	mob_spawns.clear()
	for m in S.mobs_node.get_children():
		if m is Mob:
			mob_spawns.append([m, (m as Mob).global_position])
	var n := mob_spawns.size()
	var spawn := S.level.player_spawn
	for i in avatars:
		var id := 101 + i
		var av := S._spawn_avatar(id, Player.NetRole.SERVER)
		if clustered:
			av.global_position = spawn + Vector2(i * CLUSTER_GAP, 0.0)
		elif n > 0:
			av.global_position = mob_spawns[i * n / avatars][1] + Vector2(40.0, -16.0)
		S.server.add_peer(id, av, false)
	if clustered and avatars > 0:
		var first := avatar(101)
		var x0 := spawn.x + avatars * CLUSTER_GAP + 24.0
		Crawler.spawn_swarm(MobSpawner.CRAWLER_SCENE, S.mobs_node, Vector2(x0, spawn.y), RoomLayout.SWARM_MAX, first,
			S.level.loot_seed, 900)
		var moved := 0
		for e: Array in mob_spawns:
			var m: Mob = e[0]
			if m is Captain or m is Stalker or m is VentMoth: # no special, and no moth: it leaves no body
				continue
			if moved >= CLUSTER_EXTRA:
				break
			m.global_position = Vector2(x0 + 24.0 + moved * 16.0, spawn.y)
			m.velocity = Vector2.ZERO
			if moved < CLUSTER_BODIES:
				m.take_damage(1.0e6, Vector2.LEFT, m.damage_center(), first)
			moved += 1
	return true


## Stamps the end of a physics frame's node processing: added last in processing order (priority above every other node),
## so its _physics_process runs after every mob, avatar and raid node of the tick (perf_run).
class FrameEndProbe extends Node:
	var end_usec := 0

	func _init() -> void:
		process_physics_priority = 1000000

	func _physics_process(_delta: float) -> void:
		end_usec = Time.get_ticks_usec()


## Step the perf server `n` real engine physics frames (avatars kept alive). With `fire` every avatar keeps firing at
## CLUSTER_AIM (the semi-auto pistol's trigger pulled every other tick, as fast as it fires) with its magazine kept full,
## so the ticks run shots, their spawn or entry decisions and _check_bullets for every viewer. Per tick it times (a)
## the net server logic alone (events, NetServer.step and, on a snapshot tick, snapshot_for of every viewer), "ms", and
## (b) the whole tick, "whole": from the moment the physics frame begins (the
## physics_frame signal, where this logic runs) to the end of the last node's _physics_process, so it includes the mobs'
## own AI, rays and move_and_slide as well as the net logic. Both in ms of wall time. "monitor" is Performance
## TIME_PHYSICS_PROCESS, which the engine refreshes only about once a second (the worst physics frame of that second,
## physics server step included), so it is not per tick: one entry per distinct value, an upper-bound cross-check. Every
## snapshot built goes into the server's S4.5 size record (NetServer.note_snapshot), as a sent one would. Returns {"ms",
## "whole", "monitor", "relevant": mean mob and body entries per snapshot, "snaps": snapshots built, "ticks": ticks
## run}.
func perf_run(n: int, fire := false) -> Dictionary:
	var ms := PackedFloat32Array()
	var whole := PackedFloat32Array()
	var monitor := PackedFloat32Array()
	var entries := 0
	var snaps := 0
	var probe := FrameEndProbe.new()
	tree.root.add_child(probe)
	var t0 := 0
	for i in n + 1:
		await tree.physics_frame
		if i > 0:
			whole.append(float(probe.end_usec - t0) / 1000.0)
			var m := float(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS)) * 1000.0
			if monitor.is_empty() or not is_equal_approx(monitor[-1], m):
				monitor.append(m)
		if i == n:
			break
		t0 = Time.get_ticks_usec()
		for id: int in S.server.peers:
			var av := avatar(id)
			av.hp = av.max_hp
			if fire:
				av.ammo = av.gun.magazine_size
				var f := NetInput.new()
				f.seq = i + 1
				f.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED if i % 2 == 0 else 0 # the pistol is semi-auto
				f.aim = CLUSTER_AIM
				(S.server.peers[id] as NetServer.Peer).buffer.append(f)
		var t1 := Time.get_ticks_usec()
		if S.events != null:
			S.events.tick(DT)
		if S.server.step(DT):
			for id: int in S.server.peers:
				var snap: Array = S.server.snapshot_for(id)
				S.server.note_snapshot(snap)
				entries += (snap[5] as Array).size() + (snap[6] as Array).size()
				snaps += 1
		ms.append(float(Time.get_ticks_usec() - t1) / 1000.0)
	probe.queue_free()
	return {"ms": ms, "whole": whole, "monitor": monitor, "relevant": float(entries) / maxf(snaps, 1), "snaps": snaps,
		"ticks": ms.size()}


## The q-quantile (0..1) of `values`: the element at index int(n * q) of the sorted copy (clamped), 0 when empty.
static func percentile(values: Variant, q: float) -> float:
	var a := Array(values)
	if a.is_empty():
		return 0.0
	a.sort()
	return float(a[clampi(int(a.size() * q), 0, a.size() - 1)])


## Wait until both avatars have had 30 server ticks with no repeated or dropped frame and each client draws the other.
func settle() -> bool:
	var settled := func() -> bool:
		if not S.server.peers.has(a_id) or not S.server.peers.has(b_id):
			return false
		for id: int in [a_id, b_id]:
			var p: NetServer.Peer = S.server.peers[id]
			var last_rep: int = p.repeated_at[-1] if not p.repeated_at.is_empty() else -1000
			var last_drop: int = p.dropped_at[-1] if not p.dropped_at.is_empty() else -1000
			if S.server.tick - maxi(last_rep, last_drop) < 30:
				return false
		return A.client.puppets.has(b_id) and B.client.puppets.has(a_id)
	return await wait(settled, "30 clean server ticks for both avatars")


## The server's avatar for peer `id`.
func avatar(id: int) -> Player:
	return (S.server.peers[id] as NetServer.Peer).avatar


## S2.7: Profile.current is still the sentinel, unchanged.
func profile_untouched() -> bool:
	return Profile.current == sentinel and sentinel != null and var_to_str(sentinel.to_dict()) == _sentinel_text


## N7a ground truth for avatar `id` (#265): a Callable(tick) -> {"pos": its server position at that tick, "hitbox": its
## standing collision rect there}, or {} when the server holds no position for that tick.
func avatar_truth(id: int) -> Callable:
	var p: NetServer.Peer = S.server.peers[id]
	var size: Vector2 = ((p.avatar.get_node("CollisionShape2D") as CollisionShape2D).shape as RectangleShape2D).size
	return func(t: int) -> Dictionary:
		if not p.history.has(t):
			return {}
		var at: Vector2 = p.history[t]
		return {"pos": at, "hitbox": Rect2(at.x - size.x / 2.0, at.y - size.y, size.x, size.y)}


## N7a ground truth for server mob `id` (#266): a Callable(tick) -> {"pos": its server position at that tick
## (NetMobs.history: debug builds with the outbox capture on), "hitbox": its collision rect there} while it lives; from
## the tick it is first recorded dead (NetMobs.died) {"dead": true}: a dead mob is a body, not a hidden mob, so its
## position is guarded as the body's (body_truth, the body namespace), and leaks() checks no position against it. {}
## when the server holds no position for that tick.
func mob_truth(id: int) -> Callable:
	var body := body_truth(id)
	var server := S.server
	return func(t: int) -> Dictionary:
		if server.mobs.died.has(id) and t >= int(server.mobs.died[id]):
			return {"dead": true}
		return body.call(t)


## N7a ground truth for the body mob `id` leaves (a body lies where its mob died), and for the mob at any tick: a
## Callable(tick) -> {"pos", "hitbox"} from NetMobs.history, dead or alive, or {} when the server holds no position.
func body_truth(id: int) -> Callable:
	var m := S.server.mobs.mob(id)
	var cs := m.get_node("CollisionShape2D") as CollisionShape2D
	var server := S.server
	return func(t: int) -> Dictionary:
		var h: Dictionary = server.mobs.history.get(id, {})
		if not h.has(t):
			return {}
		var at: Vector2 = h[t]
		var size: Vector2 = (cs.shape as RectangleShape2D).size
		return {"pos": at, "hitbox": Rect2(at + cs.position - size / 2.0, size)}


## N7a ground truth for container `c` (#267: a crate, body or pile lies still): a Callable(tick) -> {"pos": where it
## lies, "hitbox": its drawn box over that spot}.
static func container_truth(c: LootContainer) -> Callable:
	var at := c.global_position
	var size := LootContainer.BODY_SIZE # a body lying down
	if c.kind == LootContainer.Kind.CRATE:
		size = LootContainer.CRATE_SIZE
	elif c.kind == LootContainer.Kind.PILE:
		size = LootContainer.PILE_SIZE
	var box := Rect2(at.x - size.x / 2.0, at.y - size.y, size.x, size.y)
	return func(_t: int) -> Dictionary: return {"pos": at, "hitbox": box}


## #267: every stack uid in the loot payloads (OWN and CONTENTS events, NetLoot.payload_uids) of N7a `entries` with
## t0 <= tick <= t1, as uid -> true.
static func loot_uids(entries: Array, t0: int, t1: int) -> Dictionary:
	var out := {}
	for e: Array in entries:
		if int(e[0]) < t0 or int(e[0]) > t1:
			continue
		for u: int in NetLoot.payload_uids(e[2]):
			out[u] = true
	return out


## A client's received record as N7a entries [server tick, kind, payload]: every snapshot it applied (debug log) and
## every event it accepted, each stamped with the payload's own server tick.
static func received_record(c: NetClient) -> Array:
	var out := []
	for s: Array in c.snapshot_log:
		out.append([int(s[0]), &"snapshot", s])
	for e: Array in c.events:
		out.append([int(e[1]), &"event", e])
	return out


## The N7a leak check (#265 S3; S4 and S5 reuse it). `entries` are [server tick, kind, payload] records sent to or
## received by a viewer V (a NetServer.Peer.outbox, or received_record). `x_id` is an entity that the server's sight rule
## says V cannot see at every tick in [t0, t1]; `truth` is Callable(tick) -> {"pos", "hitbox"} for X (avatar_truth). Every
## record with t0 <= tick <= t1 is checked against each clause; returns one line per leak (empty: clean):
##   - id: X's id as an entity key (a snapshot puppet entry, a BULLET_SPAWN shooter, a GONE subject) or anywhere in the
##     payload as an int (peer ids are ENet's random 32-bit ids, so no counter collides);
##   - position: any Vector2 within 2 px of X's server position at that tick, or inside its hitbox, except a SOUND cue's
##     position (N7: cues carry a position and no id); no truth for a tick is itself reported (never a blind pass);
##   - attacker: a BULLET_HIT/BULLET_DESPAWN of a bullet whose spawn event naming X as shooter was itself sent inside
##     [t0, t1] (a bullet X fired while V could see it names nothing new), or a DAMAGE/DEATH event with any field past
##     the amount and direction (it could name a source).
## Leaves (_leaves) are read through Arrays, Dictionaries (keys too) and every packed array: ints and packed ints are
## ids; Vector2, Vector2i, Rect2 / Rect2i (corners and centre), packed vectors, and consecutive floats (in an Array or a
## packed float array) are positions.
## Containers (#267): with `ns` NetEvent.NS_CONTAINER, X is a container uid and the id clause reads only container keys:
## a container entry (snapshot index 7: the state clause, its stack count) with X's uid, a GONE naming X in that
## namespace, a CONTENTS event naming X (the contents clause: these checks are for a V that has not opened X), and an
## OWN event naming X as V's open container. The position clause is the same, with container_truth.
## Doors (#267 D2): with `ns` NetEvent.NS_DOOR, X is a door uid and the id clause reads only door keys: a door entry
## (snapshot index 8: the state clause, its state) with X's uid, and a GONE naming X in that namespace. There is no
## position clause for a door (its place is the shared seed-built level's, which every client already holds), so `truth`
## is never called.
## `ns` (#266) is X's namespace. NetEvent.NS_AVATAR (the default) is the check above. For a mob (NS_MOB) or a mob body
## (NS_BODY), whose ids are small per-raid counters, the id clause reads only the keys of that namespace: a mob entry
## (snapshot index 5) or a body entry (index 6) with X's id, a GONE naming X in that namespace, and a mob's BULLET_SPAWN
## naming X as shooter; an int elsewhere (a tick, a bullet id, an avatar's id) is not X. The position and attacker
## clauses are the same for every namespace. A truth of {"dead": true} (mob_truth after the mob died) has no position
## to guard at that tick: the mob is a body then, checked in the body namespace.
static func leaks(entries: Array, x_id: int, truth: Callable, t0: int, t1: int, ns := NetEvent.NS_AVATAR) -> PackedStringArray:
	var out := PackedStringArray()
	var x_bullets := {}
	for e: Array in entries:
		var pl: Variant = e[2]
		if int(e[0]) < t0 or int(e[0]) > t1:
			continue
		if e[1] == &"event" and pl is Array and int(pl[0]) == NetEvent.BULLET_SPAWN and _names(pl, 3, x_id, ns, NetEvent.shooter_ns(pl)):
			x_bullets[int(pl[2])] = true
	for e: Array in entries:
		var t: int = e[0]
		if t < t0 or t > t1:
			continue
		var kind: StringName = e[1]
		var pl: Variant = e[2]
		var what := "%s at tick %d" % [kind, t]
		var list_at: int = {NetEvent.NS_AVATAR: 3, NetEvent.NS_MOB: 5, NetEvent.NS_BODY: 6, NetEvent.NS_CONTAINER: 7,
			NetEvent.NS_DOOR: 8}[ns]
		if kind == &"snapshot" and pl is Array and (pl as Array).size() > list_at:
			for entry: Variant in pl[list_at]:
				if entry is Array and int(entry[0]) == x_id:
					out.append("id: %s lists X as a %s entry" % [what, ["puppet", "mob", "body", "container", "door"][ns]])
		var ev_kind := -1
		if kind in [&"event", &"contents", &"own"] and pl is Array and not (pl as Array).is_empty():
			ev_kind = int(pl[0])
			if ns == NetEvent.NS_CONTAINER and ev_kind == NetEvent.CONTENTS and int(pl[2]) == x_id:
				out.append("contents: %s carries X's contents or their end" % what)
			elif ns == NetEvent.NS_CONTAINER and ev_kind == NetEvent.OWN and int(pl[3]) == x_id:
				out.append("id: %s names X as the open container" % what)
			if ev_kind == NetEvent.BULLET_SPAWN and _names(pl, 3, x_id, ns, NetEvent.shooter_ns(pl)):
				out.append("id: %s is a bullet spawn naming X as shooter" % what)
			elif ev_kind == NetEvent.GONE and _names(pl, 2, x_id, ns, NetEvent.gone_ns(pl)):
				out.append("id: %s is a GONE naming X" % what)
			elif ev_kind in [NetEvent.BULLET_HIT, NetEvent.BULLET_DESPAWN] and x_bullets.has(int(pl[2])):
				out.append("attacker: %s ends bullet %d, whose spawn named X" % [what, int(pl[2])])
			elif ev_kind == NetEvent.DAMAGE and (pl as Array).size() != 4:
				out.append("attacker: %s carries %d fields (amount and direction only)" % [what, (pl as Array).size()])
			elif ev_kind == NetEvent.DEATH and (pl as Array).size() != 2:
				out.append("attacker: %s carries %d fields" % [what, (pl as Array).size()])
		var ints := []
		var vecs := []
		_leaves(pl, ints, vecs, ev_kind == NetEvent.SOUND)
		if ns == NetEvent.NS_AVATAR and ints.has(x_id):
			out.append("id: %s holds X's id" % what)
		if vecs.is_empty() or ns == NetEvent.NS_DOOR:
			continue
		var tr: Dictionary = truth.call(t)
		if tr.is_empty():
			out.append("position: no truth for X at tick %d (%s unchecked)" % [t, kind])
			continue
		if tr.has("dead"):
			continue
		for v: Vector2 in vecs:
			if v.distance_to(tr.pos) <= 2.0 or (tr.hitbox as Rect2).has_point(v):
				out.append("position: %s holds %s, at X (%s, hitbox %s)" % [what, v, tr.pos, tr.hitbox])
	return out


## Does event `pl` name X at `at`? For an avatar X (peer ids never collide with a counter) any namespace's field counts;
## for a mob or body X only a field in X's own namespace `field_ns`.
static func _names(pl: Array, at: int, x_id: int, ns: int, field_ns: int) -> bool:
	return pl.size() > at and int(pl[at]) == x_id and (ns == NetEvent.NS_AVATAR or field_ns == ns)


## Every id (int) and position leaf of a payload, depth first (see leaks). `sound`: the payload is a SOUND cue, whose
## position (index 3) is the one position allowed near X (N7).
static func _leaves(v: Variant, ints: Array, vecs: Array, sound := false) -> void:
	if v is Array:
		var a: Array = v
		for i in a.size():
			if sound and i == 3:
				continue
			_leaves(a[i], ints, vecs)
			if i > 0 and typeof(a[i - 1]) == TYPE_FLOAT and typeof(a[i]) == TYPE_FLOAT:
				vecs.append(Vector2(a[i - 1], a[i])) # two float fields side by side may be a position
	elif v is Dictionary:
		for k: Variant in v:
			_leaves(k, ints, vecs)
			_leaves(v[k], ints, vecs)
	elif v is int:
		ints.append(v)
	elif v is Vector2:
		vecs.append(v)
	elif v is Vector2i:
		vecs.append(Vector2(v))
	elif v is Rect2 or v is Rect2i:
		var r := Rect2(v)
		vecs.append_array([r.position, Vector2(r.end.x, r.position.y), Vector2(r.position.x, r.end.y), r.end, r.get_center()])
	elif v is PackedVector2Array:
		vecs.append_array(Array(v))
	elif v is PackedFloat32Array or v is PackedFloat64Array:
		for i in range(1, v.size()):
			vecs.append(Vector2(v[i - 1], v[i]))
	elif v is PackedInt32Array or v is PackedInt64Array:
		ints.append_array(Array(v))


## #267: empty PROFILE_DIR (the harness server's profile files) and, #512, remove the directory itself.
static func _wipe_profiles() -> void:
	var d := DirAccess.open(PROFILE_DIR)
	if d == null:
		return
	for f in d.get_files():
		d.remove(f)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PROFILE_DIR))


## Stop `raid` ticking, close its peer and free its branch now (a test that starts an extra server for a moment).
func free_branch(raid: NetRaid) -> void:
	raid.set_physics_process(false)
	raid.set_process(false)
	if raid.multiplayer.multiplayer_peer != null:
		raid.multiplayer.multiplayer_peer.close()
	var vp := raid.get_parent() as SubViewport
	raids.erase(raid)
	branches.erase(vp)
	tree.set_multiplayer(null, vp.get_path())
	vp.queue_free()


## Stop every raid ticking, close every peer and free every branch. Safe to call more than once.
func cleanup() -> void:
	for raid: NetRaid in raids:
		if raid != null and is_instance_valid(raid):
			raid.set_physics_process(false) # stop ticking (and sending) before the peers close
			raid.set_process(false)
			if raid.multiplayer.multiplayer_peer != null:
				raid.multiplayer.multiplayer_peer.close()
	raids.clear()
	for vp in branches:
		if is_instance_valid(vp):
			tree.set_multiplayer(null, vp.get_path())
			vp.queue_free()
	branches.clear()
	_wipe_profiles()
