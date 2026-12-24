class_name Mob
extends CharacterBody2D
## Patrolling AI mob (#6). PATROL -> ALERT -> FIGHT -> RETREAT -> DEAD.
## This is the gunner and the shared base: patrol, notice, death and the helpers live here;
## a subclass (Crawler, #43) sets body_size / eye_offset and overrides _fight and _make_body.
## Simulation only (a headless server runs it); the fog and Sfx just present it.
## Collision: layer 4 (enemies) so player bullets hit it; mask world + platforms,
## the player's one-way rules. It never drops through or walks off a ledge.
## Sight: a ray from its eye against solid tiles only (the fog's rule: platforms
## and ladders do not block). Its bullets hit world + player, never other mobs.

signal died(at: Vector2)

enum State { PATROL, ALERT, FIGHT, RETREAT, DEAD }

const SIZE := Vector2(12, 30)
const EYE := Vector2(0, -22)
const SHOULDER := Vector2(0, -20)
const MUZZLE_DISTANCE := 12.0
const MASK_WORLD := Layers.WORLD
const MASK_FLOOR := Layers.WORLD | Layers.PLATFORM
const BULLET_MASK := Layers.WORLD | Layers.PLAYER
const COVER_STEP := 8.0
## A walk home that gets no closer for this long is given up (#775): a door that will not open, a hop that fails.
const HOME_STALL_TIME := 2.0
## How long a heard sound keeps a mob in ALERT with nothing in sight.
const HEARD_TIME := 4.0
## Flashlight notice rule (#61), see notice_range_for.
const BEAM_MARGIN_DEG := 10.0
const BEAM_NOTICE_MULT := 2.0
const DARK_NOTICE_MULT := 0.6
## The stay-on-edge rule's effect (#802, plan 81 L13): notice range and (gunner and crawler only) patrol speed.
const STIR_NOTICE_MULT := 1.25
const STIR_PATROL_MULT := 1.5

@export_group("Health")
@export var max_hp := 60.0
## Retreat once when HP falls below this fraction of max_hp.
@export var retreat_hp_fraction := 0.3
## Armor (#189): the fraction of a bullet or melee hit it soaks, and of a blast (grenade) hit. 0 = unarmored.
@export_range(0.0, 0.95) var soak := 0.0
@export_range(0.0, 0.95) var blast_soak := 0.0

@export_group("Movement")
@export var patrol_speed := 35.0
@export var retreat_speed := 70.0
@export var gravity := 950.0
@export var fall_gravity_mult := 1.6
@export var max_fall_speed := 540.0

@export_group("Senses")
@export var notice_range := 220.0
@export var reaction_time := 0.4
## Keeps fighting a seen player out to this range.
@export var fight_range := 300.0
## Gives up and patrols again after this long without sight of the player.
@export var lose_sight_time := 4.0
## A melee mob gives a target it cannot reach (out_of_reach) this long before it walks back to its start (#775).
@export var unreached_time := 1.0
## Opens a closed door that blocks its patrol (#45). Crawlers can't.
@export var can_open_doors := true

@export_group("Gun")
@export var burst_count := 3
@export var burst_interval := 0.12
@export var burst_cooldown := 1.2
## Pause after entering FIGHT before the first burst.
@export var draw_time := 0.15
@export var spread_deg := 4.0
@export var bullet_speed := 520.0
@export var bullet_damage := 8.0

@export_group("Retreat")
@export var retreat_time := 3.0
## How far along its floor it looks for cover.
@export var cover_search := 192.0

## The avatar it is engaged with (#263), picked from `targets`; null = it only patrols.
var target: Player: set = _set_target
## Every avatar this mob may notice (#263): the engaged one is `target`, picked from here. Fill with add_target.
var targets: Array[Player] = []
var _shot_listened: Array[Player] = [] # candidates whose shot_fired is already connected (_listen_gunfire)
## Seed for its body's loot (#5), set by whoever spawns it (level loot seed + index).
var loot_seed := 0
var state := State.PATROL
## The stay-on-edge rule (L13), online raids only: NetRaid turns it on for server mobs. Off, stir() does nothing.
var stir_enabled := false
## On edge for the rest of the raid: quicker to notice by sight (and the gunner and crawler patrol faster). Set by
## stir(), never cleared, never sent to clients.
var stirred := false
## Collision box (feet at the origin) and eye, for the ledge/wall probes and sight. Subclasses set them in _init.
var body_size := SIZE
var eye_offset := EYE
var hp := 60.0
var facing := 1.0

var _alert := 0.0
var _heard := 0.0 # seconds left of a loud sound's alert (#42)
var _heard_at := Vector2.ZERO
var _unseen := 0.0
var _cooldown := 0.0
var _burst_left := 0
var _retreat_left := 0.0
var _retreated := false
var _cover_x := NAN
var _flash := 0.0
var _shake := 0.0
var _blast_soak_now := -1.0 # >= 0 only inside take_blast_damage
var _home := Vector2.INF # its starting spot: where it first stood (INF until then)
var _returning := false # walking back to _home in PATROL, deaf to sounds (#775)
var _home_closest := INF # nearest the walk home has come
var _home_stalled := 0.0 # seconds since it last came closer
var _unreached := 0.0 # seconds its target has been out of reach in FIGHT
## Whatever dealt the last hit (a player, a grenade...); on death it names the killer (#266, see killer()).
var last_damage_source: Node = null


func _ready() -> void:
	collision_layer = Layers.ENEMY
	collision_mask = Layers.WORLD | Layers.PLATFORM
	hp = max_hp
	add_to_group(&"damageable")
	FogOfWar.register(self)


## Where a blast or hit lands on it (body centre).
func damage_center() -> Vector2:
	return global_position + Vector2(0, -15)


## Vertical reach of a melee attack (feet to feet). 0 = ranged: never out of reach of anyone (#775).
func melee_reach() -> float:
	return 0.0


## True when this melee mob cannot get at `p`: a ladder camper, a reach or more above or below it (#775).
func out_of_reach(p: Player) -> bool:
	var reach := melee_reach()
	return reach > 0.0 and p != null and p.is_ladder_camper() and absf(p.global_position.y - global_position.y) >= reach


## True when a hit from `source` does nothing: its player (a grenade's thrower) is out of reach, so camping on a ladder
## cannot wear a melee mob down (#775). CombatFeedback and Projectile ask before reporting a hit.
func shrugs(source: Node) -> bool:
	var who: Variant = source
	if source is Grenade:
		who = (source as Grenade).thrower
	return is_instance_valid(who) and who is Player and out_of_reach(who)


## A shrugged hit: it thuds like a wall (no flash, no fight), and a mob that was not fighting heads home, unless it
## notices a player it can get at: shooting from a ladder must not keep it off a teammate. One already walking home is
## not sent again, so more shots cannot hold off its stall timer and keep it deaf.
func _shrug() -> void:
	Sfx.play_at(&"impact_wall", centre_global())
	var idle := (state == State.PATROL and not _returning) or state == State.ALERT
	if idle and _nearest_noticed() == null:
		_head_home()


## Drops whatever it was doing and walks back to its starting spot.
func _head_home() -> void:
	state = State.PATROL
	_returning = _home != Vector2.INF
	_home_closest = INF
	_home_stalled = 0.0
	_alert = 0.0
	_heard = 0.0


## A loud sound at `at` (a grenade): a patrolling mob turns toward it and goes ALERT for HEARD_TIME even with no
## target in sight. Mobs already fighting, retreating or walking home are left as they are; the dead hear nothing.
func hear(at: Vector2) -> void:
	if state == State.DEAD or _returning:
		return
	_heard = HEARD_TIME
	_heard_at = at
	if state == State.PATROL:
		_alert = 0.0
		state = State.ALERT
		if absf(at.x - global_position.x) > 0.5:
			facing = signf(at.x - global_position.x)


## Puts a living mob on edge for the rest of the raid (L13). Called where something loud or violent happens to it (a
## heard gunshot, a door a player used, a grenade, the captain's call, damage, a fight), never from hear(): footsteps and
## melee noise reach hear() too.
func stir() -> void:
	if stir_enabled and state != State.DEAD:
		stirred = true


## Footstep hearing (#131), shared by every mob: a patrolling mob within the player's current footstep radius
## (`Player.footstep_radius`: running 140 px, crouch-walking 40 px, perks tune it) hears it through `hear`.
func _listen_footsteps() -> void:
	for p in targets:
		if not _live(p):
			continue
		var radius := p.footstep_radius()
		if radius > 0.0 and p.global_position.distance_to(global_position) <= radius:
			hear(p.global_position)


## Fog sample points of a gunner (and a scavenger) standing at `p`, as the dummy: feet, centre, head, left/right at
## mid-height. Each kind with its own points overrides this (a client's MobPuppet reads them through NetMobs).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -15), p + Vector2(0, -29),
		p + Vector2(-5, -15), p + Vector2(5, -15)])


## Fog sample points where the mob stands (fog_points_at).
func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


func eye_global() -> Vector2:
	return global_position + eye_offset


## Centre of the body, where hits and deaths are heard.
func centre_global() -> Vector2:
	return global_position + Vector2(0, -body_size.y / 2.0)


func take_damage(amount: float, dir: Vector2 = Vector2.ZERO, at: Vector2 = Vector2.ZERO, source: Node = null) -> void:
	if state == State.DEAD:
		return
	if shrugs(source):
		_shrug()
		return
	stir()
	last_damage_source = source
	hp -= amount * (1.0 - (soak if _blast_soak_now < 0.0 else _blast_soak_now))
	_flash = 0.07
	_shake = 2.0
	if hp <= 0.0:
		_die()
		return
	_sound_at(&"hit_dummy", centre_global())
	if dir.x != 0.0 and state != State.RETREAT:
		facing = -signf(dir.x) # turn toward the shot
	var unaware := state == State.PATROL or state == State.ALERT
	if unaware and source is Player and targets.has(source) and _live(source):
		target = source # a hit from a registered avatar is noticed as that avatar, also when it retreats (#263)
	if hp < max_hp * retreat_hp_fraction and not _retreated:
		_enter_retreat()
	elif unaware:
		_enter_fight() # a hit is noticed at once


## A blast (grenade) hit: take_damage, but soaked by blast_soak instead of soak (#189).
func take_blast_damage(amount: float, dir: Vector2 = Vector2.ZERO, at: Vector2 = Vector2.ZERO, source: Node = null) -> void:
	_blast_soak_now = blast_soak
	take_damage(amount, dir, at, source)
	_blast_soak_now = -1.0


func _physics_process(delta: float) -> void:
	_flash = maxf(_flash - delta, 0.0)
	_shake = move_toward(_shake, 0.0, 20.0 * delta)
	match state:
		State.PATROL:
			_listen_footsteps()
			if _returning:
				_walk_home(delta)
			else:
				_patrol()
			if _notice_target():
				_returning = false
				_alert = 0.0
				state = State.ALERT
		State.ALERT:
			velocity.x = 0.0
			_heard = maxf(_heard - delta, 0.0)
			var seen := _sees_target(_notice_px()) and not out_of_reach(target)
			if not seen and not _notice_target():
				if _heard <= 0.0:
					state = State.PATROL
			else:
				_face_target()
				_alert += delta
				if _alert >= reaction_time:
					_enter_fight()
		State.FIGHT:
			if not _give_up_unreachable(delta):
				_fight(delta)
		State.RETREAT:
			_retreat(delta)
		State.DEAD:
			velocity.x = move_toward(velocity.x, 0.0, 400.0 * delta)
	var g := gravity * (fall_gravity_mult if velocity.y > 0.0 else 1.0)
	velocity.y = minf(velocity.y + g * delta, max_fall_speed)
	move_and_slide()
	if _home == Vector2.INF and is_on_floor():
		_home = global_position
	queue_redraw()


# --- states -------------------------------------------------------------------

func _patrol() -> void:
	if is_on_floor() and _blocked(global_position.x, facing):
		if _open_door_ahead(facing):
			velocity.x = 0.0 # waits for the slide, then walks on
			return
		facing = -facing
	velocity.x = 0.0 if is_on_floor() and _blocked(global_position.x, facing) else facing * patrol_speed * _stir_patrol_mult()


## Patrol speed factor (L13): only the gunner and the crawler (swarms included) hurry once on edge; other kinds return 1.0.
func _stir_patrol_mult() -> float:
	return STIR_PATROL_MULT if stirred else 1.0


func _enter_fight() -> void:
	stir()
	_returning = false
	_unreached = 0.0
	state = State.FIGHT
	_unseen = 0.0
	_cooldown = draw_time
	_burst_left = 0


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
	_cooldown -= delta
	if _cooldown > 0.0:
		return
	if _burst_left <= 0:
		if not seen:
			return
		_burst_left = burst_count
	_shoot()
	_burst_left -= 1
	_cooldown = burst_interval if _burst_left > 0 else burst_cooldown


## FIGHT, before _fight: once the target has been out of reach for unreached_time (and no attack is under way), it turns
## to another player it notices, else heads home. True when it left the fight this tick.
func _give_up_unreachable(delta: float) -> bool:
	if not _target_alive() or not out_of_reach(target):
		_unreached = 0.0
		return false
	_unreached += delta
	if _unreached < unreached_time or _busy():
		return false
	_unreached = 0.0
	if _repick():
		return false
	velocity.x = 0.0
	_head_home()
	return true


## True during an attack that giving up must not cut short.
func _busy() -> bool:
	return false


## One tick of the walk back to its starting spot; it patrols from there, or from wherever something stops it.
func _walk_home(delta: float) -> void:
	var dx := _home.x - global_position.x
	if absf(dx) <= _home_closest - 1.0:
		_home_closest = absf(dx)
		_home_stalled = 0.0
	else:
		_home_stalled += delta
	if absf(dx) < 2.0 or _home_stalled >= HOME_STALL_TIME:
		velocity.x = 0.0
		_returning = false
		return
	facing = signf(dx)
	if not _step_home(facing):
		velocity.x = 0.0
		_returning = false


## Walks one tick toward home in dir; false when a wall or ledge it cannot pass is in the way.
func _step_home(dir: float) -> bool:
	if is_on_floor() and _blocked(global_position.x, dir):
		velocity.x = 0.0
		return _open_door_ahead(dir)
	velocity.x = dir * patrol_speed
	return true


func _enter_retreat() -> void:
	_retreated = true
	state = State.RETREAT
	_retreat_left = retreat_time
	var away := facing * -1.0
	if target != null and absf(target.global_position.x - global_position.x) > 0.5:
		away = -signf(target.global_position.x - global_position.x)
	facing = away
	_cover_x = _find_cover(away)


func _retreat(delta: float) -> void:
	_retreat_left -= delta
	if _retreat_left <= 0.0:
		_enter_fight()
		return
	var dir := facing
	if not is_nan(_cover_x):
		if absf(_cover_x - global_position.x) < 2.0:
			velocity.x = 0.0
			return
		dir = signf(_cover_x - global_position.x)
	velocity.x = 0.0 if is_on_floor() and _blocked(global_position.x, dir) else dir * retreat_speed


func _die() -> void:
	hp = 0.0
	state = State.DEAD
	collision_layer = 0 # bullets pass the body; it stays as a lootable body (#5)
	var body := _make_body() # loot rolled in the simulation, at death (null: nothing to drop)
	if body != null:
		add_child(body)
	_sound_at(&"dummy_death", centre_global())
	Fx.burst(get_parent(), global_position, Color(0.9, 0.35, 0.3))
	died.emit(global_position)
	get_tree().call_group(&"raid", &"register_kill", xp_reward(), self, killer()) # the killer's run tallies kill XP (#53, #266)


## The avatar that dealt the last hit (#266): the last damage source when it is a player, else null (a grenade, a
## mob's own doing, or nothing known). A death credits its kill to this avatar's run.
func killer() -> Player:
	if is_instance_valid(last_damage_source) and last_damage_source is Player:
		return last_damage_source as Player
	return null


## Its hit and death sounds: positional world sounds. The captain (#34) overrides it to be heard map-wide.
func _sound_at(sound: StringName, pos: Vector2) -> void:
	Sfx.play_at(sound, pos)


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Gunner"


## XP a kill is worth (#53): the gunner's. Subclasses override.
func xp_reward() -> int:
	return 25


## The lootable body this mob leaves (#5): the gunner's holds a gun and ammo. May return null for no body.
func _make_body() -> LootContainer:
	return LootContainer.mob_body(loot_seed)


# --- senses and helpers -------------------------------------------------------

## Setter for `target` (#263): engaging an avatar also registers it as a candidate.
func _set_target(p: Player) -> void:
	target = p
	if p != null and not targets.has(p):
		targets.append(p)


## Registers an avatar the mob may notice (#263); ignores duplicates, and engages it when the mob has no target yet.
func add_target(p: Player) -> void:
	if p == null or targets.has(p):
		return
	targets.append(p)
	if target == null:
		target = p


## Gunfire hearing: a subclass that listens for shots returns its range here (0 = deaf, like the base gunner).
func _gunfire_range() -> float:
	return 0.0


## Connects to every candidate's shot_fired exactly once; call each physics frame (cheap when nothing changed).
func _listen_gunfire() -> void:
	if _gunfire_range() <= 0.0:
		return
	for p in targets:
		if is_instance_valid(p) and not _shot_listened.has(p):
			_shot_listened.append(p)
			p.shot_fired.connect(_on_candidate_shot.bind(p))


## A candidate fired (#263): a mob within its gunfire range hears it, whoever its current target is. A suppressor on
## the shooter's gun in hand shrinks that range (#380, Player.shot_noise_mult).
func _on_candidate_shot(_dir: Vector2, p: Player) -> void:
	if _live(p) and p.global_position.distance_to(global_position) <= _gunfire_range() * p.shot_noise_mult():
		hear(p.global_position)
		stir()


## Live = not freed, still in the tree and not dead. Freed or removed avatars have "left". Takes a Variant: a freed
## instance passed to a typed Player parameter would script-error before is_instance_valid could run.
func _live(p: Variant) -> bool:
	return p != null and is_instance_valid(p) and p.is_inside_tree() and p.hp > 0.0


func _target_alive() -> bool:
	return _live(target)


## The nearest live candidate (other than `skip`) the mob currently notices: sight within its flashlight-adjusted notice
## range. null when none.
func _nearest_noticed(skip: Player = null) -> Player:
	var best: Player = null
	var best_d := INF
	for p in targets:
		if p == skip or not _live(p) or out_of_reach(p):
			continue
		var d := p.global_position.distance_to(global_position)
		if d < best_d and _sees_from(eye_global(), _notice_px_for(p), p):
			best = p
			best_d = d
	return best


## Noticing (PATROL, ALERT): engages the nearest noticed candidate. True when it notices one.
func _notice_target() -> bool:
	var p := _nearest_noticed()
	if p == null:
		return false
	target = p
	return true


## Re-pick (FIGHT): the engaged target died, left or was lost; engages the nearest other noticed candidate. True when
## it found one (the lose timer restarts).
func _repick() -> bool:
	var p := _nearest_noticed(target if _target_alive() else null)
	if p == null:
		return false
	target = p
	_unseen = 0.0
	return true


## Points on the target the mob can see: its eye (shoulder) and body centre.
func _target_points(who: Player = null) -> Array[Vector2]:
	var t := who if who != null else target
	var p := t.global_position
	return [p + t.shoulder_local(), p + Vector2(0, -14)]


## The notice rule (#61): a lit flashlight pointed near the mob (within the cone half-angle + BEAM_MARGIN_DEG)
## doubles base, a dark flashlight cuts it to 60%, anything else leaves it. to_mob runs from the light to the mob.
static func notice_range_for(base: float, light_on: bool, light_dir: Vector2, to_mob: Vector2) -> float:
	if not light_on:
		return base * DARK_NOTICE_MULT
	var cone := deg_to_rad(Flashlight.HALF_ANGLE_DEG + BEAM_MARGIN_DEG)
	if to_mob.length_squared() > 0.0 and absf(light_dir.angle_to(to_mob)) <= cone:
		return base * BEAM_NOTICE_MULT
	return base


## Notice range toward the current target, after its flashlight.
func _notice_px() -> float:
	if not _target_alive():
		return notice_range * _stir_notice_mult()
	return _notice_px_for(target)


## Notice range toward one candidate, after its flashlight.
func _notice_px_for(p: Player) -> float:
	var light_at := p.global_position + p.shoulder_local()
	return notice_range_for(notice_range, p.flashlight_on, Vector2.from_angle(p.aim_angle), eye_global() - light_at) \
		* _stir_notice_mult()


## L13: the on-edge notice bonus, on top of the flashlight rule; the exported notice_range is never edited.
func _stir_notice_mult() -> float:
	return STIR_NOTICE_MULT if stirred else 1.0


func _sees_target(range_px: float) -> bool:
	if not _target_alive():
		return false
	return _sees_from(eye_global(), range_px)


func _sees_from(eye: Vector2, range_px: float, who: Player = null) -> bool:
	var space := get_world_2d().direct_space_state
	for t in _target_points(who):
		if eye.distance_to(t) > range_px:
			continue
		var q := PhysicsRayQueryParameters2D.create(eye, t, MASK_WORLD)
		if space.intersect_ray(q).is_empty():
			return true
	return false


func _face_target() -> void:
	var dx := target.global_position.x - global_position.x
	if absf(dx) > 0.5:
		facing = signf(dx)


## True when the mob standing at x cannot step further in dir: a wall ahead,
## or no floor under the next step (a ledge).
func _blocked(x: float, dir: float) -> bool:
	for h in [4.0, body_size.y / 2.0, body_size.y - 4.0]:
		if _wall_ahead(x, dir, h):
			return true
	var reach := x + dir * (body_size.x / 2.0 + 2.0)
	var y := global_position.y
	var floor_q := PhysicsRayQueryParameters2D.create(Vector2(reach, y - 2.0), Vector2(reach, y + 8.0), MASK_FLOOR, [get_rid()])
	return get_world_2d().direct_space_state.intersect_ray(floor_q).is_empty()


## True when a solid tile is just ahead (in dir) of the mob standing at x, h px above its feet.
func _wall_ahead(x: float, dir: float, h: float) -> bool:
	var y := global_position.y
	var reach := x + dir * (body_size.x / 2.0 + 2.0)
	var wall := PhysicsRayQueryParameters2D.create(Vector2(x, y - h), Vector2(reach, y - h), MASK_WORLD, [get_rid()])
	return not get_world_2d().direct_space_state.intersect_ray(wall).is_empty()


## When a closed door is what blocks it in dir and it can open doors, opens it (#45) and returns true.
func _open_door_ahead(dir: float) -> bool:
	if not can_open_doors:
		return false
	var y := global_position.y - body_size.y / 2.0
	var reach := global_position.x + dir * (body_size.x / 2.0 + 2.0)
	var q := PhysicsRayQueryParameters2D.create(Vector2(global_position.x, y), Vector2(reach, y), MASK_WORLD, [get_rid()])
	var door := get_world_2d().direct_space_state.intersect_ray(q).get("collider") as Door
	if door == null:
		return false
	door.open(self)
	return true


## Nearest x along the floor in dir from which the target is out of sight, or NAN.
func _find_cover(dir: float) -> float:
	if not _target_alive():
		return NAN
	var x := global_position.x
	var travelled := 0.0
	while travelled < cover_search:
		if _blocked(x, dir):
			return NAN
		x += dir * COVER_STEP
		travelled += COVER_STEP
		if not _sees_from(Vector2(x, global_position.y) + eye_offset, INF):
			return x
	return NAN


## Where a shot from `origin` is aimed: the target's body centre, or its shoulder when the world is in the way of the
## centre (only its head shows, e.g. on a ladder in a hatch).
func _aim_point(origin: Vector2) -> Vector2:
	var centre := target.global_position + Vector2(0, -14)
	var q := PhysicsRayQueryParameters2D.create(origin, centre, MASK_WORLD)
	if get_world_2d().direct_space_state.intersect_ray(q).is_empty():
		return centre
	return target.global_position + target.shoulder_local()


func _shoot() -> void:
	var origin := global_position + SHOULDER
	var aim := (_aim_point(origin) - origin).angle()
	var dir := Vector2.from_angle(aim + deg_to_rad(randf_range(-spread_deg, spread_deg)))
	var muzzle := origin + dir * MUZZLE_DISTANCE
	var b := Projectile.new()
	b.hit_mask = BULLET_MASK
	b.shooter = self
	b.color = Color(1.0, 0.45, 0.35)
	b.setup(origin, muzzle, dir * bullet_speed, bullet_damage, [get_rid()])
	get_parent().add_child(b)
	Sfx.play_at(&"shot", muzzle)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-14, -6, 28, 6), Color(0.35, 0.18, 0.18))
		draw_rect(Rect2(8 * facing - 3, -7, 6, 5), Color(0.5, 0.3, 0.28))
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var col := Color.WHITE if _flash > 0.0 else Color(0.62, 0.22, 0.26)
	draw_rect(Rect2(Vector2(-6, -30) + off, SIZE), col)
	# visor faces the way it looks; amber on patrol, red once it has noticed you
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(0 if facing > 0 else -5, -25) + off, Vector2(5, 3)), eye_col)
	draw_rect(Rect2(Vector2(0 if facing > 0 else -9, -20) + off, Vector2(9, 3)), Color(0.25, 0.25, 0.28))
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-8, -36, 16, 2), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-8, -36, 16.0 * pct, 2), Color(0.3, 0.9, 0.4))
