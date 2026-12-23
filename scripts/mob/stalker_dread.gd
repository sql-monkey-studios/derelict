class_name StalkerDread
extends Node
## The stalker's dread cues (#141). Presentation only: it reads the stalker's position, decides nothing.
## A looping low drone and breathing (stalker_breath) that rises as the stalker gets near, heard through walls (a
## non-positional player, never muffled by the fog), and emergency lights near it flicker, more often the closer it is.
## Lights are dimmed through their colour, like LairLights, so Ambience's energy flicker still works on top; lights in
## the boss lair are left to LairLights. Silent and still while it is in the vents. Timing is a pure function of
## (seed, light, step), so it is testable.

const SOUND := &"stalker_breath"
## Beyond this distance (px) the cue is silent.
const RANGE := 560.0
const FAR_DB := -30.0
const NEAR_DB := -10.0 # trimmed with the combat sounds, so voice chat carries over it (#776)
const SILENT_DB := -80.0
## Lights within this distance of the stalker flicker.
const FLICKER_RADIUS := 192.0
const FLICKER_RATE := 14.0 # steps per second

var stalker: Stalker
var listener: Node2D
## Current cue volume in dB (computed headless too, for tests).
var current_db := SILENT_DB
var seed_value := 0

var _lights: Array[PointLight2D] = []
var _base: Array[Color] = []
var _skip := Rect2()
var _t := 0.0
var _step := -1
var _player: AudioStreamPlayer


## `lights` are Darkness' emergency lights (may be empty in a lit raid); lights inside `skip` (the lair) are left alone.
func setup(s: Stalker, who: Node2D, lights: Array, skip := Rect2()) -> void:
	stalker = s
	listener = who
	seed_value = s.seed_value
	_skip = skip
	for l in lights:
		var pl := l as PointLight2D
		if pl != null and not skip.has_point(pl.global_position):
			_lights.append(pl)
			_base.append(pl.color)


## Cue volume for a stalker `dist` px away: silent past RANGE, then rising steadily to NEAR_DB at contact.
static func dread_db(dist: float) -> float:
	if dist >= RANGE:
		return SILENT_DB
	var k := 1.0 - dist / RANGE
	return lerpf(FAR_DB, NEAR_DB, k)


## Brightness multiplier for light `i` at flicker step `step`, `dist` px from the stalker: 1.0 out of range; inside,
## dips to 0.05-0.4 on a share of the steps that grows from 15% at the edge to 75% beside it.
static func flicker_mult(seed: int, i: int, step: int, dist: float) -> float:
	if dist >= FLICKER_RADIUS:
		return 1.0
	var r := RandomNumberGenerator.new()
	r.seed = hash([seed, i, step, &"stalker_flicker"])
	var chance := lerpf(0.15, 0.75, 1.0 - dist / FLICKER_RADIUS)
	return r.randf_range(0.05, 0.4) if r.randf() < chance else 1.0


func _ready() -> void:
	if DisplayServer.get_name() == "headless" and not Sfx.play_headless:
		return
	var s := Sfx.stream(SOUND)
	if s is AudioStreamWAV:
		var loop := (s as AudioStreamWAV).duplicate() as AudioStreamWAV
		loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
		loop.loop_begin = 0
		loop.loop_end = loop.data.size() / 2 # 16-bit mono
		_player = AudioStreamPlayer.new()
		_player.stream = loop
		_player.bus = Sfx.BUS
		_player.volume_db = SILENT_DB
		add_child(_player)


func _process(delta: float) -> void:
	tick(delta)


## Advances the cue by `delta`: volume from the stalker's distance, then the light flicker.
func tick(delta: float) -> void:
	_t += delta
	var live := is_instance_valid(stalker) and is_instance_valid(listener) and not stalker.is_venting()
	current_db = dread_db(stalker.centre_global().distance_to(listener.global_position)) if live else SILENT_DB
	if _player != null:
		_player.volume_db = current_db
		if current_db > SILENT_DB and not _player.playing:
			_player.play()
		elif current_db <= SILENT_DB and _player.playing:
			_player.stop()
	var step := int(_t * FLICKER_RATE)
	if step == _step:
		return
	_step = step
	var at := stalker.centre_global() if live else Vector2.INF
	for i in _lights.size():
		var l := _lights[i]
		if not is_instance_valid(l):
			continue
		var d := l.global_position.distance_to(at) if live else INF
		var k := flicker_mult(seed_value, i, step, d)
		var b := _base[i]
		l.color = Color(b.r * k, b.g * k, b.b * k, b.a)
