class_name Scavenger
extends Mob
## Scavenger (#106): an armed human raider, the second faction. It shares the gunner's patrol, notice
## (notice_range_for) and death from Mob, and fights with a real gun (a pistol or SMG from GunRegistry: its magazine,
## reload time and the player's projectiles): it takes cover, peeks out to fire a burst, ducks back, retreats to
## reload, and flees once below 25% HP when it has room to run. It hears footsteps and gunfire. In a dark raid it
## carries a flashlight cone, a separate light node so you spot it by its light even when the fog hides its body.
## Its body drops the gun it used (worn), ammo and one roll from LootTable.SCAV.
## Simulation only: cover, peeks, ammo and loot are decided here; the light and Sfx only present it.
## Cover comes from the tile map: a short walk along its floor to an air cell next to a solid tile where solid
## tiles block every line from its eye to the player.

## In FIGHT: TO_COVER walks to the cover spot, HOLD waits there, PEEK steps out to a spot with sight and fires a
## burst, RELOAD backs away from the player while the magazine refills.
enum Tactic { TO_COVER, HOLD, PEEK, RELOAD }

const COLOR := Color(0.62, 0.55, 0.38) # patched tan coveralls
const PIRATE_COLOR := Color(0.62, 0.3, 0.3) # a boarder (#161): the same raider in red
## How far (tiles) along its floor it looks for cover, and how far it steps out to peek.
const COVER_TILES := 10
const PEEK_TILES := 4
## Sample step (px) of the tile sight line.
const SIGHT_STEP := 4.0
## Its gun hits softer and slower than in the player's hands.
const DAMAGE_MULT := 0.6
const SPEED_MULT := 0.6
const SPREAD_MIN_DEG := 3.0
## Reloading takes this many times the gun's reload time.
const RELOAD_MULT := 1.5
## Spare magazines it starts with.
const SPARE_MAGS := 2
## Hearing: a gunshot within GUNFIRE_RANGE; footsteps use the shared Mob rule (#131).
const GUNFIRE_RANGE := 480.0

## Gun it carries (&"pistol" or &"smg"); empty = rolled from loot_seed at _ready.
@export var gun_id: StringName = &""
@export var cover_hold := 0.7
## Gives up a peek that finds no shot after this long.
@export var peek_time := 1.5
@export var peek_speed := 60.0
@export var flee_speed := 90.0
@export var flee_time := 5.0

## The level whose tiles it reads for cover; found as its sibling "Level" when not set.
var level: Level
var gun: GunDef
## A boarder from a pirate ship (#161): only changes the tint and the kill label.
var pirate := false
## Rounds in the magazine, and spare rounds.
var rounds := 0
var reserve := 0
var tactic := Tactic.TO_COVER

var _goal_x := NAN
var _timer := 0.0
var _light: PointLight2D
var _light_holder: Node2D

static var _cone_tex: Texture2D


func _init() -> void:
	retreat_hp_fraction = 0.25
	reaction_time = 0.35


func _ready() -> void:
	super()
	if gun_id == &"":
		gun_id = LootTable.scav_gun(loot_seed)
	gun = GunRegistry.get_def(gun_id)
	rounds = gun.magazine_size
	reserve = gun.magazine_size * SPARE_MAGS
	bullet_damage = gun.damage * DAMAGE_MULT
	bullet_speed = gun.bullet_speed * SPEED_MULT
	spread_deg = maxf(gun.spread_deg * 2.0, SPREAD_MIN_DEG)
	burst_count = 4 if gun.auto else 2
	burst_interval = maxf(1.0 / gun.fire_rate, 0.1 if gun.auto else 0.3)
	_attach_light.call_deferred()


func _exit_tree() -> void:
	if is_instance_valid(_light_holder):
		_light_holder.queue_free()


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Pirate" if pirate else "Scavenger"


func xp_reward() -> int:
	return 30


## Its flashlight (dark raids only), or null.
func flashlight() -> PointLight2D:
	return _light if is_instance_valid(_light) else null


func _physics_process(delta: float) -> void:
	_listen_gunfire()
	super(delta)
	_sync_light()


# --- hearing --------------------------------------------------------------------

func _gunfire_range() -> float:
	return GUNFIRE_RANGE


# --- fight ----------------------------------------------------------------------

## L13: on edge it is quicker to notice, but patrols no faster.
func _stir_patrol_mult() -> float:
	return 1.0


func _enter_fight() -> void:
	super()
	_take_cover()


func _take_cover() -> void:
	var spot := cover_spot()
	if spot == Vector2.INF:
		_start_peek() # nowhere to hide: fight from the open
		return
	_goal_x = spot.x
	tactic = Tactic.TO_COVER


func _start_peek() -> void:
	tactic = Tactic.PEEK
	_timer = peek_time
	_burst_left = 0
	_goal_x = _peek_x()
	if is_nan(_goal_x) and _target_alive():
		_goal_x = target.global_position.x # no spot with sight nearby: close in


func _start_reload() -> void:
	tactic = Tactic.RELOAD
	_timer = gun.reload_time * RELOAD_MULT
	var away := -facing
	if _target_alive() and absf(target.global_position.x - global_position.x) > 0.5:
		away = -signf(target.global_position.x - global_position.x)
	var spot := cover_spot(away)
	_goal_x = spot.x if spot != Vector2.INF else _farthest_x(away)


func _fight(delta: float) -> void:
	if not _target_alive() and not _repick():
		velocity.x = 0.0
		state = State.PATROL
		return
	var seen := _sees_target(fight_range)
	_cooldown -= delta
	match tactic:
		Tactic.RELOAD:
			_walk_to(_goal_x, retreat_speed)
			_timer -= delta
			if _timer <= 0.0:
				var take := mini(gun.magazine_size, reserve)
				rounds = take
				reserve -= take
				_take_cover()
		Tactic.TO_COVER:
			if _walk_to(_goal_x, retreat_speed):
				tactic = Tactic.HOLD
				_timer = cover_hold
		Tactic.HOLD:
			velocity.x = 0.0
			_face_target()
			_timer -= delta
			if _timer <= 0.0:
				_start_peek()
		Tactic.PEEK:
			_peek(delta, seen)


func _peek(delta: float, seen: bool) -> void:
	if not seen:
		_walk_to(_goal_x, peek_speed)
		_timer -= delta
		_unseen += delta
		if _unseen >= lose_sight_time and not _repick():
			velocity.x = 0.0
			state = State.PATROL
		elif _timer <= 0.0:
			_take_cover()
		return
	velocity.x = 0.0
	_face_target()
	if _unseen > 0.0:
		_cooldown = maxf(_cooldown, draw_time) # aims after stepping out
	_unseen = 0.0
	if _cooldown > 0.0:
		return
	if rounds <= 0:
		_start_reload()
		return
	if _burst_left <= 0:
		_burst_left = burst_count
	_shoot()
	rounds -= 1
	_burst_left -= 1
	if rounds <= 0:
		_burst_left = 0
		if reserve > 0:
			_start_reload()
		else:
			_retreated = false
			_enter_retreat() # out of ammo: run
		return
	if _burst_left > 0:
		_cooldown = burst_interval
	else:
		_cooldown = burst_cooldown
		_take_cover() # ducks back after a burst


## Walks toward x on its floor; true once there (or when a wall or ledge stops it).
func _walk_to(x: float, speed: float) -> bool:
	if is_nan(x) or absf(x - global_position.x) < 2.0:
		velocity.x = 0.0
		return true
	var dir := signf(x - global_position.x)
	facing = dir
	if is_on_floor() and _blocked(global_position.x, dir):
		velocity.x = 0.0
		return true
	velocity.x = dir * speed
	return false


func _shoot() -> void:
	var origin := global_position + SHOULDER
	var aim := (_aim_point(origin) - origin).angle()
	var dir := Vector2.from_angle(aim + deg_to_rad(randf_range(-spread_deg, spread_deg)))
	var muzzle := origin + dir * MUZZLE_DISTANCE
	var b := Projectile.new() # the player's projectile, aimed at the player
	b.hit_mask = BULLET_MASK
	b.shooter = self
	b.setup(origin, muzzle, dir * bullet_speed, bullet_damage, [get_rid()])
	get_parent().add_child(b)
	Sfx.play_at(&"shot", muzzle)


# --- fleeing --------------------------------------------------------------------

## Below 25% HP it flees away from the player for flee_time, once, if it has room to run; cornered, it fights on.
func _enter_retreat() -> void:
	_retreated = true
	var away := -facing
	if _target_alive() and absf(target.global_position.x - global_position.x) > 0.5:
		away = -signf(target.global_position.x - global_position.x)
	if _blocked(global_position.x, away):
		if state != State.FIGHT:
			_enter_fight()
		return
	state = State.RETREAT
	facing = away
	_retreat_left = flee_time


func _retreat(delta: float) -> void:
	_retreat_left -= delta
	if _retreat_left <= 0.0:
		_enter_fight()
		return
	velocity.x = 0.0 if is_on_floor() and _blocked(global_position.x, facing) else facing * flee_speed


# --- cover from the tile map ------------------------------------------------------

## The nearest cover spot (feet position) it can walk to along its floor within COVER_TILES: an air cell next to a
## solid tile where solid tiles block its eye's view of the player. side (+1/-1) keeps it to one side; 0 = either.
## Vector2.INF when there is none (or no level or target).
func cover_spot(side := 0.0) -> Vector2:
	if _lv() == null or not _target_alive():
		return Vector2.INF
	var start := _standing_cell()
	var best := Vector2.INF
	var best_d := 1 << 20
	var best_far := -1.0
	for e in _walkable_cells(COVER_TILES):
		var c: Vector2i = e[0]
		var d: int = e[1]
		if side != 0.0 and float(c.x - start.x) * side < 0.0:
			continue
		if d > best_d or not _next_to_solid(c) or not _hidden_at(c):
			continue
		var feet := _feet(c)
		var far := feet.distance_to(target.global_position)
		if d < best_d or far > best_far:
			best = feet
			best_d = d
			best_far = far
	return best


## x of the nearest walkable spot within PEEK_TILES from which it sees the player, or NAN.
func _peek_x() -> float:
	if _lv() == null:
		return NAN
	var cells := _walkable_cells(PEEK_TILES)
	cells.sort_custom(func(a: Array, b: Array) -> bool: return a[1] < b[1])
	for e in cells:
		if not _hidden_at(e[0]):
			return _feet(e[0]).x
	return NAN


## The farthest spot in dir it can walk to within COVER_TILES.
func _farthest_x(dir: float) -> float:
	if _lv() == null:
		return global_position.x + dir * cover_search
	var out := global_position.x
	for e in _walkable_cells(COVER_TILES):
		var x := _feet(e[0]).x
		if (x - out) * dir > 0.0:
			out = x
	return out


func _lv() -> Level:
	if level == null or not is_instance_valid(level):
		level = get_parent().get_node_or_null("Level") as Level if get_parent() != null else null
	return level


func _cell(p: Vector2) -> Vector2i:
	return level.local_to_map(level.to_local(p))


func _standing_cell() -> Vector2i:
	return _cell(global_position + Vector2(0, -1))


func _feet(c: Vector2i) -> Vector2:
	return level.to_global(Vector2(c.x * Level.TILE + Level.TILE / 2.0, (c.y + 1) * Level.TILE))


func _solid(c: Vector2i) -> bool:
	return level.get_cell_source_id(c) != -1 and level.get_cell_atlas_coords(c) == Level.T_SOLID


func _has_floor(c: Vector2i) -> bool:
	var below := c + Vector2i.DOWN
	return level.get_cell_source_id(below) != -1 and level.get_cell_atlas_coords(below) != Level.T_LADDER


## Cells (with walking distance in tiles) it reaches along its floor: each step has a floor and room for its body.
func _walkable_cells(max_tiles: int) -> Array:
	var start := _standing_cell()
	var out: Array = [[start, 0]]
	for dir in [-1, 1]:
		for i in range(1, max_tiles + 1):
			var n := start + Vector2i(dir * i, 0)
			if _solid(n) or _solid(n + Vector2i.UP) or not _has_floor(n):
				break
			out.append([n, i])
	return out


## A solid tile touches its 2-tile body (sides, corners or right overhead; the floor does not count).
func _next_to_solid(c: Vector2i) -> bool:
	for dx in [-1, 0, 1]:
		for dy in [-2, -1, 0]:
			if dx == 0 and dy != -2:
				continue
			if _solid(c + Vector2i(dx, dy)):
				return true
	return false


## Solid tiles block every line from its eye standing at c to the player's sight points.
func _hidden_at(c: Vector2i) -> bool:
	var eye := _feet(c) + eye_offset
	for t in _target_points():
		if not _tiles_block(eye, t):
			return false
	return true


func _tiles_block(a: Vector2, b: Vector2) -> bool:
	var n := maxi(int(ceil(a.distance_to(b) / SIGHT_STEP)), 1)
	for i in range(1, n):
		if _solid(_cell(a.lerp(b, float(i) / n))):
			return true
	return false


# --- flashlight (presentation) ----------------------------------------------------

## A cone light in dark raids, added beside it (not under it) so the fog hiding its body leaves the light showing.
## It sits in a plain Node2D holder so the parent's own PointLight2D children stay the emergency lights.
func _attach_light() -> void:
	if _lv() == null or not level.dark or get_parent() == null or state == State.DEAD:
		return
	if _cone_tex == null:
		_cone_tex = Flashlight.cone_texture()
	_light_holder = Node2D.new()
	_light_holder.name = "ScavengerLight"
	_light = PointLight2D.new()
	_light.texture = _cone_tex
	_light.texture_scale = Flashlight.RANGE / (Flashlight.CONE_PX / 2.0)
	_light.color = Color(1.0, 0.92, 0.75)
	_light.energy = 1.0
	_light.shadow_enabled = true
	_light_holder.add_child(_light)
	get_parent().add_child(_light_holder)
	_sync_light()


func _sync_light() -> void:
	if not is_instance_valid(_light):
		return
	_light.enabled = state != State.DEAD
	_light.global_position = global_position + SHOULDER
	var aim := 0.0 if facing > 0.0 else PI
	if state == State.FIGHT and _target_alive() and _sees_target(fight_range):
		aim = (target.global_position + Vector2(0, -14) - _light.global_position).angle()
	_light.global_rotation = aim


func _die() -> void:
	super()
	_sync_light()


func _make_body() -> LootContainer:
	return LootContainer.scav_body(loot_seed, gun_id)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-14, -6, 28, 6), COLOR.darkened(0.45))
		draw_rect(Rect2(8 * facing - 3, -7, 6, 5), COLOR.darkened(0.2))
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var base := PIRATE_COLOR if pirate else COLOR
	var col := Color.WHITE if _flash > 0.0 else base
	draw_rect(Rect2(Vector2(-6, -30) + off, SIZE), col)
	draw_rect(Rect2(Vector2(-6, -30) + off, Vector2(12, 4)), base.darkened(0.35)) # hood
	# goggles: amber on patrol, red once it has noticed you
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(0 if facing > 0 else -5, -25) + off, Vector2(5, 2)), eye_col)
	var gun_len := 11.0 if gun != null and gun.auto else 7.0
	draw_rect(Rect2(Vector2(0 if facing > 0 else -gun_len, -20) + off, Vector2(gun_len, 3)), Color(0.2, 0.2, 0.22))
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-8, -36, 16, 2), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-8, -36, 16.0 * pct, 2), Color(0.3, 0.9, 0.4))
