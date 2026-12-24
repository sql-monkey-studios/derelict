class_name Captain
extends Mob
## The infested captain (#34), the first boss. It lives in the bridge lair (Level.lair_rect) and never leaves it. It
## shares the gunner's notice and death from Mob and overrides the fight with three one-way phases by HP:
## 1 (stalk, over 66%): creeps the dark bridge, swipes when close. 2 (charge and spit, 66% to 33%): attacks by range,
## a swipe close, an arcing acid spit at mid range, a telegraphed charge (a 0.6 s wind-up, then a dash) when far, and
## the lair's vents put out crawlers, 2 per wave and at most 4 alive. 3 (enrage, under 33%): faster, shorter
## cooldowns, and the lair's lights die (LairLights follows phase_changed).
## Simulation only (server-authoritative). Every sound it makes is heard map-wide: positional, fog-muffled, never
## culled by the player's hearing range (Sfx.play_at map_wide).

signal phase_changed(phase: int)

enum Attack { NONE, SWIPE, SPIT, CHARGE }
enum Action { IDLE, SWIPE, WINDUP, DASH }

const CAPTAIN_SIZE := Vector2(20, 38)
const CAPTAIN_EYE := Vector2(0, -32)
## Phase thresholds as fractions of max HP: phase 2 at or below PHASE_2_AT, phase 3 below PHASE_3_AT.
const PHASE_2_AT := 0.66
const PHASE_3_AT := 0.33
## Attack ranges (px from the captain to the player): swipe within SWIPE_RANGE, spit within SPIT_RANGE, else charge.
const SWIPE_RANGE := 30.0
const SPIT_RANGE := 120.0
const VENT_WAVE := 2
const VENT_MAX_ALIVE := 4
const CRAWLER_SCENE := preload("res://scenes/crawler.tscn")
const COLOR := Color(0.3, 0.32, 0.42) # a captain's navy coat
const GROWTH := Color(0.55, 0.74, 0.2) # the infestation, the crawlers' green

@export_group("Stalk")
@export var stalk_speed := 28.0
@export var chase_speed := 50.0
@export var step_interval := 0.55
@export var growl_min := 4.0
@export var growl_max := 8.0

@export_group("Swipe")
@export var swipe_windup := 0.3
@export var swipe_damage := 22.0
@export var swipe_cooldown := 1.0

@export_group("Charge")
## The telegraph: it stops, flashes and snarls this long before the dash.
@export var charge_windup := 0.6
@export var dash_speed := 380.0
@export var dash_time := 0.6
@export var dash_damage := 40.0
@export var charge_cooldown := 2.5

@export_group("Spit")
## Horizontal speed of the lob.
@export var spit_speed := 150.0
@export var spit_gravity := 400.0
@export var spit_damage := 18.0
@export var spit_cooldown := 1.8

@export_group("Enrage")
@export var enrage_speed_mult := 1.35
@export var enrage_cooldown_mult := 0.6

@export_group("Vents")
## Seconds between vent waves in phase 2 (scaled by enrage_cooldown_mult in phase 3).
@export var vent_interval := 9.0

var phase := 1
var action := Action.IDLE
## Its lair in pixels; it never steps out of it. Empty = unbounded (tests on the fixed layout).
var home_rect := Rect2()
## Feet positions of the lair's crawler vents.
var vents: Array[Vector2] = []

var _action_left := 0.0
var _attack_cd := 0.0
var _dash_hit := false
var _vent_left := 0.0
var _vent_spawned := 0
var _vent_crawlers: Array[Crawler] = []
var _step := 0.0
var _growl := 1.0


func _init() -> void:
	body_size = CAPTAIN_SIZE
	eye_offset = CAPTAIN_EYE
	max_hp = 600.0 # 10x a gunner
	patrol_speed = stalk_speed
	reaction_time = 0.5
	fight_range = 320.0
	lose_sight_time = 6.0
	retreat_hp_fraction = 0.0 # fights to the death
	can_open_doors = false # it keeps to its lair


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Captain (boss)"


func xp_reward() -> int:
	return 250


func damage_center() -> Vector2:
	return global_position + Vector2(0, -19)


## The captain's fog sample points were it standing at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -19), p + Vector2(0, -37),
		p + Vector2(-9, -19), p + Vector2(9, -19)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


## Phase for an HP fraction: 1 over 66%, 2 from 66% to 33%, 3 under 33%.
static func phase_for(fraction: float) -> int:
	if fraction < PHASE_3_AT:
		return 3
	if fraction <= PHASE_2_AT:
		return 2
	return 1


## The attack for a phase and a distance to the target: phase 1 only swipes (NONE = keep stalking closer); phases 2
## and 3 swipe close, spit at mid range and charge when far.
static func choose_attack(p: int, distance: float) -> Attack:
	if distance <= SWIPE_RANGE:
		return Attack.SWIPE
	if p < 2:
		return Attack.NONE
	return Attack.SPIT if distance <= SPIT_RANGE else Attack.CHARGE


## Walking speed for the current phase.
func move_speed() -> float:
	if phase >= 3:
		return chase_speed * enrage_speed_mult
	return chase_speed if phase == 2 else stalk_speed


## A cooldown of `seconds`, shortened in phase 3.
func cooldown(seconds: float) -> float:
	return seconds * (enrage_cooldown_mult if phase >= 3 else 1.0)


## True during the charge's wind-up (the visual flash and the snarl).
func is_telegraphing() -> bool:
	return action == Action.WINDUP


## Crawlers it has put out of the vents that are still alive.
func vent_crawlers() -> Array[Crawler]:
	_vent_crawlers.assign(_vent_crawlers.filter(func(c: Crawler) -> bool:
		return is_instance_valid(c) and c.state != State.DEAD))
	return _vent_crawlers


func melee_reach() -> float:
	return body_size.y


## A swipe, wind-up or dash finishes before it gives an unreachable target up.
func _busy() -> bool:
	return action != Action.IDLE


func take_damage(amount: float, dir: Vector2 = Vector2.ZERO, at: Vector2 = Vector2.ZERO, source: Node = null) -> void:
	if state == State.DEAD:
		return
	super(amount, dir, at, source)
	if state != State.DEAD:
		_update_phase()


func _update_phase() -> void:
	var p := maxi(phase, phase_for(hp / max_hp)) # one-way: healing never lowers it
	if p == phase:
		return
	phase = p
	_sound_at(&"boss_roar", centre_global())
	phase_changed.emit(phase)


func _sound_at(sound: StringName, pos: Vector2) -> void:
	Sfx.play_at(sound, pos, 0.0, true)


func _die() -> void:
	action = Action.IDLE
	super()
	_sound_at(&"boss_roar", centre_global())


func _make_body() -> LootContainer:
	return LootContainer.captain_body(loot_seed)


func _physics_process(delta: float) -> void:
	super(delta)
	if state == State.DEAD:
		return
	_keep_home()
	_sounds(delta)
	_vents(delta)


## L13: on edge it is quicker to notice, but patrols no faster.
func _stir_patrol_mult() -> float:
	return 1.0


func _enter_fight() -> void:
	super()
	action = Action.IDLE
	_attack_cd = maxf(_attack_cd, 0.3)


func _patrol() -> void:
	if _leaves_home(facing):
		facing = -facing
	super()


func _fight(delta: float) -> void:
	_attack_cd = maxf(_attack_cd - delta, 0.0)
	match action:
		Action.SWIPE:
			velocity.x = 0.0
			_action_left -= delta
			if _action_left <= 0.0:
				_swipe_hit()
				action = Action.IDLE
				_attack_cd = cooldown(swipe_cooldown)
			return
		Action.WINDUP:
			velocity.x = 0.0
			_action_left -= delta
			if _action_left <= 0.0:
				action = Action.DASH
				_action_left = dash_time
				_dash_hit = false
			return
		Action.DASH:
			_dash(delta)
			return
	if not _target_alive() and not _repick():
		velocity.x = 0.0
		state = State.PATROL
		return
	var seen := _sees_target(fight_range)
	if seen:
		_unseen = 0.0
		_face_target()
	else:
		_unseen += delta
		if _unseen >= lose_sight_time and not _repick():
			velocity.x = 0.0
			state = State.PATROL
			return
	var d := target.global_position - global_position
	var reach := d.length()
	if target.is_ladder_camper() and absf(d.x) <= SWIPE_RANGE and absf(d.y) < body_size.y:
		reach = minf(reach, SWIPE_RANGE) # the swipe lands there, so it swipes: a low ladder is no safe spot (#775)
	var attack := choose_attack(phase, reach) if seen and _attack_cd <= 0.0 else Attack.NONE
	match attack:
		Attack.SWIPE:
			velocity.x = 0.0
			action = Action.SWIPE
			_action_left = swipe_windup
			_sound_at(&"boss_swipe", centre_global())
		Attack.SPIT:
			velocity.x = 0.0
			_spit()
			_attack_cd = cooldown(spit_cooldown)
		Attack.CHARGE:
			velocity.x = 0.0
			action = Action.WINDUP
			_action_left = charge_windup
			_sound_at(&"boss_charge", centre_global())
		_:
			_approach(d)


## Walks toward the target until it is in swipe reach (it waits there for its cooldown).
func _approach(d: Vector2) -> void:
	var dir := signf(d.x)
	if absf(d.x) <= SWIPE_RANGE * 0.7 or dir == 0.0 or not is_on_floor() \
			or _blocked(global_position.x, dir) or _leaves_home(dir):
		velocity.x = 0.0
		return
	velocity.x = dir * move_speed()


func _swipe_hit() -> void:
	if not _target_alive():
		return
	var d := target.global_position - global_position
	if absf(d.x) <= SWIPE_RANGE + 6.0 and absf(d.y) < body_size.y:
		target.take_damage(swipe_damage, Vector2(facing, 0.0), centre_global(), self)


func _dash(delta: float) -> void:
	_action_left -= delta
	if _action_left <= 0.0 or (is_on_floor() and _blocked(global_position.x, facing)) or _leaves_home(facing):
		velocity.x = 0.0
		action = Action.IDLE
		_attack_cd = cooldown(charge_cooldown)
		return
	velocity.x = facing * dash_speed * (enrage_speed_mult if phase >= 3 else 1.0)
	if not _dash_hit and _target_alive():
		var d := target.global_position - global_position
		if absf(d.x) <= body_size.x / 2.0 + 8.0 and absf(d.y) < body_size.y:
			_dash_hit = true # once per dash
			target.take_damage(dash_damage, Vector2(facing, 0.0), centre_global(), self)


func _spit() -> void:
	var origin := global_position + Vector2(facing * 10.0, -30.0)
	var aim := target.global_position + Vector2(0, -14)
	var s := AcidSpit.new()
	s.hit_mask = BULLET_MASK
	s.shooter = self
	s.gravity = spit_gravity
	s.setup(origin, origin, AcidSpit.launch_velocity(origin, aim, spit_speed, spit_gravity), spit_damage, [get_rid()])
	get_parent().add_child(s)
	_sound_at(&"boss_spit", origin)


# --- lair -------------------------------------------------------------------------

## True when one more step in dir would take it out of its lair (the lair's inner columns, past the wall sockets).
func _leaves_home(dir: float) -> bool:
	if not home_rect.has_area():
		return false
	var next := global_position.x + dir * (body_size.x / 2.0 + 2.0)
	return next < home_rect.position.x + Level.TILE or next > home_rect.end.x - Level.TILE


func _keep_home() -> void:
	if not home_rect.has_area():
		return
	var half := body_size.x / 2.0
	global_position.x = clampf(global_position.x, home_rect.position.x + Level.TILE + half, home_rect.end.x - Level.TILE - half)


## Phase 2 on: a wave of crawlers out of the vents every vent_interval, the first as soon as phase 2 starts.
func _vents(delta: float) -> void:
	if phase < 2 or vents.is_empty():
		return
	_vent_left -= delta
	if _vent_left > 0.0:
		return
	_vent_left = cooldown(vent_interval)
	var n := mini(VENT_WAVE, VENT_MAX_ALIVE - vent_crawlers().size())
	for i in n:
		var c: Crawler = CRAWLER_SCENE.instantiate()
		c.loot_seed = hash([loot_seed, "vent", _vent_spawned])
		var at := vents[_vent_spawned % vents.size()]
		_vent_spawned += 1
		get_parent().add_child(c)
		c.global_position = at
		for a in targets:
			c.add_target(a) # vent crawlers inherit the captain's candidates (#263)
		c.target = target
		if _target_alive():
			c.hear(target.global_position)
			c.stir() # L13: the captain's call puts it on edge
		_vent_crawlers.append(c)
	if n > 0:
		_sound_at(&"eerie_hiss", vents[0])


func _sounds(delta: float) -> void:
	_step = maxf(_step - delta, 0.0)
	if is_on_floor() and absf(velocity.x) > 1.0 and _step <= 0.0:
		_sound_at(&"boss_step", global_position)
		_step = step_interval if action != Action.DASH else step_interval * 0.4
	_growl -= delta
	if _growl <= 0.0:
		_sound_at(&"boss_growl", centre_global())
		_growl = randf_range(growl_min, growl_max) * (0.6 if phase >= 3 else 1.0)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-18, -7, 36, 7), COLOR.darkened(0.4))
		draw_rect(Rect2(-10, -9, 8, 4), GROWTH.darkened(0.4))
		draw_rect(Rect2(10 * facing - 4, -8, 8, 6), Color(0.5, 0.42, 0.35))
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var col := COLOR
	if _flash > 0.0:
		col = Color.WHITE
	elif is_telegraphing():
		col = COLOR.lerp(Color(1.0, 0.9, 0.5), 0.5 + 0.5 * sin(_action_left * 40.0)) # the wind-up flash
	draw_rect(Rect2(Vector2(-10, -38) + off, CAPTAIN_SIZE), col)
	# infested growths over the coat; they spread with each phase
	for i in phase + 1:
		draw_rect(Rect2(Vector2(-8 + i * 5, -30 + i * 7) + off, Vector2(5, 4)), GROWTH)
	draw_rect(Rect2(Vector2(-6, -40) + off, Vector2(12, 3)), Color(0.12, 0.12, 0.16)) # cap
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(2 if facing > 0 else -6, -34) + off, Vector2(4, 2)), eye_col)
	draw_rect(Rect2(Vector2(10 if facing > 0 else -16, -22) + off, Vector2(6, 3)), GROWTH.darkened(0.2)) # claw
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-14, -46, 28, 3), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-14, -46, 28.0 * pct, 3), Color(0.9, 0.3, 0.3))
