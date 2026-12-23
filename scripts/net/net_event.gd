class_name NetEvent
extends RefCounted
## One-shot server-to-client messages (#36 S2, design.md "Networking" N11). Every event goes out through the one
## `authority` reliable RPC `NetRaid._net_event` and is an Array: [kind, server tick, ...fields]. The client checks the
## type and shape of every field (valid) and disconnects on a malformed one, like a malformed snapshot.
##   BULLET_SPAWN   [kind, tick, bullet id, shooter peer id, shooter's input seq, origin: Vector2, velocity: Vector2]
##   BULLET_HIT     [kind, tick, bullet id]
##   BULLET_DESPAWN [kind, tick, bullet id]
##   DAMAGE         [kind, tick, amount, direction: Vector2]  (to the victim only; no attacker or source: N7a)
##   DEATH          [kind, tick]                               (to the victim)
##   GONE           [kind, tick, entity id]  (#265 S3: the entity left this peer's sight; the client ends its puppet at once
##                  (the node fades out, #516) and ignores it in any snapshot at or below its tick: the N11 ordering rule)
##   BULLET_ENTER   [kind, tick, bullet id, position: Vector2, velocity: Vector2]  (#265 N6: a bullet whose shooter this
##                  peer cannot see, from where it enters its sight; no shooter id and no seq)
##   SOUND          [kind, tick, cue, position: Vector2]  (#265 N7: a positional cue, e.g. an unseen gunshot; no entity id)
##   SOUND          [kind, tick, cue]  (#266 D3: a map-wide cue, heard everywhere: no position and no entity id)
## Protocol 7 (#266, #36 S4) adds mobs and mob bodies, whose small per-raid ids live in their own namespaces (NS_MOB,
## NS_BODY), never confused with an avatar's ENet peer id (NS_AVATAR). The avatar shapes above are unchanged; a mob's
## add trailing fields:
##   BULLET_SPAWN   [kind, tick, bullet id, shooter mob id, 0, origin, velocity, NS_MOB, PROJ_BULLET]  (a mob's bullet)
##   BULLET_SPAWN   [kind, tick, bullet id, shooter mob id, 0, origin, velocity, NS_MOB, PROJ_ACID, gravity: float]
##                  (a mob's acid glob, with the shooter's spit gravity so the client's arc follows the server's)
##   GONE           [kind, tick, entity id, namespace]  (NS_MOB or NS_BODY; an avatar's GONE keeps the 3-field form)
##   BULLET_ENTER   [kind, tick, bullet id, position, velocity, PROJ_ACID, gravity: float]  (acid; a plain bullet keeps
##                  the 5-field form whoever fired it, so an entry never tells a mob's shot from a player's)
## Protocol 8 (#267, #36 S5) adds the container namespace (NS_CONTAINER: every crate, body and pile, named by its
## LootContainer uid) and two loot payloads, shaped and checked by NetLoot:
##   GONE           [kind, tick, container uid, NS_CONTAINER]
##   CONTENTS       [kind, tick, container uid, true, grid] / [kind, tick, container uid, false]  (only to the peer that
##                  opened it, N7a; the server's _send kind is &"contents")
##   OWN            [kind, tick, bag open, open container uid, bag grid, pouch grid, worn armor, hand, worn perks,
##                  busy bits]  (only to its own peer; the _send kind is &"own"; the last two since #267 R1, still
##                  protocol 10: NetLoot)
## Protocol 9 (#267 D2) adds the door namespace (NS_DOOR: every door and the vault door, named by its Door.uid; the entry
## is NetDoors'):
##   GONE           [kind, tick, door uid, NS_DOOR]
## Protocol 10 (#267 D3) adds grenades (PROJ_GRENADE: a server projectile through N6), their blasts and an actor-only
## refusal:
##   BULLET_SPAWN   [kind, tick, grenade id, thrower peer id, 0, origin, velocity, NS_AVATAR, PROJ_GRENADE, gravity]
##   BULLET_ENTER   [kind, tick, grenade id, position, velocity, PROJ_GRENADE, gravity]  (no thrower id, as any entry)
##   EXPLOSION      [kind, tick, grenade id, position]  (to the peers in sight of the blast; the rest within
##                  Sfx.MAX_DISTANCE get a positional BLAST cue)
##   REFUSED        [kind, tick, reason, door uid]  (to the actor only: the locked vault door refused its DOOR intent)
## Protocol 11 (#268, #36 S6) adds the raid result, to its own peer only (N7a; the _send kind is &"result"):
##   RESULT         [kind, tick, outcome (Raid.Outcome: EXTRACTED, MIA or KIA), exit name, exit kind, exit time left,
##                  item value, item lines ([line, value] pairs), XP, levels gained, level after, kills ([label, count]
##                  pairs, by label), elapsed, killer (a mob kind, NetServer.PVP_KILLER, RaidStats.DISCONNECTED or ""), event
##                  line]: its own RaidStats summary (result / result_stats). Never a peer id, name or player id.
## Protocol 12 (#268 D2) adds the raid's clock and the peer's own extract progress, to its own peer only (the _send kind
## is &"raid_state"; a display figure: the clock never ends a raid on a client):
##   RAID_STATE     [kind, tick, time left (s), extract progress (s), extract time (s), zone name, zone kind]  (the zone
##                  fields are "" while the avatar stands in no open zone)
## Protocol 17 (#493) adds the raid event announcement, to every remote peer in the raid (the _send kind is &"event"):
##   ANNOUNCE       [kind, tick, line id (a RaidEvents.Line, a fixed message; never text)]  (the client formats it from
##                  RaidEvents.line_text, the breach line with its own breached zone's name)
## Protocol 18 (#457) adds the blackout, to every live peer in the raid (the _send kind is &"event"):
##   BLACKOUT       [kind, tick, on: bool]  (the lights go out (true) or come back (false): one event per edge; a peer
##                  that joins or reattaches mid-blackout is sent one true)
## Protocol 19 (#494) adds the supply-drop beacon (to every live peer, the _send kind is &"event") and the surge's
## screech (a map-wide SOUND cue, SCREECH, sent at the surge trigger like the captain's roar):
##   BEACON         [kind, tick, at: Vector2, sound: bool]  (the crate's position: the client builds offline's light
##                  there; `sound` is true for the live drop and false for the state a peer that joins or reattaches
##                  after the drop is sent)

const BULLET_SPAWN := 1
const BULLET_HIT := 2
const BULLET_DESPAWN := 3
const DAMAGE := 4
const DEATH := 5
const GONE := 6
const BULLET_ENTER := 7
const SOUND := 8
const CONTENTS := 9
const OWN := 10
const EXPLOSION := 11
const REFUSED := 12
const RESULT := 13
const RAID_STATE := 14
const ANNOUNCE := 15
const BLACKOUT := 16
const BEACON := 17

## SOUND cues: a small int naming what was heard, never who made it. ACID (#266): a spitter's lob. BOSS_ROAR (#266 D3):
## the captain's roar at a phase change and at its death, heard map-wide offline; on the wire a map-wide cue, so it never
## says where an unseen captain is.
const GUNSHOT := 1
const ACID := 2
const BOSS_ROAR := 3
## BLAST (#267 D3): a grenade's explosion out of the hearer's sight.
const BLAST := 4
## SCREECH (#494): the infestation surge's screech at its trigger, heard map-wide offline; a map-wide cue on the wire.
const SCREECH := 5
const CUES := [GUNSHOT, ACID, BOSS_ROAR, BLAST, SCREECH]
## Cues sent positionally (the 4-field SOUND) and map-wide (the 3-field SOUND, no position); no cue has both forms.
const POSITIONAL_CUES := [GUNSHOT, ACID, BLAST]
const MAP_WIDE_CUES := [BOSS_ROAR, SCREECH]

## Entity namespaces (#266): an avatar is named by its ENet peer id, a mob and a mob body each by a small per-raid id.
const NS_AVATAR := 0
const NS_MOB := 1
const NS_BODY := 2
## Containers (#267): crates, vault crates, mob and player bodies and piles, by LootContainer uid.
const NS_CONTAINER := 3
## Doors (#267 D2): every door and the vault door, by Door.uid.
const NS_DOOR := 4
## Projectile kinds (#266): what the client draws (acid arcs under gravity).
const PROJ_BULLET := 0
const PROJ_ACID := 1
## #267 D3: a thrown grenade (bounces, explodes on its fuse; the explosion is its own event).
const PROJ_GRENADE := 2
const PROJ_KINDS := [PROJ_BULLET, PROJ_ACID, PROJ_GRENADE]
## REFUSED reasons (#267 D3): the locked vault door (no captain's ID).
const REFUSED_LOCKED := 1
const REFUSALS := [REFUSED_LOCKED]
## The largest spit gravity (px/s^2) an acid event may carry; a larger one, a negative or a non-finite one is malformed.
const MAX_GRAVITY := 10000.0
## A RESULT's bounds: text fields (a name, a line) of at most RESULT_TEXT characters, at most RESULT_LINES item lines and
## RESULT_KILLS kill labels.
const RESULT_TEXT := 128
const RESULT_LINES := 256
const RESULT_KILLS := 64
const RESULT_OUTCOMES := [Raid.Outcome.EXTRACTED, Raid.Outcome.MIA, Raid.Outcome.KIA]


## A bullet left a gun: where it starts, its velocity, and the shooter's input seq (the shooter's client matches its
## predicted bullet by it).
static func bullet_spawn(tick: int, bullet_id: int, shooter: int, seq: int, origin: Vector2, velocity: Vector2) -> Array:
	return [BULLET_SPAWN, tick, bullet_id, shooter, seq, origin, velocity]


## A mob's shot (#266): the shooter is a mob id (NS_MOB), the seq is 0 (a mob has no input), and the projectile kind
## says what to draw; acid also carries its spit `gravity` (AcidSpit.gravity).
static func mob_shot(tick: int, bullet_id: int, mob_id: int, origin: Vector2, velocity: Vector2, kind: int,
		gravity := 0.0) -> Array:
	var ev := [BULLET_SPAWN, tick, bullet_id, mob_id, 0, origin, velocity, NS_MOB, kind]
	if kind == PROJ_ACID:
		ev.append(float(gravity))
	return ev


## A thrown grenade (#267 D3): the thrower is an avatar (NS_AVATAR), the seq 0 (a throw is an intent, not a frame), and
## the grenade's `gravity` so the client's arc follows the server's.
static func grenade_spawn(tick: int, grenade_id: int, thrower: int, origin: Vector2, velocity: Vector2,
		gravity: float) -> Array:
	return [BULLET_SPAWN, tick, grenade_id, thrower, 0, origin, velocity, NS_AVATAR, PROJ_GRENADE, float(gravity)]


## A grenade's blast (#267 D3) where it went off, to a peer in sight of it; the id ends that peer's cosmetic grenade.
static func explosion(tick: int, grenade_id: int, at: Vector2) -> Array:
	return [EXPLOSION, tick, grenade_id, at]


## The server refused the actor's own intent for `reason` (#267 D3: REFUSED_LOCKED, the vault door `door`). Actor only.
static func refused(tick: int, reason: int, door: int) -> Array:
	return [REFUSED, tick, reason, door]


## A raid result (#268): `st`, the peer's own run's RaidStats, as its summary (item lines with their values, kills by
## label in label order). Only to that peer.
static func result(tick: int, st: RaidStats) -> Array:
	var items := []
	var values := st.item_values()
	for i in st.item_lines.size():
		items.append([st.item_lines[i], values[i] if i < values.size() else 0])
	var kills := []
	var labels := st.kills_by_type.keys()
	labels.sort()
	for k: Variant in labels:
		kills.append([str(k), int(st.kills_by_type[k])])
	return [RESULT, tick, int(st.outcome), st.exit_name, st.exit_kind, float(st.exit_time_left), int(st.item_value), items,
		int(st.xp_gained), int(st.levels_gained), int(st.level_after), kills, float(st.elapsed), st.killer, st.event_line]


## A raid event line (#493): `line` is a RaidEvents.Line id, never text; the client formats it (RaidEvents.line_text).
static func announce(tick: int, line: int) -> Array:
	return [ANNOUNCE, tick, line]


## The blackout starting (`on`) or ending (#457).
static func blackout(tick: int, on: bool) -> Array:
	return [BLACKOUT, tick, on]


## The supply drop's beacon at `at`, with its sound when `sound` (#494).
static func beacon(tick: int, at: Vector2, sound: bool) -> Array:
	return [BEACON, tick, at, sound]


## The server's raid clock and this peer's own extract progress (#268 D2): `time_left` seconds on the raid clock,
## `progress` of `extract_time` seconds stood in the open zone `zone` of kind `zone_kind` (both "" when in none).
static func raid_state(tick: int, time_left: float, progress: float, extract_time: float, zone: String, zone_kind: String) -> Array:
	return [RAID_STATE, tick, time_left, progress, extract_time, zone, zone_kind]


## The RaidStats a valid RESULT event carries (a client rebuilding its result screen from the server's).
static func result_stats(ev: Array) -> RaidStats:
	var st := RaidStats.new()
	st.outcome = int(ev[2]) as Raid.Outcome
	st.exit_name = ev[3]
	st.exit_kind = ev[4]
	st.exit_time_left = float(ev[5])
	var lines: Array[String] = []
	var values: Array[int] = []
	for e: Array in ev[7]:
		lines.append(str(e[0]))
		values.append(int(e[1]))
	st.set_item_lines(lines, values)
	st.item_value = int(ev[6])
	st.xp_gained = int(ev[8])
	st.levels_gained = int(ev[9])
	st.level_after = int(ev[10])
	for e: Array in ev[11]:
		st.kills_by_type[str(e[0])] = int(e[1])
	st.elapsed = float(ev[12])
	st.killer = ev[13]
	st.event_line = ev[14]
	return st


## The namespace of a BULLET_SPAWN's shooter: NS_MOB for a mob's shot, else NS_AVATAR.
static func shooter_ns(ev: Array) -> int:
	return int(ev[7]) if ev.size() >= 9 else NS_AVATAR


## The SOUND cue a projectile kind makes when it is fired unseen.
static func cue_for(kind: int) -> int:
	return ACID if kind == PROJ_ACID else GUNSHOT


## A bullet's end: BULLET_HIT when it struck something, BULLET_DESPAWN when its life ran out.
static func bullet_end(tick: int, bullet_id: int, hit: bool) -> Array:
	return [BULLET_HIT if hit else BULLET_DESPAWN, tick, bullet_id]


## Damage the victim took: the amount and the direction it came from (no source: N7a).
static func damage(tick: int, amount: float, direction: Vector2) -> Array:
	return [DAMAGE, tick, float(amount), direction]


## The victim died (KIA).
static func death(tick: int) -> Array:
	return [DEATH, tick]


## An entity left the viewer's sight. An avatar (a peer id, the 3-field form): sight lost, KIA or disconnect. A mob or a
## mob body (#266: a small id in NS_MOB / NS_BODY, the namespaced form): sight lost, or the mob died (its body begins). A
## container (#267, NS_CONTAINER): sight lost, or it left the world. A door (#267 D2, NS_DOOR): sight lost (a door never
## leaves the world).
static func gone(tick: int, entity: int, ns := NS_AVATAR) -> Array:
	return [GONE, tick, entity] if ns == NS_AVATAR else [GONE, tick, entity, ns]


## The namespace of a GONE's entity.
static func gone_ns(ev: Array) -> int:
	return int(ev[3]) if ev.size() == 4 else NS_AVATAR


## A projectile entering the sight of a viewer that cannot see its shooter: where it is now and its velocity, nothing
## else. A plain bullet keeps the 5-field form whoever fired it; acid adds its kind and its spit `gravity` (#266).
static func bullet_enter(tick: int, bullet_id: int, position: Vector2, velocity: Vector2, kind := PROJ_BULLET,
		gravity := 0.0) -> Array:
	if kind == PROJ_BULLET:
		return [BULLET_ENTER, tick, bullet_id, position, velocity]
	return [BULLET_ENTER, tick, bullet_id, position, velocity, kind, float(gravity)]


## The projectile kind of a BULLET_SPAWN or BULLET_ENTER (PROJ_BULLET for the plain forms).
static func projectile_kind(ev: Array) -> int:
	match int(ev[0]):
		BULLET_SPAWN:
			return int(ev[8]) if ev.size() >= 9 else PROJ_BULLET
		BULLET_ENTER:
			return int(ev[5]) if ev.size() >= 6 else PROJ_BULLET
	return PROJ_BULLET


## The gravity (px/s^2) a BULLET_SPAWN or BULLET_ENTER says its projectile falls under: an acid event's spit gravity, 0
## for a bullet.
static func gravity_of(ev: Array) -> float:
	match int(ev[0]):
		BULLET_SPAWN:
			return float(ev[9]) if ev.size() == 10 else 0.0
		BULLET_ENTER:
			return float(ev[6]) if ev.size() == 7 else 0.0
	return 0.0


## A positional sound cue: what was heard (a CUES constant) and where, never who.
static func sound(tick: int, cue: int, position: Vector2) -> Array:
	return [SOUND, tick, cue, position]


## A map-wide cue (#266 D3): what was heard and nothing else, no position and no entity id.
static func map_wide_sound(tick: int, cue: int) -> Array:
	return [SOUND, tick, cue]


## True when `ev` is a well-formed event of a known kind: every field type-checked, every number finite.
static func valid(ev: Variant) -> bool:
	if typeof(ev) != TYPE_ARRAY:
		return false
	var a: Array = ev
	if a.size() < 2 or typeof(a[0]) != TYPE_INT or typeof(a[1]) != TYPE_INT:
		return false
	match int(a[0]):
		BULLET_SPAWN:
			if a.size() != 7 and a.size() != 9 and a.size() != 10:
				return false
			if not (typeof(a[2]) == TYPE_INT and typeof(a[3]) == TYPE_INT and typeof(a[4]) == TYPE_INT and _is_vec(a[5])
					and _is_vec(a[6])):
				return false
			if a.size() == 7:
				return true
			if typeof(a[7]) != TYPE_INT or int(a[3]) < 1 or typeof(a[8]) != TYPE_INT:
				return false
			if int(a[7]) == NS_AVATAR: # #267 D3: an avatar's grenade, 10 fields, the last its gravity
				return a.size() == 10 and int(a[8]) == PROJ_GRENADE and _is_gravity(a[9])
			if int(a[7]) != NS_MOB:
				return false
			# A mob's bullet is 9 fields; its acid 10, the last the spit gravity.
			return (a.size() == 9 and int(a[8]) == PROJ_BULLET) or (a.size() == 10 and int(a[8]) == PROJ_ACID
				and _is_gravity(a[9]))
		BULLET_HIT, BULLET_DESPAWN:
			return a.size() == 3 and typeof(a[2]) == TYPE_INT
		DAMAGE:
			return a.size() == 4 and typeof(a[2]) == TYPE_FLOAT and is_finite(float(a[2])) and float(a[2]) >= 0.0 \
				and _is_vec(a[3])
		DEATH:
			return a.size() == 2
		GONE:
			if a.size() == 3:
				return typeof(a[2]) == TYPE_INT
			return a.size() == 4 and typeof(a[2]) == TYPE_INT and typeof(a[3]) == TYPE_INT \
				and (int(a[3]) == NS_MOB or int(a[3]) == NS_BODY or int(a[3]) == NS_CONTAINER or int(a[3]) == NS_DOOR)
		BULLET_ENTER:
			if a.size() != 5 and a.size() != 7:
				return false
			return typeof(a[2]) == TYPE_INT and _is_vec(a[3]) and _is_vec(a[4]) \
				and (a.size() == 5 or (typeof(a[5]) == TYPE_INT and (int(a[5]) == PROJ_ACID or int(a[5]) == PROJ_GRENADE)
					and _is_gravity(a[6])))
		SOUND:
			if a.size() == 3:
				return typeof(a[2]) == TYPE_INT and MAP_WIDE_CUES.has(int(a[2]))
			return a.size() == 4 and typeof(a[2]) == TYPE_INT and POSITIONAL_CUES.has(int(a[2])) and _is_vec(a[3])
		CONTENTS:
			return NetLoot.valid_contents(a)
		OWN:
			return NetLoot.valid_own(a)
		EXPLOSION:
			return a.size() == 4 and typeof(a[2]) == TYPE_INT and _is_vec(a[3])
		REFUSED:
			return a.size() == 4 and typeof(a[2]) == TYPE_INT and REFUSALS.has(int(a[2])) and typeof(a[3]) == TYPE_INT \
				and int(a[3]) >= 1
		RESULT:
			return _valid_result(a)
		RAID_STATE:
			return _valid_raid_state(a)
		ANNOUNCE:
			return a.size() == 3 and typeof(a[2]) == TYPE_INT and RaidEvents.is_line(int(a[2]))
		BLACKOUT:
			return a.size() == 3 and typeof(a[2]) == TYPE_BOOL
		BEACON:
			return a.size() == 4 and _is_vec(a[2]) and typeof(a[3]) == TYPE_BOOL
	return false


## A RAID_STATE (#268 D2): three finite non-negative floats and two bounded texts.
static func _valid_raid_state(a: Array) -> bool:
	if a.size() != 7:
		return false
	for i in [2, 3, 4]:
		if typeof(a[i]) != TYPE_FLOAT or not is_finite(float(a[i])) or float(a[i]) < 0.0:
			return false
	return _is_text(a[5]) and _is_text(a[6])


## A RESULT (#268): 15 fields, each of its type; text bounded, numbers finite and not negative.
static func _valid_result(a: Array) -> bool:
	if a.size() != 15 or typeof(a[2]) != TYPE_INT or not RESULT_OUTCOMES.has(int(a[2])):
		return false
	for i: int in [3, 4, 13, 14]:
		if not _is_text(a[i]):
			return false
	for i: int in [5, 12]:
		if typeof(a[i]) != TYPE_FLOAT or not is_finite(float(a[i])) or float(a[i]) < 0.0:
			return false
	for i: int in [6, 8, 9, 10]:
		if typeof(a[i]) != TYPE_INT or int(a[i]) < 0:
			return false
	for li: int in [7, 11]:
		if typeof(a[li]) != TYPE_ARRAY or (a[li] as Array).size() > (RESULT_LINES if li == 7 else RESULT_KILLS):
			return false
		for e: Variant in a[li]:
			if typeof(e) != TYPE_ARRAY or (e as Array).size() != 2 or not _is_text(e[0]) or typeof(e[1]) != TYPE_INT \
					or int(e[1]) < 0:
				return false
	return true


static func _is_text(x: Variant) -> bool:
	return typeof(x) == TYPE_STRING and (x as String).length() <= RESULT_TEXT


## A spit gravity on the wire: a float, finite, 0..MAX_GRAVITY.
static func _is_gravity(x: Variant) -> bool:
	return typeof(x) == TYPE_FLOAT and is_finite(float(x)) and float(x) >= 0.0 and float(x) <= MAX_GRAVITY


static func _is_vec(x: Variant) -> bool:
	return typeof(x) == TYPE_VECTOR2 and is_finite((x as Vector2).x) and is_finite((x as Vector2).y)
