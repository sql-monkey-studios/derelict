class_name Stalker
extends Mob
## The stalker (#141, epic #79): a rare, unkillable hunter that tracks by sound. Mostly dread, a few cheap ambushes.
## It is a Mob so every noise source reaches it through Mob.hear (grenades, doors; gunfire through its own shot
## listener, as the scavenger's; footsteps once #131 lands), but it runs its own state machine and never uses the
## gunner's sight: it does not see at all. It walks to the last heard spot, searches it, then drifts away and slips
## into the vents to another room. On reaching the player it lands one heavy hit (HIT_FRACTION of max HP, never a
## one-shot from full), then retreats out of sight and vents away for a cooldown before it hunts again.
## Damage only staggers it (knockback + flinch): no HP loss, no health bar, no death, no body, no XP.
## Spawn: about 1 raid in 8 (CHANCE), seeded from the level's layout seed, at most one, never in the start room;
## Debug.force_stalker (or `-- --stalker`) forces it in debug builds. Simulation only; StalkerDread presents it.

enum Mode { PROWL, HUNT, SEARCH, WINDUP, RETREAT, VENT }

const CHANCE := 1.0 / 8.0
const STALKER_SIZE := Vector2(14, 34)
const STALKER_EYE := Vector2(0, -28)
const COLOR := Color(0.16, 0.14, 0.18)
## The heavy hit: this share of the player's max HP. Below 1.0, so it never kills from full HP.
const HIT_FRACTION := 0.6
## Contact: it strikes when the player is this close (horizontal / vertical, feet to feet).
const STRIKE_REACH := Vector2(24, 32)
## A gunshot within this range is heard (gunfire is loud; the scavenger hears it at 480).
const GUNFIRE_RANGE := 560.0
## How far the player is taken to see for "out of sight" (no fog live, as in tests).
const PLAYER_SIGHT := 400.0
## A noise this far above or below it is on another storey: it vents there instead of walking.
const STOREY_DY := 40.0
## It never emerges from a vent this close to the player.
const MIN_EMERGE := 128.0
## A roam spot this far from the player counts as "far" when it drifts or retreats away.
const FAR_SPOT := 320.0

@export_group("Stalker")
@export var prowl_speed := 28.0
@export var hunt_speed := 62.0 # the player runs at 130: you can outrun it
@export var stalker_retreat_speed := 95.0
@export var search_time := 4.0
@export var drift_time := 5.0
## Seconds between roam relocations while it prowls with nothing heard.
@export var roam_time := 18.0
@export var windup_time := 0.3
@export var vent_time := 2.5
## After a hit it ignores every sound this long.
@export var hit_cooldown := 25.0
@export var max_retreat_time := 4.0
@export var stagger_time := 0.35
@export var knockback := 140.0

var mode := Mode.PROWL
## Floor spots it may vent to (Main passes Stalker.roam_spots(level)).
var spots: Array[Vector2] = []
## Seeds its own choices (Main passes the level's layout seed).
var seed_value := 0
## Seconds left before it hunts again after a hit.
var cooldown_left := 0.0
var goal := Vector2.ZERO

var _rng := RandomNumberGenerator.new()
var _mode_left := 0.0
var _stuck := 0.0
var _stagger := 0.0
var _vent_to := Vector2.ZERO
var _heard_while_venting := false
var _turn_left := 0.0


func _init() -> void:
	body_size = STALKER_SIZE
	eye_offset = STALKER_EYE
	max_hp = 1.0 # never read: it takes no damage
	can_open_doors = true


func _ready() -> void:
	super()
	_rng.seed = hash([seed_value, 141])
	_mode_left = roam_time


## Name on the raid summary (#139): it never dies, but it can be the killer.
func kill_label() -> String:
	return "Stalker"


func xp_reward() -> int:
	return 0


## The stalker's fog sample points were it standing at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -17), p + Vector2(0, -33),
		p + Vector2(-6, -17), p + Vector2(6, -17)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


# --- spawn (pure functions of the level) ------------------------------------------

## Whether a raid with this layout seed has a stalker: about 1 in 8.
static func rolls(layout_seed: int) -> bool:
	var r := RandomNumberGenerator.new()
	r.seed = hash([layout_seed, &"stalker"])
	return r.randf() < CHANCE


## The debug flag: Debug.force_stalker or `-- --stalker`, in debug builds only.
static func forced() -> bool:
	if not DebugGate.on():
		return false
	var tree := Engine.get_main_loop() as SceneTree
	var d: Node = tree.root.get_node_or_null(^"Debug") if tree != null else null
	if d != null and bool(d.get("force_stalker")):
		return true
	return OS.get_cmdline_user_args().has("--stalker")


## Pixel rect of the room (RoomChunk cell) holding the player's spawn.
static func start_room(level: Level) -> Rect2:
	var room := Vector2(RoomChunk.W, RoomChunk.H) * Level.TILE
	var cell := (level.player_spawn - Vector2(0, 1)) / room
	return Rect2(Vector2(floorf(cell.x), floorf(cell.y)) * room, room)


## Floor spots it may stand on: every mob, crawler, scavenger, spitter, brute and swarm spot outside the boss lair and the vault.
static func roam_spots(level: Level) -> Array[Vector2]:
	var out: Array[Vector2] = []
	for p in level.all_mob_spawns():
		var c: Vector2 = p - Vector2(0, 1)
		if not level.lair_rect.has_point(c) and not level.vault_rect.has_point(c):
			out.append(p)
	return out


## Where this raid's one stalker spawns, or null for none: the roll (or `force`), then a seeded roam spot outside
## the start room.
static func spawn_for(level: Level, force := false) -> Variant:
	if not force and not rolls(level.layout_seed):
		return null
	var start := start_room(level)
	var options: Array[Vector2] = []
	for p in roam_spots(level):
		if not start.has_point(p - Vector2(0, 1)):
			options.append(p)
	if options.is_empty():
		return null
	var r := RandomNumberGenerator.new()
	r.seed = hash([level.layout_seed, &"stalker_spot"])
	return options[r.randi() % options.size()]


## Damage of its one heavy hit against a player with this max HP.
static func heavy_hit(player_max_hp: float) -> float:
	return player_max_hp * HIT_FRACTION


# --- senses ---------------------------------------------------------------------

## A noise at `at` (Mob.hear's path: grenades, doors, gunfire). It walks there unless it is cooling down after a hit
## or retreating; while in a vent it remembers the noise for when it comes out.
func hear(at: Vector2) -> void:
	if cooldown_left > 0.0 or mode == Mode.RETREAT or mode == Mode.WINDUP:
		return
	_heard_at = at
	goal = at
	if mode == Mode.VENT:
		_heard_while_venting = true
		return
	_enter(Mode.HUNT)


## The stalker is outside the stay-on-edge rule (L13): it hunts by sound, never spots by sight and never calms down.
func stir() -> void:
	pass


func _stir_patrol_mult() -> float:
	return 1.0


## Unkillable: a hit only staggers it (knockback away from the shot and a flinch). Its HP never changes.
func take_damage(_amount: float, dir: Vector2 = Vector2.ZERO, _at: Vector2 = Vector2.ZERO, _source: Node = null) -> void:
	if mode == Mode.VENT:
		return
	_flash = 0.07
	_shake = 2.5
	_stagger = stagger_time
	var push := signf(dir.x) if absf(dir.x) > 0.01 else -facing
	velocity.x = push * knockback
	if is_on_floor():
		velocity.y = -60.0
	Sfx.play_at(&"eerie_thud", centre_global(), -4.0)
	if mode == Mode.WINDUP: # the flinch spoils the strike; it goes back to hunting the noise
		_enter(Mode.HUNT)


func is_staggered() -> bool:
	return _stagger > 0.0


## True while it is in the vents (hidden, no body).
func is_venting() -> bool:
	return mode == Mode.VENT


## Whether any avatar could see a point: the live fog's rule, or (no fog, as in tests) a clear ray within PLAYER_SIGHT.
func player_sees(p: Vector2) -> bool:
	if not targets.any(_live):
		return false
	if FogOfWar.hiding_active(self):
		return FogOfWar.point_in_sight(p, self)
	for c in targets:
		if not _live(c):
			continue
		var eye := c.global_position + c.shoulder_local()
		if eye.distance_to(p) > PLAYER_SIGHT:
			continue
		var q := PhysicsRayQueryParameters2D.create(eye, p, MASK_WORLD)
		if get_world_2d().direct_space_state.intersect_ray(q).is_empty():
			return true
	return false


func _gunfire_range() -> float:
	return GUNFIRE_RANGE


# --- loop -----------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	_listen_gunfire()
	_flash = maxf(_flash - delta, 0.0)
	_shake = move_toward(_shake, 0.0, 20.0 * delta)
	cooldown_left = maxf(cooldown_left - delta, 0.0)
	if mode == Mode.VENT:
		_vent(delta)
		queue_redraw()
		return
	if _stagger > 0.0:
		_stagger -= delta
		velocity.x = move_toward(velocity.x, 0.0, 500.0 * delta)
	else:
		match mode:
			Mode.PROWL:
				_prowl(delta)
			Mode.HUNT:
				_hunt(delta)
			Mode.SEARCH:
				_search(delta)
			Mode.WINDUP:
				_windup(delta)
			Mode.RETREAT:
				_retreat_away(delta)
		if mode in [Mode.PROWL, Mode.HUNT, Mode.SEARCH] and cooldown_left <= 0.0 and _in_reach():
			target = _avatar_in_reach() # the strike is aimed at the avatar in reach (#263)
			_enter(Mode.WINDUP)
	var g := gravity * (fall_gravity_mult if velocity.y > 0.0 else 1.0)
	velocity.y = minf(velocity.y + g * delta, max_fall_speed)
	move_and_slide()
	queue_redraw()


func _enter(m: Mode) -> void:
	mode = m
	_stuck = 0.0
	match m:
		Mode.PROWL:
			_mode_left = roam_time
		Mode.HUNT:
			_mode_left = 0.0
		Mode.SEARCH:
			_mode_left = search_time
			_turn_left = 1.0
			velocity.x = 0.0
		Mode.WINDUP:
			_mode_left = windup_time
			velocity.x = 0.0
			_face_target()
			Sfx.play_at(&"boss_growl", centre_global(), -2.0)
		Mode.RETREAT:
			_mode_left = max_retreat_time
			if _target_alive() and absf(target.global_position.x - global_position.x) > 0.5:
				facing = -signf(target.global_position.x - global_position.x)


## Wanders slowly; every roam_time (when the player can't see it) it vents to a far room.
func _prowl(delta: float) -> void:
	_walk(facing, prowl_speed, true)
	_mode_left -= delta
	if _mode_left <= 0.0:
		if not _vent_far():
			_mode_left = 1.0 # seen: try again shortly


## Walks to the last heard spot; on another storey it vents there; at the spot (or stuck) it searches.
func _hunt(delta: float) -> void:
	var dx := goal.x - global_position.x
	if absf(goal.y - global_position.y) > STOREY_DY and is_on_floor():
		if _vent_near(goal):
			return
	if absf(dx) < 6.0:
		_enter(Mode.SEARCH)
		return
	var moved := _walk(signf(dx), hunt_speed, false)
	_stuck = 0.0 if moved else _stuck + delta
	if _stuck > 1.5:
		_enter(Mode.SEARCH)


## Paces about the heard spot, then drifts away from it.
func _search(delta: float) -> void:
	_mode_left -= delta
	_turn_left -= delta
	if _turn_left <= 0.0:
		facing = -facing
		_turn_left = 1.0
	_walk(facing, prowl_speed, true)
	if _mode_left <= 0.0:
		facing = signf(global_position.x - goal.x) if absf(global_position.x - goal.x) > 0.5 else -facing
		_enter(Mode.PROWL)
		_mode_left = drift_time # drift away, then vent to another room


func _windup(delta: float) -> void:
	velocity.x = 0.0
	_mode_left -= delta
	if _mode_left > 0.0:
		return
	var victim := _avatar_in_reach(8.0)
	if victim != null:
		target = victim
		target.take_damage(heavy_hit(target.max_hp), Vector2(facing, 0.0), centre_global(), self)
		Sfx.play_at(&"boss_swipe", centre_global())
		cooldown_left = hit_cooldown
		_enter(Mode.RETREAT)
	else:
		_enter(Mode.SEARCH) # it missed: it lingers


## Runs from the player until out of sight (or the time runs out), then vents far away.
func _retreat_away(delta: float) -> void:
	_mode_left -= delta
	if not player_sees(centre_global()) or _mode_left <= 0.0:
		if _vent_far():
			return
	if not _walk(facing, stalker_retreat_speed, false) and is_on_floor():
		facing = -facing # cornered: the other way


func _vent(delta: float) -> void:
	velocity = Vector2.ZERO
	_mode_left -= delta
	if _mode_left > 0.0:
		return
	global_position = _vent_to
	collision_layer = Layers.ENEMY
	if _heard_while_venting and cooldown_left <= 0.0:
		_heard_while_venting = false
		_enter(Mode.HUNT)
	else:
		_heard_while_venting = false
		facing = 1.0 if _rng.randf() < 0.5 else -1.0
		_enter(Mode.PROWL)


func _start_vent(to: Vector2) -> void:
	mode = Mode.VENT
	_vent_to = to
	_mode_left = vent_time
	collision_layer = 0 # bullets pass; it is not there
	velocity = Vector2.ZERO


## Vents to a random far spot the player can't see; false when none (or the player sees it now).
func _vent_far() -> bool:
	if spots.is_empty() or player_sees(centre_global()):
		return false
	var options: Array[Vector2] = []
	var best := Vector2.INF
	var best_d := -1.0
	for p in spots:
		if _emerge_ok(p) and p.distance_to(global_position) > 64.0:
			var d := _player_dist(p)
			if d >= FAR_SPOT:
				options.append(p)
			if d > best_d:
				best_d = d
				best = p
	if not options.is_empty():
		_start_vent(options[_rng.randi() % options.size()])
		return true
	if best_d >= 0.0:
		_start_vent(best)
		return true
	return false


## Vents to the spot nearest a noise on another storey, when the player can't see it go or come out.
func _vent_near(at: Vector2) -> bool:
	if spots.is_empty() or player_sees(centre_global()):
		return false
	var best := Vector2.INF
	for p in spots:
		if _emerge_ok(p) and p.distance_to(at) < best.distance_to(at):
			best = p
	if best == Vector2.INF or absf(best.y - at.y) > STOREY_DY:
		return false
	_start_vent(best)
	return true


func _emerge_ok(p: Vector2) -> bool:
	return _player_dist(p) >= MIN_EMERGE and not player_sees(p + Vector2(0, -body_size.y / 2.0))


func _player_dist(p: Vector2) -> float:
	var best := INF
	for c in targets:
		if _live(c):
			best = minf(best, c.global_position.distance_to(p))
	return best


## The avatar a strike would land on (#263): the current target when live and in reach, else the nearest live
## candidate in reach, else null. Pure: it never changes `target`.
func _avatar_in_reach(extra := 0.0) -> Player:
	if _target_alive() and _within_reach(target, extra):
		return target
	var best: Player = null
	var best_d := INF
	for c in targets:
		if _live(c) and _within_reach(c, extra):
			var d := c.global_position.distance_to(global_position)
			if d < best_d:
				best = c
				best_d = d
	return best


func _in_reach(extra := 0.0) -> bool:
	return _avatar_in_reach(extra) != null


func _within_reach(p: Player, extra: float) -> bool:
	var d := p.global_position - global_position
	return absf(d.x) <= STRIKE_REACH.x + extra and absf(d.y) <= STRIKE_REACH.y


## Walks along its floor in dir; opens a closed door in the way; drops off a ledge when not `careful`.
## Turns at a wall or ledge when careful (prowling). Returns whether it is moving.
func _walk(dir: float, speed: float, careful: bool) -> bool:
	facing = dir
	if not is_on_floor():
		velocity.x = dir * speed
		return true
	if not _blocked(global_position.x, dir):
		velocity.x = dir * speed
		return true
	if _open_door_ahead(dir):
		velocity.x = 0.0
		return true # waits for the slide
	var wall := false
	for h in [4.0, body_size.y / 2.0, body_size.y - 4.0]:
		wall = wall or _wall_ahead(global_position.x, dir, h)
	if not wall and not careful:
		velocity.x = dir * speed # a ledge: it drops
		return true
	if careful:
		facing = -dir
	velocity.x = 0.0
	return false


# --- placeholder art ------------------------------------------------------------

## A tall, stooped shadow with two pale pinprick eyes. No health bar: it has none.
func _draw() -> void:
	if mode == Mode.VENT:
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var col := Color(0.8, 0.8, 0.85) if _flash > 0.0 else COLOR
	draw_rect(Rect2(Vector2(-7, -34) + off, STALKER_SIZE), col)
	draw_rect(Rect2(Vector2(3 * facing - 4, -38) + off, Vector2(8, 6)), col) # the stooped head, leaning ahead
	for lx in [-5.0, 4.0]: # long arms
		draw_rect(Rect2(Vector2(lx, -26) + off, Vector2(1, 22)), col.lightened(0.08))
	var eye_col := Color(1, 0.25, 0.2) if mode in [Mode.HUNT, Mode.WINDUP] else Color(0.85, 0.9, 1.0, 0.8)
	var ex := 3.0 * facing
	draw_rect(Rect2(Vector2(ex - 2, -36) + off, Vector2(1, 1)), eye_col)
	draw_rect(Rect2(Vector2(ex + 1, -36) + off, Vector2(1, 1)), eye_col)
