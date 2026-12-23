class_name Crawler
extends Mob
## Crawler (#43): a fast, low melee mob. It shares the gunner's patrol, notice (sight ray, 0.2 s reaction) and death
## from Mob, and overrides the fight: it rushes the player along its floor, hops up 1-tile steps, and lunges in contact
## range; while rushing it also drops down ledges of at most 1 tile (patrolling, it turns at every ledge). It never retreats. Its body drops creature loot (LootTable.CRAWLER), never a gun.
## Simulation only; the skitter and screech are positional world sounds (Sfx.play_at, muffled through the fog).

const CRAWLER_SIZE := Vector2(16, 14) # fits a 1-tile (16 px) gap, like a crouched player
const CRAWLER_EYE := Vector2(0, -8)
const SKITTER_INTERVAL := 0.25
## A wall ahead counts as a hoppable step when it is clear this high (1 tile + 2 px) and at the body's height above that.
const STEP_CLEAR := 18.0
const COLOR := Color(0.55, 0.74, 0.2) # sickly green

## Swarm variant (#188): a pack of small, fast, low-HP crawlers (tunable). Stats apply through make_swarm_member.
const SWARM_HP := 8.0
const SWARM_SPEED_MULT := 1.5 # of the crawler's patrol and rush speed
const SWARM_BITE := 4.0 # lunge damage
const SWARM_ALERT_RADIUS := 160.0 # the first member to notice alerts packmates this close
const SWARM_SIZE := Vector2(12, 10) # a 12x10 body (the crawler's is 16x14)
const SWARM_XP := 3 # a quarter of a crawler's 10, so a pack of 5-8 is worth about two crawlers
const SWARM_LOOT_BODIES := 1 # members per pack that drop the crawler loot body; the rest drop nothing
const SWARM_COLOR := Color(0.8, 0.72, 0.2) # yellower than the big ones

@export_group("Rush")
@export var rush_speed := 110.0
## Upward speed of the hop onto a 1-tile step (clears about 28 px, never 2 tiles).
@export var step_jump_speed := 230.0

@export_group("Lunge")
## Horizontal distance to the target at which it lunges.
@export var lunge_range := 20.0
@export var lunge_speed := 200.0
@export var lunge_hop := 120.0
@export var lunge_time := 0.25
@export var lunge_damage := 15.0
@export var lunge_cooldown := 0.8
## Its bite reaches this far above or below its own height.
@export var bite_margin := 8.0

var _lunge_left := 0.0
var _lunge_hit := false
var _lunge_cd := 0.0
var _skitter := 0.0
## Swarm variant (#188): true for a swarm member; `pack` is the shared array of its swarm's members (same Array in each).
var is_swarm := false
var pack: Array = []
var _pack_alerted := false # entering FIGHT through a packmate's alert: no screech of its own


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Crawler"


func xp_reward() -> int:
	return SWARM_XP if is_swarm else 10


func _init() -> void:
	body_size = CRAWLER_SIZE
	eye_offset = CRAWLER_EYE
	max_hp = 30.0
	patrol_speed *= 1.6
	reaction_time = 0.2
	retreat_hp_fraction = 0.0 # fights to the death
	can_open_doors = false # #45: it turns back at a closed door


## Turns this crawler into a swarm member (#188): small variant stats, sharing `members` as its pack. Call before it
## enters the tree (or at least before its first physics tick) so HP starts full.
func make_swarm_member(members: Array) -> void:
	is_swarm = true
	pack = members
	max_hp = SWARM_HP
	hp = SWARM_HP
	patrol_speed *= SWARM_SPEED_MULT
	rush_speed *= SWARM_SPEED_MULT
	lunge_damage = SWARM_BITE
	body_size = SWARM_SIZE
	var shape_node := get_node_or_null("CollisionShape2D") as CollisionShape2D
	if shape_node != null: # the scene's shape resource is shared by every crawler, so give this one its own
		var box := RectangleShape2D.new()
		box.size = SWARM_SIZE
		shape_node.shape = box
		shape_node.position = Vector2(0, -SWARM_SIZE.y / 2.0)


## Spawns one swarm (#188): `count` small crawlers around the marker's `feet`, all in one shared pack, hunting `target`.
## Positions are a fixed deterministic spread inside the marker's tile; loot seeds are index_base + i off `level_loot_seed`.
static func spawn_swarm(scene: PackedScene, parent: Node, feet: Vector2, count: int, target: Player, level_loot_seed: int, index_base: int) -> Array[Crawler]:
	var members: Array = []
	var out: Array[Crawler] = []
	for i in count:
		var c: Crawler = scene.instantiate()
		c.make_swarm_member(members)
		c.loot_seed = LootTable.seed_for(level_loot_seed, index_base + i)
		parent.add_child(c)
		c.global_position = feet + Vector2((float(i % 4) - 1.5) * 4.0, 0.0)
		c.add_target(target)
		members.append(c)
		out.append(c)
	return out


## Pack alert (#188): the first member to notice calls this. Every living, unaware packmate within SWARM_ALERT_RADIUS
## goes straight to FIGHT; members further away keep patrolling. Not chained, so it never spreads past the radius.
func _alert_pack() -> void:
	if not is_swarm or _pack_alerted:
		return
	for m in pack:
		var o := m as Crawler
		if o == null or o == self or not is_instance_valid(o) or o.state == State.DEAD:
			continue
		if (o.state == State.PATROL or o.state == State.ALERT) and o.global_position.distance_to(global_position) <= SWARM_ALERT_RADIUS:
			o._pack_alerted = true
			if _target_alive() and o.targets.has(target):
				o.target = target # the packmate fights who the alerter does (#263)
			o._face_target()
			o._enter_fight()
			o._pack_alerted = false


## A crawler's fog sample points (a swarm member's too) were it standing at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -7), p + Vector2(0, -13),
		p + Vector2(-7, -6), p + Vector2(7, -6)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


func _physics_process(delta: float) -> void:
	super(delta)
	_skitter = maxf(_skitter - delta, 0.0)
	if state != State.DEAD and is_on_floor() and absf(velocity.x) > 1.0 and _skitter <= 0.0:
		Sfx.play_at(&"crawler_skitter", centre_global())
		_skitter = SKITTER_INTERVAL


## Dying outright (a one-hit kill skips _enter_fight) alerts the pack too, with the same radius rule.
func _die() -> void:
	super()
	_alert_pack()


func melee_reach() -> float:
	return body_size.y + bite_margin


func _busy() -> bool:
	return _lunge_left > 0.0


## Walking home (#775) it hops 1-tile steps and drops down 1-tile ledges, as when rushing.
func _step_home(dir: float) -> bool:
	if is_on_floor() and _blocked(global_position.x, dir) and not _can_step_down(dir):
		if not _can_step_up(dir):
			return false
		velocity.y = -step_jump_speed
	velocity.x = dir * patrol_speed
	return true


func _enter_fight() -> void:
	super()
	if not _pack_alerted:
		Sfx.play_at(&"crawler_screech", centre_global())
		_alert_pack()


func _fight(delta: float) -> void:
	_lunge_cd = maxf(_lunge_cd - delta, 0.0)
	if _lunge_left > 0.0:
		_lunge_left -= delta
		if not _lunge_hit and _target_alive() and (_overlaps_target() or _bites_camper()):
			_lunge_hit = true # once per lunge
			target.take_damage(lunge_damage, Vector2(facing, 0.0), centre_global(), self)
		return # the hop carries it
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
	var close := absf(d.x) <= lunge_range and absf(d.y) < melee_reach()
	if close and is_on_floor():
		if _lunge_cd <= 0.0:
			_lunge()
		else:
			velocity.x = 0.0 # wait out the cooldown in contact range
		return
	if not is_on_floor():
		velocity.x = facing * rush_speed
		return
	if not _blocked(global_position.x, facing) or _can_step_down(facing):
		velocity.x = facing * rush_speed
	elif _can_step_up(facing):
		velocity.x = facing * rush_speed
		velocity.y = -step_jump_speed
	else:
		velocity.x = 0.0 # a ledge over a tile deep, or a wall over a tile tall: it stops


func _lunge() -> void:
	velocity.x = facing * lunge_speed
	velocity.y = -lunge_hop
	_lunge_left = lunge_time
	_lunge_hit = false
	_lunge_cd = lunge_cooldown


## A wall ahead whose top is within one tile: blocked low, clear from STEP_CLEAR up to a body's height above it.
func _can_step_up(dir: float) -> bool:
	var x := global_position.x
	if not _wall_ahead(x, dir, 4.0):
		return false
	return not _wall_ahead(x, dir, STEP_CLEAR) and not _wall_ahead(x, dir, STEP_CLEAR + body_size.y - 2.0)


## A ledge ahead with floor no more than one tile below it (and no wall): safe to drop down while rushing.
func _can_step_down(dir: float) -> bool:
	var x := global_position.x
	for h in [4.0, body_size.y / 2.0, body_size.y - 4.0]:
		if _wall_ahead(x, dir, h):
			return false
	var reach := x + dir * (body_size.x / 2.0 + 2.0)
	var y := global_position.y
	var q := PhysicsRayQueryParameters2D.create(Vector2(reach, y - 2.0), Vector2(reach, y + STEP_CLEAR), MASK_FLOOR, [get_rid()])
	return not get_world_2d().direct_space_state.intersect_ray(q).is_empty()


## True when its body overlaps the target's (a physics shape query on the player layer).
func _overlaps_target() -> bool:
	var shape_node := get_node("CollisionShape2D") as CollisionShape2D
	var q := PhysicsShapeQueryParameters2D.new()
	q.shape = shape_node.shape
	q.transform = shape_node.global_transform
	q.collision_mask = Layers.PLAYER
	q.exclude = [get_rid()]
	for hit in get_world_2d().direct_space_state.intersect_shape(q, 4):
		if hit.collider == target:
			return true
	return false


## A lunge bites a ladder camper anywhere inside its reach (#775): the hop alone tops out a little short of it.
func _bites_camper() -> bool:
	var d := target.global_position - global_position
	return target.is_ladder_camper() and absf(d.y) < melee_reach() \
			and absf(d.x) <= (body_size.x + Player.STAND_SIZE.x) / 2.0


## A swarm member drops the body only when it is among the pack's first SWARM_LOOT_BODIES (spawn order); others drop none.
func _make_body() -> LootContainer:
	if is_swarm and pack.find(self) >= SWARM_LOOT_BODIES:
		return null
	return LootContainer.crawler_body(loot_seed)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if is_swarm:
		draw_set_transform(Vector2.ZERO, 0.0, Vector2(0.75, 0.75)) # same art, scaled to the small body
	if state == State.DEAD:
		draw_rect(Rect2(-8, -4, 16, 4), COLOR.darkened(0.55))
		draw_line(Vector2(-6, -1), Vector2(-10, 0), COLOR.darkened(0.4), 1.0)
		draw_line(Vector2(6, -1), Vector2(10, 0), COLOR.darkened(0.4), 1.0)
		return
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	var col := Color.WHITE if _flash > 0.0 else (SWARM_COLOR if is_swarm else COLOR)
	# legs: three pairs, splayed to the floor
	for lx in [-6.0, 0.0, 6.0]:
		draw_line(Vector2(lx, -5) + off, Vector2(lx - 2, 0) + off, COLOR.darkened(0.3), 1.0)
		draw_line(Vector2(lx, -5) + off, Vector2(lx + 2, 0) + off, COLOR.darkened(0.3), 1.0)
	draw_rect(Rect2(Vector2(-8, -13) + off, Vector2(16, 8)), col)
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.2, 0.15)
	draw_rect(Rect2(Vector2(4 if facing > 0 else -6, -11) + off, Vector2(2, 2)), eye_col)
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-8, -17, 16, 2), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-8, -17, 16.0 * pct, 2), Color(0.3, 0.9, 0.4))
