class_name Raid
extends Node
## The shared raid (#260): the countdown timer, extract zones, the power switch that opens the conditional extract,
## the raid event and the smuggler, plus one RaidRun per avatar (extract progress, outcome, kills, XP, body drop).
## `run` is this machine's own run (Main keeps exactly one); its end shows the result screen. All outcome decisions
## live here and in the runs, so this can move to the server later.
## The dedicated server (#268, #36 S6) runs one of these too (setup_server): no local run, no input, sound or result
## screen; one run per avatar (add_run), stepped by NetRaid after its server step; its power switch and smuggler are
## asked through raid intents that NetServer validates (PowerSwitch.flip, pay_smuggler).

## The local run ended (single player: the raid is over for this machine).
signal ended(outcome: Outcome)
## Any run ended, the local one included; read the result from its stats.
signal run_ended(run: RaidRun)

enum Outcome { NONE, EXTRACTED, MIA, KIA }

## Hard cap of a normal raid in seconds (20 min). Time out is MIA.
const NORMAL_DURATION := 1200.0
## Hard cap of a raid on a boss derelict (the captain's bridge fight) in seconds (30 min).
const BOSS_DURATION := 1800.0

## Raid length in seconds. Defaults to the normal cap; a level with the captain's lair raises it to BOSS_DURATION
## (see duration_for) when the map is built, before the events and HUD read it.
@export var raid_duration := NORMAL_DURATION
## Seconds standing in an open zone to extract, by default (a networked client shows it until the server says, #268).
const EXTRACT_TIME := 8.0
## Seconds standing in an open zone to extract.
@export var extract_time := EXTRACT_TIME
## Remaining time after pressing the debug short-timer key (T).
@export var debug_short_time := 30.0
## Damage dealt by the debug hurt key (K).
@export var debug_damage := 10.0
@export var level_path: NodePath
@export var player_path: NodePath

var time_left := 0.0
## A raid server under a director (#800, L12): the clock runs on with no live run, for late joiners; NetRaid ends it.
var keep_open := false
## The line-of-sight fog (#98): hidden extracts are revealed once it has seen their tiles. Null = no fog, all revealed.
var fog: FogOfWar
var zones: Array[ExtractZone] = []
var power_switch: PowerSwitch
## Seeded raid event (#107); built with the extracts.
var events: RaidEvents
## Boarding mode (#161): the shuttle interior, no switch or events, a 5:00 clock that ends as a win. Cached from
## Boarding.active() in _ready; never read Boarding.pending afterwards (Main finishes it when the raid ends).
var boarding := false
## Boarders still alive in a boarding; the cockpit opens at 0.
var boarders_left := 0
## What the clock running out means: MIA in a raid, EXTRACTED in a boarding (the boarders give up, Q39/D3).
var timeout_outcome := Outcome.MIA

## This machine's own avatar's run (the player at player_path). Main keeps exactly this one and reads its stats.
var run := RaidRun.new()
## Every avatar's run in this raid, the local run first.
var runs: Array[RaidRun] = []
## The local run's result screen, once it has ended.
var summary: RaidSummary

# The local run's state, read through here (the HUD, tests and older callers use the Raid's names).
var extract_progress: float:
	get:
		return run.extract_progress
	set(value):
		run.extract_progress = value
var current_zone: ExtractZone:
	get:
		return run.current_zone
	set(value):
		run.current_zone = value
var outcome: Outcome:
	get:
		return run.outcome
	set(value):
		run.outcome = value
var extracted_at: String:
	get:
		return run.extracted_at
	set(value):
		run.extracted_at = value
var extracted_kind: String:
	get:
		return run.extracted_kind
	set(value):
		run.extracted_kind = value
var kill_xp: int:
	get:
		return run.kill_xp
	set(value):
		run.kill_xp = value
var kills: int:
	get:
		return run.kills
var xp_earned: int:
	get:
		return run.xp_earned
	set(value):
		run.xp_earned = value
var levels_gained: int:
	get:
		return run.levels_gained
	set(value):
		run.levels_gained = value
var level_after: int:
	get:
		return run.level_after
	set(value):
		run.level_after = value
## What the local run was worth (#139): its RaidStats, shown by RaidSummary.
var stats: RaidStats:
	get:
		return run.stats
	set(value):
		run.stats = value

var _level: Level
var _player: Player
## True on the dedicated server (#268): set by setup_server before the raid enters the tree.
var server := false


func _ready() -> void:
	if server:
		_ready_server()
		return
	process_mode = Node.PROCESS_MODE_ALWAYS # keeps R-to-restart alive while paused
	add_to_group(&"raid") # mobs report their deaths here
	boarding = Boarding.active()
	if boarding:
		raid_duration = Boarding.TIME
		timeout_outcome = Outcome.EXTRACTED
	time_left = raid_duration
	_level = get_node(level_path) as Level
	_player = get_node(player_path) as Player
	run.local = true
	_track(run, _player)
	# Don't rely on sibling _ready order: build once the level says its map exists.
	if _level.is_built:
		_build_extracts()
	else:
		_level.map_built.connect(_build_extracts, CONNECT_ONE_SHOT)


## The hard cap for a raid on `level`: BOSS_DURATION when it has the captain's lair, else NORMAL_DURATION.
static func duration_for(level: Level) -> float:
	return BOSS_DURATION if level != null and level.has_lair() else NORMAL_DURATION


## Server (#268): make this the dedicated server's shared raid on `level`, before it enters the tree. `p_events` is the
## server's own RaidEvents (RaidEvents.setup_server, ticked by NetRaid); `duration` is the clock's
## length (Raid.duration_for, or the debug-only override).
func setup_server(level: Level, p_events: RaidEvents, duration: float) -> void:
	server = true
	_level = level
	events = p_events
	raid_duration = duration


## Server: no local run (every run is an avatar's, add_run), no input, not in the "raid" group (NetServer credits every
## kill itself: one path), not stepped by the tree (NetRaid calls step after its server step). The zones and the switch
## are built at once (the server builds its level before the raid) and are never drawn.
func _ready_server() -> void:
	set_physics_process(false)
	set_process_unhandled_input(false)
	time_left = raid_duration
	_build_zones()
	for z in zones:
		z.set_process(false)


## Adds another avatar's run to this raid (the server's other players); it shares the clock, zones and events.
func add_run(avatar: Player) -> RaidRun:
	var r := RaidRun.new()
	_track(r, avatar)
	r.joined_time_left = time_left # #802: a late joiner's result counts from its join
	return r


func _track(r: RaidRun, avatar: Player) -> void:
	r.setup(self, _level, avatar)
	r.ended.connect(_on_run_ended)
	runs.append(r)


func _build_extracts() -> void:
	if boarding:
		_build_boarding_extracts()
		return
	if raid_duration == NORMAL_DURATION: # not overridden by a caller: the level decides
		raid_duration = duration_for(_level)
		time_left = raid_duration
	_build_zones()
	events = RaidEvents.new()
	events.name = "RaidEvents"
	add_child(events)
	events.setup(self, _level, _player)


## A boarding (#161): the cockpit zone only. No power switch and no events (both stay null); the cockpit opens when
## the last boarder dies (register_kill).
func _build_boarding_extracts() -> void:
	_build_zones(false)
	boarders_left = _level.scav_spawns.size()
	for z in zones:
		z.closed_label = Boarding.COCKPIT_CLOSED_LABEL
		if boarders_left == 0:
			z.open()


## The level's extract zones and (when `with_switch`) its power switch.
func _build_zones(with_switch := true) -> void:
	for e in _level.extracts:
		var z := ExtractZone.new()
		z.setup(e.name, e.rect, e.conditional, e.get("kind", ""), e.get("hidden", false))
		_level.add_child(z)
		zones.append(z)
	if not with_switch:
		return
	power_switch = PowerSwitch.new()
	power_switch.position = _level.power_switch_pos
	_level.add_child(power_switch)
	power_switch.flipped.connect(_on_power_flipped)


## A mob died: tally its XP for the run of the avatar that killed it (called by Mob through the "raid" group).
## A kill naming no avatar is the only run's in a one-run raid, and nobody's when several runs share the raid.
func register_kill(xp: int, mob: Node = null, killer: Node = null) -> void:
	if boarding and mob is Scavenger and (mob as Scavenger).pirate:
		boarders_left = maxi(boarders_left - 1, 0)
		if boarders_left == 0:
			for z in zones:
				z.open() # the way to the cockpit is clear
	var r := _run_for(killer)
	if r != null:
		r.register_kill(xp, mob)


func _run_for(avatar: Node) -> RaidRun:
	if avatar == null:
		return runs[0] if runs.size() == 1 else null
	for r in runs:
		if r.player == avatar:
			return r
	return null


## The interact key: flips the power switch, else pays the smuggler when standing in its zone.
## Returns true if it did either. Decided here, in the simulation (#98).
func try_interact() -> bool:
	Profile.get_current() # loads the profile when the raid was started without one (the interact key is the only caller)
	_update_zones()
	if power_switch != null and power_switch.try_flip():
		return true
	for z in zones:
		if z.kind == "smuggler" and not z.is_open and not z.sealed and z.has_player(_player):
			return _pay_smuggler(z)
	return false


func _pay_smuggler(z: ExtractZone) -> bool:
	return pay_smuggler(z, Profile.get_current())


## Pays the smuggler at `z` from `profile` (offline the local one; on the server the payer's server profile, #268) and
## opens the zone. False when the credits do not cover the fee. The save writes the in-raid loadout too; both offline
## (Main) and on the server (NetRaid's join, #268 F2) the profile is marked raid_in_progress first, so a crash after it
## resolves as a death on the next open, never as a banked bag.
func pay_smuggler(z: ExtractZone, profile: Profile) -> bool:
	if profile.credits < ExtractZone.SMUGGLER_FEE:
		return false
	profile.credits -= ExtractZone.SMUGGLER_FEE
	profile.save() # saved at once: quitting or dying does not refund the fee
	z.credits_have = profile.credits
	z.open()
	if not server:
		Sfx.play(&"power_switch")
	return true


## Names of the extracts the player knows about: every one except hidden ones not yet seen.
func revealed_extracts() -> Array[String]:
	var out: Array[String] = []
	for z in zones:
		if z.revealed:
			out.append(z.zone_name)
	return out


func _update_zones() -> void:
	# Never loads the profile itself: Main decides whether a raid has one (RoomHistory keys off Profile.current).
	var credits := Profile.current.credits if Profile.current != null else 0
	var seen := fog.seen_memory() if fog != null and fog.enabled else PackedByteArray()
	for z in zones:
		z.credits_have = credits
		if z.revealed:
			continue
		if seen.is_empty() or _any_seen(seen, z):
			z.reveal()


func _any_seen(seen: PackedByteArray, z: ExtractZone) -> bool:
	var t := float(Level.TILE)
	var x0 := maxi(int(floorf(z.position.x / t)), 0)
	var y0 := maxi(int(floorf(z.position.y / t)), 0)
	var x1 := mini(int(ceilf((z.position.x + z.size.x) / t)), Level.W)
	var y1 := mini(int(ceilf((z.position.y + z.size.y) / t)), Level.H)
	for y in range(y0, y1):
		for x in range(x0, x1):
			if seen[y * Level.W + x]:
				return true
	return false


func extract_fraction() -> float:
	return run.extract_fraction()


## The local run has ended (the raid is over for this machine).
func is_over() -> bool:
	return run.is_over()


## Every run has ended: the clock stops. Never while `keep_open` (#800).
func is_finished() -> bool:
	return not keep_open and not runs.is_empty() and runs.all(func(r: RaidRun) -> bool: return r.is_over())


func _unhandled_input(event: InputEvent) -> void:
	if is_over():
		# Plain R (and Enter, Space, Esc) continue from the summary; only the debug Shift+R is handled here.
		if event.is_action_pressed("restart") and DebugGate.on() and not boarding and event is InputEventKey and event.shift_pressed: # a boarding is not replayable
			get_viewport().set_input_as_handled()
			restart() # debug: straight back into a raid
		return
	if event.is_action_pressed("interact"):
		try_interact()
	elif not DebugGate.on():
		return
	elif event.is_action_pressed("debug_event"):
		if events != null:
			events.force((events.kind % 4 + 1) as RaidEvents.Kind) # cycles blackout, surge, breach, supply
	elif event.is_action_pressed("debug_damage"):
		_player.take_damage(debug_damage)
	elif event.is_action_pressed("debug_short_timer"):
		time_left = minf(time_left, debug_short_time)


func _physics_process(delta: float) -> void:
	step(delta)


## One raid tick: offline this node's own physics tick; on the server NetRaid's, after its server step (#268), where
## the zones are never revealed or labelled, the clock makes no sound and the events tick with NetRaid.
func step(delta: float) -> void:
	if is_finished():
		return
	if time_left <= 0.0:
		# Timed out last tick: every run still in the raid is MIA. Resolving one tick late lets a lethal hit
		# in the expiry frame (processed after us) win as KIA.
		for r in runs:
			r.end(timeout_outcome) # a run that already ended keeps its outcome
		return
	if not server:
		_update_zones()
	var before := time_left
	time_left = maxf(time_left - delta, 0.0)
	if not server:
		_timer_sounds(before, time_left)
		if events != null:
			events.tick(delta)
	if time_left <= 0.0:
		return
	for r in runs:
		r.tick(delta)


## Warning on entering the last minute, then one tick per second for the last 10 s.
func _timer_sounds(before: float, after: float) -> void:
	if before > 60.0 and after <= 60.0:
		Sfx.play(&"timer_warning")
	for k in range(10, 0, -1):
		if before > k and after <= k:
			Sfx.play(&"timer_tick")
			return


func restart() -> void:
	HitchLog.note("scene change: restart")
	Sfx.stop_all() # the sting must not carry into the new raid
	get_tree().paused = false
	get_tree().reload_current_scene()


## Where the result screen's continue goes (a pure route, #161): a won boarding returns to space, a lost one to the
## stash (the ship is docked at the hub); a raid started from a derelict dock returns to space beside it (#157), any
## other to the between-raid stash screen.
func next_scene() -> String:
	if boarding:
		return SpaceMap.SPACE_SCENE if run.outcome == Outcome.EXTRACTED else SpaceMap.STASH_SCENE
	return SpaceMap.SPACE_SCENE if ShipState.raid_from_space else SpaceMap.STASH_SCENE


## Set by tests: receives the scene path to_stash goes to, instead of changing scene.
var scene_changer := Callable()


## Result screen continue: go on to the next scene (next_scene).
func to_stash() -> void:
	HitchLog.note("scene change: stash")
	Sfx.stop_all()
	get_tree().paused = false
	var path := next_scene()
	ShipState.end_dock_visit() # #458: the dock id lives until here so a debug restart still counts
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file(path)


func _on_power_flipped() -> void:
	HitchLog.note("power flipped")
	for z in zones:
		if z.conditional:
			z.open()
	if events != null: # null only offline before setup; a server always has them
		events.restore_power()


## Ends the local run with `o` (resolved once).
func _end(o: Outcome) -> void:
	run.end(o)


## A run ended. The local run's end is the raid's end on this machine: sting, pause and the result screen.
func _on_run_ended(r: RaidRun) -> void:
	if r.local:
		Sfx.play(&"extract_success" if r.outcome == Outcome.EXTRACTED else &"sting")
		get_tree().paused = true
		MouseCapture.end_raid() # result screen is not gameplay: show the OS cursor (#55)
		_show_result()
		ended.emit(r.outcome)
		if summary != null:
			summary.reconcile_local(Profile.get_current()) # the owner has banked the extract: overflow opens the reconcile step (#689)
	run_ended.emit(r)


func _show_result() -> void:
	summary = RaidSummary.new()
	add_child(summary)
	summary.setup(run.stats)
	summary.continued.connect(to_stash)
