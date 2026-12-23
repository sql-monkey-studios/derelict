class_name Sfx
extends Node
## Sound effects (#20). Presentation only: decides nothing, so a headless server
## can ignore it. Static API; the first call adds one Sfx node to the tree root
## (kept across scene reloads, and it processes while paused so end-of-raid
## stings play). Each sound has a small round-robin voice pool.
## World sounds: play_at() (AudioStreamPlayer2D). Out of the player's line of
## sight while an enabled fog is live they still play, quieter and low-passed
## (the muffled bus). Player, UI and raid sounds: play(). Boss fight sounds (#34) pass map_wide: still positional
## and fog-muffled, but never culled by the player's hearing range.
## Loud combat sounds play COMBAT_TRIM_DB quieter, and in sight on their own compressed bus (COMBAT_BUS, which feeds
## SFX), so players can talk over a fight (#776): voice chat runs outside the game, which therefore cannot duck it.
## Buses come from res://default_bus_layout.tres. The SFX volume (the - / = keys,
## 3 dB steps from 0 dB down to mute) persists in settings_path.

const BUS := &"SFX"
const MUFFLED_BUS := &"SFX Muffled"
## Where a combat sound's voice plays instead of BUS; callers and the sink still say BUS.
const COMBAT_BUS := &"Combat"
const MUFFLED_DB := -9.0
const VOLUME_STEP_DB := 3.0
const MIN_VOLUME_DB := -30.0 # one step below this is mute
const MUTE_DB := -80.0 # saved / returned for mute
const MAX_DISTANCE := 900.0
## Max distance of a map-wide (boss fight) sound: far past any map, so range never culls it.
const MAP_WIDE_DISTANCE := 100000.0
const DIR := "res://assets/sfx/"
## How much quieter the loud combat sounds play (#776). Added where the voice is played, so callers and the sink keep
## the volume they asked for.
const COMBAT_TRIM_DB := -8.0
## The trimmed sounds. crawler_skitter is left out on purpose: it is already quiet (peak -9 dBFS) and is the stealth cue.
const COMBAT_SOUNDS: Array[StringName] = [&"shot", &"explosion", &"impact_wall", &"hit_dummy", &"dummy_death",
		&"player_hurt", &"player_death", &"crawler_screech", &"boss_step", &"boss_growl", &"boss_roar", &"boss_swipe",
		&"boss_charge", &"boss_spit"]

## name -> [voices, pitch jitter (+/- fraction)]
const SOUNDS := {
	&"shot": [6, 0.07],
	&"empty_click": [2, 0.0],
	&"reload_start": [1, 0.0],
	&"reload_finish": [1, 0.0],
	&"med_start": [1, 0.0],
	&"med_done": [1, 0.0],
	&"med_cancel": [1, 0.0],
	&"explosion": [1, 0.0],
	&"impact_wall": [6, 0.08],
	&"hit_dummy": [4, 0.06],
	&"dummy_death": [2, 0.0],
	&"player_hurt": [2, 0.05],
	&"player_death": [1, 0.0],
	&"low_health": [1, 0.0], # repeated by LowHealth (#776)
	&"jump": [2, 0.05],
	&"land": [2, 0.05],
	&"step": [3, 0.08],
	&"ladder": [2, 0.08],
	&"inv_pickup": [2, 0.0],
	&"inv_place": [2, 0.0],
	&"timer_warning": [1, 0.0],
	&"timer_tick": [2, 0.0],
	&"extract_tick": [2, 0.0],
	&"extract_success": [1, 0.0],
	&"sting": [1, 0.0],
	&"power_switch": [1, 0.0],
	&"loot_open": [2, 0.0],
	&"crawler_skitter": [4, 0.1],
	&"crawler_screech": [2, 0.06],
	&"flashlight_click": [2, 0.0],
	&"melee_slash": [2, 0.06],
	&"ambient_drone": [1, 0.0], # looped by Ambience on its own player, not through the voice pool
	&"eerie_groan": [1, 0.04],
	&"eerie_creak": [1, 0.04],
	&"eerie_thud": [1, 0.04],
	&"eerie_hiss": [1, 0.04],
	&"eerie_clank": [1, 0.04],
	&"spark_crackle": [2, 0.06],
	&"door_open": [2, 0.0],
	&"door_close": [2, 0.0],
	&"boss_step": [3, 0.08],
	&"boss_growl": [2, 0.06],
	&"boss_roar": [1, 0.0],
	&"boss_swipe": [2, 0.05],
	&"boss_charge": [1, 0.0],
	&"boss_spit": [2, 0.06],
	&"stalker_breath": [1, 0.0], # looped by StalkerDread on its own player (#141)
	&"boss_theme": [1, 0.0], # looped by BossMusic through Sfx.loop_start (#331)
	&"space_pad": [1, 0.0], # looped by SpaceMap through Sfx.loop_start (#330)
	&"jet_thrust": [1, 0.0], # looped by SpaceMap on its own player (#201); written by tools/sfx/gen_jet.gd
}

## Test sink: when an Array, every call appends
## {name, positional, pos, muffled, bus, volume_db, pitch, map_wide, max_distance}. Playback still happens.
static var sink: Variant = null
## Headless runs (tests, a dedicated server) record but play nothing, so no
## playback is alive when they quit. test_sfx.gd turns this on to exercise the
## real playback path on the Dummy audio driver.
static var play_headless := false
## Where the SFX volume is saved (tests point this elsewhere).
static var settings_path := "user://settings.cfg"

static var _node: Sfx
static var _rng := RandomNumberGenerator.new()
## Positional range in px (#14: the ears perk raises it). Set per raid by Main.
static var audible_range := MAX_DISTANCE
static var _started := 0
## Looping sounds (#330): name -> the one player looping it. Headless runs keep a null placeholder so the state is testable.
static var _loops := {}

var _pools := {} # "name:2d" / "name" -> {players: Array, next: int}


## The imported stream for a sound, or null. Not cached here: a static cache would
## outlive the tree (ResourceCache already shares loaded streams).
static func stream(sound: StringName) -> AudioStream:
	var path := DIR + String(sound) + ".wav"
	return load(path) if SOUNDS.has(sound) and ResourceLoader.exists(path) else null


## The volume a voice plays `sound` at, when `volume_db` was asked for (#776).
static func voice_db(sound: StringName, volume_db: float) -> float:
	return volume_db + (COMBAT_TRIM_DB if sound in COMBAT_SOUNDS else 0.0)


## Non-positional sound (player, UI, raid).
## pitch multiplies the sound's own random jitter (1.0 = as authored).
static func play(sound: StringName, volume_db := 0.0, pitch := 1.0) -> void:
	_emit(sound, false, Vector2.ZERO, false, volume_db, pitch)


## Positional world sound at pos; muffled when out of the player's sight. map_wide (#34, boss fights) ignores the
## player's hearing range (audible_range), so it is heard across the whole map, still panned and fog-muffled.
## ambient (#100): the sound belongs on the Ambience bus (the eerie one-shots).
## where (#261): a node in the sound's world; only that world's fog muffles it (null: any world's fog).
static func play_at(sound: StringName, pos: Vector2, volume_db := 0.0, map_wide := false, ambient := false, where: Node = null) -> void:
	var muffled := not FogOfWar.point_in_sight(pos, where)
	var db := volume_db + (MUFFLED_DB if muffled else 0.0)
	if ambient and muffled: # the muffled bus has no Ambience parent, so apply the ambience level here
		var i := AudioServer.get_bus_index(Ambience.BUS)
		db += AudioServer.get_bus_volume_db(i) if i != -1 else 0.0
	_emit(sound, true, pos, muffled, db, 1.0, map_wide, ambient)


## SFX bus volume (the player-facing setting), clamped to MIN_VOLUME_DB..0; unmutes.
static func set_volume_db(db: float) -> void:
	var i := AudioServer.get_bus_index(BUS)
	if i == -1:
		return
	AudioServer.set_bus_mute(i, false)
	AudioServer.set_bus_volume_db(i, clampf(db, MIN_VOLUME_DB, 0.0))


## Current SFX volume in dB, or MUTE_DB when muted.
static func volume_db() -> float:
	var i := AudioServer.get_bus_index(BUS)
	if i == -1:
		return 0.0
	return MUTE_DB if AudioServer.is_bus_mute(i) else AudioServer.get_bus_volume_db(i)


static func is_muted() -> bool:
	var i := AudioServer.get_bus_index(BUS)
	return i != -1 and AudioServer.is_bus_mute(i)


## Moves the volume `steps` 3 dB steps (negative = quieter, past MIN_VOLUME_DB is
## mute), saves it and returns the new volume_db().
static func step_volume(steps: int) -> float:
	var levels := int(-MIN_VOLUME_DB / VOLUME_STEP_DB) # 10 audible steps below 0 dB
	var level := levels + 1 if is_muted() else int(round(-volume_db() / VOLUME_STEP_DB))
	level = clampi(level - steps, 0, levels + 1)
	if level > levels:
		set_volume_db(MIN_VOLUME_DB)
		AudioServer.set_bus_mute(AudioServer.get_bus_index(BUS), true)
	else:
		set_volume_db(-VOLUME_STEP_DB * level)
	save_settings()
	return volume_db()


## HUD text for the current volume, e.g. "SFX -6 dB" or "SFX MUTE".
static func volume_label() -> String:
	return "SFX MUTE" if is_muted() else "SFX %d dB" % int(round(volume_db()))


static func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(settings_path) # keep any other sections
	cfg.set_value("audio", "sfx_volume_db", volume_db())
	HitchLog.note("settings save")
	cfg.save(settings_path)


## A numeric settings value: `v` only when it is an int or float and finite, else `default`. Settings files are
## hand-editable, so a wrong type, NaN or inf must never reach a bus (#603). The one guard all four loaders share.
static func finite_or(v: Variant, default: float) -> float:
	if (v is int or v is float) and is_finite(float(v)):
		return float(v)
	return default


## A boolean settings value: `v` only when it is a bool, else `default` (#603).
static func bool_or(v: Variant, default: bool) -> bool:
	return v if v is bool else default


## Applies the saved SFX volume, if any (called at start by main.gd). A missing, wrong-typed or non-finite
## sfx_volume_db leaves the current volume and mute state unchanged, like Settings.load_file (#605).
static func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) != OK:
		return
	var db := finite_or(cfg.get_value("audio", "sfx_volume_db", NAN), NAN)
	if is_nan(db):
		return
	if db <= MUTE_DB:
		set_volume_db(MIN_VOLUME_DB)
		AudioServer.set_bus_mute(AudioServer.get_bus_index(BUS), true)
	else:
		set_volume_db(db)


## Starts a looping sound on `bus` (#330). One voice per sound: starting a sound that already loops does nothing, so
## re-entering a scene never stacks voices. Recorded in the sink as {name, action: "loop_start", bus, volume_db}; headless
## runs record and track it but play nothing.
static func loop_start(sound: StringName, volume_db := 0.0, bus: StringName = BUS) -> void:
	if sink is Array:
		(sink as Array).append({"name": sound, "action": "loop_start", "bus": bus, "volume_db": volume_db})
	if _loops.has(sound) or not SOUNDS.has(sound):
		return
	_loops[sound] = null
	if DisplayServer.get_name() == "headless" and not play_headless:
		return
	var s := stream(sound)
	if not (s is AudioStreamWAV):
		return
	var loop := (s as AudioStreamWAV).duplicate() as AudioStreamWAV
	loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
	loop.loop_begin = 0
	loop.loop_end = roundi(loop.get_length() * loop.mix_rate) # samples (the import may compress the data)
	var p := AudioStreamPlayer.new()
	p.stream = loop
	p.bus = bus
	p.volume_db = volume_db
	var n := _instance()
	if n == null:
		_loops.erase(sound)
		return
	p.autoplay = true # the Sfx node may not be in the tree yet; it starts on entering
	n.add_child(p)
	_loops[sound] = p


## Stops a looping sound (#330). Recorded in the sink as {name, action: "loop_stop", fade}; stopping one that is not
## looping plays nothing. `fade` (#331) fades the voice out over that many seconds instead of cutting it; the sound
## counts as stopped at once either way.
static func loop_stop(sound: StringName, fade := 0.0) -> void:
	if sink is Array:
		(sink as Array).append({"name": sound, "action": "loop_stop", "fade": fade})
	var p: Variant = _loops.get(sound)
	_loops.erase(sound)
	if not is_instance_valid(p):
		return
	var player := p as AudioStreamPlayer
	if fade > 0.0 and player.is_inside_tree():
		var tw := player.create_tween()
		tw.tween_property(player, "volume_db", MUTE_DB, fade)
		tw.tween_callback(player.queue_free)
	else:
		player.stop()
		player.queue_free()


## Whether a sound is looping (a probe for tests).
static func loop_active(sound: StringName) -> bool:
	return _loops.has(sound)


## Voices currently playing (a probe for tests).
static func voices_playing() -> int:
	var n := 0
	if is_instance_valid(_node):
		for p in _node.get_children():
			if p.get("playing"):
				n += 1
	return n


## Voices started since load (a playback-path probe for tests).
static func voices_started() -> int:
	return _started


## Stops every voice (e.g. before quitting, so no playback outlives the tree).
static func stop_all() -> void:
	for sound in _loops.keys():
		var p: Variant = _loops[sound]
		if is_instance_valid(p):
			(p as AudioStreamPlayer).queue_free()
	_loops.clear()
	if is_instance_valid(_node):
		for p in _node.get_children():
			p.call("stop")


## Pick-up / place sounds for an inventory's grid moves.
static func watch_inventory(inv: Inventory) -> void:
	if not inv.placed.is_connected(_on_placed):
		inv.placed.connect(_on_placed)
		inv.removed.connect(_on_removed)


static func _on_placed(_stack: ItemStack) -> void:
	play(&"inv_place")


static func _on_removed(_stack: ItemStack) -> void:
	play(&"inv_pickup")


static func _emit(sound: StringName, positional: bool, pos: Vector2, muffled: bool, volume_db: float, pitch := 1.0,
		map_wide := false, ambient := false) -> void:
	var bus := MUFFLED_BUS if muffled else (Ambience.BUS if ambient else BUS)
	var max_distance := MAP_WIDE_DISTANCE if map_wide else audible_range
	if sink is Array:
		(sink as Array).append({"name": sound, "positional": positional, "pos": pos, "muffled": muffled,
			"bus": bus, "volume_db": volume_db, "pitch": pitch, "map_wide": map_wide, "max_distance": max_distance})
	if not SOUNDS.has(sound):
		push_warning("Sfx: unknown sound %s" % sound)
		return
	if DisplayServer.get_name() == "headless" and not play_headless:
		return
	var n := _instance()
	if n == null:
		return
	if n.is_inside_tree():
		n._play(sound, positional, pos, bus, volume_db, pitch, max_distance)
	else:
		n._play.call_deferred(sound, positional, pos, bus, volume_db, pitch, max_distance)


static func _instance() -> Sfx:
	if is_instance_valid(_node):
		return _node
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null or tree.root == null:
		return null
	_node = Sfx.new()
	_node.name = "Sfx"
	_node.process_mode = Node.PROCESS_MODE_ALWAYS
	tree.root.add_child.call_deferred(_node) # the root may be busy building the main scene
	return _node


func _play(sound: StringName, positional: bool, pos: Vector2, bus: StringName, volume_db: float, pitch := 1.0,
		max_distance := MAX_DISTANCE) -> void:
	var s := stream(sound)
	if s == null:
		return
	var p: Node = _voice(sound, positional)
	var jitter: float = SOUNDS[sound][1]
	p.set("stream", s)
	p.set("bus", COMBAT_BUS if bus == BUS and sound in COMBAT_SOUNDS else bus)
	p.set("volume_db", voice_db(sound, volume_db))
	p.set("pitch_scale", pitch * (_rng.randf_range(1.0 - jitter, 1.0 + jitter) if jitter > 0.0 else 1.0))
	if positional:
		(p as AudioStreamPlayer2D).global_position = pos
		(p as AudioStreamPlayer2D).max_distance = max_distance
	p.call("play")
	_started += 1


func _voice(sound: StringName, positional: bool) -> Node:
	var key := String(sound) + (":2d" if positional else "")
	if not _pools.has(key):
		var players: Array[Node] = []
		for i in int(SOUNDS[sound][0]):
			var p: Node
			if positional:
				var p2 := AudioStreamPlayer2D.new()
				p2.max_distance = MAX_DISTANCE
				p = p2
			else:
				p = AudioStreamPlayer.new()
			add_child(p)
			players.append(p)
		_pools[key] = {"players": players, "next": 0}
	var pool: Dictionary = _pools[key]
	var player: Node = pool.players[pool.next]
	pool.next = (pool.next + 1) % pool.players.size()
	return player


## Sets how far away positional world sounds are heard (#14 ears perk).
static func set_audible_range(px: float) -> void:
	audible_range = px
