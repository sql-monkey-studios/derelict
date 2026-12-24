class_name VentMoth
extends Mob
## Vent moth (#190): a flying ambusher that hangs on the ceiling of a big room (#118). It extends Mob for hearing, the
## flashlight notice rule (#61), hit/death plumbing and the group/fog registration, and replaces the walking brain:
## no gravity, no patrol, no gun. 20 HP (two pistol hits).
##
## Phases (`phase`): PERCH (hangs nearly still on its ceiling spot, a barely visible sway) -> TELEGRAPH (it let go:
## wings blur and it trembles for `telegraph_time` s, the player's warning) -> SWOOP (a deterministic arc from the perch
## to the point the target stood at when the telegraph ended, at `swoop_speed`) -> CLIMB (straight back up to its
## perch, or the nearest ceiling above it when a wall blocks the way home) -> REST (`rest_time` s hanging, deaf to
## everything) -> PERCH again.
##
## Waking (PERCH only): `hear` (a gunshot within GUNFIRE_RANGE from any candidate avatar's `shot_fired`, a grenade, a
## door, a melee swing, footsteps), a hit, or noticing an avatar within `notice_range` through Mob.notice_range_for, so a lit
## flashlight pointed at it wakes it from twice as far (BEAM_NOTICE_MULT) and a dark one from 0.6x.
##
## The arc is pos(u) = lerp(perch, aim, u) + (0, swoop_sag * sin(pi * u)), u = elapsed / duration, duration =
## arc length / swoop_speed. It is moved with move_and_collide against solid tiles only (collision mask WORLD: one-way
## platforms and floors are not obstacles), so a wall cancels the swoop on contact and it climbs back. Contact with the
## player on the way deals `bite_damage` once and ends the swoop. While swooping its hitbox shrinks to SWOOP_HITBOX
## and it moves at swoop_speed, with no aim assist, so a bullet aimed at where it is rarely lands.
## Simulation only: damage, waking and loot are decided here, never on a client.

enum Phase { PERCH, TELEGRAPH, SWOOP, CLIMB, REST }

const PERCH_HITBOX := Vector2(14, 10) # hanging: a comfortable target
const SWOOP_HITBOX := Vector2(7, 5) # mid-swoop: small and fast
const COLOR := Color(0.5, 0.42, 0.6)
## A gunshot this close to a perched moth is heard (shorter than the scavenger's 480: it is not listening for guns).
const GUNFIRE_RANGE := 400.0
## Distance to the target body at which the bite lands (centre to centre).
const BITE_REACH := 9.0
## A climb arrives within this many px of its target.
const ARRIVE := 3.0
## A climb that has not arrived after this long (a lip catching the body) settles on the ceiling above it.
const CLIMB_TIMEOUT := 3.0
## The player's body centre relative to its feet (the gunner's aim point too).
const BODY_CENTRE_DY := -14.0
## A dead moth falls at this acceleration (px/s^2).
const DEAD_GRAVITY := 900.0
const SWAY_AMPLITUDE := 0.6

@export_group("Moth")
@export var bite_damage := 10.0
@export var telegraph_time := 0.4
@export var swoop_speed := 260.0
## How far below the straight line the arc dips at its middle.
@export var swoop_sag := 28.0
@export var climb_speed := 130.0
@export var rest_time := 2.0

var phase := Phase.PERCH
## Where it hangs (body centre) and the arc's end, locked when the telegraph ends.
var perch := Vector2.ZERO
var aim_point := Vector2.ZERO
## True when this swoop was cancelled by a wall (readable by tests and art).
var swoop_cancelled := false
## Arc progress 0..1 while swooping.
var swoop_u := 0.0

var _swoop_from := Vector2.ZERO
var _swoop_len := 1.0
var _swoop_hit := false
var _phase_left := 0.0
var _climb_to := Vector2.ZERO
var _sway := 0.0
var _climb_time := 0.0
var _sway_phase := 0.0 # deterministic sway offset hashed from the perch position
var _perch_set := false # the perch is where the spawner puts it, read on the first physics tick


func _init() -> void:
	body_size = PERCH_HITBOX
	eye_offset = Vector2.ZERO
	max_hp = 20.0
	notice_range = 140.0
	reaction_time = 0.0
	retreat_hp_fraction = 0.0 # it never flees
	can_open_doors = false
	gravity = 0.0


func _ready() -> void:
	super()
	collision_mask = Layers.WORLD # one-way platforms (and so floors made of them) never stop it
	_set_hitbox(PERCH_HITBOX)


func xp_reward() -> int:
	return 15


## Body centre: the origin is the centre of the body (it flies), not its feet.
func damage_center() -> Vector2:
	return global_position


func centre_global() -> Vector2:
	return global_position


func eye_global() -> Vector2:
	return global_position


## A moth's fog sample points were it at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p, p + Vector2(0, -4), p + Vector2(0, 4), p + Vector2(-6, 0), p + Vector2(6, 0)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


func is_telegraphing() -> bool:
	return phase == Phase.TELEGRAPH


## Wakes a perched moth: it lets go and telegraphs the swoop. Public so a test or a script can force one. A moth that
## is not perched (already waking, swooping, climbing or resting) ignores it.
func wake() -> void:
	if phase != Phase.PERCH or state == State.DEAD:
		return
	phase = Phase.TELEGRAPH
	state = State.FIGHT
	_phase_left = telegraph_time
	Sfx.play_at(&"crawler_skitter", centre_global())


## Any heard sound (grenade, door, melee, footsteps, a gunshot in range) wakes a perched moth.
func hear(at: Vector2) -> void:
	if state == State.DEAD or phase != Phase.PERCH:
		return
	_heard_at = at
	_heard = HEARD_TIME
	wake()


## A hit wakes a perched moth at once: Mob.take_damage calls _enter_fight for a hit that did not kill it.
func _enter_fight() -> void:
	wake()


## L13: on edge it is quicker to notice, but patrols no faster.
func _stir_patrol_mult() -> float:
	return 1.0


func _enter_retreat() -> void:
	pass # no retreat


func _die() -> void:
	phase = Phase.REST # no further motion
	_set_hitbox(PERCH_HITBOX)
	super()


func _physics_process(delta: float) -> void:
	_flash = maxf(_flash - delta, 0.0)
	_shake = move_toward(_shake, 0.0, 20.0 * delta)
	if not _perch_set:
		_perch_set = true
		perch = global_position
		_sway_phase = fposmod(perch.x * 0.13 + perch.y * 0.07, TAU)
	_listen_gunfire()
	if state == State.DEAD:
		velocity.y = minf(velocity.y + DEAD_GRAVITY * delta, max_fall_speed) # the corpse drops to the floor
		if move_and_collide(Vector2(0.0, velocity.y * delta)) != null:
			velocity = Vector2.ZERO
		queue_redraw()
		return
	match phase:
		Phase.PERCH:
			_perch(delta)
		Phase.TELEGRAPH:
			_telegraph(delta)
		Phase.SWOOP:
			_swoop(delta)
		Phase.CLIMB:
			_climb(delta)
		Phase.REST:
			_rest(delta)
	queue_redraw()


## Gunfire hearing (#263): Mob._listen_gunfire hears every candidate's shots within this range, not just the target's.
func _gunfire_range() -> float:
	return GUNFIRE_RANGE


func _perch(delta: float) -> void:
	velocity = Vector2.ZERO
	_sway += delta
	state = State.PATROL
	global_position = perch + Vector2(sin(_sway * 1.4 + _sway_phase) * SWAY_AMPLITUDE, 0.0)
	_listen_footsteps()
	if phase == Phase.PERCH and _notice_target(): # #263: the nearest avatar it notices becomes the one it swoops at
		wake()


func _telegraph(delta: float) -> void:
	global_position = perch # the tremble is draw-only (_draw), so the swoop starts exactly at the perch
	_phase_left -= delta
	if _phase_left > 0.0:
		return
	var point := _aim_now()
	if is_nan(point.x):
		_start_climb() # nothing to swoop at: back up
		return
	begin_swoop(point)


## The point to swoop at: the target's body centre when it has a clear line to it; else where the sound came from;
## NAN when neither (nothing in sight and nothing heard).
func _aim_now() -> Vector2:
	if _target_alive() and _sees_target(INF):
		return target.global_position + Vector2(0, BODY_CENTRE_DY)
	if _heard > 0.0:
		return _heard_at
	return Vector2(NAN, NAN)


## Starts a swoop at `point` now from wherever it hangs. Public so a test can force an exact arc.
func begin_swoop(point: Vector2) -> void:
	stir() # L13: its fight is the swoop, whatever woke it
	phase = Phase.SWOOP
	state = State.FIGHT
	aim_point = point
	_swoop_from = global_position
	swoop_u = 0.0
	swoop_cancelled = false
	_swoop_hit = false
	_set_hitbox(SWOOP_HITBOX)
	_swoop_len = maxf(_swoop_from.distance_to(aim_point), 1.0) + swoop_sag # arc length, near enough
	Sfx.play_at(&"crawler_screech", centre_global())


## The arc at progress u: the straight line perch -> aim, dipped by swoop_sag at the middle.
func arc_at(u: float) -> Vector2:
	return _swoop_from.lerp(aim_point, u) + Vector2(0.0, swoop_sag * sin(PI * u))


func _swoop(delta: float) -> void:
	swoop_u = minf(swoop_u + swoop_speed * delta / _swoop_len, 1.0)
	var want := arc_at(swoop_u)
	var hit := move_and_collide(want - global_position)
	if hit != null:
		swoop_cancelled = true # a solid wall: the swoop is over
		_start_climb()
		return
	if not _swoop_hit and _target_alive() and global_position.distance_to(target.global_position + Vector2(0, BODY_CENTRE_DY)) <= BITE_REACH:
		_swoop_hit = true # one bite per swoop
		target.take_damage(bite_damage, (target.global_position - global_position).normalized(), global_position)
		_start_climb()
		return
	if swoop_u >= 1.0:
		_start_climb()


func _start_climb() -> void:
	phase = Phase.CLIMB
	_climb_time = 0.0
	_set_hitbox(PERCH_HITBOX)
	_climb_to = _climb_target()


## Home when a straight line to it is clear of solid tiles; otherwise the ceiling straight above (or, with none
## above within reach, the nearest ceiling found by rays to either side), as a hanging position.
func _climb_target() -> Vector2:
	if _clear_line(global_position, perch):
		return perch
	var up := _ceiling_above(global_position)
	if not is_nan(up.x):
		return up
	for dx in [-24.0, 24.0, -48.0, 48.0, -96.0, 96.0]:
		var c := _ceiling_above(global_position + Vector2(dx, 0.0))
		if not is_nan(c.x) and _clear_line(global_position, c):
			return c
	return perch


func _clear_line(a: Vector2, b: Vector2) -> bool:
	var q := PhysicsRayQueryParameters2D.create(a, b, Layers.WORLD, [get_rid()])
	return get_world_2d().direct_space_state.intersect_ray(q).is_empty()


## The hanging position under the first solid tile straight above `p` (within 256 px), or NAN.
func _ceiling_above(p: Vector2) -> Vector2:
	var q := PhysicsRayQueryParameters2D.create(p, p + Vector2(0, -256.0), Layers.WORLD, [get_rid()])
	var hit := get_world_2d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return Vector2(NAN, NAN)
	var at: Vector2 = hit.position
	return Vector2(at.x, at.y + PERCH_HITBOX.y / 2.0)


func _climb(delta: float) -> void:
	var to := _climb_to - global_position
	var step := climb_speed * delta
	_climb_time += delta
	# Arrived, or stuck (a box edge catching a lip the centre ray misses): either way it settles on its ceiling target.
	if to.length() <= maxf(step, ARRIVE) or _climb_time >= CLIMB_TIMEOUT:
		var up := _ceiling_above(global_position)
		if _climb_time >= CLIMB_TIMEOUT and not is_nan(up.x):
			_climb_to = up
		global_position = _climb_to
		perch = _climb_to # a nearest-ceiling climb re-perches here
		phase = Phase.REST
		_phase_left = rest_time
		state = State.PATROL
		return
	var hit := move_and_collide(to.normalized() * step)
	if hit != null: # blocked on the way up: hang where it is if there is a ceiling right above, else try a new one
		var up := _ceiling_above(global_position)
		_climb_to = up if not is_nan(up.x) else perch


func _rest(delta: float) -> void:
	_phase_left -= delta
	global_position = perch
	if _phase_left <= 0.0:
		phase = Phase.PERCH
		_heard = 0.0
		state = State.PATROL


## Resizes the collision box (a hit test and the physics body share it) without touching the scene's shared shape.
func _set_hitbox(size: Vector2) -> void:
	body_size = size
	var shape_node := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node == null:
		return
	var box := shape_node.shape as RectangleShape2D
	if box == null or box.size != size:
		box = RectangleShape2D.new()
		box.size = size
		shape_node.shape = box
	shape_node.position = Vector2.ZERO


func _make_body() -> LootContainer:
	return null # a moth leaves nothing behind


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-5, -2, 10, 4), COLOR.darkened(0.5))
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	if phase == Phase.TELEGRAPH:
		off += Vector2(randf_range(-1.0, 1.0), randf_range(-0.5, 0.5)) # trembles (draw only: the body stays exactly on its perch)
	var col := Color.WHITE if _flash > 0.0 else COLOR
	var flap := 0.0
	if phase == Phase.TELEGRAPH or phase == Phase.SWOOP:
		flap = float(Engine.get_physics_frames() % 4 < 2) * 3.0 # wings blur
	var wing := Color(0.7, 0.6, 0.85, 0.8)
	draw_rect(Rect2(Vector2(-8, -3 - flap) + off, Vector2(5, 4)), wing)
	draw_rect(Rect2(Vector2(3, -3 - flap) + off, Vector2(5, 4)), wing)
	draw_rect(Rect2(Vector2(-3, -3) + off, Vector2(6, 7)), col)
	var eye_col := Color(1, 0.85, 0.2) if phase == Phase.PERCH or phase == Phase.REST else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(-2, -1) + off, Vector2(1, 1)), eye_col)
	draw_rect(Rect2(Vector2(1, -1) + off, Vector2(1, 1)), eye_col)
	if phase == Phase.TELEGRAPH: # the telegraph: a warning mark above it
		draw_rect(Rect2(-4, -9, 8, 1), Color(1, 0.3, 0.2))
	if hp < max_hp:
		var pct := clampf(hp / max_hp, 0.0, 1.0)
		draw_rect(Rect2(-6, -8, 12, 1), Color(0.15, 0.15, 0.15))
		draw_rect(Rect2(-6, -8, 12.0 * pct, 1), Color(0.3, 0.9, 0.4))
