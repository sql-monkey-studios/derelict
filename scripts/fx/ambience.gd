class_name Ambience
extends Node
## Raid atmosphere (#54): no music, just dread. A looping drone that ducks under gunfire, cave-style eerie one-shots
## from a random direction 200-400 px away every 30-90 s, a deterministic flicker on about half of the emergency
## lights (#61) and the odd spark plus crackle on two of them. Presentation only. Timing and selection are pure
## static functions of (seed, index) so they are testable; the node only applies them. F9 toggles the drone and the
## eerie sounds (a player setting, saved in settings.cfg).

const EERIE: Array[StringName] = [&"eerie_groan", &"eerie_creak", &"eerie_thud", &"eerie_hiss", &"eerie_clank"]
const DRONE := &"ambient_drone"
const CRACKLE := &"spark_crackle"
const DRONE_DB := -14.0
## The Ambience bus (#100): the drone and the eerie one-shots, 6 dB under the level they used to have. It feeds the
## SFX bus, so the SFX volume still applies. `ambience_volume` (0..1) scales it further.
const BUS := &"Ambience"
const BUS_DB := -6.0
const DUCK_DB := -8.0
const BLACKOUT_DB := -12.0
## The boss theme (#331) ducks the drone by this while it plays.
const MUSIC_DUCK_DB := -10.0
const DUCK_HOLD := 0.4
const DUCK_RECOVER := 0.5
const EERIE_MIN_DELAY := 30.0
const EERIE_MAX_DELAY := 90.0
const EERIE_MIN_DIST := 200.0
const EERIE_MAX_DIST := 400.0
const EERIE_DB := -4.0
const FLICKER_RATE := 12.0 # flicker steps per second
const FLICKER_CHANCE := 0.25 # share of steps a flickering light is dipped
const SPARK_CHANCE := 1.0 / 90.0 # per flicker step, per spark light (about one every 7 s)
const SPARK_LIGHTS := 2

## Where the setting is saved (tests point this elsewhere).
static var settings_path := "user://settings.cfg"
static var enabled := true
## The ambience_volume setting: 0..1 linear, 1 = the bus at BUS_DB.
static var volume := 1.0

var seed_value := 0
## Blackout (#107): the drone drops while the emergency lights are out.
var blackout := false
## Boss music (#331): the drone is ducked while the captain's theme plays.
var music_playing := false
## Where eerie sounds are placed around (the player). Tests set this.
var listener: Callable = Callable()

var _t := 0.0
var _since_shot := INF
var _eerie_n := 0
var _eerie_left := -1.0
var _step := -1
var _lights: Array[PointLight2D] = []
var _spark_idx: Array[int] = []
var _drone: AudioStreamPlayer


## Wires the ambience to a raid: `lights` are Darkness' emergency lights, `player` fires the ducking shots.
func setup(level: Level, player: Player, lights: Array) -> void:
	seed_value = level.loot_seed
	for l in lights:
		_lights.append(l)
	_spark_idx = spark_lights(seed_value, _lights.size())
	listener = func() -> Vector2: return player.global_position
	player.shot_fired.connect(func(_dir: Vector2) -> void: on_shot())


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	if DisplayServer.get_name() == "headless" and not Sfx.play_headless:
		return
	var s := Sfx.stream(DRONE)
	if s is AudioStreamWAV:
		var loop := (s as AudioStreamWAV).duplicate() as AudioStreamWAV
		loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
		loop.loop_begin = 0
		loop.loop_end = loop.data.size() / 2 # 16-bit mono
		_drone = AudioStreamPlayer.new()
		_drone.stream = loop
		ensure_bus()
		_drone.bus = BUS
		_drone.volume_db = drone_db()
		add_child(_drone)
		if enabled:
			_drone.play()


func _process(delta: float) -> void:
	tick(delta)


func on_shot() -> void:
	_since_shot = 0.0


## The drone's current volume: its base level plus the gunfire duck (-8 dB for 0.4 s, then a 0.5 s recovery).
func drone_db() -> float:
	var duck := 0.0
	if _since_shot < DUCK_HOLD:
		duck = DUCK_DB
	elif _since_shot < DUCK_HOLD + DUCK_RECOVER:
		duck = DUCK_DB * (1.0 - (_since_shot - DUCK_HOLD) / DUCK_RECOVER)
	return DRONE_DB + duck + (BLACKOUT_DB if blackout else 0.0) + (MUSIC_DUCK_DB if music_playing else 0.0)


## Advances time by `delta`: duck recovery, eerie schedule, light flicker and sparks.
func tick(delta: float) -> void:
	_t += delta
	_since_shot += delta
	if _eerie_left < 0.0:
		_eerie_left = eerie_delay(seed_value, 0)
	_eerie_left -= delta
	while _eerie_left <= 0.0:
		if enabled and listener.is_valid():
			Sfx.play_at(eerie_pick(seed_value, _eerie_n), (listener.call() as Vector2) + eerie_offset(seed_value, _eerie_n), EERIE_DB, false, true)
		_eerie_n += 1
		_eerie_left += eerie_delay(seed_value, _eerie_n)
	var step := int(_t * FLICKER_RATE)
	if step != _step:
		_step = step
		_flicker(step)
	if _drone != null:
		_drone.volume_db = drone_db()
		if enabled and not _drone.playing:
			_drone.play()
		elif not enabled and _drone.playing:
			_drone.stop()


func _flicker(step: int) -> void:
	for i in _lights.size():
		var l := _lights[i]
		if not is_instance_valid(l):
			continue
		if flickers(seed_value, i) or _spark_idx.has(i):
			l.energy = Darkness.EMERGENCY_ENERGY * flicker_mult(seed_value, i, step)
		if _spark_idx.has(i) and spark_due(seed_value, i, step) and l.get_parent() != null:
			Fx.spark(l.get_parent(), l.global_position, Vector2.UP)
			Sfx.play_at(CRACKLE, l.global_position)


# --- pure functions of (seed, index) -------------------------------------------------

static func _rng(seed: int, a: int, b: int, tag: int) -> RandomNumberGenerator:
	var r := RandomNumberGenerator.new()
	r.seed = hash([seed, a, b, tag])
	return r


## Whether light `i` is one of the flickering half.
static func flickers(seed: int, i: int) -> bool:
	return _rng(seed, i, 0, 1).randf() < 0.5


## Brightness multiplier for light `i` at flicker step `step`: 1.0 most of the time, a dip to 0.1-0.5 otherwise.
static func flicker_mult(seed: int, i: int, step: int) -> float:
	var r := _rng(seed, i, step, 2)
	return r.randf_range(0.1, 0.5) if r.randf() < FLICKER_CHANCE else 1.0


## The (up to two) lights that also spark: the first flickering ones from a seeded start, topped up if fewer flicker.
static func spark_lights(seed: int, count: int) -> Array[int]:
	var out: Array[int] = []
	if count <= 0:
		return out
	var start := _rng(seed, 0, 0, 3).randi() % count
	for pass_flicker in [true, false]:
		for k in count:
			var i := (start + k) % count
			if out.size() < SPARK_LIGHTS and not out.has(i) and (not pass_flicker or flickers(seed, i)):
				out.append(i)
	return out


static func spark_due(seed: int, i: int, step: int) -> bool:
	return _rng(seed, i, step, 4).randf() < SPARK_CHANCE


## Seconds from the previous eerie sound (or the raid start for n = 0) to sound n: 30-90 s.
static func eerie_delay(seed: int, n: int) -> float:
	return _rng(seed, n, 0, 5).randf_range(EERIE_MIN_DELAY, EERIE_MAX_DELAY)


static func eerie_pick(seed: int, n: int) -> StringName:
	return EERIE[_rng(seed, n, 0, 6).randi() % EERIE.size()]


## Offset from the listener for sound n: a random direction, 200-400 px away.
static func eerie_offset(seed: int, n: int) -> Vector2:
	var r := _rng(seed, n, 0, 7)
	return Vector2.from_angle(r.randf() * TAU) * r.randf_range(EERIE_MIN_DIST, EERIE_MAX_DIST)


# --- F9 setting ----------------------------------------------------------------------

static func toggle() -> bool:
	enabled = not enabled
	save_settings()
	return enabled


static func label() -> String:
	return "AMBIENCE " + ("ON" if enabled else "OFF")


static func save_settings() -> void:
	var cfg := ConfigFile.new()
	cfg.load(settings_path) # keep any other sections
	cfg.set_value("audio", "ambience", enabled)
	cfg.set_value("audio", "ambience_volume", volume)
	HitchLog.note("settings save")
	cfg.save(settings_path)


## Loads the saved settings and makes sure the bus exists at the saved level (called at start by main.gd).
static func load_settings() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(settings_path) == OK:
		# A malformed or missing key keeps the current value (#605).
		enabled = Sfx.bool_or(cfg.get_value("audio", "ambience", enabled), enabled)
		volume = clampf(Sfx.finite_or(cfg.get_value("audio", "ambience_volume", volume), volume), 0.0, 1.0)
	apply_volume()


# --- Ambience bus (#100) ---------------------------------------------------------------

## Creates the Ambience bus in code if the bus layout did not (feeds SFX, at BUS_DB).
static func ensure_bus() -> void:
	if AudioServer.get_bus_index(BUS) != -1:
		return
	AudioServer.add_bus()
	var i := AudioServer.bus_count - 1
	AudioServer.set_bus_name(i, BUS)
	AudioServer.set_bus_send(i, Sfx.BUS)
	AudioServer.set_bus_volume_db(i, BUS_DB)


## Puts the bus at BUS_DB plus the ambience_volume setting; zero mutes it.
static func apply_volume() -> void:
	ensure_bus()
	var i := AudioServer.get_bus_index(BUS)
	AudioServer.set_bus_mute(i, volume <= 0.0)
	AudioServer.set_bus_volume_db(i, BUS_DB + (linear_to_db(volume) if volume > 0.0 else 0.0))


## Sets the ambience_volume setting (clamped 0..1), applies and saves it.
static func set_volume(v: float) -> void:
	volume = clampf(v, 0.0, 1.0)
	apply_volume()
	save_settings()
