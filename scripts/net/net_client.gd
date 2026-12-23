class_name NetClient
extends RefCounted
## A client's side of a networked raid (#154, design.md "Networking"): sends input frames (N2, N3), predicts its own
## avatar and reconciles it against the newest snapshot (N4), and draws the other players as puppets interpolated
## INTERP_DELAY_TICKS in the past (N5). It also applies the N11 events: cosmetic bullets (spawned or entering view), the
## own combat state (HP, ammo), GONE (the puppet fades out where it stood, #516; the N11 ordering rule) and SOUND cues
## (#265). NetRaid owns the nodes and the RPCs and calls tick() once per physics tick. Networked loot (#267): it keeps
## the containers in sight (their entries: kind, position, stack count) and two read-only mirrors built from the
## server's events, its own bag, pouch, worn armor and hand (OWN) and the contents of the container it has open
## (CONTENTS), each stack carrying the server's uid so an intent can name it; the loot panel (#267 D3, below) draws
## them. The own state's worn pieces (with their perks), bag and busy bits also go onto the predicted avatar (#267 R1),
## so it jumps and walks as the server moves it: a spring perk, the carried weight, a med's or armor swap's slowdown.
## Doors (#267 D2): each door entry in a snapshot drives this client's own node for that door (NetDoors.apply), so the
## predicted avatar (and every replay) collides against the last state it saw; a door out of sight keeps that state, and
## when it is wrong the server's movement result corrects the avatar through the normal reconciliation, with nothing
## door-specific added.
## The loot UI (#267 D3): with a loot session (`loot`, NetRaid.build_loot_ui) the client draws each container in sight as
## a view node (container_views: a LootContainer outside LootContainer.GROUP, named by the server's uid) and hands the
## session its mirrors whenever they change (sync_loot_view), so the real LootPanel shows the server's bag, pouch, hand
## and open contents; every gesture goes back as an intent. A seen door's change plays its sound; the server's REFUSED
## (the locked vault door, to this actor only) shows the door's message. Grenades (PROJ_GRENADE) are drawn as
## CosmeticGrenade nodes and ended by the server's EXPLOSION, which plays the blast's effects (Grenade.effects); quick-use
## sends MED and THROW intents (quick_intent). The raid result (#268): the server's RESULT event, this peer's own, is
## kept as `result` (a RaidStats) and raises result_received.

## Frames per input packet: the last few unacked ones, so a lost packet costs nothing.
const SEND_FRAMES := 4
## Remote avatars are drawn this far in the past: 100 ms, two snapshot intervals (a tunable default).
const INTERP_DELAY_TICKS := 6.0
## Reconciliation tolerance: a prediction within this of the server's (and with equal flags) is kept.
const RECONCILE_EPSILON := 0.01
## A correction moving the drawn avatar more than this is shown as a decaying offset; past SNAP_PX it snaps.
const VISIBLE_CORRECTION_PX := 0.5
const SNAP_PX := 64.0
const CORRECTION_DECAY_SEC := 0.1
## Ring buffer sizes (test record), about 10 s of ticks.
const RECORD_TICKS := 600
const MAX_SNAPSHOTS := 32
## Unacked frames kept (and replayed) at most; older ones are dropped if acks stop.
const MAX_PENDING := 120
## The estimated server tick is pulled back when it runs this far ahead of the newest snapshot.
const EST_MAX_LEAD := 3
## N11 events kept in the debug test record at most.
const MAX_EVENTS := 600
## Cosmetic bullets (D2): a predicted one the server never confirms goes after this many seconds.
const UNCONFIRMED_SEC := 0.5
## Any cosmetic bullet goes after this many seconds (the fallback when no end event arrives).
const COSMETIC_LIFE_SEC := 1.0
## A spawn event is fast-forwarded by the ticks it came late, at most this many.
const MAX_LATE_TICKS := 30
## Cosmetic bullet records kept (debug builds, test record).
const MAX_COSMETIC_RECORDS := 200
## Received snapshots kept in the debug test record (30 s at 20 Hz).
const MAX_SNAPSHOT_LOG := 600
## The sound a SOUND cue plays, by cue: one entry per NetEvent.CUES value (NetEvent.valid admits no other cue).
const CUE_SOUNDS := {NetEvent.GUNSHOT: &"shot", NetEvent.ACID: &"boss_spit", NetEvent.BOSS_ROAR: &"boss_roar",
	NetEvent.BLAST: &"explosion", NetEvent.SCREECH: &"crawler_screech"}
## A cosmetic grenade (#267 D3) goes after this many seconds when no explosion or despawn ends it (the fuse, plus slack).
const GRENADE_LIFE_SEC := Grenade.FUSE + 0.5
## Fields of a snapshot before protocol 7's mob payload, and with it ([..., mob entries, body entries], #266).
const SNAPSHOT_FIELDS := 5
const SNAPSHOT_FIELDS_MOBS := 7
## Protocol 8 (#267): [..., container entries] (NetLoot.container_entry).
const SNAPSHOT_FIELDS_LOOT := 8
## Protocol 9 (#267 D2): [..., door entries] (NetDoors.entry).
const SNAPSHOT_FIELDS_DOORS := 9
## A strike counts as a hit marker when the cosmetic bullet's path over the ticks the BULLET_HIT came late crosses a visible
## avatar's hitbox (grown by HIT_SLACK px) or passes within MOB_HIT_RADIUS px of a visible mob puppet's sample points: the
## client's bullet and the server's differ by the latency. BULLET_HIT carries no point; a wall hit's path misses every body.
const HIT_SLACK := 10.0
const MOB_HIT_RADIUS := 16.0
## #516 (#154 H4): an avatar, mob or body puppet whose GONE says it left sight fades out over this many seconds, frozen
## where it was last drawn, then goes (a tunable default).
const GONE_FADE_SEC := 0.25
## #516: a body first listed (a mob's body entry, an avatar's player-body container) in a snapshot at or after the
## GONE's tick, within this many px of the fading puppet, means it died there: the puppet goes at once, no fade.
const DEATH_BODY_PX := 48.0

var raid: NetRaid
var local: Player
var puppets := {} # peer id -> Player
var seq := 0
## Frames sent but not yet acked, oldest first.
var pending: Array[NetInput] = []
## seq -> predicted movement state after that frame (overwritten by replays), the last RECORD_TICKS frames.
var predicted := {}
## Tests: when set, used as this tick's input instead of the global Input. pause_sending stops the input packets.
var input_override: NetInput
var pause_sending := false
## The newest snapshot not yet reconciled, stored by the RPC handler (older ones are dropped).
var _newest: Array = []
var newest_tick := -1
## Snapshots kept for puppet interpolation: [server tick, {peer id: entry}], ascending.
var _snaps: Array = []
## peer id -> the newest snapshot tick that listed it: a puppet is removed only once the render time has passed this.
var last_seen := {}
## Estimated current server tick, advanced each tick and pulled to the snapshots.
var est_tick := -1.0
var client_tick := 0
var snapshots_seen := 0
var corrections := 0
var starved_ticks := 0
## Per client tick: [client tick, rendered server tick, {peer id: drawn position}] (test record).
var render_log: Array = []
## Last reconciled own position and the snapshot tick it came from.
var reconciled_tick := -1
## seq the newest reconciled snapshot acked.
var last_ack := 0
## Per reconciled snapshot: [server tick, ack, matched, position error] (test record).
var reconcile_log: Array = []
## The combat own-state of the newest snapshot (Player.combat_state: HP, ammo, reloading, reload progress, slot); empty
## until the first snapshot. A test record: the HUD reads the local avatar, which _apply_own_combat overwrites.
var own_combat: Array = []
## N11 events received and accepted, oldest first, the last MAX_EVENTS (debug builds only; a test record: _apply_event
## drives the cosmetics).
var events: Array = []
## Count of accepted N11 events (every build).
var events_received := 0
## #268: this peer's last raid result (NetEvent.RESULT, its own RaidStats summary; null until one arrives), the results
## received, and the signal each one raises (D2's result screen listens).
var result: RaidStats
var results_received := 0
signal result_received(stats: RaidStats)
## #268 D2: the server's raid clock and this avatar's own extract progress, as the server last said (RAID_STATE, and the
## raid_info's clock for a late joiner), counted on between updates. Display only: nothing here ends a raid or extracts.
## `time_left` is -1 until the server has said; `zone_name` is "" while the avatar stands in no open zone.
var time_left := -1.0
var extract_progress := 0.0
var extract_time := Raid.EXTRACT_TIME
var zone_name := ""
var zone_kind := ""
## #493: the raid event line on screen (the text, from RaidEvents.line_text) and the seconds it has left, counted down
## in the client tick; a later line replaces it and restarts the count. Display only.
var announcement := ""
var announcement_left := 0.0
## #457: whether the server's blackout is running (NetEvent.BLACKOUT, its only writer), and the signal for a change.
var blackout := false
signal blackout_changed(on: bool)
## #494: where the server's supply-drop beacon is (NetEvent.BEACON, its only writer; Vector2.INF until one arrives).
## `beacon_received` fires for each one; NetRaid builds the light, this plays the sound.
var beacon_at := Vector2.INF
signal beacon_received(at: Vector2)
## Debug builds only (test record): each beacon sound played, [client tick, position], the last MAX_EVENTS.
var beacon_sound_log: Array = []
## Live cosmetic bullets: {node, id (server bullet id, -1 until snapped), seq, predicted, snapped, age, rec}.
var cosmetics: Array = []
## Debug builds only (test record): per cosmetic bullet {tick, id, seq, shooter, predicted, origin, dir, snapped, late,
## snap_origin, snap_dir, removed, removed_by, entered (placed by a BULLET_ENTER)}, the last MAX_COSMETIC_RECORDS.
var cosmetic_log: Array = []
## Seconds until the predicted shot's fire-rate timer lets the next one draw.
var _pred_cd := 0.0
## #793: seconds left in which a jump or up press cancels no attachment swap, counted from the ATTACH sent
## (note_raid_intent): the server's swap starts when that arrives, a round trip before OWN says local.attaching.
var _attach_grace := 0.0
## N11 ordering rule (#265 S3): entity id -> the server tick of the last GONE received for it. A snapshot at or below it
## has that entity's entry ignored (built before it left sight); a later one re-adds it.
var gone_tick := {}
## Debug builds only (test record): every well-formed snapshot applied, as received, the last MAX_SNAPSHOT_LOG.
var snapshot_log: Array = []
## Debug builds only (test record): every positional sound played for an event (a SOUND cue, or a remote shooter's
## BULLET_SPAWN heard at its origin as GUNSHOT), [client tick, cue, position], and every map-wide cue (D3) with a null
## position, the last MAX_EVENTS.
var sound_log: Array = []
## Debug builds only (test hook, S3.3): while true, store_snapshot keeps each well-formed snapshot in `held` instead of
## applying it, as if the unreliable snapshot channel ran late; the test then delivers them through NetRaid._on_snapshot.
var hold_snapshots := false
## The snapshots held back while hold_snapshots is set, in arrival order (the test delivers or clears them).
var held: Array = []
## S4 (#266): the mobs and mob bodies of the newest applied snapshot (id -> entry, NetMobs' shapes), after the N11
## ordering rule in each namespace. mob_puppets and body_puppets draw them (D2); nothing on a client simulates a mob.
var mobs := {}
var bodies := {}
## N11 ordering rule per namespace (#266, #267): NetEvent.NS_MOB / NS_BODY / NS_CONTAINER / NS_DOOR -> {id: the server
## tick of the last GONE for it}. Ids of different namespaces never mix (an avatar's stay in gone_tick).
var ns_gone_tick := {NetEvent.NS_MOB: {}, NetEvent.NS_BODY: {}, NetEvent.NS_CONTAINER: {}, NetEvent.NS_DOOR: {}}
## #267 D2: the doors in sight in the newest applied snapshot (uid -> [uid, state, position]), after the N11 ordering
## rule in the door namespace; door_nodes maps a server uid to this client's own node at that place (found once), and
## door_states the last state applied to it (kept after the door leaves sight: the node keeps it too).
var doors := {}
var door_nodes := {}
var door_states := {}
## #267: the containers in sight in the newest applied snapshot (uid -> [uid, kind, position, stack count]), after the
## N11 ordering rule in the container namespace. With the loot UI each is drawn as a view node (container_views, D3).
var containers := {}
## #267 own-state mirror (the newest OWN event; own_tick -1 until the first): the bag and pouch as Inventories, the worn
## armor pieces and the held stack, whether the bag is open on the server and which container is open (0: none).
var own_tick := -1
var bag: Inventory
var pouch: Inventory
var armor_pieces: Array = []
var hand: ItemStack
var bag_open := false
var open_container := 0
## #267: the contents of the container this client has open on the server (contents_id; 0 and null when none).
var contents_id := 0
var contents: Inventory
## D2: the presentation-only nodes drawn for them (id -> MobPuppet): mobs interpolated like avatar puppets (N5), bodies
## static. Nothing here simulates: no AI, no physics, no collision.
var mob_puppets := {}
var body_puppets := {}
## #516: puppets fading out after their GONE, by Vector2i(namespace, id) -> {node, left (seconds), tick (the GONE's),
## checked (the death check ran)}. Cosmetic only: a fading node is in none of puppets, mob_puppets or body_puppets, so
## nothing interpolates, moves, hit-tests or counts it, and nothing new reaches it.
var fading := {}
## #516: Vector2i(namespace, id) -> the tick of the first applied snapshot that listed it, for body entries (NS_BODY)
## and player-body containers (NS_CONTAINER): the death check's "a new body appeared".
var _first_seen := {}
var _mob_snaps: Array = [] # [tick, {mob id: entry}], as _snaps
var _mob_last_seen := {}
## #267 D3: the client's loot session (NetRaid.build_loot_ui; null without the loot UI), its view node per container in
## sight (server uid -> LootContainer, kept while that container is open too; only with the loot UI) and each mapped door
## node's server uid (Door -> uid). The session reads both Dictionaries; they are never replaced.
var loot: Looting
var container_views := {}
var door_uids := {}
## Debug builds only (test record): [client tick, door uid, sound] per door sound played, [client tick, grenade id,
## position] per explosion drawn, the last MAX_EVENTS.
var door_sound_log: Array = []
var explosion_log: Array = []
## Read the quick keys each tick (a client with a display; NetRaid sets it): taps send MED / THROW intents.
var quick_keys := false
## #269: set by NetRaid.build_presentation. The client then turns the server's DAMAGE and this client's own bullet strikes
## into feedback (CombatFeedback: hurt vignette and shake, hit marker). Presentation only: nothing here decides damage.
var presenting := false
## #814: the own avatar's sounds. Only the server steps its combat, so the client plays them: the shot, the empty click and
## the slash as it predicts them, the rest from what the server says changed.
## A predicted shot's sound waits this long for its spawn, which then plays nothing.
const SHOT_CONFIRM_TICKS := 120
## A med use ending within this many ticks of its use time ran out, rather than was cancelled.
const MED_DUE_SLACK_TICKS := 6
var _shots_unconfirmed: Array = [] # [input seq, client tick] of each
var _shots_unacked: Array = [] # [input seq, slot] of each predicted shot the server's ammo does not count yet
var _trigger_down := false
var _melee_cd := 0.0
var _melee_seq := 0 # input seq of the last melee press: a reload that ends at it was cancelled, not finished
var _reload_seq := 0 # input seq of the last reload press: until it is acked, no shot is predicted
var _med_asked: ItemStack # the med the last MED intent asked for (null: unknown, as after a join)
var _med_due := -1 # the client tick the use under way runs out at (-1: unknown)
var _hurts := 0 # DAMAGE events not yet heard: a DEATH in the same batch takes the lethal one
var _dead := false
var _combat_seen := {} # the server's last combat state (empty until the first snapshot, which is silent)
var _own_seen := {} # the last OWN's busy actions and what each changes when it completes

func _init(owner: NetRaid, avatar: Player) -> void:
	raid = owner
	local = avatar


## True when `s` is a well-formed snapshot: [tick: int, ack: int, own movement state, [puppet entry, ...], own combat
## state], and from protocol 7 (#266) also [mob entry, ...] and [body entry, ...] (NetMobs.valid_entry /
## valid_body_entry; the 5-field form carries no mob payload). Every field is type-checked and every number finite, so
## nothing downstream indexes or converts a bad value.
static func valid_snapshot(s: Variant) -> bool:
	if typeof(s) != TYPE_ARRAY or (s as Array).size() not in [SNAPSHOT_FIELDS, SNAPSHOT_FIELDS_MOBS, SNAPSHOT_FIELDS_LOOT,
			SNAPSHOT_FIELDS_DOORS]:
		return false
	var a: Array = s
	if typeof(a[0]) != TYPE_INT or typeof(a[1]) != TYPE_INT or not _valid_move_state(a[2]) or typeof(a[3]) != TYPE_ARRAY \
			or not _valid_combat_state(a[4]):
		return false
	for e: Variant in a[3]:
		if not _valid_puppet_entry(e):
			return false
	if a.size() == SNAPSHOT_FIELDS:
		return true
	if typeof(a[5]) != TYPE_ARRAY or typeof(a[6]) != TYPE_ARRAY:
		return false
	for e: Variant in a[5]:
		if not NetMobs.valid_entry(e):
			return false
	for e: Variant in a[6]:
		if not NetMobs.valid_body_entry(e):
			return false
	if a.size() == SNAPSHOT_FIELDS_MOBS:
		return true
	if typeof(a[7]) != TYPE_ARRAY:
		return false
	for e: Variant in a[7]:
		if not NetLoot.valid_container_entry(e):
			return false
	if a.size() == SNAPSHOT_FIELDS_LOOT:
		return true
	if typeof(a[8]) != TYPE_ARRAY:
		return false
	for e: Variant in a[8]:
		if not NetDoors.valid_entry(e):
			return false
	return true


static func _is_number(x: Variant) -> bool:
	return typeof(x) == TYPE_INT or (typeof(x) == TYPE_FLOAT and is_finite(float(x)))


static func _is_vec(x: Variant) -> bool:
	return typeof(x) == TYPE_VECTOR2 and is_finite((x as Vector2).x) and is_finite((x as Vector2).y)


## Player.get_move_state(): [position, velocity, floor, ladder, ladder x, crouching, coyote, jump buffer, ladder jump
## buffer, jumping, drop timer, platforms, weight].
static func _valid_move_state(m: Variant) -> bool:
	if typeof(m) != TYPE_ARRAY or (m as Array).size() != Player.MOVE_STATE_FIELDS:
		return false
	var a: Array = m
	for i in [0, 1]:
		if not _is_vec(a[i]):
			return false
	for i in [2, 3, 5, 9, 11]:
		if typeof(a[i]) != TYPE_BOOL:
			return false
	for i in [4, 6, 7, 8, 10, 12]:
		if not _is_number(a[i]):
			return false
	return true


## Player.combat_state(): [hp: number, ammo: int, reloading: bool, reload progress: number, slot: int, flashlight on: bool,
## battery charge: number, battery swap progress: number, gun in hand jammed: bool].
static func _valid_combat_state(c: Variant) -> bool:
	if typeof(c) != TYPE_ARRAY or (c as Array).size() != Player.COMBAT_STATE_FIELDS:
		return false
	var a: Array = c
	return _is_number(a[0]) and typeof(a[1]) == TYPE_INT and typeof(a[2]) == TYPE_BOOL and _is_number(a[3]) \
		and typeof(a[4]) == TYPE_INT and typeof(a[5]) == TYPE_BOOL and _is_number(a[6]) and _is_number(a[7]) and typeof(a[8]) == TYPE_BOOL


## Player.puppet_entry(): [peer id, position, crouching, on_ladder, facing, aim, grounded, moving, flashlight on].
static func _valid_puppet_entry(e: Variant) -> bool:
	if typeof(e) != TYPE_ARRAY or (e as Array).size() != Player.PUPPET_FIELDS:
		return false
	var a: Array = e
	return typeof(a[0]) == TYPE_INT and _is_vec(a[1]) and typeof(a[2]) == TYPE_BOOL and typeof(a[3]) == TYPE_BOOL \
		and _is_number(a[4]) and _is_number(a[5]) and typeof(a[6]) == TYPE_BOOL and typeof(a[7]) == TYPE_BOOL \
		and typeof(a[8]) == TYPE_BOOL



## RPC handler side: keep only the newest snapshot for reconciliation, and every snapshot's puppet entries for
## interpolation. Returns false (and stores nothing) for a malformed snapshot; a stale one is ignored and returns true.
func store_snapshot(s: Variant) -> bool:
	if not valid_snapshot(s):
		return false
	if OS.is_debug_build() and hold_snapshots:
		held.append(s)
		return true
	if OS.is_debug_build():
		snapshot_log.append(s)
		if snapshot_log.size() > MAX_SNAPSHOT_LOG:
			snapshot_log.pop_front()
	var t: int = s[0]
	if t <= newest_tick:
		return true
	newest_tick = t
	_newest = s
	own_combat = s[4]
	var entries := {}
	for e: Array in s[3]:
		var id := int(e[0])
		if t <= int(gone_tick.get(id, -1)):
			continue # N11 ordering rule: built before the entity's GONE
		entries[id] = e
		last_seen[id] = t
	_snaps.append([t, entries])
	if _snaps.size() > MAX_SNAPSHOTS:
		_snaps.pop_front()
	mobs = _ns_entries(s[5] if s.size() >= SNAPSHOT_FIELDS_MOBS else [], NetEvent.NS_MOB, t)
	bodies = _ns_entries(s[6] if s.size() >= SNAPSHOT_FIELDS_MOBS else [], NetEvent.NS_BODY, t)
	containers = _ns_entries(s[7] if s.size() >= SNAPSHOT_FIELDS_LOOT else [], NetEvent.NS_CONTAINER, t)
	sync_container_views()
	var seen := doors # in sight in the last snapshot (a GONE removed those that left): their changes are seen
	doors = _ns_entries(s[8] if s.size() >= SNAPSHOT_FIELDS_DOORS else [], NetEvent.NS_DOOR, t)
	for id: int in doors:
		_apply_door(doors[id], seen.has(id))
	_note_new_bodies(t)
	_confirm_fades(t)
	_mob_snaps.append([t, mobs])
	for id: int in mobs:
		_mob_last_seen[id] = t
	if _mob_snaps.size() > MAX_SNAPSHOTS:
		_mob_snaps.pop_front()
	snapshots_seen += 1
	return true


## A snapshot's mob or body entries (tick `t`) by id, without those built before that id's last GONE in namespace `ns`
## (the N11 ordering rule, per namespace).
func _ns_entries(list: Array, ns: int, t: int) -> Dictionary:
	var out := {}
	var gones: Dictionary = ns_gone_tick[ns]
	for e: Array in list:
		var id := int(e[0])
		if t > int(gones.get(id, -1)):
			out[id] = e
	return out


## RPC handler side: apply a well-formed N11 event (the test log `events` is kept in debug builds only). Returns false
## (and keeps nothing) for a malformed one; the caller disconnects, as for a malformed snapshot.
func store_event(ev: Variant) -> bool:
	if not NetEvent.valid(ev):
		return false
	var k := int(ev[0])
	if (k == NetEvent.OWN and not _apply_own(ev)) or (k == NetEvent.CONTENTS and not _apply_contents(ev)):
		return false # well-shaped but not mirrorable (an unknown item, an overlap, one uid twice): malformed
	if k == NetEvent.RAID_STATE: # periodic state, like a snapshot: applied, not recorded as an event (#268 D2)
		_apply_event(ev)
		return true
	if OS.is_debug_build():
		events.append(ev)
		if events.size() > MAX_EVENTS:
			events.pop_front()
	events_received += 1
	_apply_event(ev)
	return true


# --- events (N11) -----------------------------------------------------------------------------------------------------

## True when the segment `from`..`to` crosses a body this client can see: a visible puppet's hitbox (grown by HIT_SLACK) or
## within MOB_HIT_RADIUS of a visible live mob puppet's sample points (a dead mob is not struck). Presentation only.
func _struck_body(from: Vector2, to: Vector2) -> bool:
	for id: int in puppets:
		var p: Player = puppets[id]
		if p.visible and _segment_hits_rect(from, to, Rect2(p.damage_center() - Vector2(5, 14), Vector2(10, 28)).grow(HIT_SLACK)):
			return true
	for id: int in mob_puppets:
		var m: MobPuppet = mob_puppets[id]
		if not m.visible:
			continue
		for pt in m.fog_sample_points():
			if Geometry2D.get_closest_point_to_segment(pt, from, to).distance_to(pt) <= MOB_HIT_RADIUS:
				return true
	return false


## Slab test: does the segment `from`..`to` touch `rect` (its inside counts)?
static func _segment_hits_rect(from: Vector2, to: Vector2, rect: Rect2) -> bool:
	var t0 := 0.0
	var t1 := 1.0
	var d := to - from
	for axis in 2:
		var lo: float = rect.position[axis]
		var hi: float = rect.end[axis]
		if absf(d[axis]) < 0.00001:
			if from[axis] < lo or from[axis] > hi:
				return false
			continue
		var ta := (lo - from[axis]) / d[axis]
		var tb := (hi - from[axis]) / d[axis]
		t0 = maxf(t0, minf(ta, tb))
		t1 = minf(t1, maxf(ta, tb))
		if t0 > t1:
			return false
	return true


## The cosmetic bullet flies on after the server's hit (the BULLET_HIT came `late` ticks after it): test the segment from
## where it was at the hit tick (rewound by its velocity) to where it is now.
func _hit_path_struck_body(node: Node2D, event_tick: int) -> bool:
	var vel := Vector2.ZERO
	if node is CosmeticBullet:
		vel = (node as CosmeticBullet).velocity
	var now := node.global_position
	return _struck_body(now - vel * float(_late_ticks(event_tick)) * _physics_delta(), now)


## N11: apply one accepted event by kind. BULLET_SPAWN places (or snaps) a cosmetic bullet and plays a remote shot;
## BULLET_ENTER places one with no shooter; BULLET_HIT / BULLET_DESPAWN remove it; GONE fades the entity out; SOUND
## plays a positional cue. DAMAGE only raises `local.damaged` (the hurt vignette and shake; presentation): the snapshot's own
## combat state carries HP. DEATH plays the death sound (both stay in the `events` record). BLACKOUT sets `blackout`
## (#457); ANNOUNCE shows a raid event line (#493).
func _apply_event(ev: Array) -> void:
	match int(ev[0]):
		NetEvent.BULLET_SPAWN:
			_on_bullet_spawn(ev)
		NetEvent.BULLET_HIT, NetEvent.BULLET_DESPAWN:
			for c: Dictionary in cosmetics:
				if int(c.id) == int(ev[2]):
					if presenting and int(ev[0]) == NetEvent.BULLET_HIT and bool(c.own) and is_instance_valid(c.node) 							and _hit_path_struck_body(c.node as Node2D, int(ev[1])):
						CombatFeedback.show_hit(false) # no kill marker or damage number: the server tells the shooter no amount
					_remove_cosmetic(c, "end")
					break
		NetEvent.DAMAGE:
			_hurts += 1 # heard at the next tick, unless the DEATH that follows says it was lethal
			local.damaged.emit(float(ev[2])) # the hurt vignette and shake (CombatFeedback.watch_player); HP is the snapshot's
		NetEvent.BULLET_ENTER:
			_on_bullet_enter(ev)
		NetEvent.DEATH:
			_dead = true
			_hurts = maxi(_hurts - 1, 0)
			Sfx.play(&"player_death")
		NetEvent.GONE:
			var ns := NetEvent.gone_ns(ev)
			if ns == NetEvent.NS_AVATAR:
				_on_gone(int(ev[2]), int(ev[1]))
			else:
				_on_ns_gone(ns, int(ev[2]), int(ev[1]))
		NetEvent.SOUND:
			if ev.size() == 3:
				_on_map_wide_sound(int(ev[2]))
			else:
				_on_sound(int(ev[2]), ev[3])
		NetEvent.EXPLOSION:
			_on_explosion(int(ev[2]), ev[3])
		NetEvent.REFUSED:
			_on_refused(int(ev[2]), int(ev[3]))
		NetEvent.RESULT:
			_on_result(ev)
		NetEvent.RAID_STATE:
			set_raid_state(float(ev[2]), float(ev[3]), float(ev[4]), ev[5], ev[6])
		NetEvent.ANNOUNCE:
			_on_announce(int(ev[2]))
		NetEvent.BLACKOUT:
			set_blackout(bool(ev[2]))
		NetEvent.BEACON:
			_on_beacon(ev[2], bool(ev[3]))


## #494: take the server's beacon: keep its position and signal (the light), then play offline's map-wide beacon sound
## when the event carries one (a live drop; a joiner's replayed state is silent).
func _on_beacon(at: Vector2, sound: bool) -> void:
	beacon_at = at
	beacon_received.emit(at)
	if not sound:
		return
	if OS.is_debug_build():
		beacon_sound_log.append([client_tick, at])
		if beacon_sound_log.size() > MAX_EVENTS:
			beacon_sound_log.pop_front()
	Sfx.play_at(&"timer_warning", at, 0.0, true, false, raid)


## #457: take the server's blackout state; the signal fires only on a change.
func set_blackout(on: bool) -> void:
	if on == blackout:
		return
	blackout = on
	blackout_changed.emit(on)


## #493: show line `id`. The breach line names this client's own breached zone (derived from the seed, #327), not the
## server's: the wire carries no name. A debug force(BREACH) on a seed that rolled no breach leaves this client with no
## breached zone, so the line reads "An exit"; production has no force path.
func _on_announce(id: int) -> void:
	var zone := ""
	if raid != null and raid.client_breach >= 0 and raid.client_breach < raid.client_zones.size():
		zone = raid.client_zones[raid.client_breach].zone_name
	announcement = RaidEvents.line_text(id, zone)
	announcement_left = RaidEvents.ANNOUNCE_TIME


## The line on screen: "" once it has timed out or this avatar's raid is over.
func shown_text() -> String:
	return announcement if announcement_left > 0.0 and result == null else ""


## #268 D2: take the server's clock and this avatar's extract progress (RAID_STATE).
func set_raid_state(p_time_left: float, progress: float, p_extract_time: float, zone: String, kind: String) -> void:
	time_left = p_time_left
	extract_progress = progress
	extract_time = maxf(p_extract_time, 0.001)
	zone_name = zone
	zone_kind = kind


## Fraction (0..1) of the extract time stood in the current zone, as last said and counted on.
func extract_fraction() -> float:
	var need := extract_seconds()
	return 0.0 if need <= 0.0 else clampf(extract_progress / need, 0.0, 1.0)


## Seconds the current zone takes to extract, derived from its kind as ExtractZone.extract_seconds does (#319): the paid
## smuggler is instant (#310), so 0 and nothing timed to show. Display only; the server decides the extract.
func extract_seconds() -> float:
	return 0.0 if zone_kind == "smuggler" else extract_time


## Count the server's clock down (and the extract progress up, in a zone) between its updates, on the client's own tick.
## Never ends anything: at 0 the clock just reads 0 until the server's MIA result arrives.
func _count_on(delta: float) -> void:
	announcement_left = maxf(announcement_left - delta, 0.0)
	if result != null:
		return # this avatar's raid is over
	if time_left > 0.0:
		time_left = maxf(time_left - delta, 0.0)
	if zone_name != "":
		extract_progress = minf(extract_progress + delta, maxf(extract_seconds(), 0.0))


## #268 D2: the raid intent the interact key sends when no container or door took it: POWER near the power switch, else
## PAY (the 1-based index into the level's extracts, the order the server's Raid.zones is built in) in a smuggler's
## zone. Empty when there is nothing to ask. Only a proposal: the server checks reach, sight, state and funds.
func rule_intent() -> Dictionary:
	if local == null or not is_instance_valid(local) or local.hp <= 0.0 or result != null or raid == null or raid.level == null:
		return {}
	var body := local.global_position + Vector2(0, -8)
	var lv: Level = raid.level
	var sw := Rect2(lv.power_switch_pos + Vector2(-PowerSwitch.SIZE.x / 2.0, -PowerSwitch.SIZE.y), PowerSwitch.SIZE)
	if sw.grow(4.0).has_point(body):
		return {"action": RaidIntents.POWER}
	for i in lv.extracts.size():
		var e := lv.extracts[i]
		if e.get("kind", "") == "smuggler" and (e.rect as Rect2).has_point(body):
			return {"action": RaidIntents.PAY, "zone": i + 1}
	return {}


## #268: this peer's raid result (its own RaidStats summary, NetEvent.RESULT): kept as `result`, and announced.
func _on_result(ev: Array) -> void:
	result = NetEvent.result_stats(ev)
	results_received += 1
	_end_all_fades() # #516: this avatar's raid is over: nothing lingers
	result_received.emit(result)


# --- interest management (#265 S3): GONE and positional sounds -------------------------------------------------------

## S3 GONE: the entity left sight. Its live puppet ends at once (no grace of live state, N7) and every stored entry for
## it up to the GONE's tick is forgotten, so neither a held pose nor a late snapshot built before it brings it back (N11
## ordering rule); the node itself fades out where it was last drawn (#516, _start_fade).
func _on_gone(id: int, t: int) -> void:
	if t <= int(gone_tick.get(id, -1)):
		return
	gone_tick[id] = t
	for s: Array in _snaps:
		if int(s[0]) <= t:
			(s[1] as Dictionary).erase(id)
	last_seen.erase(id)
	if puppets.has(id):
		_start_fade(NetEvent.NS_AVATAR, id, puppets[id], t)
		puppets.erase(id)


## S4 GONE for a mob or a mob body (#266): forget it at once, and ignore it in any snapshot at or below the GONE's tick
## (the N11 ordering rule, kept per namespace); its puppet fades out as an avatar's does (#516).
func _on_ns_gone(ns: int, id: int, t: int) -> void:
	var gones: Dictionary = ns_gone_tick[ns]
	if t <= int(gones.get(id, -1)):
		return
	gones[id] = t
	if ns == NetEvent.NS_CONTAINER:
		containers.erase(id)
		if id != open_container:
			_free_view(id)
		return
	if ns == NetEvent.NS_DOOR:
		doors.erase(id) # its node keeps the last state seen (N4 corrects a stale one)
		return
	(mobs if ns == NetEvent.NS_MOB else bodies).erase(id)
	if ns == NetEvent.NS_MOB:
		for s: Array in _mob_snaps:
			if int(s[0]) <= t:
				(s[1] as Dictionary).erase(id)
		_mob_last_seen.erase(id)
	var live: Dictionary = mob_puppets if ns == NetEvent.NS_MOB else body_puppets
	if live.has(id):
		_start_fade(ns, id, live[id], t)
		live.erase(id)


# --- the GONE fade (#516, #154 H4) ------------------------------------------------------------------------------------

## A puppet whose entity left sight (its GONE, stamped `t`) starts fading: frozen where it was last drawn, out of every
## live table, at full alpha now, gone after GONE_FADE_SEC (_step_fades). It goes at once instead when this avatar's
## raid is over (its result is in, or it is dead), when an avatar was standing in an extract zone (taken as extracted),
## or when the death check finds the body it left (_check_fade: now if a snapshot at or after `t` is already in, else
## at the first). Presentation only: these choose between fading and going, never a death, loot or an extract.
func _start_fade(ns: int, id: int, puppet: Variant, t: int) -> void:
	var key := Vector2i(ns, id)
	_end_fade(key)
	if not is_instance_valid(puppet):
		return
	var node := puppet as Node2D
	if result != null or _viewer_dead() or (ns == NetEvent.NS_AVATAR and _in_extract(node.global_position)):
		_drop_node(ns, node)
		return
	node.modulate.a = 1.0
	fading[key] = {"node": node, "left": GONE_FADE_SEC, "tick": t, "checked": false}
	if newest_tick >= t:
		_check_fade(key)


## The fade of `key` ends early when the entity died there: a mob whose body entry, or an avatar whose player-body
## container, first shows up at or after the GONE's tick within DEATH_BODY_PX of where it was drawn (a mob's body entry
## begins in the snapshot its GONE comes with; a KIA avatar's body lies where it fell). A death that leaves no body (a
## vent moth, a swarm crawler past the pack's loot bodies) looks like leaving sight on the wire and fades.
func _check_fade(key: Vector2i) -> void:
	var rec: Dictionary = fading[key]
	rec.checked = true
	if not is_instance_valid(rec.node) or _died_here(key.x, (rec.node as Node2D).global_position, int(rec.tick)):
		_end_fade(key)


## True when a body first listed at or after tick `t` lies within DEATH_BODY_PX of `at`: a mob's body entry for a mob
## (`ns` NS_MOB), a player-body container for an avatar (NS_AVATAR); never for a body's own GONE.
func _died_here(ns: int, at: Vector2, t: int) -> bool:
	if ns == NetEvent.NS_MOB:
		for bid: int in bodies:
			if int(_first_seen.get(Vector2i(NetEvent.NS_BODY, bid), -1)) >= t \
					and (bodies[bid][2] as Vector2).distance_to(at) <= DEATH_BODY_PX:
				return true
	elif ns == NetEvent.NS_AVATAR:
		for uid: int in containers:
			var e: Array = containers[uid]
			if int(e[1]) == LootContainer.Kind.PLAYER_BODY \
					and int(_first_seen.get(Vector2i(NetEvent.NS_CONTAINER, uid), -1)) >= t \
					and (e[2] as Vector2).distance_to(at) <= DEATH_BODY_PX:
				return true
	return false


## Snapshot `t` (applied): remember the first tick each body entry and player-body container was listed.
func _note_new_bodies(t: int) -> void:
	for bid: int in bodies:
		var k := Vector2i(NetEvent.NS_BODY, bid)
		if not _first_seen.has(k):
			_first_seen[k] = t
	for uid: int in containers:
		var k := Vector2i(NetEvent.NS_CONTAINER, uid)
		if int(containers[uid][1]) == LootContainer.Kind.PLAYER_BODY and not _first_seen.has(k):
			_first_seen[k] = t


## Snapshot `t` (applied): this avatar dead ends every fade; otherwise each fade not yet checked whose GONE is at or
## before `t` gets its death check.
func _confirm_fades(t: int) -> void:
	if _viewer_dead():
		_end_all_fades()
		return
	for key: Vector2i in fading.keys():
		if not bool(fading[key].checked) and t >= int(fading[key].tick):
			_check_fade(key)


## True when the newest snapshot's own combat state says this avatar is dead (0 HP).
func _viewer_dead() -> bool:
	return not own_combat.is_empty() and float(own_combat[0]) <= 0.0


## True when `at` (an avatar's position) is inside one of the level's extract zones, as rule_intent tests the own body.
## Presentation only: it only skips the fade; the server decides every extract.
func _in_extract(at: Vector2) -> bool:
	if raid == null or raid.level == null:
		return false
	for e: Dictionary in raid.level.extracts:
		if (e.rect as Rect2).has_point(at + Vector2(0, -8)):
			return true
	return false


## One client tick of every fade: alpha falls linearly from 1 to 0 over GONE_FADE_SEC, then the node goes. Nothing else
## about the node changes: no position, pose or entry.
func _step_fades(delta: float) -> void:
	for key: Vector2i in fading.keys():
		var rec: Dictionary = fading[key]
		rec.left = float(rec.left) - delta
		if float(rec.left) <= 0.000001 or not is_instance_valid(rec.node): # the epsilon absorbs the summed ticks' rounding
			_end_fade(key)
		else:
			(rec.node as CanvasItem).modulate.a = float(rec.left) / GONE_FADE_SEC


## Re-sighted during its fade (a snapshot entry newer than its GONE): the same node comes back at full alpha for the
## live puppet code to pose; null when `ns`/`id` is not fading.
func _resume_fade(ns: int, id: int) -> Node2D:
	var key := Vector2i(ns, id)
	if not fading.has(key):
		return null
	var node: Variant = fading[key].node # untyped: it may have been freed
	fading.erase(key)
	if not is_instance_valid(node):
		return null
	(node as Node2D).modulate.a = 1.0
	return node


## End the fade of `key` now and remove its node.
func _end_fade(key: Vector2i) -> void:
	if not fading.has(key):
		return
	var node: Variant = fading[key].node
	fading.erase(key)
	_drop_node(key.x, node)


## End every fade now (this avatar's raid is over).
func _end_all_fades() -> void:
	for key: Vector2i in fading.keys():
		_end_fade(key)


## Remove a puppet node now: an avatar's through NetRaid.remove_puppet, a mob's or body's freed.
func _drop_node(ns: int, node: Variant) -> void:
	if not is_instance_valid(node):
		return
	if ns == NetEvent.NS_AVATAR and raid != null:
		raid.remove_puppet(node as Player)
	else:
		(node as Node).queue_free()


# --- loot mirrors (#267) -----------------------------------------------------------------------------------------------

## An OWN event: the server's view of this player's bag, pouch, armor, hand, bag open and open container, mirrored with
## the server's uids. The local avatar's guns follow the carried ones (Main.carried_guns, as the server's), so a predicted
## shot uses the gun the server fires. The predicted avatar also carries the mirrored bag and wears the mirrored armor
## (perks included), so its weight, jump and worn-gun spread are the server avatar's, and takes the busy bits (a med or
## armor swap in use: Player.MED_SPEED_MULT; an attachment swap, #380: no predicted shot, _predict_shot). It never steps
## a med or swap itself: the server's OWN starts and ends them. The bag's guns carry their mounted attachments, so the
## local guns' stats and the scope's camera lead follow the server's. False when it cannot be mirrored.
func _apply_own(ev: Array) -> bool:
	var m := NetLoot.mirror_own(ev)
	if m.is_empty():
		return false
	var first := own_tick < 0
	own_tick = int(ev[1])
	bag = m.bag
	pouch = m.pouch
	armor_pieces = m.armor
	hand = m.hand
	bag_open = m.bag_open
	open_container = m.open
	if local != null:
		var worn := ArmorSet.new()
		for s: ItemStack in armor_pieces:
			worn.wear(s)
		local.armor = worn
		local.inventory = bag
		local.med_using = int(m.busy) & NetLoot.BUSY_MED != 0
		local.equipping = int(m.busy) & NetLoot.BUSY_EQUIP != 0
		local.attaching = int(m.busy) & NetLoot.BUSY_ATTACH != 0 # #380: no predicted shot while the server swaps
		local.sync_guns(Main.carried_guns(bag))
		_own_cues(int(m.busy), first)
	sync_loot_view()
	return true


## A CONTENTS event: the open container's contents (the server sends them only to the peer that opened it), or the end
## of them. False when they cannot be mirrored.
func _apply_contents(ev: Array) -> bool:
	if not bool(ev[3]):
		if contents_id == int(ev[2]):
			contents_id = 0
			contents = null
		return true
	var inv := NetLoot.mirror_grid(ev[4])
	if inv == null:
		return false
	contents_id = int(ev[2])
	contents = inv
	var v: LootContainer = container_views.get(contents_id)
	if v != null and is_instance_valid(v):
		v.inventory = inv # the open view shows the server's contents; a closed one keeps its last (the panel closes on OWN)
	return true


# --- the loot UI (#267 D3) ------------------------------------------------------------------------------------------------

## With the loot UI: a view node per container in sight (its kind and place from its entry), freed when the entry goes,
## except the open one, which stays until the server says it closed. Called on every snapshot and when the UI is built.
func sync_container_views() -> void:
	if loot == null or raid == null or raid.avatars_node == null:
		return
	for uid: int in container_views.keys():
		if not containers.has(uid) and uid != open_container:
			_free_view(uid)
	for uid: int in containers:
		var e: Array = containers[uid]
		var v := _view(uid, int(e[1]))
		if v.global_position != e[2] or not v.visible:
			v.global_position = e[2]
			v.visible = true
			v.queue_redraw()


## This client's view node for server container `uid`, made on first use: a LootContainer outside LootContainer.GROUP (so
## nothing simulates or finds it as a real one), carrying the server's uid, hidden until an entry places it.
func _view(uid: int, kind: int) -> LootContainer:
	var v: LootContainer = container_views.get(uid)
	if v != null and is_instance_valid(v):
		return v
	v = LootContainer.new()
	v.remove_from_group(LootContainer.GROUP)
	v.uid = uid
	v.kind = kind as LootContainer.Kind
	v.visible = false
	raid.avatars_node.add_child(v)
	container_views[uid] = v
	return v


func _free_view(uid: int) -> void:
	var v: LootContainer = container_views.get(uid)
	container_views.erase(uid)
	if v != null and is_instance_valid(v):
		v.queue_free()


## Hand the loot session the mirrors as they are now: bag open, the open container's view (with the open contents), the
## bag, pouch and hand. Called on every OWN and when the loot UI is built.
func sync_loot_view() -> void:
	if loot == null or bag == null:
		return
	var v: LootContainer = null
	if open_container != 0:
		var e: Array = containers.get(open_container, [])
		v = _view(open_container, int(e[1]) if not e.is_empty() else LootContainer.Kind.CRATE)
		if contents_id == open_container and contents != null:
			v.inventory = contents
	loot.apply_net_view(bag_open, v, bag, pouch, hand)


## #267 D2: door entry `e` (in sight) drives this client's own node for that door: found once by its place, then given
## the entry's state whenever it differs from the last one applied. An entry matching no local door changes nothing.
## #267 D3: when the door was in sight in the last snapshot too (`seen`), its change plays the door's sound here, as the
## server's toggle played it offline.
func _apply_door(e: Array, seen := false) -> void:
	var uid := int(e[0])
	var d: Door = door_nodes.get(uid)
	if d == null or not is_instance_valid(d):
		d = raid.local_door_at(e[2]) if raid != null else null
		if d == null:
			return
		door_nodes[uid] = d
		door_uids[d] = uid
	var state := int(e[1])
	var old := int(door_states.get(uid, -1))
	if old != state:
		door_states[uid] = state
		NetDoors.apply(d, state)
		if seen and old >= 0:
			_door_sound(uid, d, old, state)


## A seen door went from `old` to `state` (NetDoors): its slide's sound, or a brute's break, at its centre.
func _door_sound(uid: int, d: Door, old: int, state: int) -> void:
	var sounds: Array[StringName] = []
	if state == NetDoors.BROKEN:
		sounds = [&"impact_wall", &"door_open"]
	elif old != NetDoors.BROKEN and NetDoors.targets_open(old) != NetDoors.targets_open(state):
		sounds = [&"door_open" if NetDoors.targets_open(state) else &"door_close"]
	for s in sounds:
		Sfx.play_at(s, d.centre_global(), 0.0, false, false, raid)
		if OS.is_debug_build():
			door_sound_log.append([client_tick, uid, s])
			if door_sound_log.size() > MAX_EVENTS:
				door_sound_log.pop_front()


## REFUSED (to this actor only): the locked vault door shows its message, on this client's node for it.
func _on_refused(reason: int, uid: int) -> void:
	if reason != NetEvent.REFUSED_LOCKED:
		return
	var v := door_nodes.get(uid) as VaultDoor
	if v == null and raid != null:
		for d in raid.doors:
			if d is VaultDoor:
				v = d
	if v != null and is_instance_valid(v):
		v.show_locked()


## The intent a tap on quick key `cat` sends (empty: nothing to send), from the mirrored bag and the avatar's own quick
## selection: Heal names the selected med's stack, or 0 for Auto (the server picks its best_med); Throw the selected
## throwable's stack, at the speed the aim point's distance gives, as offline.
func quick_intent(cat: StringName) -> Dictionary:
	if bag == null or local == null:
		return {}
	var s := QuickSlots.stack_of(bag, local.quick.effective_id(cat, bag))
	match cat:
		ItemDef.QUICK_HEAL:
			return {"action": RaidIntents.MED, "item": s.uid if s != null else 0}
		ItemDef.QUICK_THROW:
			if s == null:
				return {}
			var speed := Grenade.throw_speed(local.aim_target().distance_to(local.global_position + local.shoulder_local()))
			return {"action": RaidIntents.THROW, "item": s.uid, "speed": float(speed)}
	return {}


## Send the quick-use intent for `cat`. True when one was sent; the server decides whether it happens.
func use_quick(cat: StringName) -> bool:
	var intent := quick_intent(cat)
	if intent.is_empty() or raid == null:
		return false
	raid.send_raid_intent(intent)
	return true


## A client with a display, once per tick: the quick keys (QuickSlots: taps, and the wheel over the mirrored bag) send
## their intents.
func tick_quick_keys(delta: float) -> void:
	if bag == null or local == null:
		return
	for cat in local.quick.tick(delta, local, QuickSlots.sample_keys(), bag):
		use_quick(cat)


func _free_puppet(from: Dictionary, id: int) -> void:
	if from.has(id):
		if is_instance_valid(from[id]):
			(from[id] as Node).queue_free()
		from.erase(id)


## N7: a positional cue (no entity): played where it happened (nothing audible headless); debug builds keep a record.
func _on_sound(cue: int, at: Vector2) -> void:
	_play_cue(cue, at)


## D3: a map-wide cue (no position, no entity: the captain's roar), played flat, as offline's map-wide sounds reach the
## player wherever it is; debug builds record it in sound_log with a null position.
func _on_map_wide_sound(cue: int) -> void:
	if OS.is_debug_build():
		sound_log.append([client_tick, cue, null])
		if sound_log.size() > MAX_EVENTS:
			sound_log.pop_front()
	Sfx.play(CUE_SOUNDS[cue])


## Play `cue` (a NetEvent.CUES value; every one has a CUE_SOUNDS entry) at `at` with Sfx.play_at; debug builds record it
## in sound_log.
func _play_cue(cue: int, at: Vector2) -> void:
	if OS.is_debug_build():
		sound_log.append([client_tick, cue, at])
		if sound_log.size() > MAX_EVENTS:
			sound_log.pop_front()
	Sfx.play_at(CUE_SOUNDS[cue], at, 0.0, false, false, raid)


# --- cosmetic bullets (#264 D2): drawn only, never judged; the server's events place and end them ---------------------

## The ticks an event stamped `event_tick` came late (the estimated server tick minus it), 0..MAX_LATE_TICKS: a cosmetic
## bullet is fast-forwarded by them (N11).
func _late_ticks(event_tick: int) -> int:
	if est_tick < 0.0:
		return 0
	return clampi(int(floor(est_tick - float(event_tick))), 0, MAX_LATE_TICKS)


## N6: a bullet whose shooter this client cannot see, drawn like a remote cosmetic from where it entered sight
## (fast-forwarded by the ticks the event came late; nothing to snap: no shooter, no seq).
func _on_bullet_enter(ev: Array) -> void:
	var vel: Vector2 = ev[4]
	var late := _late_ticks(int(ev[1]))
	var c: Dictionary
	if NetEvent.projectile_kind(ev) == NetEvent.PROJ_GRENADE: # #267 D3: it flies its own arc, fast-forwarded tick by tick
		c = _new_cosmetic(ev[3], vel, false, -1, -1, NetEvent.gravity_of(ev))
		_fast_forward(c, late)
	else:
		c = _new_cosmetic((ev[3] as Vector2) + vel * float(late) * _physics_delta(), vel, false, -1, -1)
		(c.node as CosmeticBullet).acid = NetEvent.projectile_kind(ev) == NetEvent.PROJ_ACID
		(c.node as CosmeticBullet).gravity = NetEvent.gravity_of(ev)
	c.id = int(ev[2])
	c.age = float(late) * _physics_delta()
	var rec: Dictionary = c.rec
	if not rec.is_empty():
		rec.id = c.id
		rec.late = late
		rec.entered = true
		rec.kind = NetEvent.projectile_kind(ev)
		rec.gravity = NetEvent.gravity_of(ev)


## A spawn event: the own shot's prediction snaps to it, any other spawn draws a bullet; a remote shooter's shot (seen,
## or it would have come as an entry) is also heard at its origin, as a SOUND cue is (F9). A mob's shot (#266) is never
## the own one, whatever its small id; its cue is its projectile kind's.
func _on_bullet_spawn(ev: Array) -> void:
	if NetEvent.projectile_kind(ev) == NetEvent.PROJ_GRENADE:
		_on_grenade_spawn(ev)
		return
	var bullet_id: int = ev[2]
	var shooter: int = ev[3]
	var bseq: int = ev[4]
	var origin: Vector2 = ev[5]
	var vel: Vector2 = ev[6]
	var late := _late_ticks(int(ev[1]))
	var at := origin + vel * float(late) * _physics_delta() # N11: fast-forwarded by the ticks the event came late
	var own := NetEvent.shooter_ns(ev) == NetEvent.NS_AVATAR and shooter == raid.my_id
	if own:
		_confirm_shot_sound(bseq)
	else:
		_play_cue(NetEvent.cue_for(NetEvent.projectile_kind(ev)), origin)
	var c: Dictionary = {}
	if own:
		for p: Dictionary in cosmetics:
			if bool(p.predicted) and not bool(p.snapped) and int(p.seq) == bseq:
				c = p
				break
	if c.is_empty():
		c = _new_cosmetic(at, vel, false, bseq, shooter)
	else:
		c.node.global_position = at
		c.node.velocity = vel
	(c.node as CosmeticBullet).acid = NetEvent.projectile_kind(ev) == NetEvent.PROJ_ACID
	(c.node as CosmeticBullet).gravity = NetEvent.gravity_of(ev)
	c.id = bullet_id
	c.own = own # this client's own avatar's bullet: the hit marker's (#269)
	c.snapped = true
	c.age = float(late) * _physics_delta()
	var rec: Dictionary = c.rec
	if not rec.is_empty():
		rec.id = bullet_id
		rec.shooter_ns = NetEvent.shooter_ns(ev)
		rec.kind = NetEvent.projectile_kind(ev)
		rec.gravity = NetEvent.gravity_of(ev)
		rec.snapped = true
		rec.late = late
		rec.snap_origin = at
		rec.snap_dir = vel.normalized()


## #267 D3: a grenade's spawn (a thrower this client sees: never predicted, a throw is an intent). Drawn from its origin
## along its own arc, fast-forwarded by the ticks the event came late; the thrower's throw makes no sound offline either.
func _on_grenade_spawn(ev: Array) -> void:
	var late := _late_ticks(int(ev[1]))
	var c := _new_cosmetic(ev[5], ev[6], false, int(ev[4]), int(ev[3]), NetEvent.gravity_of(ev))
	_fast_forward(c, late)
	c.id = int(ev[2])
	var rec: Dictionary = c.rec
	if not rec.is_empty():
		rec.id = c.id
		rec.shooter_ns = NetEvent.NS_AVATAR
		rec.kind = NetEvent.PROJ_GRENADE
		rec.gravity = NetEvent.gravity_of(ev)
		rec.snapped = true
		rec.late = late


## A cosmetic grenade stepped `late` ticks ahead (the ticks its event came late).
func _fast_forward(c: Dictionary, late: int) -> void:
	for i in late:
		(c.node as CosmeticGrenade).advance(_physics_delta())
	c.age = float(late) * _physics_delta()


## #267 D3: a blast this client is in sight of: its grenade (if drawn) goes, and the blast's effects play where it was.
func _on_explosion(grenade_id: int, at: Vector2) -> void:
	for c: Dictionary in cosmetics:
		if int(c.id) == grenade_id:
			_remove_cosmetic(c, "explosion")
			break
	if OS.is_debug_build():
		explosion_log.append([client_tick, grenade_id, at])
		if explosion_log.size() > MAX_EVENTS:
			explosion_log.pop_front()
	if raid != null and raid.avatars_node != null:
		Grenade.effects(raid.avatars_node, at, raid.camera)


## A drawn projectile: a CosmeticBullet, or (`grenade_gravity` >= 0, #267 D3) a CosmeticGrenade under that gravity.
func _new_cosmetic(at: Vector2, vel: Vector2, predicted: bool, bseq: int, shooter: int, grenade_gravity := -1.0) -> Dictionary:
	var grenade := grenade_gravity >= 0.0
	var node: Node2D
	if grenade:
		var g := CosmeticGrenade.new()
		g.velocity = vel
		g.gravity = grenade_gravity
		node = g
	else:
		var b := CosmeticBullet.new()
		b.velocity = vel
		node = b
	FogOfWar.register(node)
	raid.avatars_node.add_child(node)
	node.global_position = at
	var rec := {}
	if OS.is_debug_build():
		rec = {"tick": client_tick, "id": -1, "seq": bseq, "shooter": shooter, "predicted": predicted, "origin": at,
			"dir": vel.normalized(), "snapped": false, "late": 0, "snap_origin": Vector2.ZERO, "snap_dir": Vector2.ZERO,
			"removed": false, "removed_by": "", "entered": false, "shooter_ns": NetEvent.NS_AVATAR, "kind": NetEvent.PROJ_BULLET,
			"gravity": 0.0}
		cosmetic_log.append(rec)
		if cosmetic_log.size() > MAX_COSMETIC_RECORDS:
			cosmetic_log.pop_front()
	var c := {"node": node, "id": -1, "seq": bseq, "predicted": predicted, "own": predicted, "snapped": not predicted, "age": 0.0, "rec": rec,
		"life": GRENADE_LIFE_SEC if grenade else COSMETIC_LIFE_SEC}
	cosmetics.append(c)
	return c


func _remove_cosmetic(c: Dictionary, why: String) -> void:
	if is_instance_valid(c.node):
		(c.node as Node).queue_free()
	if not (c.rec as Dictionary).is_empty():
		c.rec.removed = true
		c.rec.removed_by = why
	cosmetics.erase(c)


## Advance every cosmetic bullet and grenade one tick; an unconfirmed predicted one goes after UNCONFIRMED_SEC, any one
## after its life.
func _step_cosmetics(delta: float) -> void:
	for c: Dictionary in cosmetics.duplicate():
		if c.node is CosmeticGrenade:
			(c.node as CosmeticGrenade).advance(delta) # #267 D3: the grenade's own arc, bounces included
		else:
			var node: CosmeticBullet = c.node
			node.velocity.y += node.gravity * delta # an acid glob's spit gravity from its event; 0 for a bullet
			node.global_position += node.velocity * delta
			node.travelled += node.velocity.length() * delta
			node.queue_redraw()
		c.age += delta
		if bool(c.predicted) and not bool(c.snapped) and float(c.age) > UNCONFIRMED_SEC:
			_remove_cosmetic(c, "unconfirmed")
		elif float(c.age) > float(c.life):
			_remove_cosmetic(c, "life")


## #793: NetRaid.send_raid_intent sent `intent`. An ATTACH starts the swap's jump grace; one sent while a swap already
## runs, or repeated before OWN shows the first, is refused by the server and restarts nothing.
func note_raid_intent(intent: Dictionary) -> void:
	if intent.action == RaidIntents.ATTACH and not local.attaching and _attach_grace <= 0.0:
		_attach_grace = Player.ATTACH_JUMP_GRACE
	elif intent.action == RaidIntents.MED and not local.med_using:
		var uid := int(intent.item)
		var med: ItemStack = local.best_med() if uid == 0 else null # 0 is Auto: the server picks by the same rule
		if uid != 0 and bag != null:
			for s: ItemStack in bag.items():
				if s.uid == uid:
					med = s
		_med_asked = med


## N12: draw the shot this frame fires at once, if the local gun can (fire-rate timer, magazine). Cosmetic: plain random
## spread, tagged with the frame's seq, no damage; the snapshot's own state overwrites the ammo.
func _predict_shot(f: NetInput, delta: float) -> void:
	_pred_cd = maxf(_pred_cd - delta, 0.0)
	if result != null: # #814: out of the raid (dead or extracted), a click on the result screen is no shot
		return
	var grace := local.attaching and _attach_grace > 0.0 # #793: as Player._update_attach, jump and up cancel nothing
	_attach_grace = maxf(_attach_grace - delta, 0.0)
	if local.attaching or local.equipping:
		var fired := f.fire_pressed() and not local.looting # #773: in the open bag it is a click, and cancels nothing
		if not (fired or ((f.jump_pressed() or f.up_pressed()) and not grace)):
			return # #380 (BUSY_ATTACH, BUSY_EQUIP): the server's swap fires nothing, held fire included
		# This frame cancels the server's swap (Player._update_attach / _update_equip), and the server fires; its OWN
		# confirms. `equipping` is left for that OWN: it also sets the predicted movement speed.
		local.attaching = false
	var g := local.gun
	_predict_empty_click(f)
	# As Player._update_gun: a reload press that starts a reload fires nothing, and the server says so a round trip later.
	if f.reload_pressed() and g != null and not local.switching and not local.looting and local.ammo < g.magazine_size \
			and local.reserve_ammo() > 0:
		_reload_seq = f.seq
	if g == null or local.hp <= 0.0 or not f.fire_held() or not (g.auto or f.fire_pressed()):
		return
	if _pred_cd > 0.0 or local.ammo <= 0 or local.reloading or _reload_seq > last_ack or local.switching \
			or local.gun_jammed():
		return
	if local.looting: # #267 D3: the loot panel or bag is open (the server's word): a click there is no shot, as offline
		return
	_pred_cd = 1.0 / g.fire_rate
	local.ammo -= 1
	var spread := g.spread_deg
	if not local.is_on_floor() and not local.on_ladder: # as Player._fire (the server's rule)
		spread = local.air_spread_deg
	elif local.crouching:
		spread *= local.crouch_spread_mult
	var worn := local.gun_stack()
	if worn != null:
		spread *= worn.spread_mult()
	var dir := Vector2.from_angle(local.aim_angle + deg_to_rad(randf_range(-spread, spread)))
	local.shot_fired.emit(dir) # presentation listeners (muzzle light, ambience ducking, shot shake, casing); no simulation hangs on it
	_new_cosmetic(local.muzzle_global(), dir * g.bullet_speed, true, f.seq, raid.my_id)
	local.play_shot_sound(worn)
	_shots_unconfirmed.append([f.seq, client_tick])
	_shots_unacked.append([f.seq, local.slot])


# --- own-avatar sounds (#814) -----------------------------------------------------------------------------------------

## The server's spawn of an own bullet: silent when its shot was heard as predicted, else (nothing predicted it) heard now.
## Matched by input seq, within about one fire interval (the server's cooldown can fire a frame or so off the client's):
## a predicted shot the server refused must not silence a later one.
func _confirm_shot_sound(bseq: int) -> void:
	while not _shots_unconfirmed.is_empty() and client_tick - int(_shots_unconfirmed[0][1]) > SHOT_CONFIRM_TICKS:
		_shots_unconfirmed.pop_front()
	var slack := 2 if local.gun == null else ceili(Engine.physics_ticks_per_second / local.gun.fire_rate) + 2
	var best := -1
	for i in _shots_unconfirmed.size():
		var off := absi(int(_shots_unconfirmed[i][0]) - bseq)
		if off <= slack and (best < 0 or off < absi(int(_shots_unconfirmed[best][0]) - bseq)):
			best = i
	if best >= 0:
		_shots_unconfirmed.remove_at(best)
	elif local.gun != null:
		local.play_shot_sound(local.gun_stack())


## The server's ammo lags the predicted shots it has not acked: taken off again, so latency cannot predict (and sound) a
## shot past the last round.
func _keep_unacked_shots(ack: int) -> void:
	while not _shots_unacked.is_empty() and int(_shots_unacked[0][0]) <= ack:
		_shots_unacked.pop_front()
	if local.reloading:
		return
	var spent := _shots_unacked.filter(func(e: Array) -> bool: return int(e[1]) == local.slot).size()
	local.ammo = maxi(local.ammo - spent, 0)


## A trigger pulled on an empty or jammed gun, as Player._update_gun.
func _predict_empty_click(f: NetInput) -> void:
	var trigger := f.fire_held() and MouseCapture.trigger_live() and not local.looting
	if trigger and not _trigger_down and local.gun != null and local.hp > 0.0 and not local.switching \
			and (local.ammo <= 0 or local.gun_jammed()):
		Sfx.play(&"empty_click")
	_trigger_down = trigger


## The frame's own-avatar sounds that need no word from the server, and the hurts received since the last tick.
func _predict_cues(f: NetInput, delta: float) -> void:
	for i in _hurts:
		Sfx.play(&"player_hurt")
	_hurts = 0
	_melee_cd = maxf(_melee_cd - delta, 0.0)
	if local.hp <= 0.0 or _dead or result != null:
		return
	if f.melee_pressed() and not local.looting: # as Player.melee
		_melee_seq = f.seq
		if _melee_cd <= 0.0:
			_melee_cd = Player.MELEE_COOLDOWN
			Sfx.play(&"melee_slash", Player.MELEE_SFX_DB)
	if f.flashlight_pressed() and not local.flashlight_on and local.battery.is_empty(): # as Player.toggle_flashlight
		Sfx.play(&"empty_click") # the server refuses it, so no state change will say so


## The reload, flashlight and battery sounds, from what changed between the server's combat states. Call before `c`
## (Player.combat_state) is applied to the avatar. `meleed`: the server has run a melee press since the last one.
func _combat_cues(c: Array, meleed: bool) -> void:
	if own_tick < 0: # no mirror of the guns yet (a join or a rejoin): the first state recorded must be a whole one
		return
	var sl := int(c[4])
	var now := {"ammo": int(c[1]), "reloading": bool(c[2]), "progress": float(c[3]), "light": bool(c[5]),
		"charge": float(c[6]), "swapping": float(c[7]) > 0.0,
		"gun": local.guns[sl].id if sl >= 0 and sl < local.guns.size() else &""}
	var was := _combat_seen
	_combat_seen = now
	if was.is_empty() or float(c[0]) <= 0.0 or _dead:
		return
	var same_gun: bool = was.gun == now.gun
	if now.reloading and not (was.reloading and same_gun):
		Sfx.play(&"reload_start")
	elif was.reloading and not now.reloading and same_gun and local.gun != null:
		# Finished, not cancelled: rounds went in. A shot before this snapshot may have spent them again, so a reload
		# that was all but done counts too, unless a melee cancelled it there.
		var slack := 2.0 * NetServer.SNAPSHOT_EVERY * _physics_delta() / local.gun.reload_time
		if now.ammo > was.ammo or (now.ammo == was.ammo and was.progress >= 1.0 - slack and not meleed):
			Sfx.play(&"reload_finish")
	if was.light != now.light:
		Sfx.play(&"empty_click" if was.light and now.charge <= 0.0 else &"flashlight_click") # ran dry, or toggled
	if now.swapping and not was.swapping:
		Sfx.play(&"reload_start")
	elif was.swapping and not now.swapping and now.charge > was.charge:
		Sfx.play(&"reload_finish")


## The med, armor swap and attachment swap sounds, from the server's busy bits: an action that ends having changed what
## it changes (a med used up, the worn armor, a gun's or a grid's attachments) is done, else it was cancelled. A med that
## ran its time and used nothing up had left the bag: silent, as offline. `silent`: the first mirror (a join or a
## rejoin), which only records.
func _own_cues(busy: int, silent: bool) -> void:
	var meds := 0
	var mounts := []
	for s: ItemStack in bag.items():
		if s.def.heal > 0.0:
			meds += s.count
		var k := Attachments.key(s)
		if k != "":
			mounts.append("%d:%s" % [s.uid, k])
	for s: ItemStack in bag.items() + pouch.items(): # an identical replacement changes only which stack is loose
		if s.def.is_attachment():
			mounts.append(str(s.uid))
	mounts.sort()
	var worn := armor_pieces.map(func(s: ItemStack) -> int: return s.uid)
	worn.sort()
	var now := {"busy": busy, NetLoot.BUSY_MED: meds, NetLoot.BUSY_EQUIP: worn, NetLoot.BUSY_ATTACH: mounts}
	var was := _own_seen
	_own_seen = now
	if silent or was.is_empty():
		return
	for bit: int in [NetLoot.BUSY_MED, NetLoot.BUSY_EQUIP, NetLoot.BUSY_ATTACH]:
		if busy & bit != 0 and int(was.busy) & bit == 0:
			Sfx.play(&"med_start")
			if bit == NetLoot.BUSY_MED:
				_med_due = client_tick + roundi(_med_asked.def.use_time * Engine.physics_ticks_per_second) \
						if _med_asked != null else -1
		elif busy & bit == 0 and int(was.busy) & bit != 0:
			var done: bool = not _dead and (now[bit] < was[bit] if bit == NetLoot.BUSY_MED else now[bit] != was[bit])
			if bit == NetLoot.BUSY_MED and not done and _med_ran_out_gone():
				continue
			Sfx.play(&"med_done" if done else &"med_cancel")


## True when the med use that just ended ran its time with the med no longer in the bag (offline's silent end). A cancel
## with the med still there, or well before its time, is a cancel.
func _med_ran_out_gone() -> bool:
	if _dead or _med_due < 0 or client_tick < _med_due - MED_DUE_SLACK_TICKS:
		return false
	return not bag.items().any(func(s: ItemStack) -> bool: return s.uid == _med_asked.uid)


## The server's own combat state wins over any prediction.
func _apply_own_combat(c: Array, meleed := false) -> void:
	_combat_cues(c, meleed)
	var sl := int(c[4])
	if sl >= 0 and sl < local.guns.size():
		local.slot = sl
	local.hp = float(c[0])
	local.server_jammed = bool(c[8])
	local.ammo = int(c[1])
	local.reloading = bool(c[2])
	local.reload_progress = float(c[3])
	local.flashlight_on = bool(c[5]) # the server's V handling is the truth: no local prediction of the toggle (#269)
	local.battery.charge = clampf(float(c[6]), 0.0, 1.0) # #326: the server owns the battery (this avatar's never ticks); its swap too
	local.battery.swap_progress = clampf(float(c[7]), 0.0, 1.0)
	local.battery.swapping = local.battery.swap_progress > 0.0


## One client physics tick, in the N4 order: reconcile, sample input, step the local avatar, send; then the puppets.
func tick(delta: float) -> void:
	client_tick += 1
	_count_on(delta)
	_reconcile()
	var f := input_override.copy() if input_override != null else NetInput.sample_local(local)
	seq += 1
	f.seq = seq
	local.step_movement(f, delta)
	local.decay_draw_offset(delta)
	local.tick_gun_timers(delta) # #812: as the server's step_combat, or a switch the OWN mirror starts never ends
	_step_cosmetics(delta)
	_predict_cues(f, delta)
	_predict_shot(f, delta)
	predicted[seq] = local.get_move_state()
	predicted.erase(seq - RECORD_TICKS)
	pending.append(f)
	if pending.size() > MAX_PENDING:
		pending.pop_front()
	if not pause_sending:
		var packet := []
		for g in pending.slice(maxi(pending.size() - SEND_FRAMES, 0)):
			packet.append(g.encode_v3()) # N3b: protocol 5 sends v3 frames
		raid.send_input(packet)
	_update_puppets()
	_update_mob_puppets()
	_step_fades(delta)


func _reconcile() -> void:
	if _newest.is_empty():
		return
	var s := _newest
	_newest = []
	var ack: int = s[1]
	_apply_own_combat(s[4], _melee_seq > last_ack and _melee_seq <= ack)
	last_ack = ack
	_keep_unacked_shots(ack)
	var server_state: Array = s[2]
	while not pending.is_empty() and pending[0].seq <= ack:
		pending.pop_front()
	_pull_est(s[0])
	var matched := predicted.has(ack) and Player.same_move_state(predicted[ack], server_state, RECONCILE_EPSILON)
	var err := (predicted[ack][0] as Vector2).distance_to(server_state[0]) if predicted.has(ack) else INF
	reconcile_log.append([s[0], ack, matched, err])
	if reconcile_log.size() > RECORD_TICKS:
		reconcile_log.pop_front()
	if matched:
		reconciled_tick = s[0]
		return
	# Mispredicted (or nothing predicted yet): restore the server's state, replay the unacked frames silently.
	var before := local.global_position
	local.set_move_state(server_state)
	for f in pending:
		local.replay_movement(f, _physics_delta())
		predicted[f.seq] = local.get_move_state()
	corrections += 1
	reconciled_tick = s[0]
	var correction := before - local.global_position
	if correction.length() > SNAP_PX:
		local.set_draw_offset(Vector2.ZERO, 0.0)
	elif correction.length() > VISIBLE_CORRECTION_PX:
		local.set_draw_offset(local.draw_offset + correction, CORRECTION_DECAY_SEC)


func _physics_delta() -> float:
	return 1.0 / Engine.physics_ticks_per_second


func _pull_est(t: int) -> void:
	if est_tick < 0.0 or t > est_tick or est_tick > t + EST_MAX_LEAD:
		est_tick = t


## Puppets: interpolate every remote avatar at est_tick - INTERP_DELAY_TICKS between the two snapshots around it,
## holding the last pose when starved.
func _update_puppets() -> void:
	if est_tick < 0.0 or _snaps.is_empty():
		return
	est_tick += 1.0
	var render := est_tick - INTERP_DELAY_TICKS
	var newest: Array = _snaps[_snaps.size() - 1]
	var ids := {}
	var drawn := {}
	for id: int in newest[1]:
		ids[id] = true
	for id: int in puppets:
		ids[id] = true
	for id: int in ids:
		# Missing from the newest snapshot: keep drawing it (held at its last pose) until the render time has passed the
		# last snapshot that listed it, i.e. it has been missing for the whole interpolation window.
		if not newest[1].has(id) and render > float(last_seen.get(id, -1)):
			if puppets.has(id):
				raid.remove_puppet(puppets[id])
				puppets.erase(id)
			last_seen.erase(id)
			continue
		var entry := _entry_at(id, render)
		if entry.is_empty():
			continue
		var p: Player = puppets.get(id)
		if p == null:
			p = _resume_fade(NetEvent.NS_AVATAR, id) as Player # re-sighted mid-fade: the same node, live again (#516)
			if p == null:
				p = raid.spawn_puppet(id)
			puppets[id] = p
		p.apply_puppet(entry)
		drawn[id] = p.global_position
	if render > float(newest[0]):
		starved_ticks += 1
	render_log.append([client_tick, render, drawn])
	if render_log.size() > RECORD_TICKS:
		render_log.pop_front()


## The entry for `id` at fractional server tick `t` in `snaps` ([server tick, {id: entry}] in tick order: the avatar
## puppets' _snaps by default, or the mobs' _mob_snaps): the field at `pos_i` (the position: 1 in a puppet entry, 2 in
## a mob entry) lerped between the bracketing snapshots, every other field from the earlier one. Before the oldest
## snapshot listing it, the oldest; past the newest, the newest; [] when none lists it.
func _entry_at(id: int, t: float, snaps: Array = _snaps, pos_i := 1) -> Array:
	var prev: Array = []
	var prev_t := 0.0
	for s: Array in snaps:
		if not s[1].has(id):
			continue
		var st := float(s[0])
		var e: Array = s[1][id]
		if st >= t:
			if prev.is_empty() or st == t:
				return e
			var out := prev.duplicate()
			out[pos_i] = (prev[pos_i] as Vector2).lerp(e[pos_i], (t - prev_t) / (st - prev_t))
			return out
		prev = e
		prev_t = st
	return prev


## D2: draw the mobs and bodies. A mob puppet is interpolated at est_tick - INTERP_DELAY_TICKS (N5) and removed once the
## render time has passed the last snapshot that listed it (its GONE started its fade already, #516); a body puppet
## stands where its entry is until the entry (or its GONE) goes. A mob or body re-sighted mid-fade takes back its fading
## node. est_tick advances in _update_puppets.
func _update_mob_puppets() -> void:
	if est_tick < 0.0 or raid == null:
		return
	var render := est_tick - INTERP_DELAY_TICKS
	var newest: Dictionary = _mob_snaps[_mob_snaps.size() - 1][1] if not _mob_snaps.is_empty() else {}
	var ids := {}
	for id: int in newest:
		ids[id] = true
	for id: int in mob_puppets:
		ids[id] = true
	for id: int in ids:
		if not newest.has(id) and render > float(_mob_last_seen.get(id, -1)):
			_free_puppet(mob_puppets, id)
			_mob_last_seen.erase(id)
			continue
		var e := _entry_at(id, render, _mob_snaps, 2)
		if e.is_empty():
			continue
		var f := NetMobs.unpack(int(e[1]))
		var p: MobPuppet = mob_puppets.get(id)
		if p == null:
			p = _resume_fade(NetEvent.NS_MOB, id) as MobPuppet
			if p == null:
				p = raid.spawn_mob_puppet(int(f.kind), false)
			mob_puppets[id] = p
		p.kind = int(f.kind)
		p.global_position = e[2]
		p.apply(f)
	for id: int in body_puppets.keys():
		if not bodies.has(id):
			_free_puppet(body_puppets, id)
	for id: int in bodies:
		var be: Array = bodies[id]
		var b: MobPuppet = body_puppets.get(id)
		if b == null:
			b = _resume_fade(NetEvent.NS_BODY, id) as MobPuppet
			if b == null:
				b = raid.spawn_mob_puppet(int(be[1]), true)
			body_puppets[id] = b
		b.global_position = be[2]
