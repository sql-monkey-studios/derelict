class_name RaidEvents
extends Node
## Raid events (#107, slice of #78). About 40% of raids roll one event from a seeded table: blackout, infestation
## surge, hull breach or supply drop. Everything is decided here, in the simulation, from the level's layout_seed;
## lights, sounds and the HUD line only present it. The Raid owns this node and ticks it; on the dedicated server NetRaid
## does (setup_server, #266).

signal announced(text: String)
## #493: the same line as a fixed id (Line), what the dedicated server sends a client instead of text.
signal announced_line(id: int)
signal blackout_changed(active: bool)
## Surge: the positions the extra crawlers spawn at (Main, or the server's NetRaid, instantiates them).
signal surge_spawned(positions: Array)
## #494: the surge has triggered (its screech; the crawlers follow SURGE_WARNING later).
signal screeched
## #494: the supply crate was placed at `at` (a server sends the beacon).
signal supply_dropped(at: Vector2)

enum Kind { NONE, BLACKOUT, SURGE, BREACH, SUPPLY }
## #493: every announcement line the wire can name (NetEvent.ANNOUNCE). One table: line_text is the only place the
## strings live, for the offline HUD and a networked client alike. BLACKOUT is the blackout trigger line and
## POWER_RESTORED the power switch's (#457). Ids are wire values and append-only: never renumber or insert, only append.
enum Line { ROLL_BLACKOUT = 1, ROLL_SURGE, ROLL_BREACH, ROLL_SUPPLY, SURGE, BREACH, SUPPLY, BLACKOUT, POWER_RESTORED }

const EVENT_CHANCE := 0.4
const BLACKOUT_MIN := 180.0 # 3-8 min in
const BLACKOUT_MAX := 480.0
const BLACKOUT_TIME := 60.0
const SURGE_MIN := 180.0
const SURGE_MAX := 720.0
const SURGE_COUNT := 3
const SURGE_WARNING := 3.0 # the screech comes this long before the crawlers
const SURGE_MIN_DIST := 128.0
const SURGE_MAX_DIST := 640.0
const SUPPLY_MIN_DIST := 320.0
const ANNOUNCE_TIME := 6.0
const BEACON_COLOR := Color(0.4, 0.9, 1.0)
## The beacon light's offset above the crate (#494: offline and the networked client share it).
const BEACON_OFFSET := Vector2(0, -8)

var kind := Kind.NONE
var triggered := false
var elapsed := 0.0
var trigger_at := 0.0
var announcement := ""
var announcement_left := 0.0
## Blackout state: seconds of dark left (0 when the lights are on).
var blackout_left := 0.0
var breached_zone: ExtractZone
var supply_crate: LootContainer
var beacon: PointLight2D
## Emergency lights (Darkness' PointLight2Ds); Main hands them over. Blackout hides them.
var lights: Array = []

var _raid: Raid
var _zones: Array[ExtractZone] = [] # the server's zones (begin_server); it has no _raid
var _level: Level
var _player: Player
var _seed := 0
var _surge_left := -1.0
## The dedicated server's events (setup_server, #266 D3): no Raid and no local player.
var _server := false
var _origin := Callable()


# --- pure functions of the seed ------------------------------------------------------

static func _rng(seed: int, tag: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = hash([seed, 107, tag])
	return r


## The raid's event for this seed: NONE about 60% of the time, otherwise one of the four, evenly.
static func roll(seed: int) -> Kind:
	var r := _rng(seed, 0)
	if r.randf() >= EVENT_CHANCE:
		return Kind.NONE
	return (1 + r.randi() % 4) as Kind


## Seconds into the raid the event triggers (breach is in effect from the start; supply drops halfway).
static func trigger_time(seed: int, k: Kind, raid_duration: float) -> float:
	var r := _rng(seed, 1)
	match k:
		Kind.BLACKOUT:
			return r.randf_range(BLACKOUT_MIN, BLACKOUT_MAX)
		Kind.SURGE:
			return r.randf_range(SURGE_MIN, SURGE_MAX)
		Kind.SUPPLY:
			return raid_duration * 0.5
	return 0.0


## Which extract (index into `conditional`, one flag per extract) a hull breach closes, or -1 for none. At least one
## non-conditional extract always stays open: a conditional one may always go, a plain one only if another remains.
static func breach_index(seed: int, conditional: Array) -> int:
	var plain := conditional.count(false)
	var ok: Array[int] = []
	for i in conditional.size():
		if conditional[i] or plain >= 2:
			ok.append(i)
	if ok.is_empty():
		return -1
	return ok[_rng(seed, 2).randi() % ok.size()]


## The per-extract flags breach_index reads: only a visible, ordinary open exit counts as the raid's guaranteed way out
## (#98, #327); every other kind may go.
static func zone_flags(zones: Array[ExtractZone]) -> Array:
	var flags: Array = []
	for z: ExtractZone in zones:
		flags.append(z.conditional or z.concealed or not (z.kind in ["open", ""]))
	return flags


## The index into `zones` this seed's hull breach closes, or -1 when the seed rolls no breach. A pure function of the
## seed and the level's zones, so a client that builds the same level derives the server's choice (#327).
static func breach_zone_index(seed: int, zones: Array[ExtractZone]) -> int:
	if roll(seed) != Kind.BREACH:
		return -1
	return breach_index(seed, zone_flags(zones))


## Where a supply drop's crate lands: a crate spawn at least SUPPLY_MIN_DIST from `from` (any crate spawn when none is
## that far), chosen by the seed; Vector2.INF when the level has none (#107, #327). Shared by single player and the
## server.
static func supply_spot(level: Level, seed: int, from: Vector2) -> Vector2:
	var far: Array[Vector2] = []
	for c in level.crate_spawns:
		if c.distance_to(from) >= SUPPLY_MIN_DIST:
			far.append(c)
	if far.is_empty():
		far.append_array(level.crate_spawns)
	if far.is_empty():
		return Vector2.INF
	return far[_rng(seed, 4).randi() % far.size()]


## True when `id` names a Line.
static func is_line(id: int) -> bool:
	return id in Line.values()


## The roll line's id for an event kind, or 0 for none.
static func roll_line(k: Kind) -> int:
	match k:
		Kind.BLACKOUT:
			return Line.ROLL_BLACKOUT
		Kind.SURGE:
			return Line.ROLL_SURGE
		Kind.BREACH:
			return Line.ROLL_BREACH
		Kind.SUPPLY:
			return Line.ROLL_SUPPLY
	return 0


## The text of line `id` ("" for an unknown id). `zone_name` fills the breach line; empty it reads "An exit".
static func line_text(id: int, zone_name := "") -> String:
	match id:
		Line.ROLL_BLACKOUT:
			return "EVENT: " + kind_name(Kind.BLACKOUT)
		Line.ROLL_SURGE:
			return "EVENT: " + kind_name(Kind.SURGE)
		Line.ROLL_BREACH:
			return "EVENT: " + kind_name(Kind.BREACH)
		Line.ROLL_SUPPLY:
			return "EVENT: " + kind_name(Kind.SUPPLY)
		Line.SURGE:
			return "INFESTATION SURGE: something is coming."
		Line.BREACH:
			return "HULL BREACH: %s is sealed. Find another way out." % (zone_name if zone_name != "" else "An exit")
		Line.SUPPLY:
			return "SUPPLY DROP: a beacon marks a crate somewhere far away."
		Line.BLACKOUT:
			return "BLACKOUT: the emergency lights are down. Find the power switch."
		Line.POWER_RESTORED:
			return "POWER RESTORED"
	return ""


static func kind_name(k: Kind) -> String:
	match k:
		Kind.BLACKOUT:
			return "Blackout"
		Kind.SURGE:
			return "Infestation surge"
		Kind.BREACH:
			return "Hull breach"
		Kind.SUPPLY:
			return "Supply drop"
	return "None"


## True when a solid tile lies on the straight line a to b (tile-stepped; cheap and deterministic).
static func sight_blocked(level: Level, a: Vector2, b: Vector2) -> bool:
	var steps := int(a.distance_to(b) / (Level.TILE * 0.5)) + 1
	for i in range(1, steps):
		var p := a.lerp(b, float(i) / steps)
		if level.get_cell_source_id(level.local_to_map(level.to_local(p))) != -1:
			return true
	return false


# --- simulation ----------------------------------------------------------------------

func setup(raid: Raid, level: Level, player: Player) -> void:
	_raid = raid
	_level = level
	_player = player
	_seed = level.layout_seed
	kind = roll(_seed)
	trigger_at = trigger_time(_seed, kind, raid.raid_duration)
	if kind != Kind.NONE:
		_say(roll_line(kind))


## The dedicated server's events (#266, #36 S4 D3): the same seeded roll and trigger time as setup, with no Raid and no
## local player; NetRaid owns this node and ticks it. The infestation surge acts, its spots chosen around the point
## `origin` returns (Callable() -> Vector2) as single player chooses them around its player; the supply drop spawns its
## crate (an ordinary server container) at the spot chosen the same way; the hull breach acts from begin_server. A
## blackout runs its timer and emits `blackout_changed` (the server has no lights of its own: #457, NetRaid sends each
## edge). The server builds no light and plays no sound: it emits `screeched` and `supply_dropped` and NetRaid sends
## the screech and the beacon (#494); the event lines go out through `announced_line` (#493).
func setup_server(level: Level, raid_duration: float, origin: Callable) -> void:
	_server = true
	_level = level
	_origin = origin
	_seed = level.layout_seed
	kind = roll(_seed)
	trigger_at = trigger_time(_seed, kind, raid_duration)


## Server (#327): once the raid's zones exist, a hull breach closes its zone from tick 0, as single player's does on its
## first tick, before any avatar can extract.
func begin_server(zones: Array[ExtractZone]) -> void:
	_zones = zones
	if kind == Kind.BREACH and not triggered:
		triggered = true
		_breach(zones)


## Debug: makes `k` the raid's event and triggers it on the next tick.
func force(k: Kind) -> void:
	kind = k
	triggered = false
	trigger_at = elapsed
	if k != Kind.NONE:
		_say(roll_line(k))


## #493: the raid's standing line as a Line id, or 0 for none: the breach line once its zone is sealed, the blackout
## trigger line while a blackout is running (#457), the supply line while its crate is in the raid (#507), else the
## roll line of an event that has not fired yet. Once an event is over (blackout ended, surge fired, crate gone) it
## is nothing: one rule for every event (#507). What a peer entering the raid for the first time is told.
## The crate counts while the node is valid, emptied or not: it is still in the raid and the beacon still marks it.
func standing_line() -> int:
	if kind == Kind.BREACH and breached_zone != null:
		return Line.BREACH
	if kind == Kind.BLACKOUT and blackout_left > 0.0:
		return Line.BLACKOUT
	if kind == Kind.SUPPLY and triggered:
		return Line.SUPPLY if is_instance_valid(supply_crate) else 0
	if kind in [Kind.BLACKOUT, Kind.SURGE] and triggered:
		return 0
	return roll_line(kind)


## "Event: Hull breach" for the result screen; empty on an eventless raid.
func result_text() -> String:
	return "" if kind == Kind.NONE else "Event: " + kind_name(kind)


func tick(delta: float) -> void:
	elapsed += delta
	if announcement_left > 0.0:
		announcement_left = maxf(announcement_left - delta, 0.0)
	if kind != Kind.NONE and not triggered and elapsed >= trigger_at:
		triggered = true
		_trigger()
	if blackout_left > 0.0:
		blackout_left = maxf(blackout_left - delta, 0.0)
		if blackout_left <= 0.0:
			_set_lights(true)
	if _surge_left >= 0.0:
		_surge_left -= delta
		if _surge_left < 0.0:
			_surge_left = -1.0
			surge_spawned.emit(_surge_positions())


## The power switch brings the emergency lights back early.
func restore_power() -> void:
	if blackout_left > 0.0:
		blackout_left = 0.0
		_set_lights(true)
		_say(Line.POWER_RESTORED)


func _trigger() -> void:
	match kind:
		Kind.BLACKOUT:
			blackout_left = BLACKOUT_TIME
			_set_lights(false)
			_say(Line.BLACKOUT)
		Kind.SURGE:
			_surge_left = SURGE_WARNING
			if not _server:
				Sfx.play_at(&"crawler_screech", _player.global_position, 0.0, true)
			screeched.emit()
			_say(Line.SURGE)
		Kind.BREACH:
			_breach(_raid.zones if _raid != null else _zones) # a server has no _raid: its zones come from begin_server
		Kind.SUPPLY:
			_drop_supply()


func _set_lights(on: bool) -> void:
	show_lights(lights, on)
	blackout_changed.emit(not on)


## Show or hide `p_lights` (the level's emergency lights): offline's `_set_lights`, and a networked client's blackout
## (#457).
static func show_lights(p_lights: Array, on: bool) -> void:
	for l in p_lights:
		if is_instance_valid(l):
			(l as Node2D).visible = on


func _breach(zones: Array[ExtractZone]) -> void:
	if breached_zone != null:
		return
	var i := breach_index(_seed, zone_flags(zones))
	if i < 0:
		return
	breached_zone = zones[i]
	breached_zone.breach()
	_say(Line.BREACH, breached_zone.zone_name)


## Out-of-sight spots 128-640 px from the player among the level's room spawn points, in a seeded order.
func _surge_positions() -> Array:
	var cands: Array[Vector2] = []
	for src in [_level.crawler_spawns, _level.mob_spawns, _level.door_spawns, _level.crate_spawns]:
		cands.append_array(src)
	var r := _rng(_seed, 3)
	var from: Vector2 = _origin.call() if _server else _player.global_position
	var out: Array = []
	var pool := cands.filter(func(c: Vector2) -> bool:
		var d := c.distance_to(from)
		return d >= SURGE_MIN_DIST and d <= SURGE_MAX_DIST and sight_blocked(_level, from, c))
	while out.size() < SURGE_COUNT and not pool.is_empty():
		out.append(pool.pop_at(r.randi() % pool.size()))
	if out.size() < SURGE_COUNT: # a sparse map: fall back to the farthest spots even if in sight
		cands.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.distance_to(from) > b.distance_to(from))
		for c in cands:
			if out.size() >= SURGE_COUNT:
				break
			if not out.has(c):
				out.append(c)
	return out


## The supply drop's cyan beacon light over a crate at `at`, added to `parent`;
## offline and a networked client both build it here so the look cannot drift (#494).
static func make_beacon(parent: Node2D, at: Vector2) -> PointLight2D:
	var light := PointLight2D.new()
	light.texture = Darkness.radial_texture(Darkness.EMERGENCY_RADIUS * 3)
	light.color = BEACON_COLOR
	light.energy = 1.0
	parent.add_child(light)
	light.global_position = at + BEACON_OFFSET
	return light


## A vault-tier crate in a far room, with a cyan beacon light and a map-wide beacon sound.
func _drop_supply() -> void:
	var from: Vector2 = _origin.call() if _server else _player.global_position
	var at := supply_spot(_level, _seed, from)
	if at == Vector2.INF:
		return
	supply_crate = LootContainer.vault_crate(LootTable.seed_for(_level.loot_seed, 400), false) # not the locked room: no blueprint (#397)
	_level.add_child(supply_crate)
	supply_crate.global_position = at
	supply_dropped.emit(at)
	if _server:
		_say(Line.SUPPLY)
		# an ordinary server container: NetRaid sends the beacon (#494); the line goes out (#493)
		return
	beacon = make_beacon(_level, at)
	Sfx.play_at(&"timer_warning", at, 0.0, true)
	_say(Line.SUPPLY)


## Announce line `id` (zone_name fills the breach line): the offline text, and the id for a server to send.
func _say(id: int, zone_name := "") -> void:
	_announce(line_text(id, zone_name))
	announced_line.emit(id)


func _announce(text: String) -> void:
	announcement = text
	announcement_left = ANNOUNCE_TIME
	announced.emit(text)
