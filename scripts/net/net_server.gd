class_name NetServer
extends RefCounted
## The dedicated server's side of a networked raid (#154, design.md "Networking"). NetRaid owns the nodes and the RPCs;
## this holds the per-peer input buffers (N3), steps every avatar once per physics tick (movement, then combat from the
## same frame: #264), builds each peer's snapshot through relevant() (N7), turns shots, hits, damage and deaths into N11
## events (sent through NetRaid._send, N7a), rolls the salted spread (N12) and arms every avatar from its server profile
## (#267: the real loadout; the N15 pistol kit for an empty one). It never reads the global Input or the local profile.
## Interest management (#265 S3, N7/N13): relevant() is the fog's own rule cast as one segment per point
## (point_in_sight: inside the N13 rect around the shoulder eye, and the segment from the eye clear of LineOfSight.MASK
## in this world, which is being inside the fog's sight polygon), each viewer's eye read once per snapshot tick; a GONE
## goes when an entity leaves a viewer's sight, a bullet whose shooter a viewer cannot see reaches it only as a
## BULLET_ENTER where it enters its sight (N6), and an unseen gunshot within Sfx.MAX_DISTANCE as a SOUND cue (N7). A
## bullet that leaves a peer's sight is despawned for it there (N6), and a KIA viewer is relevant to itself only (N7).
## Server mobs (#266, #36 S4): every mob the raid spawns gets an id in the mob namespace (NetMobs) and every live avatar
## as a candidate; mobs and their bodies reach a viewer through the same sight rule (mob_relevant, body_relevant, with
## GONEs per namespace), mob projectiles through the same N6 rules as an avatar's, and a mob killed by an avatar credits
## that avatar's run (register_kill). R4 (the #36 plan's bandwidth budget): a snapshot over SNAPSHOT_BUDGET bytes drops
## its mob and body entries farthest from the viewer first until it fits (_cut_to_budget); avatars are never dropped.
## Networked loot (#267, #36 S5): each SERVER avatar has its own Looting session (Peer.looting), the RaidIntents actor.
## Raid intents arrive as packets (receive_raid_intent), are budgeted (MAX_RAID_INTENTS_PER_SECOND) and queued, and are
## applied at the start of the next tick, before any avatar steps, in ascending peer id then arrival order, each through
## RaidIntents.apply (reach from that avatar's position at that tick, ownership, state); rejections are counted per peer
## by reason. An OPEN or DOOR also needs a clear line from the avatar's shoulder eye to its target (#267 R1: reach is a
## distance, and a crate or door within it may stand behind a wall or a closed door), else it is BLOCKED. Every crate,
## body and pile in the raid is an entity in the container namespace (container_relevant: the same sight rule on its fog
## points), listed in a snapshot with its visible state only while in sight. A peer gets the contents of the container
## it opened, and only that peer, while it stays open and in reach, and its own bag, pouch, armor and hand on every
## change (_flush_loot, NetLoot payloads). Server doors (#267 D2): the raid's doors (NetRaid.doors, placed as offline)
## are simulated here as offline and change only through a DOOR intent or the simulation; a closed one sits on the world
## layer the sight segment casts against, so point_in_sight sees a door's change at once. Each is an entity in the door
## namespace (door_relevant: the same sight rule on NetDoors.sight_points), listed with its state only while in sight,
## with a GONE when it leaves. Quick-use and grenades (#267 D3): MED and THROW arrive as raid intents (the same queue).
## A thrown grenade is a server projectile in `_live` (kind PROJ_GRENADE) under N6's rules (spawn to the peers that see
## the thrower, an entry where it enters a sight past F1's muzzle margin, a despawn where it leaves); its blast
## (Grenade.detonated) goes as an EXPLOSION to the peers in sight of it and a BLAST cue to the rest within
## Sfx.MAX_DISTANCE, and its damage reaches each victim as a DAMAGE (amount and direction). A DOOR intent the locked
## vault door refuses gets its actor, and only it, a REFUSED event.
## Raid rules (#268, #36 S6): each avatar's run is a RaidRun of NetRaid's one shared Raid (add_peer), and every kill an
## avatar makes, a mob's or another avatar's, by gun, melee or grenade (the thrower's), is credited here once to the
## killer's run (register_kill); a PvP victim's cause is PVP_KILLER. POWER and PAY arrive as raid intents (the same
## queue) and are validated here like OPEN and DOOR (_apply_rule_intent). An extracted avatar is out of play like a KIA
## one (Peer.extracted); a disconnected one stays in the raid (Peer.disconnected, NetRaid's Q23 rule).

## 2^32: the divisor turning a 32-bit hash word into a roll in [0, 1).
const U32_RANGE := 4294967296.0
## N13: the server sight rect, centred on the avatar's shoulder eye: the fog's 640x360 view (SIGHT_VIEW, the same
## constant as FogOfWar.FALLBACK_VIEW) grown on each side by the fog's VIEW_GROW (32) and LOOK_AHEAD, which mirrors
## GameCamera.max_look_ahead (80; test_net_interest checks they agree). LOOK_AHEAD is the unscoped base: an avatar
## whose gun in hand has a scope on the server's own copy (#380, O8) grows by its Player.look_ahead_cap() (160)
## instead, as its camera leads that far (sight_rect). A client can never claim one.
const SIGHT_VIEW := FogOfWar.FALLBACK_VIEW
const LOOK_AHEAD := 80.0
const SIGHT_GROW := FogOfWar.VIEW_GROW + LOOK_AHEAD
## N6 / N7a: a bullet within its shooter's hitbox grown by this many px enters nobody's sight, so a hidden shooter's
## muzzle is never placed (the leak rule's 2 px).
const MUZZLE_MARGIN := 2.0
## Snapshots go out every SNAPSHOT_EVERY ticks (60 Hz / 3 = 20 Hz).
const SNAPSHOT_EVERY := 3
## R4 (the #36 plan): one snapshot must fit one ENet packet, so at most this many bytes of var_to_bytes payload (ENet's
## 1400-byte MTU less its headers; SmallPackets splits it for the network). Never raised: an over-budget snapshot is cut.
const SNAPSHOT_BUDGET := 1200
## S4.5 size record (debug builds): a snapshot of up to SIZE_BUCKETS bytes has its own histogram bucket; a larger one
## counts in the last.
const SIZE_BUCKETS := 4096
## Input buffer trim (N3, a tunable default): when the buffer has stayed above TRIM_ABOVE frames for TRIM_AFTER
## consecutive ticks, drop the oldest down to TRIM_TO.
const TRIM_ABOVE := 6
const TRIM_AFTER := 10
const TRIM_TO := 2
## Ticks of position history kept per avatar (test record), about 10 s.
const HISTORY_TICKS := 600
## Hard cap on one peer's input buffer: frames past it are dropped on arrival (counted in dropped_frames), so a flood
## cannot build an unbounded backlog before the trim runs.
const MAX_BUFFER := 32
## Snapshots kept per peer in the `sent` test record.
const SENT_RECORD := 200
## A frame may carry a seq at most this far past the highest received (plus one per tick the peer was silent: a client that
## stalled N ticks is legitimately N seq ahead); a frame beyond it is dropped on arrival (counted in jumped_frames), so
## one huge seq cannot make the server ignore every later frame. #819: a server that froze counted no such ticks and can
## have lost what was sent meanwhile, so a seq the link's real age explains (Peer.linked_msec) is accepted too.
const MAX_SEQ_JUMP := 2 * MAX_BUFFER
## After this many consecutive ticks with no frame to apply, the repeated held input decays to neutral (axes and buttons
## off, aim kept), so a stalled client stops running instead of repeating its last controls until the connection times out.
const HELD_DECAY_TICKS := 12
## #819 (Q23): a peer with no frame accepted for this many ticks (3 s) makes no extract progress (NetRaid._tick_rules), so a
## frozen or crashed client that ENet has not dropped yet is not extracted.
const SILENT_EXTRACT_TICKS := 180
## Profile intents (#155) per peer per window of INTENT_WINDOW_TICKS server ticks (60 Hz: one second); packets past it are
## dropped unapplied and unanswered (counted in intents_throttled), so a flood cannot force a push and a save each.
const MAX_INTENTS_PER_SECOND := 10
const INTENT_WINDOW_TICKS := 60
## N7a outbox (debug builds with NetRaid.capture_outbox only): payloads kept per peer for this many server ticks (10 s),
## and never more than OUTBOX_MAX entries.
const OUTBOX_TICKS := 600
const OUTBOX_MAX := 8192
## N12: bytes of the per-raid spread salt, drawn from a crypto RNG when the server starts and never sent or logged.
const SALT_BYTES := 16
## N15 kit: a pistol, KIT_MAGS of its magazines as one `ammo` stack, one bandage, an empty pouch. Since #267 only the
## fallback for an empty loadout (and the bag of a test avatar with no profile), and since #268 a loaner (Peer.loaner).
## The smuggler is paid from the server profile's credits (#268), not a per-avatar balance.
const KIT_GUN := &"pistol"
const KIT_MAGS := 3
## Raid intents (#267, N3a) per peer per INTENT_WINDOW_TICKS window; the excess is counted (Peer.raid_throttled) and
## dropped unapplied.
const MAX_RAID_INTENTS_PER_SECOND := 20
## #268: what a PvP victim's result names as its killer (N7a: never a peer id, name or player id).
const PVP_KILLER := "another player"
## #268: the raid-rule intents NetServer applies itself (_apply_rule_intent), never a Looting session.
const RULE_ACTIONS := [RaidIntents.POWER, RaidIntents.PAY]


## Per-peer input state.
class Peer:
	var id := 0
	var avatar: Player
	## The player id (#155; a debug id until #156), the server-side profile it keys, and the raid inventory the avatar
	## carries (the profile's loadout carried in). Empty/null for a test avatar.
	var player_id := ""
	var profile: Profile
	var raid_inventory: Inventory
	## #821: the profile as it was right after this join (before the avatar and any loaner kit), which a voided raid
	## writes back (NetRaid.void_raid). Empty for a test avatar.
	var as_joined := {}
	## True from the moment the peer is accepted until a raid result ends the raid (the networked raid is the only state
	## in this slice). While true every profile intent is rejected: trading is a between-raids action.
	var in_raid := true
	## The intent window (server tick / INTENT_WINDOW_TICKS) and the intents received in it.
	var intent_window := -1
	var intent_count := 0
	## False for a test avatar with no network peer behind it (it gets no snapshots).
	var remote := true
	## Snapshots sent to this peer: [server tick, ack, own state], the last 200 (test record).
	var sent: Array = []
	var buffer: Array[NetInput] = []
	var highest_received := 0
	## Last applied frame (repeated, edges cleared, when no new frame arrives).
	var held := NetInput.new()
	## seq of the last applied frame: the snapshot's ack.
	var ack := 0
	var over_ticks := 0
	var repeated_ticks := 0
	## Consecutive ticks with no buffered frame (reset when one applies): drives the held-input decay.
	var empty_streak := 0
	## Ticks since a frame was last accepted: widens the seq jump cap while the peer is silent.
	var idle_ticks := 0
	var jumped_frames := 0
	## #819: Time.get_ticks_msec() when this link began (join or reattach). The client numbers one frame a tick from then
	## on, so its seq cannot honestly be further than the link's age in ticks.
	var linked_msec := 0
	var repeated_at: Array[int] = []
	var dropped_frames := 0
	var dropped_at: Array[int] = []
	## server tick -> position, the last HISTORY_TICKS ticks.
	var history := {}
	## seq of the frame the avatar is stepping this tick (the N12 spread roll and the bullet spawn event name it).
	var current_seq := 0
	## The secure pouch: the server profile's (#267), or an empty one for a test avatar; it never goes into the body (Q18).
	var pouch := Inventory.secure_pouch(Profile.POUCH_SIZE.x, Profile.POUCH_SIZE.y)
	## Killed in action: out of play (not stepped, in no snapshot), still connected, no respawn. The server tick it died.
	## Since #268 also set for an extracted avatar (`extracted`), which is out of play the same way.
	var kia := false
	## #268: the run ended EXTRACTED: the avatar left the world (out of the tree, no body), the peer stays connected.
	var extracted := false
	## #268 (Q23): the peer disconnected while its run was unfinished; its avatar stays in the raid, killable, with no
	## input, until its result or until the same player id logs in again within the reconnect window (#363,
	## NetServer.reattach). Nothing is sent to it while it is held (remote is false from then on).
	var disconnected := false
	## #363: the current transport (ENet) peer id. `id` is the ENTITY id (the transport id the avatar first joined with) and
	## never changes; a reattach moves only this.
	var net_id := 0
	## #363: the server tick the link dropped (the reconnect window opens here).
	var disconnected_tick := -1
	## #363 (N12): seqs rolled by earlier sessions of this avatar: the spread roll uses roll_base + current_seq, so a
	## reconnecting client (whose seq restarts at 1) never gets an earlier session's rolls again.
	var roll_base := 0
	## #268, the owner's loaner rule: uid -> true for each N15 kit stack the server placed into this peer's empty loadout.
	## Only a preference now (which stacks are stripped first); the loan itself is `loaned`.
	var loaner := {}
	## The loan, per item (split/merge-proof): item id -> units still lent, drawn down as kit units are used up (a reload,
	## a med, a throw: NetRaid._on_items_used). An extract removes these units of each item from what the avatar carries,
	## wherever they sit; a KIA or MIA only the kit-uid stacks parked in the pouch (NetRaid._strip_loaner).
	var loaned := {}
	## #268 F2 (T2): item id -> units the pouch held at the join (the player's own, set only with a loan): never stripped.
	var pre_raid := {}
	## #806: the pouch as last saved mid-raid (NetRaid._pouch_key of its rows).
	var saved_pouch := ""
	## #806: a saved_pouch no pouch can produce ("" is the empty pouch's own key): the file must be rewritten.
	const POUCH_STALE := "?"
	var saved_units := 0
	var kia_tick := -1
	## The shoulder eye it saw from when it died (its snapshot-tick eye): a bullet that ends on the tick it was killed is
	## judged from here (_on_bullet_ended). Vector2.INF while alive.
	var dead_eye := Vector2.INF
	## The N13 rect it saw in when it died (#380: a scope's grow included), read with dead_eye.
	var dead_rect := Rect2()
	## The body left where it died (a LootContainer holding what it carried and wore, minus the pouch: Q18).
	var body: LootContainer
	## N7a test record: [server tick, kind, deep copy of payload] for every payload sent to this peer (debug builds with
	## NetRaid.capture_outbox only), the last OUTBOX_TICKS ticks.
	var outbox: Array = []
	## S3: the entities (peer ids) listed in this peer's last snapshot; one leaving gets this peer a GONE.
	var known := {}
	## S3: the live bullets this peer knows (bullet id -> true): it got a BULLET_SPAWN or BULLET_ENTER and the bullet has
	## not left its sight since. Only they get its end event.
	var known_bullets := {}
	## S4: the mob ids and body ids listed in this peer's last snapshot (each namespace on its own); one leaving gets
	## this peer a namespaced GONE (as does one the R4 cut drops).
	var known_mobs := {}
	var known_bodies := {}
	## S4 (W3): this avatar's run: its kills and kill XP so far (RaidRun.register_kill); since #268 a run of NetRaid's
	## shared Raid (Raid.add_run), whose end is the peer's raid result.
	var run := RaidRun.new()
	## #267 (N3a): this SERVER avatar's Looting session, the RaidIntents actor (its body, bag, pouch, open container and
	## hand); null for any other avatar.
	var looting: Looting
	## Raid intents received and not yet applied: the next tick applies them (N3a's queue).
	var raid_queue: Array = []
	var raid_window := -1
	var raid_count := 0
	## Raid intents applied, dropped over the budget, and rejected by reason (RaidIntents codes; MALFORMED also counts a
	## packet that does not decode).
	var raid_applied := 0
	var raid_throttled := 0
	var raid_rejected := {}
	## The own state (NetLoot.own) may have changed: a bag, pouch or armor change, the session opening or closing
	## something, or an applied intent. The last one sent (without its tick) is kept, so only a real change is sent.
	var own_dirty := true
	var own_last: Array = []
	## The busy bits (NetLoot.busy_of) its last own state carried: a med or armor swap starting or ending sends a new
	## one.
	var busy_last := 0
	## The container whose contents this peer was last sent (0: none open).
	var contents_open := 0
	## The container uids listed in this peer's last snapshot; one leaving gets this peer a GONE (NS_CONTAINER).
	var known_containers := {}
	## #267 D2: the door uids listed in this peer's last snapshot; one leaving gets this peer a GONE (NS_DOOR).
	var known_doors := {}
	## [Signal, Callable] pairs this server connected for the peer, disconnected when it leaves.
	var watches: Array = []


## The raid this server runs (null in unit tests).
var raid: NetRaid
## #269, debug builds only (--net-mob-ignore-peers, set by NetRaid): mobs never get an avatar as a candidate target.
var mobs_ignore_peers := false
var tick := 0
var peers := {} # peer id (the entity id) -> Peer
## #363: live transport links: transport (ENet) peer id -> entity id. Erased the moment ENet reports the drop.
var links := {}
## S3: each viewer's shoulder eye (peer id -> Vector2; Vector2.INF: it sees nothing) for the snapshot tick `_sight_tick`;
## read lazily, once per viewer per snapshot tick (step() drops them after the avatars move on a snapshot tick).
var _eyes := {}
## #380: each viewer's N13 rect (peer id -> Rect2) for the same snapshot tick, read with its eye (_eye): the scope on the
## gun in hand is looked up once per viewer per snapshot tick, never per sight cast.
var _rects := {}
var _sight_tick := -1
## The sight segment cast (point_in_sight), on LineOfSight.MASK: solid tiles block, and so do closed doors (#267 D2), which
## sit on the same world layer; the cast reads the live physics space, so a door's change counts from the moment its
## collision changes. Platforms and ladders do not block.
var _ray := PhysicsRayQueryParameters2D.new()
## #267 R1: the reach line an OPEN or DOOR needs (_line_clear), on the same mask; it may exclude the door it aims at.
var _reach_ray := PhysicsRayQueryParameters2D.new()
## S3: live server bullets: bullet id -> {node: the Projectile, shooter: peer id or mob id, ns: the shooter's namespace
## (NetEvent.NS_AVATAR or NS_MOB), kind: NetEvent.PROJ_*, seq, born: the tick it was fired}, checked every tick for
## entering or leaving a viewer's sight (N6).
var _live := {}
## S4: the raid's mobs and their bodies (ids, entries, positions).
var mobs := NetMobs.new()
## Bullets fired during this tick's avatar loop, announced (spawn, entry, sound) after it (F6: one sight time).
var _fired: Array[int] = []
## S4 (N1): projectiles mobs fired since the last step (a mob shoots in its own _physics_process, after step() in the
## frame), announced in the next step once mobs.record has put every mob where it stood when it fired, and stamped with
## that step's tick, so the spawn, the mob's recorded position (truth) and its snapshot entry agree.
var _mob_fired: Array[int] = []
## True while step() runs the avatar loop.
var _stepping := false
## True while step() applies the raid intent queue (#267 D3: a THROW's grenade is announced after the avatar loop, F6).
var _applying := false
## #267 D3: each live thrown grenade's thrower (Grenade -> peer id), so a kill by its blast is the thrower's.
var _thrown := {}
## The raid's layout seed (an N12 spread input; set by NetRaid.start_server).
var raid_seed := 0
## N12: the per-raid server secret mixed into every spread roll. Never sent, printed, logged or put in any payload.
var _salt := Crypto.new().generate_random_bytes(SALT_BYTES)
## Bullet ids handed out so far (the N11 spawn/hit/despawn events name a bullet by it).
var bullets := 0
## Input packets rejected as malformed (each counted once).
var rejected := 0
## Input packets ignored because the sender has no avatar.
var ignored := 0
## Profile intents (#155): applied to the sender's server-side profile / rejected (malformed, forged, unknown type, or
## nothing to act on, each counted once, nothing changed).
var intents_applied := 0
var intents_rejected := 0
## Intents dropped over the per-peer budget (not applied, no push-back).
var intents_throttled := 0
## S4.5 (debug builds only, a test record over the whole run): the var_to_bytes size of every snapshot sent
## (NetRaid._send calls note_snapshot) or built for a test avatar (the perf harness calls it), as a histogram (index:
## bytes, the last bucket SIZE_BUCKETS and over), their count and the largest.
var snapshot_hist := PackedInt32Array()
var snapshot_count := 0
var snapshot_max := 0
## R4 (debug builds only): the largest snapshot snapshot_for built before any cut, the snapshots it cut, and the mob and
## body entries it dropped to fit SNAPSHOT_BUDGET.
var snapshot_uncut_max := 0
var snapshots_cut := 0
var snapshot_drops := 0
## #267: container uids whose contents changed this tick (an open container's inventory signals it), and the containers
## already watched.
var _container_dirty := {}
var _watched := {}
## The raid's containers, gathered once per tick (_level_containers).
var _boxes: Array = []
var _boxes_tick := -1


func _init(owner: NetRaid) -> void:
	raid = owner
	_ray.collision_mask = LineOfSight.MASK
	_reach_ray.collision_mask = LineOfSight.MASK


## A peer joined: give it an avatar at the spawn. A SERVER avatar's spread, shots, damage and death are wired to this
## server (N11, N12), and it gets its Looting session (#267). `profile` (#155) is the server profile the avatar was armed
## from (arm_avatar): its loadout is the raid inventory and its pouch the peer's pouch.
func add_peer(id: int, avatar: Player, remote := true, profile: Profile = null) -> void:
	var p := Peer.new()
	p.id = id
	p.net_id = id
	p.linked_msec = Time.get_ticks_msec()
	links[id] = id
	p.avatar = avatar
	p.remote = remote
	if profile != null:
		p.profile = profile
		p.pouch = profile.pouch
		if avatar != null:
			p.raid_inventory = avatar.inventory
	peers[id] = p
	if avatar != null and raid != null and raid.rules != null:
		# #268: the avatar's run in the shared raid, set up before this server's own died handler is connected, so the
		# run records the death (what was lost, the killer) before _on_died strips the body; the body is the server's.
		p.run = raid.rules.add_run(avatar)
		p.run.drops_body = false
	else:
		p.run.player = avatar
	if avatar != null and avatar.net_role == Player.NetRole.SERVER:
		avatar.spread_provider = _spread_offset.bind(id)
		avatar.projectile_spawned.connect(_on_projectile.bind(id))
		avatar.grenade_thrown.connect(_on_grenade.bind(id))
		avatar.damaged.connect(_on_damaged.bind(id))
		avatar.died.connect(_on_died.bind(id))
		_open_session(p)
	if avatar != null and not _mobs_ignore():
		for mid in range(1, mobs.count() + 1): # S4: every live mob may notice the new avatar (#263)
			var m := mobs.mob(mid)
			if m != null and m.state != Mob.State.DEAD:
				m.add_target(avatar)


## #269: the debug hook is honoured only in a debug build.
func _mobs_ignore() -> bool:
	return OS.is_debug_build() and mobs_ignore_peers


## S4: a mob joined the raid (spawned under NetRaid's Mobs node): give it an id, every live avatar as a candidate (#263),
## and listen for its death.
func add_mob(m: Mob) -> void:
	if mobs.id_of(m) != 0:
		return
	var id := mobs.register(m)
	for p: Peer in peers.values():
		if not p.kia and p.avatar != null and not _mobs_ignore():
			m.add_target(p.avatar)
	m.died.connect(_on_mob_died.bind(id), CONNECT_ONE_SHOT)


## S4: a projectile a mob fired (a gunner's or scavenger's bullet, a spitter's or the captain's acid, with its spit
## gravity), seen as it enters the tree: it gets a bullet id and goes through the same N6 rules as an avatar's shot. A
## shot from a mob's own _physics_process (after step() in the frame) is announced in the next step, after mobs.record
## (N1: stamped with that tick); one fired inside the avatar loop, after the loop.
func add_mob_projectile(b: Projectile) -> void:
	var mid := mobs.id_of(b.shooter)
	if mid == 0:
		return
	bullets += 1
	var bullet_id := bullets
	b.ended.connect(_on_bullet_ended.bind(bullet_id))
	_live[bullet_id] = {"node": b, "shooter": mid, "ns": NetEvent.NS_MOB,
		"kind": NetEvent.PROJ_ACID if b is AcidSpit else NetEvent.PROJ_BULLET, "seq": 0,
		"gravity": (b as AcidSpit).gravity if b is AcidSpit else 0.0, "born": tick if _stepping else tick + 1}
	if _stepping:
		_fired.append(bullet_id)
	else:
		_mob_fired.append(bullet_id)


## S4: mob `id` died. Its entry ends (each viewer that knew it gets a GONE at its next snapshot) and its body, if it
## left one, gets a body id; the kill goes to the run of the avatar that dealt the killing hit, or (#267 R1) threw the
## grenade that did (Mob.killer() names a player only, so a grenade source is passed on for register_kill to resolve).
func _on_mob_died(_at: Vector2, id: int) -> void:
	var m := mobs.mob(id)
	if m == null:
		return
	mobs.note_death(id)
	var src := m.last_damage_source if is_instance_valid(m.last_damage_source) else null
	register_kill(m.xp_reward(), m, src if src is Grenade else m.killer())


## S4 (Raid.register_kill's rule on the server): the kill and its XP go to the run of `killer`'s avatar; a grenade's
## (#267 D3) to its thrower's (_killer_avatar); a kill naming no avatar (nothing known) is nobody's.
func register_kill(xp: int, mob: Node, killer: Node) -> void:
	var r := run_for(_killer_avatar(killer))
	if r != null:
		r.register_kill(xp, mob)


## The run of the peer whose avatar is `avatar`, or null.
func run_for(avatar: Node) -> RaidRun:
	if avatar == null:
		return null
	for p: Peer in peers.values():
		if p.avatar == avatar:
			return p.run
	return null


## #267: `p`'s server Looting session, a child of its avatar: the RaidIntents actor for the peer's intents, with its
## pouch and its own hand (a StackCursor). It never reads this machine's input. A bag, pouch or armor change, or the
## session opening or closing something, marks the peer's own state for sending; a bag change also re-syncs the guns
## (a gun taken or dropped mid-raid is equipped or gone at once, as offline: #47).
func _open_session(p: Peer) -> void:
	var av := p.avatar
	var lt := Looting.new()
	lt.name = "Looting"
	lt.setup(av)
	lt.pouch = p.pouch
	lt.register_hand(StackCursor.new())
	av.add_child(lt)
	lt.set_process_unhandled_input(false)
	p.looting = lt
	var mark := _mark_own.bind(p.id)
	if av.inventory != null:
		_watch(p, av.inventory.changed, _on_bag_changed.bind(p.id))
	_watch(p, p.pouch.changed, mark)
	if av.armor != null:
		_watch(p, av.armor.changed, mark)
	lt.bag_opened.connect(mark)
	lt.bag_closed.connect(mark)
	lt.opened.connect(_on_opened.bind(p.id))
	lt.closed.connect(mark.unbind(1))


func _watch(p: Peer, sig: Signal, c: Callable) -> void:
	sig.connect(c)
	p.watches.append([sig, c])


func _mark_own(id: int) -> void:
	var p: Peer = peers.get(id)
	if p != null:
		p.own_dirty = true


func _on_bag_changed(id: int) -> void:
	var p: Peer = peers.get(id)
	if p == null or not is_instance_valid(p.avatar):
		return
	p.avatar.sync_guns(Main.carried_guns(p.avatar.inventory))
	p.own_dirty = true


## A session opened container `c`: its contents go to that peer (_flush_loot), and from now on any change to them marks
## them for every peer that has it open.
func _on_opened(c: LootContainer, id: int) -> void:
	_mark_own(id)
	if c != null and not _watched.has(c.uid):
		_watched[c.uid] = true
		c.inventory.changed.connect(_on_container_changed.bind(c.uid))


func _on_container_changed(uid: int) -> void:
	_container_dirty[uid] = true


## One raid intent packet (NetIntent.RAID_MAGIC) from `sender`, already identified by the packet's peer (#267, N3a).
## Counted against the peer's budget first (over it: dropped, raid_throttled); a packet that does not decode is rejected
## as MALFORMED; anything else is queued for the next tick, where RaidIntents validates and applies it. True when queued.
## #268 F2 (T3): a peer whose raid is over (its run ended, whatever the outcome, MIA included, or its result applied) is
## ignored: nothing it sends can put loot into a loadout its result already settled.
func receive_raid_intent(sender: int, bytes: PackedByteArray) -> bool:
	var p: Peer = peers.get(sender)
	if p == null or _raid_done(p) or p.looting == null or not is_instance_valid(p.looting):
		ignored += 1 # #268: an extracted avatar has left the raid
		return false
	var window := floori(tick / float(INTENT_WINDOW_TICKS))
	if p.raid_window != window:
		p.raid_window = window
		p.raid_count = 0
	p.raid_count += 1
	if p.raid_count > MAX_RAID_INTENTS_PER_SECOND:
		p.raid_throttled += 1
		return false
	var intent: Variant = NetIntent.decode_raid(bytes)
	if intent == null:
		_count_rejection(p, RaidIntents.MALFORMED)
		return false
	p.raid_queue.append(intent)
	return true


## #268 F2 (T3): `p`'s raid is over: extracted, its run ended (EXTRACTED, KIA or MIA), or its result applied (in_raid).
func _raid_done(p: Peer) -> bool:
	return p.extracted or not p.in_raid or (p.run != null and p.run.is_over())


func _count_rejection(p: Peer, why: StringName) -> void:
	p.raid_rejected[why] = int(p.raid_rejected.get(why, 0)) + 1


## N3a's queue, at the start of a tick before any avatar steps: every queued raid intent, in ascending peer id, then in
## arrival order within a peer, through RaidIntents.apply on that peer's own session (the one validator: reach from the
## avatar's position now, ownership, state). An OPEN or DOOR RaidIntents would accept is first checked for a clear line
## (_blocked: BLOCKED, nothing applied). Rejections are counted per peer by reason.
func _apply_raid_intents() -> void:
	var ids: Array = []
	for id: int in peers:
		if not (peers[id] as Peer).raid_queue.is_empty():
			ids.append(id)
	if ids.is_empty():
		return
	ids.sort()
	_applying = true
	for id: int in ids:
		var p: Peer = peers[id]
		var queue := p.raid_queue
		p.raid_queue = []
		if p.looting == null or not is_instance_valid(p.looting) or _raid_done(p):
			continue # #268 F2 (T3): queued before the run ended: dropped, never applied
		for intent: Variant in queue:
			if intent.action in RULE_ACTIONS: # #268: POWER and PAY are the raid's rules, not the session's
				var why := _apply_rule_intent(p, intent)
				if why == RaidIntents.OK:
					p.raid_applied += 1
				else:
					_count_rejection(p, why)
				continue
			if _blocked(p, intent):
				_count_rejection(p, RaidIntents.BLOCKED)
				continue
			var rejected0 := p.looting.intents_rejected
			RaidIntents.apply(p.looting, intent)
			if p.looting.intents_rejected > rejected0:
				_count_rejection(p, p.looting.last_rejection)
			else:
				p.raid_applied += 1
				if intent.action == RaidIntents.DOOR:
					_door_feedback(p, intent.door)
		p.own_dirty = true
	_applying = false


## #267 R1: is `intent` an OPEN or DOOR that RaidIntents would accept from `p`, but whose target `p`'s avatar has no
## clear line to? The line runs from the shoulder eye on LineOfSight.MASK (solid tiles and closed doors): to a crate's
## centre, or any of a body's or pile's fog points; to a door's centre, past that door itself. Server only: offline
## Looting and RaidIntents are unchanged. One to three rays per such intent.
func _blocked(p: Peer, intent: Variant) -> bool:
	if typeof(intent) != TYPE_DICTIONARY or not (intent.get("action") in [RaidIntents.OPEN, RaidIntents.DOOR]):
		return false
	if RaidIntents.validate(p.looting, intent) != RaidIntents.OK:
		return false # its own reason wins (unknown, out of reach, state...)
	var av := p.avatar
	var eye := av.global_position + av.shoulder_local()
	if intent.action == RaidIntents.DOOR:
		var d := RaidIntents.find_door(p.looting, intent.door)
		return not _line_clear(av, eye, d.centre_global(), [d.get_rid()])
	var c := RaidIntents.find_container(p.looting, intent.container)
	var points := PackedVector2Array([c.global_position + Vector2(0, -LootContainer.CRATE_SIZE.y / 2.0)]) \
		if c.kind == LootContainer.Kind.CRATE else c.fog_sample_points()
	for pt in points:
		if _line_clear(av, eye, pt, []):
			return false
	return true


## Is the segment `from` -> `to` clear of LineOfSight.MASK in `av`'s world (ignoring `exclude`)?
func _line_clear(av: Player, from: Vector2, to: Vector2, exclude: Array[RID]) -> bool:
	_reach_ray.from = from
	_reach_ray.to = to
	_reach_ray.exclude = exclude
	return av.get_world_2d().direct_space_state.intersect_ray(_reach_ray).is_empty()


## #268 (#36 S6): a raid-rule intent, ids only: POWER (the level's one switch) or PAY (a smuggler zone, by its 1-based
## index in the raid's zones). Validated like OPEN and DOOR: the sender's own avatar (alive, in the world, its run
## open), reach from where it stands at this tick (overlapping the switch's area, or standing in the zone: the offline
## interact key's reach), and a clear line from its shoulder eye on LineOfSight.MASK (to the switch's centre; to the
## zone's nearest point, which is the eye itself while it stands inside). Then the shared raid's own rule applies it: the
## switch flips (Raid opens the conditional zones), or the fee leaves the payer's server profile, saved at once, and the
## zone opens (Raid.pay_smuggler, as offline; the profile is pushed). The rejection reason otherwise (nothing changed):
## STATE also covers a zone that is no smuggler's, already open (a second payment), sealed or breached; FUNDS too few
## credits.
func _apply_rule_intent(p: Peer, intent: Dictionary) -> StringName:
	var rules: Raid = raid.rules if raid != null else null
	var av := p.avatar
	if rules == null or av == null or not is_instance_valid(av) or not av.is_inside_tree():
		return RaidIntents.NO_ACTOR
	if p.kia or av.hp <= 0.0:
		return RaidIntents.DEAD
	if p.run.is_over():
		return RaidIntents.STATE
	var eye := av.global_position + av.shoulder_local()
	if intent.action == RaidIntents.POWER:
		var sw := rules.power_switch
		if sw == null:
			return RaidIntents.UNKNOWN
		if sw.is_on:
			return RaidIntents.STATE
		if not sw.overlaps_body(av):
			return RaidIntents.REACH
		if not _line_clear(av, eye, sw.global_position + Vector2(0, -PowerSwitch.SIZE.y / 2.0), []):
			return RaidIntents.BLOCKED
		sw.flip(false)
		return RaidIntents.OK
	var i := int(intent.zone) - 1
	if i < 0 or i >= rules.zones.size():
		return RaidIntents.UNKNOWN
	var z := rules.zones[i]
	if z.kind != "smuggler" or z.is_open or z.sealed or z.breached:
		return RaidIntents.STATE
	if not z.has_player(av):
		return RaidIntents.REACH
	if not _line_clear(av, eye, eye.clamp(z.global_position, z.global_position + z.size), []):
		return RaidIntents.BLOCKED
	if p.profile == null:
		return RaidIntents.NO_ACTOR
	if not rules.pay_smuggler(z, p.profile):
		return RaidIntents.FUNDS
	p.saved_pouch = Peer.POUCH_STALE # #806: the fee's save wrote the pouch as it lies (hand, loaner): rewrite it this tick
	if raid != null:
		raid.push_profile(p.id)
	return RaidIntents.OK


## #267 D3: an applied DOOR intent the vault door refused (it is still locked: no card) gets its actor a REFUSED event,
## and nobody else (the locked message is the actor's alone, as offline).
func _door_feedback(p: Peer, uid: int) -> void:
	var v := RaidIntents.find_door(p.looting, uid) as VaultDoor
	if v != null and v.is_locked():
		_emit(p.id, NetEvent.refused(tick, NetEvent.REFUSED_LOCKED, uid))


## At the end of a tick, for every networked peer with a session: the contents of the container it has open (on the open
## and on every change, while it stays open and in reach; a closed notice once it is not), and its own state when it
## changed (#267 R1: also when a med or armor swap starts or ends, its busy bits). Only to that peer (N7a: contents to
## the opener only, own state to its owner only).
func _flush_loot() -> void:
	for p: Peer in peers.values():
		if not p.remote or p.extracted or p.looting == null or not is_instance_valid(p.looting) or not is_instance_valid(p.avatar):
			continue
		var lt := p.looting
		var cur: LootContainer = null
		if is_instance_valid(lt.current) and lt.current.is_inside_tree():
			cur = lt.current
		var cur_id := cur.uid if cur != null else 0
		if p.contents_open != 0 and p.contents_open != cur_id:
			_emit_loot(p.id, &"contents", NetLoot.contents_closed(tick, p.contents_open))
			p.contents_open = 0
		if cur != null and (p.contents_open != cur_id or _container_dirty.has(cur_id)):
			_emit_loot(p.id, &"contents", NetLoot.contents(tick, cur_id, cur.inventory))
			p.contents_open = cur_id
		var busy := NetLoot.busy_of(p.avatar)
		if busy != p.busy_last:
			p.busy_last = busy
			p.own_dirty = true
		if p.own_dirty:
			p.own_dirty = false
			var own := NetLoot.own(tick, lt.bag_open, cur_id, p.avatar.inventory, p.pouch, p.avatar.armor,
				lt.hold.held if lt.hold != null else null, busy)
			var key := own.slice(2)
			if key != p.own_last:
				p.own_last = key
				_emit_loot(p.id, &"own", own)
	_container_dirty.clear()


func _emit_loot(viewer: int, kind: StringName, payload: Array) -> void:
	if raid != null:
		raid._send(viewer, kind, payload)


## The N15 kit's bag: a pistol, KIT_MAGS pistol magazines of `ammo` in one stack, one bandage.
static func kit_inventory() -> Inventory:
	var inv := Inventory.new()
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(KIT_GUN)))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), KIT_MAGS * GunRegistry.get_def(KIT_GUN).magazine_size))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	return inv


## Arm a SERVER avatar before it enters the tree from its server `profile` (#267, the owner's amendment to N15), never
## from Profile.current or anything a client sent: the bag is the profile's loadout itself (so it is the peer's
## raid_inventory), the armor worn is the profile's, the flashlight battery its saved charge, and the guns are the ones
## carried (Main.carried_guns, as Main arms the offline player, without the debug all-guns fallback; Player._ready's
## default SMG never applies to a SERVER avatar, so one that carries no gun is unarmed). An empty loadout gets the N15
## pistol kit placed in it (the owner's fallback; a loaner since #268: NetRaid records its stacks in Peer.loaner and an
## extract strips them). With no profile (a test avatar) it carries the kit in a bag of its own. Its bullets hit players too (PvP, friendly fire on: Q14; the shooter is still excluded by RID).
static func arm_avatar(p: Player, profile: Profile = null) -> void:
	if profile == null:
		p.inventory = kit_inventory()
		p.armor = ArmorSet.new()
	else:
		if profile.loadout.items().is_empty():
			for s in kit_inventory().items():
				profile.loadout.auto_place(s)
		p.inventory = profile.loadout
		p.armor = profile.armor
		p.battery.charge = profile.battery_charge
	p.equip(Main.carried_guns(p.inventory))
	p.shot_hit_mask = Projectile.HIT_MASK | Layers.PLAYER


## N12: the spread roll for (raid seed, salt, peer id, roll seq), uniform in [0, 1): the first 4 bytes of the SHA-256 of
## seed (8 bytes) + salt + peer id (8) + seq (8). The caller's roll seq is the input seq shifted by Peer.roll_base (#363):
## a reattach restarts the client's input seq, so a roll after one differs from the same input seq before it.
static func spread_roll(seed_value: int, salt: PackedByteArray, peer_id: int, seq: int) -> float:
	var head := PackedByteArray()
	head.resize(8)
	head.encode_s64(0, seed_value)
	var tail := PackedByteArray()
	tail.resize(16)
	tail.encode_s64(0, peer_id)
	tail.encode_s64(8, seq)
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(head)
	if not salt.is_empty(): # HashingContext refuses an empty chunk; an empty salt hashes as seed + peer + seq
		ctx.update(salt)
	ctx.update(tail)
	var digest := ctx.finish()
	return float(digest.decode_u32(0)) / U32_RANGE


## N12: a SERVER avatar's spread provider (Player.spread_provider, bound to its peer id): the shot's angle offset in
## degrees, -spread..spread from the salted roll of the frame being stepped.
func _spread_offset(spread: float, id: int) -> float:
	var p: Peer = peers.get(id)
	return lerpf(-spread, spread, spread_roll(raid_seed, _salt, id, p.roll_base + p.current_seq if p != null else 0))


## D3: a map-wide cue (NetEvent.MAP_WIDE_CUES: the captain's roar) to every live peer, with no position and no id, so it
## never says where its source is (N7a); a KIA peer hears nothing (F7).
func map_wide_cue(cue: int) -> void:
	for p: Peer in peers.values():
		if not p.kia:
			_emit(p.id, NetEvent.map_wide_sound(tick, cue))


## #457: the blackout starts or ends: one BLACKOUT event to every live peer, like a map-wide cue (a KIA or extracted
## peer is out of play and hears none: `kia` covers extracted, #268; a held peer's _send is dropped).
func blackout_event(on: bool) -> void:
	for p: Peer in peers.values():
		if not p.kia:
			_emit(p.id, NetEvent.blackout(tick, on))


## #494: the supply drop's beacon at `at`, with its sound: one BEACON event to every live peer (the blackout's rule).
func beacon_event(at: Vector2) -> void:
	for p: Peer in peers.values():
		if not p.kia:
			_emit(p.id, NetEvent.beacon(tick, at, true))


## Send one N11 event to `viewer` through NetRaid._send (no-op without a raid: unit tests).
func _emit(viewer: int, ev: Array) -> void:
	if raid != null:
		raid._send(viewer, &"event", ev)


## A SERVER avatar fired: name the bullet. Fired inside step()'s avatar loop, it is announced after the loop, once this
## tick's sight cache is current (F6); fired outside a step (a direct call), at once.
func _on_projectile(b: Projectile, id: int) -> void:
	bullets += 1
	var bullet_id := bullets
	var p: Peer = peers.get(id)
	b.ended.connect(_on_bullet_ended.bind(bullet_id))
	_live[bullet_id] = {"node": b, "shooter": id, "ns": NetEvent.NS_AVATAR, "kind": NetEvent.PROJ_BULLET,
		"seq": p.current_seq if p != null else 0, "born": tick}
	if _stepping:
		_fired.append(bullet_id)
	else:
		_announce(bullet_id)


## #267 D3: avatar `id` threw grenade `g` (a THROW intent, applied at the start of a step): it gets a bullet id and goes
## through N6 like a shot (announced after this step's avatar loop, at one sight time: F6); its blast is _on_detonated.
func _on_grenade(g: Grenade, id: int) -> void:
	bullets += 1
	var bullet_id := bullets
	_thrown[g] = id
	g.detonated.connect(_on_detonated.bind(bullet_id))
	g.tree_exiting.connect(func() -> void: _thrown.erase(g))
	_live[bullet_id] = {"node": g, "shooter": id, "ns": NetEvent.NS_AVATAR, "kind": NetEvent.PROJ_GRENADE, "seq": 0,
		"gravity": g.gravity, "born": tick}
	if _stepping or _applying:
		_fired.append(bullet_id)
	else:
		_announce(bullet_id)


## #267 D3: grenade `bullet_id` went off at `at` (before its damage is dealt). A live peer with the blast in its sight gets
## an EXPLOSION (the grenade id, where), unless the blast is inside its thrower's hitbox grown by MUZZLE_MARGIN and that
## peer cannot see the thrower (F1: it would place a hidden thrower); any other live peer within Sfx.MAX_DISTANCE gets a
## BLAST cue there (N7: no id), and one that knew the grenade a despawn first. The damage follows as DAMAGE events.
func _on_detonated(at: Vector2, bullet_id: int) -> void:
	var lb: Dictionary = _live.get(bullet_id, {})
	_live.erase(bullet_id)
	_fired.erase(bullet_id)
	var thrower := int(lb.get("shooter", 0))
	var on_thrower := _near_shooter(thrower, at)
	for viewer: int in peers:
		var v: Peer = peers[viewer]
		var knew := v.known_bullets.has(bullet_id)
		v.known_bullets.erase(bullet_id)
		if v.kia:
			continue
		if point_in_sight(viewer, at) and (not on_thrower or relevant(viewer, thrower)):
			_emit(viewer, NetEvent.explosion(tick, bullet_id, at))
			continue
		if knew:
			_emit(viewer, NetEvent.bullet_end(tick, bullet_id, false))
		if v.avatar != null and v.avatar.global_position.distance_to(at) <= Sfx.MAX_DISTANCE:
			_emit(viewer, NetEvent.sound(tick, NetEvent.BLAST, at))


## A new bullet's spawn, at the shot tick: a live peer to whom the shooter is relevant under N7's snapshot-tick sight
## cache gets the spawn event (shooter id and seq, N11); any other live peer gets nothing until the bullet enters its
## sight (_check_bullets: BULLET_ENTER, N6), and a SOUND cue at the muzzle when it is within Sfx.MAX_DISTANCE of the
## shot (N7: no entity id). A KIA peer gets neither (F7). A mob's shot (S4) is the same with the mob's sight: its spawn
## names the mob (NS_MOB) and the projectile kind, and its cue is the kind's (ACID for acid).
func _announce(bullet_id: int) -> void:
	var lb: Dictionary = _live.get(bullet_id, {})
	if lb.is_empty() or not is_instance_valid(lb.node):
		return
	var b: Node2D = lb.node # a Projectile, or (#267 D3) a Grenade
	var vel: Vector2 = lb.node.velocity
	var shooter: int = lb.shooter
	var ns := int(lb.ns)
	var kind := int(lb.kind)
	var ev: Array
	if kind == NetEvent.PROJ_GRENADE:
		ev = NetEvent.grenade_spawn(int(lb.born), bullet_id, shooter, b.global_position, vel, float(lb.gravity))
	elif ns == NetEvent.NS_AVATAR:
		ev = NetEvent.bullet_spawn(int(lb.born), bullet_id, shooter, int(lb.seq), b.global_position, vel)
	else:
		ev = NetEvent.mob_shot(int(lb.born), bullet_id, shooter, b.global_position, vel, kind, float(lb.get("gravity", 0.0)))
	for viewer: int in peers:
		var v: Peer = peers[viewer]
		if v.kia:
			continue
		var sees_shooter := relevant(viewer, shooter) if ns == NetEvent.NS_AVATAR else _sees_mob_shooter(viewer, shooter)
		if sees_shooter:
			v.known_bullets[bullet_id] = true
			_emit(viewer, ev)
		elif kind != NetEvent.PROJ_GRENADE and v.avatar != null \
				and v.avatar.global_position.distance_to(b.global_position) <= Sfx.MAX_DISTANCE: # a throw is silent
			_emit(viewer, NetEvent.sound(int(lb.born), NetEvent.cue_for(kind), b.global_position))


## A bullet's end goes only to the peers that still know it (it was in their sight at this tick's check). A hit whose
## point (1 px short of it, so a wall face counts as seen) is outside a knower's sight reaches that knower as a despawn
## instead, the same notice as the bullet leaving its view, so the hit names no unseen target (F4). Only a knower that
## died this tick can be KIA here (_check_bullets forgets a dead peer's bullets on the next tick).
func _on_bullet_ended(hit: bool, bullet_id: int) -> void:
	var lb: Dictionary = _live.get(bullet_id, {})
	_live.erase(bullet_id)
	_fired.erase(bullet_id)
	_mob_fired.erase(bullet_id)
	var end := Vector2.INF
	if hit and not lb.is_empty() and is_instance_valid(lb.node):
		end = _hit_point(lb.node)
	for viewer: int in peers:
		var v: Peer = peers[viewer]
		if not v.known_bullets.has(bullet_id):
			continue
		v.known_bullets.erase(bullet_id)
		var shown := hit
		if hit and end != Vector2.INF:
			# A knower killed this tick (the bullet's own victim) is judged from the eye it had while it knew the bullet.
			shown = _clear_from(v, v.dead_eye, v.dead_rect, end) if v.kia else point_in_sight(viewer, end)
		_emit(viewer, NetEvent.bullet_end(tick, bullet_id, shown))


## Where a bullet ending with a hit this tick struck, 1 px back along its path (the projectile's own ray from its
## position over one step); its position when the ray finds nothing (it hit between the shoulder and the muzzle).
func _hit_point(b: Projectile) -> Vector2:
	var to := b.global_position + b.velocity / float(Engine.physics_ticks_per_second)
	var exclude: Array[RID] = []
	if is_instance_valid(b.shooter) and b.shooter is CollisionObject2D:
		exclude.append((b.shooter as CollisionObject2D).get_rid())
	var q := PhysicsRayQueryParameters2D.create(b.global_position, to, b.hit_mask, exclude)
	q.hit_from_inside = true
	var r := b.get_world_2d().direct_space_state.intersect_ray(q)
	if r.is_empty():
		return b.global_position
	return (r.position as Vector2) - b.velocity.normalized()


## N6, every tick, for each live bullet older than this tick. Its position here is where it was at the end of the
## previous tick (projectiles step after NetRaid in the frame, and a new one first steps the frame after its spawn), so
## that position is on the spawn's timeline at `tick - 1` and the events below are stamped with it (F2).
##   - A peer that does not know it, with that position in its sight, gets a BULLET_ENTER (position and velocity only),
##     unless the bullet is still within its shooter's hitbox grown by MUZZLE_MARGIN (F1: a hidden shooter's muzzle is
##     never placed; the first entry is the first position clear of it).
##   - A peer that knows it, with that position out of its sight, gets a BULLET_DESPAWN and forgets it (F4: the point it
##     left view is in view, so it names nothing unseen; it never gets the bullet's real end).
## A KIA peer's sight is empty (F7). A projectile gone without its `ended` signal is dropped and forgotten by every
## peer.
func _check_bullets() -> void:
	for bullet_id: int in _live.keys():
		var lb: Dictionary = _live[bullet_id]
		if not is_instance_valid(lb.node) or (lb.node as Node).is_queued_for_deletion():
			_live.erase(bullet_id)
			for v: Peer in peers.values():
				v.known_bullets.erase(bullet_id)
			continue
		if int(lb.born) == tick:
			continue
		var b: Node2D = lb.node # a Projectile, or (#267 D3) a Grenade
		var vel: Vector2 = lb.node.velocity
		var at := b.global_position
		var at_muzzle := _near_shooter(int(lb.shooter), at) if int(lb.ns) == NetEvent.NS_AVATAR \
			else mobs.near(int(lb.shooter), at, MUZZLE_MARGIN)
		for viewer: int in peers:
			var v: Peer = peers[viewer]
			var seen := point_in_sight(viewer, at)
			if v.known_bullets.has(bullet_id):
				if not seen:
					v.known_bullets.erase(bullet_id)
					_emit(viewer, NetEvent.bullet_end(tick - 1, bullet_id, false))
			elif seen and not at_muzzle:
				v.known_bullets[bullet_id] = true
				_emit(viewer, NetEvent.bullet_enter(tick - 1, bullet_id, at, vel, int(lb.kind),
					float(lb.get("gravity", 0.0))))


## F1: is `at` within `shooter`'s hitbox (read from its collision shape) grown by MUZZLE_MARGIN, where the shooter stood
## at the bullet position's tick (`tick - 1`) or stands now?
func _near_shooter(shooter: int, at: Vector2) -> bool:
	var sp: Peer = peers.get(shooter)
	if sp == null or sp.avatar == null:
		return false
	var cs := sp.avatar.get_node_or_null("CollisionShape2D") as CollisionShape2D
	if cs == null or not (cs.shape is RectangleShape2D):
		return false
	var size: Vector2 = (cs.shape as RectangleShape2D).size
	for t: int in [tick - 1, tick]:
		var p: Vector2 = sp.history.get(t, sp.avatar.global_position)
		if Rect2(p + cs.position - size / 2.0, size).grow(MUZZLE_MARGIN).has_point(at):
			return true
	return false


## The victim alone learns the amount (after armor) and the direction; never who or what hit it (N7a). A lethal hit's is
## sent after its DEATH (deferred past `died`): the two can arrive a tick apart, and the hit must not sound as a hurt.
func _on_damaged(amount: float, id: int) -> void:
	var p: Peer = peers.get(id)
	if p != null:
		var ev := NetEvent.damage(tick, amount, p.avatar.last_damage_dir)
		if p.avatar.hp > 0.0:
			_emit(id, ev)
		else:
			(func() -> void:
				if peers.has(id): # a held, disconnected avatar is removed by its death's own settling
					_emit(id, ev)).call_deferred()


## 0 HP: the avatar is killed in action. It leaves play (no stepping, no snapshot entry, not damageable, no collision),
## the peer stays connected and does not respawn, and its kit minus the pouch stays as a body at the death spot (Q18).
## Its run has already ended KIA (its handler runs first: add_peer); NetRaid applies the result at its next tick (#268).
## A kill by another avatar, or by another avatar's grenade, is credited once to the killer's run, and the victim's
## cause is PVP_KILLER (N7a: never who).
func _on_died(id: int) -> void:
	var p: Peer = peers.get(id)
	if p == null or p.kia:
		return
	p.dead_eye = _eye(id)
	p.dead_rect = _rects.get(id, Rect2())
	p.kia = true
	p.kia_tick = tick
	var av := p.avatar
	av.remove_from_group(&"damageable")
	av.collision_layer = 0
	av.collision_mask = 0
	av.visible = false
	if p.looting != null and is_instance_valid(p.looting):
		p.looting.release_hold() # a stack on the hand goes back to the bag (or pouch) first, so the body gets what it carried
	var body := LootContainer.player_body(av.inventory)
	if av.armor != null:
		for slot in ArmorSet.SLOTS:
			var s := av.armor.take_off(slot)
			if s == null:
				continue
			var rows_left := ArmorSet.SLOTS.size() + 8 # a stack that never fits must not spin forever
			while not body.inventory.auto_place(s) and rows_left > 0:
				body.inventory.resize(body.inventory.width, body.inventory.height + 1)
				rows_left -= 1
			if rows_left == 0 and not body.inventory.auto_place(s):
				push_warning("NetServer: dropped armor piece %s: it does not fit the body container" % s)
	var parent: Node = raid.level if raid != null and raid.level != null else av.get_parent()
	parent.add_child(body)
	body.global_position = av.global_position
	p.body = body
	var by := _killer_avatar(av.last_damage_source)
	if by != null and by != av:
		register_kill(0, av, by)
		p.run.stats.killer = PVP_KILLER
	_emit(id, NetEvent.death(tick))


## #268: the avatar that dealt a hit from `src`: a Player itself, or the thrower of a live grenade it threw; else null.
func _killer_avatar(src: Variant) -> Player:
	if src == null or not is_instance_valid(src):
		return null
	if src is Player:
		return src as Player
	if src is Grenade and _thrown.has(src):
		var tp: Peer = peers.get(int(_thrown[src]))
		return tp.avatar if tp != null else null
	return null


## N7a: keep a deep copy of a payload sent to `p` (NetRaid._send calls this only in a debug build with capture on).
func record_outbox(p: Peer, kind: StringName, payload: Variant) -> void:
	var copy: Variant = payload.duplicate(true) if payload is Array or payload is Dictionary else payload
	p.outbox.append([tick, kind, copy])
	while not p.outbox.is_empty() and (int(p.outbox[0][0]) <= tick - OUTBOX_TICKS or p.outbox.size() > OUTBOX_MAX):
		p.outbox.pop_front()


## #363: the entity id behind transport (ENet) peer id `net_id`'s live link, 0 when it has none.
func entity_of(net_id: int) -> int:
	return int(links.get(net_id, 0))


## #363: a new connection `net_id` takes over the held avatar `id` (NetRaid decided it may: same validated player id,
## inside the window, run unfinished). The avatar, its hp, bag, armor, pouch, run and loan records stay; the link state
## resets as for a fresh client: input seq restarts (the old session's rolled seqs move into roll_base first, N12), the
## viewer state is cleared so the new client gets everything and a GONE for nothing it never saw, and the Looting session
## closes whatever it had open (its hand was released at the drop). The caller sends raid_info and the profile.
func reattach(id: int, net_id: int) -> void:
	var p: Peer = peers.get(id)
	if p == null:
		return
	if links.get(p.net_id, 0) == id: # only a link that still belongs to this avatar
		links.erase(p.net_id)
	p.net_id = net_id
	p.linked_msec = Time.get_ticks_msec() # the new client's seq counts from 1 again
	links[net_id] = id
	p.disconnected = false
	p.disconnected_tick = -1
	p.remote = true
	if p.run != null:
		p.run.progress_frozen = false
	p.roll_base += p.highest_received
	# #485: the old session's throttle and history state must not carry into the new one.
	p.intent_window = -1
	p.intent_count = 0
	p.raid_window = -1
	p.raid_count = 0
	p.history.clear()
	p.over_ticks = 0
	p.repeated_ticks = 0
	p.buffer.clear()
	p.highest_received = 0
	p.ack = 0
	p.idle_ticks = 0
	p.empty_streak = 0
	p.held = NetInput.new()
	p.current_seq = 0
	p.known.clear()
	p.known_bullets.clear()
	p.known_mobs.clear()
	p.known_bodies.clear()
	p.known_containers.clear()
	p.known_doors.clear()
	p.contents_open = 0
	p.own_last = []
	p.own_dirty = true
	p.busy_last = 0
	p.raid_queue.clear()
	var lt := p.looting
	if lt != null and is_instance_valid(lt):
		lt._leave_container()
		lt._leave_bag()


## A peer left: every peer that knew its avatar gets a GONE for it at once.
func remove_peer(id: int) -> Player:
	var p: Peer = peers.get(id)
	peers.erase(id)
	_eyes.erase(id)
	_rects.erase(id)
	if p != null:
		if links.get(p.net_id, 0) == id:
			links.erase(p.net_id)
		for w: Array in p.watches:
			if (w[0] as Signal).is_connected(w[1]):
				(w[0] as Signal).disconnect(w[1])
		p.watches.clear()
	for v: Peer in peers.values():
		if v.known.has(id):
			v.known.erase(id)
			_emit(v.id, NetEvent.gone(tick, id))
	return p.avatar if p != null else null


## One input packet from `sender` (already identified by get_remote_sender_id()).
func receive(sender: int, packet: Variant) -> void:
	var p: Peer = peers.get(sender)
	if p == null:
		ignored += 1
		return
	var frames := NetInput.decode_packet(packet)
	if frames.is_empty():
		rejected += 1
		return
	var age_ticks := floori((Time.get_ticks_msec() - p.linked_msec) * Engine.physics_ticks_per_second / 1000.0)
	for f in frames:
		if f.seq <= p.highest_received:
			continue
		if f.seq > maxi(p.highest_received + p.idle_ticks, age_ticks) + MAX_SEQ_JUMP:
			p.jumped_frames += 1
			continue
		p.idle_ticks = 0
		p.highest_received = f.seq
		if p.buffer.size() >= MAX_BUFFER:
			p.buffer[-1].merge_edges(f) # keep its "pressed" edges, drop the frame
			_note(p.dropped_at, tick)
			p.dropped_frames += 1
		else:
			p.buffer.append(f)


## One profile intent packet from an accepted peer (#155). Returns true when it was valid and applied to that peer's
## profile; false (counted, nothing changed) otherwise. Over the per-peer budget it is dropped (intents_throttled) and the
## caller must not push; otherwise the caller pushes the profile back either way. Rejected whole while the peer is in_raid.
func receive_intent(sender: int, bytes: PackedByteArray) -> bool:
	var p: Peer = peers.get(sender)
	if p == null or p.profile == null:
		ignored += 1
		return false
	var window := floori(tick / float(INTENT_WINDOW_TICKS))
	if p.intent_window != window:
		p.intent_window = window
		p.intent_count = 0
	p.intent_count += 1
	if p.intent_count > MAX_INTENTS_PER_SECOND:
		intents_throttled += 1
		return false
	if p.in_raid:
		intents_rejected += 1 # trading is a between-raids action: the raid inventory is the profile's loadout
		return false
	var intent := NetIntent.decode(bytes, p.profile.stash_size())
	if intent.is_empty() or not NetIntent.apply(p.profile, intent):
		intents_rejected += 1
		return false
	intents_applied += 1
	return true


## Append a server tick to a bounded test record.
func _note(record: Array[int], at: int) -> void:
	record.append(at)
	if record.size() > HISTORY_TICKS:
		record.pop_front()


## The frame `p` applies this tick: the oldest buffered one, else the held controls repeated (edges cleared).
func next_frame(p: Peer) -> NetInput:
	p.idle_ticks += 1
	if p.buffer.size() > TRIM_ABOVE:
		p.over_ticks += 1
	else:
		p.over_ticks = 0
	if p.over_ticks >= TRIM_AFTER:
		var folded := NetInput.new()
		while p.buffer.size() > TRIM_TO:
			folded.merge_edges(p.buffer.pop_front())
			p.dropped_frames += 1
			_note(p.dropped_at, tick)
		p.buffer[0].merge_edges(folded)
		p.over_ticks = 0
	if p.buffer.is_empty():
		p.repeated_ticks += 1
		_note(p.repeated_at, tick)
		p.empty_streak += 1
		p.held = p.held.neutral() if p.empty_streak >= HELD_DECAY_TICKS else p.held.held()
		return p.held
	p.empty_streak = 0
	var f: NetInput = p.buffer.pop_front()
	p.held = f
	p.ack = f.seq
	return f


## One server physics tick: step every live avatar on its next frame (movement, then combat), record history, and
## return true when snapshots go out. A KIA peer's frames are still consumed (and acked), but its avatar never steps.
func step(delta: float) -> bool:
	tick += 1
	_apply_raid_intents() # N3a: before any avatar steps, from where each stands now
	_stepping = true
	for p: Peer in peers.values():
		var f := next_frame(p)
		if p.kia:
			continue
		p.current_seq = f.seq
		p.avatar.step_movement(f, delta)
		p.avatar.step_combat(f, delta)
		p.history[tick] = p.avatar.global_position
		p.history.erase(tick - HISTORY_TICKS)
	_stepping = false
	mobs.record(tick, OS.is_debug_build() and raid != null and raid.capture_outbox)
	var snapshot_tick := tick % SNAPSHOT_EVERY == 0
	if snapshot_tick or _sight_tick < 0:
		_eyes.clear() # every avatar has moved: this snapshot tick's eyes (and rects) are read afresh, once each
		_rects.clear()
		_sight_tick = tick
	for bullet_id: int in _fired: # shots of this tick's loop, judged at one sight time (F6)
		_announce(bullet_id)
	_fired.clear()
	for bullet_id: int in _mob_fired: # mob shots since the last step, judged where mobs.record has the mobs (N1)
		_announce(bullet_id)
	_mob_fired.clear()
	_check_bullets()
	_flush_loot()
	return snapshot_tick


## Interest management (N7): may `viewer` know about `entity`? A viewer always sees itself; a KIA avatar is nobody's,
## and a KIA viewer sees nobody else (F7: a dead player cannot ghost for a live one). Any other avatar is relevant while
## one of its sight points (sight_points: the shoulder eye and the body centre) is in the viewer's sight
## (point_in_sight).
func relevant(viewer: int, entity: int) -> bool:
	if viewer == entity:
		return true
	var v: Peer = peers.get(viewer)
	var e: Peer = peers.get(entity)
	if v == null or v.kia or e == null or e.kia or e.avatar == null:
		return false
	for pt: Vector2 in sight_points(e.avatar):
		if point_in_sight(viewer, pt):
			return true
	return false


## S4: may `viewer` know about mob `id`? A live mob is relevant while one of its sight points (Mob.fog_sample_points, the
## points the fog tests for it) is in the viewer's sight (point_in_sight); a dead mob never is (its body may be:
## body_relevant), and a KIA viewer sees no mob (F7). A stalker in the vents (D3: hidden, no body) is nobody's, wherever
## it stands, so a viewer that knew it gets a GONE as it slips in.
func mob_relevant(viewer: int, id: int) -> bool:
	var m := mobs.mob(id)
	var v: Peer = peers.get(viewer)
	if m == null or v == null or v.kia or m.state == Mob.State.DEAD or not m.is_inside_tree():
		return false
	if m is Stalker and (m as Stalker).is_venting():
		return false
	for pt: Vector2 in m.fog_sample_points():
		if point_in_sight(viewer, pt):
			return true
	return false


## S4 (N1): may `viewer` be told that mob `id` fired the shot announced in this step? As mob_relevant, except that a mob
## that died between its shot and this step still counts where it fell: one of its sample points in the viewer's sight
## means the viewer sees it or its body there, so naming it tells nothing unseen.
func _sees_mob_shooter(viewer: int, id: int) -> bool:
	var m := mobs.mob(id)
	if m == null or m.state != Mob.State.DEAD:
		return mob_relevant(viewer, id)
	var v: Peer = peers.get(viewer)
	if v == null or v.kia or not m.is_inside_tree():
		return false
	for pt: Vector2 in m.fog_sample_points():
		if point_in_sight(viewer, pt):
			return true
	return false


## S4: may `viewer` know about mob body `body_id`? While one of its points (NetMobs.body_points) is in its sight.
func body_relevant(viewer: int, body_id: int) -> bool:
	var b := mobs.body_node(body_id)
	var v: Peer = peers.get(viewer)
	if b == null or v == null or v.kia or not b.is_inside_tree():
		return false
	for pt: Vector2 in NetMobs.body_points(b.global_position):
		if point_in_sight(viewer, pt):
			return true
	return false


## #267: may `viewer` know about container `c` (a crate, a body, a pile)? While one of its fog points
## (LootContainer.fog_sample_points: a mob body's are NetMobs.body_points) is in the viewer's sight; a KIA viewer sees
## none (F7). Its state (the stack count) reaches a viewer only through this.
func container_relevant(viewer: int, c: LootContainer) -> bool:
	var v: Peer = peers.get(viewer)
	if v == null or v.kia or c == null or not is_instance_valid(c) or not c.is_inside_tree():
		return false
	for pt: Vector2 in c.fog_sample_points():
		if point_in_sight(viewer, pt):
			return true
	return false


## #267 D2: may `viewer` know the state of door `d`? While one of its sight points (NetDoors.sight_points: its centre and
## a point just outside each face) is in the viewer's sight; a KIA viewer sees none (F7). N7a's state clause: a door's
## state reaches a viewer only through this.
func door_relevant(viewer: int, d: Door) -> bool:
	var v: Peer = peers.get(viewer)
	if v == null or v.kia or d == null or not is_instance_valid(d) or not d.is_inside_tree():
		return false
	for pt: Vector2 in NetDoors.sight_points(d):
		if point_in_sight(viewer, pt):
			return true
	return false


## Every container in this server's raid (the level's crates, the mobs' bodies, the avatars' bodies and piles), gathered
## once per tick.
func _level_containers() -> Array:
	if _boxes_tick == tick:
		return _boxes
	_boxes_tick = tick
	_boxes = []
	if raid == null or not raid.is_inside_tree():
		return _boxes
	for n in raid.get_tree().get_nodes_in_group(LootContainer.GROUP):
		var c := n as LootContainer
		if c != null and c.is_inside_tree() and not c.is_queued_for_deletion() and raid.is_ancestor_of(c):
			_boxes.append(c)
	return _boxes


## The points the fog tests for an avatar: its shoulder eye and its body centre (Player.fog_sample_points, the client
## fog's own points for a puppet).
static func sight_points(av: Player) -> PackedVector2Array:
	return av.fog_sample_points()


## N13: the rect `av`'s sight is cast in, centred on its shoulder eye and grown by its own look-ahead cap: LOOK_AHEAD, or
## further with a scope on the gun in its hand (#380, O8). Player.look_ahead_cap reads the avatar's own inventory, so on
## a server it is the server's copy.
static func sight_rect(av: Player) -> Rect2:
	return _rect_at(av.global_position + av.shoulder_local(), maxf(LOOK_AHEAD, av.look_ahead_cap()))


## N13: the sight rect centred on `eye`, grown on each side by VIEW_GROW and `look_ahead`.
static func _rect_at(eye: Vector2, look_ahead := LOOK_AHEAD) -> Rect2:
	var size := SIGHT_VIEW + Vector2.ONE * (FogOfWar.VIEW_GROW + look_ahead) * 2.0
	return Rect2(eye - size / 2.0, size)


## Is `point` in `viewer`'s sight (N7)? The fog's rule as one segment cast: `point` is inside the N13 rect around the
## viewer's shoulder eye for this snapshot tick, and the segment from that eye to it is clear of LineOfSight.MASK in the
## viewer's world. The fog's sight polygon is star-shaped around the eye, so this is exactly being inside it. False
## without a level or an avatar in the tree, and for a KIA viewer (F7).
func point_in_sight(viewer: int, point: Vector2) -> bool:
	var v: Peer = peers.get(viewer)
	return v != null and _clear_from(v, _eye(viewer), _rects.get(viewer, Rect2()), point)


## `viewer`'s shoulder eye for this snapshot tick: read once per viewer per snapshot tick (after every avatar has moved on
## it) and cached. Vector2.INF (it sees nothing) without a level or an avatar in the tree, and for a KIA viewer (F7).
func _eye(viewer: int) -> Vector2:
	var v: Peer = peers.get(viewer)
	if v == null or v.kia:
		return Vector2.INF
	if _eyes.has(viewer):
		return _eyes[viewer]
	var eye := Vector2.INF
	var rect := Rect2()
	if v.avatar != null and v.avatar.is_inside_tree() and raid != null and raid.level != null:
		eye = v.avatar.global_position + v.avatar.shoulder_local()
		rect = sight_rect(v.avatar) # #380: its scope's grow, read once here with the eye
	_eyes[viewer] = eye
	_rects[viewer] = rect
	return eye


## Is `point` inside `rect` (the N13 rect around `eye`, read with it), with the segment from `eye` to it clear of
## LineOfSight.MASK in `v`'s avatar's world? False for an eye of Vector2.INF.
func _clear_from(v: Peer, eye: Vector2, rect: Rect2, point: Vector2) -> bool:
	if eye == Vector2.INF or v.avatar == null or not v.avatar.is_inside_tree() or not rect.has_point(point):
		return false
	_ray.from = eye
	_ray.to = point
	return v.avatar.get_world_2d().direct_space_state.intersect_ray(_ray).is_empty()


## The snapshot for `viewer`: [server tick, ack seq, own movement state, puppet entries, own combat state (HP, ammo,
## reload, slot: Player.combat_state), mob entries, body entries, container entries (#267: NetLoot.container_entry, each
## container in sight with its state), door entries (#267 D2: NetDoors.entry, each door in sight with its state)]. Only
## relevant avatars, mobs, bodies, containers and doors are listed (a
## KIA avatar and a dead mob never are; a dead mob's body entry begins where its mob entry ends); an entity listed in
## this viewer's last snapshot that is not listed now gets it a GONE first, in its own namespace (S3, S4). R4: a
## snapshot over SNAPSHOT_BUDGET bytes is cut to fit (_cut_to_budget); a mob or body dropped by the cut is not listed,
## so one the viewer knew gets the same GONE as one that left its sight, and it re-enters like a re-sighting.
func snapshot_for(viewer: int) -> Array:
	var me: Peer = peers[viewer]
	var others := []
	var now := {}
	for p: Peer in peers.values():
		if p.id != viewer and relevant(viewer, p.id):
			others.append(p.avatar.puppet_entry(p.id))
			now[p.id] = true
	for id: int in me.known:
		if not now.has(id):
			_emit(viewer, NetEvent.gone(tick, id))
	me.known = now
	var mob_list := []
	var body_list := []
	for mid in range(1, mobs.count() + 1):
		var m := mobs.mob(mid)
		if m == null:
			continue
		if m.state != Mob.State.DEAD:
			if mob_relevant(viewer, mid):
				mob_list.append(NetMobs.entry(mid, m))
			continue
		var bid := mobs.body_of(mid)
		if bid > 0 and body_relevant(viewer, bid):
			body_list.append(mobs.body_entry(bid))
	var box_list := []
	for c: LootContainer in _level_containers():
		if container_relevant(viewer, c):
			box_list.append(NetLoot.container_entry(c))
	var door_list := []
	if raid != null:
		for d: Door in raid.doors:
			if door_relevant(viewer, d):
				door_list.append(NetDoors.entry(d))
	var s := [tick, me.ack, me.avatar.get_move_state(), others, me.avatar.combat_state(), mob_list, body_list, box_list,
		door_list]
	var size := var_to_bytes(s).size()
	if OS.is_debug_build():
		snapshot_uncut_max = maxi(snapshot_uncut_max, size)
	if size > SNAPSHOT_BUDGET:
		_cut_to_budget(s, me.avatar.global_position, size - SNAPSHOT_BUDGET)
	var now_mobs := {}
	var now_bodies := {}
	for e: Array in s[5]:
		now_mobs[int(e[0])] = true
	for e: Array in s[6]:
		now_bodies[int(e[0])] = true
	for mid: int in me.known_mobs:
		if not now_mobs.has(mid):
			_emit(viewer, NetEvent.gone(tick, mid, NetEvent.NS_MOB))
	for bid: int in me.known_bodies:
		if not now_bodies.has(bid):
			_emit(viewer, NetEvent.gone(tick, bid, NetEvent.NS_BODY))
	me.known_mobs = now_mobs
	me.known_bodies = now_bodies
	var now_boxes := {}
	for e: Array in s[7]:
		now_boxes[int(e[0])] = true
	for uid: int in me.known_containers:
		if not now_boxes.has(uid):
			_emit(viewer, NetEvent.gone(tick, uid, NetEvent.NS_CONTAINER))
	me.known_containers = now_boxes
	var now_doors := {}
	for e: Array in s[8]:
		now_doors[int(e[0])] = true
	for uid: int in me.known_doors:
		if not now_doors.has(uid):
			_emit(viewer, NetEvent.gone(tick, uid, NetEvent.NS_DOOR))
	me.known_doors = now_doors
	me.sent.append([tick, me.ack, s[2]])
	if me.sent.size() > SENT_RECORD:
		me.sent.pop_front()
	return s


## R4: drop snapshot `s`'s mob, body, container and door entries (s[5] to s[8]; each carries its position at index 2)
## farthest from `from` (the viewer's avatar) first until `over` bytes are gone; the avatars and the own state are never
## dropped. An Array encodes each element as itself, so an entry's own var_to_bytes size is exactly what it adds.
## Surviving entries keep their id order. Counted in snapshots_cut and snapshot_drops (debug builds). If even every mob,
## body, container and door entry is not enough, the snapshot stays over budget (the S4.5 check reports it).
func _cut_to_budget(s: Array, from: Vector2, over: int) -> void:
	var order := [] # [distance squared, list index (5 to 8), index in that list]
	for li: int in [5, 6, 7, 8]:
		var list: Array = s[li]
		for i in list.size():
			order.append([from.distance_squared_to(list[i][2]), li, i])
	order.sort_custom(func(a: Array, b: Array) -> bool: return float(a[0]) > float(b[0]))
	var drop := {5: {}, 6: {}, 7: {}, 8: {}}
	var dropped := 0
	for o: Array in order:
		if over <= 0:
			break
		var li: int = o[1]
		over -= var_to_bytes(s[li][o[2]]).size()
		drop[li][o[2]] = true
		dropped += 1
	for li: int in [5, 6, 7, 8]:
		var kept := []
		var list: Array = s[li]
		for i in list.size():
			if not drop[li].has(i):
				kept.append(list[i])
		s[li] = kept
	if OS.is_debug_build():
		snapshots_cut += 1
		snapshot_drops += dropped


## S4.5 (debug builds only): count one snapshot's var_to_bytes size in the run's size record (snapshot_hist).
func note_snapshot(payload: Array) -> void:
	if not OS.is_debug_build():
		return
	var size := var_to_bytes(payload).size()
	if snapshot_hist.is_empty():
		snapshot_hist.resize(SIZE_BUCKETS + 1)
	snapshot_hist[mini(size, SIZE_BUCKETS)] += 1
	snapshot_count += 1
	snapshot_max = maxi(snapshot_max, size)


## The q-quantile (0..1) of the sizes in histogram `hist` holding `count` sizes: the size at index int(count * q) of
## the sorted sizes (clamped), as NetHarness.percentile picks it; 0 when empty.
static func size_percentile(hist: PackedInt32Array, count: int, q: float) -> int:
	if count <= 0:
		return 0
	var k := clampi(int(count * q), 0, count - 1)
	var seen := 0
	for size in hist.size():
		seen += hist[size]
		if seen > k:
			return size
	return hist.size() - 1


## The server's position of `id`'s avatar at `server_tick` (fractional ticks interpolate), or null when not recorded.
func position_at(id: int, server_tick: float) -> Variant:
	var p: Peer = peers.get(id)
	if p == null:
		return null
	var t0 := floori(server_tick)
	if not p.history.has(t0):
		return null
	var a: Vector2 = p.history[t0]
	var frac := server_tick - t0
	if frac <= 0.0:
		return a
	if not p.history.has(t0 + 1):
		return null
	return a.lerp(p.history[t0 + 1], frac)
