class_name Spitter
extends Mob
## Spitter (#187): a slow ranged mob that keeps its distance. It shares the gunner's patrol, notice and death from Mob
## and overrides the fight: it backs off when the player gets within back_off_range, closes in when farther than
## hold_max, holds still in between, and lobs an acid glob (AcidSpit, hits world + player only) every spit_cooldown.
## Never retreats (kiting is its retreat), never opens doors, never walks off a ledge. Its body drops creature loot
## (LootTable.SPITTER). Simulation only; the spit sound is positional (Sfx.play_at).

const SPITTER_SIZE := Vector2(14, 22) # collision box, feet at the origin
const SPITTER_EYE := Vector2(0, -18)
const COLOR := Color(0.7, 0.8, 0.25) # green-yellow
const MOUTH := Vector2(6, -16)
## Flatter (shorter-flight) fallbacks tried when the normal lob would hit a low ceiling.
const FLAT_FLIGHTS: Array[float] = [0.6, 0.45, 0.33, 0.25, 0.18]
const RECHECK := 0.25 # seconds before it looks for a clear arc again
enum Kite { HOLD, BACK, APPROACH }

@export_group("Kiting")
@export var kite_speed := 40.0
## Closer than this (horizontal px) it backs off, until it is hold_min away.
@export var back_off_range := 120.0
@export var hold_min := 160.0
## Farther than this it closes in, until it is approach_stop away.
@export var hold_max := 220.0
@export var approach_stop := 200.0

@export_group("Spit")
@export var spit_damage := 10.0
@export var spit_cooldown := 2.0
@export var spit_speed := 140.0
@export var spit_gravity := 400.0

var _kite := Kite.HOLD


func _init() -> void:
	body_size = SPITTER_SIZE
	eye_offset = SPITTER_EYE
	max_hp = 40.0
	patrol_speed *= 0.8
	reaction_time = 0.5
	fight_range = 320.0
	draw_time = 0.5 # first spit
	retreat_hp_fraction = 0.0 # kiting is its retreat
	can_open_doors = false


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Spitter"


func xp_reward() -> int:
	return 15


## A spitter's fog sample points were it standing at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -11), p + Vector2(0, -21),
		p + Vector2(-6, -11), p + Vector2(6, -11)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


## L13: on edge it is quicker to notice, but patrols no faster.
func _stir_patrol_mult() -> float:
	return 1.0


func _enter_fight() -> void:
	super()
	_kite = Kite.HOLD


func _fight(delta: float) -> void:
	velocity.x = 0.0
	if not _target_alive() and not _repick():
		state = State.PATROL
		return
	var seen := _sees_target(fight_range)
	if seen:
		_unseen = 0.0
		_face_target()
	else:
		_unseen += delta
		if _unseen >= lose_sight_time and not _repick():
			state = State.PATROL
			return
	_cooldown = maxf(_cooldown - delta, 0.0)
	if not seen:
		return
	var dx := absf(target.global_position.x - global_position.x)
	if dx < back_off_range:
		_kite = Kite.BACK
	elif dx > hold_max:
		_kite = Kite.APPROACH
	if _kite == Kite.BACK and dx >= hold_min:
		_kite = Kite.HOLD
	elif _kite == Kite.APPROACH and dx <= approach_stop:
		_kite = Kite.HOLD
	if is_on_floor() and _kite != Kite.HOLD:
		var dir := facing if _kite == Kite.APPROACH else -facing
		if not _blocked(global_position.x, dir): # a wall or ledge: it stands and keeps spitting
			velocity.x = dir * kite_speed
	if _cooldown <= 0.0:
		# A blocked arc wastes no spit: it holds fire and looks again shortly.
		_cooldown = spit_cooldown if spit() != null else RECHECK


## Lobs one glob from its mouth at the target's body, or at its shoulder when no arc to the body is clear (#775).
## It picks the highest lob whose arc is clear of the world, else a flatter, faster shot (low ceilings); with no clear arc it does not spit and returns null (as it does with
## no live target). The clearance check is the same stepped physics the glob flies, so a clear arc is not clipped.
func spit() -> AcidSpit:
	if not _target_alive():
		return null
	var origin := global_position + Vector2(facing * MOUTH.x, MOUTH.y)
	var v := _clear_launch(origin, target.global_position + Vector2(0, -14))
	if v == Vector2.ZERO:
		v = _clear_launch(origin, target.global_position + target.shoulder_local())
	if v == Vector2.ZERO:
		return null
	var s := AcidSpit.new()
	s.hit_mask = BULLET_MASK
	s.gravity = spit_gravity
	s.shooter = self # the raid summary names the killer (#139)
	s.setup(origin, origin, v, spit_damage, [get_rid()])
	get_parent().add_child(s)
	Sfx.play_at(&"boss_spit", origin)
	return s


## Launch velocity of the first clear arc (the normal lob, then flatter and faster ones), or ZERO when all are blocked.
func _clear_launch(origin: Vector2, aim: Vector2) -> Vector2:
	var lob := AcidSpit.launch_velocity(origin, aim, spit_speed, spit_gravity)
	var t0 := maxf(absf(aim.x - origin.x) / spit_speed, AcidSpit.MIN_FLIGHT)
	var flights: Array[float] = [t0]
	for f in FLAT_FLIGHTS:
		if f < t0:
			flights.append(f)
	for t in flights:
		var d := aim - origin
		var v := lob if t == t0 else Vector2(d.x / t, (d.y - 0.5 * spit_gravity * t * t) / t)
		if _arc_clear(origin, v, t):
			return v
	return Vector2.ZERO


## True when a glob launched with `v` flies `flight` seconds without touching the world (stepped like AcidSpit).
func _arc_clear(origin: Vector2, v: Vector2, flight: float) -> bool:
	var space := get_world_2d().direct_space_state
	var p := origin
	var vel := v
	var dt := 1.0 / float(Engine.physics_ticks_per_second)
	var exclude: Array[RID] = [get_rid()]
	for i in ceili(flight / dt):
		vel.y += spit_gravity * dt
		var n := p + vel * dt
		var q := PhysicsRayQueryParameters2D.create(p, n, Layers.WORLD, exclude)
		if not space.intersect_ray(q).is_empty():
			return false
		p = n
	return true


func _make_body() -> LootContainer:
	return LootContainer.spitter_body(loot_seed)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-9, -5, 18, 5), COLOR.darkened(0.55))
		draw_rect(Rect2(8 * facing - 3, -7, 6, 5), COLOR.darkened(0.4))
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var col := Color.WHITE if _flash > 0.0 else COLOR
	draw_rect(Rect2(Vector2(-8, -24) + off, Vector2(16, 24)), col.darkened(0.25))
	draw_rect(Rect2(Vector2(-6, -22) + off, Vector2(12, 18)), col)
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(2 if facing > 0 else -5, -19) + off, Vector2(3, 2)), eye_col)
	draw_rect(Rect2(Vector2(4 if facing > 0 else -8, -17) + off, Vector2(4, 3)), Color(0.35, 0.5, 0.1))
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-8, -29, 16, 2), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-8, -29, 16.0 * pct, 2), Color(0.3, 0.9, 0.4))
