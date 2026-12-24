class_name Brute
extends Mob
## Brute (#189): a slow, armored mob that charges and breaks doors. It shares the gunner's patrol, notice, hearing,
## death and loot plumbing from Mob and overrides the fight. 250 HP, and its armor soaks `soak` (50%) of every bullet and
## melee hit and `blast_soak` (25%) of a grenade blast (Mob.take_damage / take_blast_damage). It walks slowly; within
## `charge_trigger` px of a seen target on its floor it winds up for `charge_windup` s (telegraphed: it rears red and
## roars), then runs straight along its floor at `charge_speed` for up to `charge_distance` px. Contact with the player
## deals `charge_damage` once and knocks them back; a charge that ends on a wall, a ledge or its full distance leaves it
## stunned for `stun_time`. A closed door in its way (on patrol, walking toward you or charging) is smashed with
## Door.break_open and it runs on; the captain's VaultDoor refuses to break, so the vault door is a wall to it. It never
## climbs, hops, drops down a ledge or retreats. Body: creature loot (LootTable.BRUTE). Simulation only: damage, door
## breaking and loot are decided here, never on a client; sounds are positional (Sfx.play_at).

const BRUTE_SIZE := Vector2(28, 32) # collision box, feet at the origin; drawn as a 2x2 tile (32x32) placeholder
const BRUTE_EYE := Vector2(0, -26)
const COLOR := Color(0.42, 0.3, 0.34)
const PLATE := Color(0.5, 0.52, 0.58)
const STEP_INTERVAL := 0.55
const DOOR_PROBE := 4.0
enum Action { IDLE, WINDUP, CHARGE, STUN }

@export_group("Charge")
## Horizontal distance to a seen target (on its floor) at which it starts a charge.
@export var charge_trigger := 220.0
@export var charge_windup := 0.5
@export var charge_speed := 260.0
@export var charge_distance := 200.0
@export var charge_damage := 35.0
## Horizontal speed given to the player on a hit (and a small hop).
@export var charge_knockback := 240.0
## Frames the push is held against input and friction (6 = 0.1 s, about 24 px before it decays).
@export var knockback_frames := 6
@export var knockback_hop := 120.0
## Stunned this long after a charge that missed or hit a wall.
@export var stun_time := 1.0
## Recovery after a charge that hit the player.
@export var hit_recover_time := 0.5
## Pause between the end of a stun and the next wind-up.
@export var charge_cooldown := 1.0

@export_group("Walk")
@export var walk_speed := 40.0

var action := Action.IDLE

var _action_left := 0.0
var _run_from := 0.0
var _charge_dir := 1.0
var _hit := false
var _cd := 0.0
var _step := 0.0


func _init() -> void:
	body_size = BRUTE_SIZE
	eye_offset = BRUTE_EYE
	max_hp = 250.0
	soak = 0.5
	blast_soak = 0.25
	patrol_speed *= 0.6
	reaction_time = 0.5
	fight_range = 300.0
	retreat_hp_fraction = 0.0 # fights to the death
	can_open_doors = false # it breaks them instead, see _open_door_ahead


## Name on the raid summary (#139).
func kill_label() -> String:
	return "Brute"


func xp_reward() -> int:
	return 60


## A brute's fog sample points were it standing at `p` (a client's MobPuppet reads them).
static func fog_points_at(p: Vector2) -> PackedVector2Array:
	return PackedVector2Array([p + Vector2(0, -1), p + Vector2(0, -16), p + Vector2(0, -30),
		p + Vector2(-12, -16), p + Vector2(12, -16)])


func fog_sample_points() -> PackedVector2Array:
	return fog_points_at(global_position)


## True during the charge's wind-up (the telegraph: the red rear-up and the roar).
func is_telegraphing() -> bool:
	return action == Action.WINDUP


func is_charging() -> bool:
	return action == Action.CHARGE


func is_stunned() -> bool:
	return action == Action.STUN


func melee_reach() -> float:
	return body_size.y


## The wind-up, the run and its recovery finish before it gives an unreachable target up.
func _busy() -> bool:
	return action != Action.IDLE


func _physics_process(delta: float) -> void:
	super(delta)
	_cd = maxf(_cd - delta, 0.0)
	_step = maxf(_step - delta, 0.0)
	if state != State.DEAD and is_on_floor() and absf(velocity.x) > 1.0 and _step <= 0.0:
		Sfx.play_at(&"boss_step", centre_global())
		_step = STEP_INTERVAL


## L13: on edge it is quicker to notice, but patrols no faster.
func _stir_patrol_mult() -> float:
	return 1.0


func _enter_fight() -> void:
	super()
	action = Action.IDLE


## A hit does not turn it while it winds up or charges: the charge keeps its locked direction (_charge_dir).
func take_damage(amount: float, dir: Vector2 = Vector2.ZERO, at: Vector2 = Vector2.ZERO, source: Node = null) -> void:
	var locked := action == Action.WINDUP or action == Action.CHARGE
	var keep := facing
	super(amount, dir, at, source)
	if locked and state != State.DEAD:
		facing = keep


func _die() -> void:
	action = Action.IDLE
	super()


func _fight(delta: float) -> void:
	match action:
		Action.WINDUP:
			velocity.x = 0.0
			_action_left -= delta
			if _action_left <= 0.0:
				_begin_run()
			return
		Action.CHARGE:
			_charge()
			return
		Action.STUN:
			velocity.x = 0.0
			_action_left -= delta
			if _action_left <= 0.0:
				action = Action.IDLE
				_cd = charge_cooldown # the cooldown runs from the end of the stun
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
	if not is_on_floor():
		velocity.x = 0.0
		return
	var d := target.global_position - global_position
	var same_floor := absf(d.y) < body_size.y + 8.0 and not out_of_reach(target) # never charges at what it cannot hit (#775)
	if seen and same_floor and absf(d.x) <= charge_trigger and _cd <= 0.0:
		start_charge()
		return
	if seen and same_floor and absf(d.x) <= body_size.x:
		velocity.x = 0.0 # in its face, waiting for the cooldown
		return
	if _open_door_ahead(facing):
		velocity.x = 0.0 # smashed; it walks on next frame
		return
	velocity.x = 0.0 if _blocked(global_position.x, facing) else facing * walk_speed


## Starts a charge now: the wind-up (it faces the target, or the way it looks with none), then the run. FIGHT calls it
## when a seen target is in range; it is public so a test or a script can force one.
func start_charge() -> void:
	action = Action.WINDUP
	_action_left = charge_windup
	velocity.x = 0.0
	if _target_alive():
		_face_target()
	_charge_dir = facing # the run is straight: the direction is locked now, a hit cannot turn it
	Sfx.play_at(&"boss_charge", centre_global())


func _begin_run() -> void:
	action = Action.CHARGE
	_run_from = global_position.x
	_hit = false


func _charge() -> void:
	var door := _door_ahead(_charge_dir)
	if door != null:
		if not door.break_open(self):
			_end_charge(stun_time) # the vault door: a wall
			return
	elif is_on_floor() and _blocked(global_position.x, _charge_dir):
		_end_charge(stun_time) # a wall or a ledge
		return
	facing = _charge_dir
	velocity.x = _charge_dir * charge_speed
	if not _hit and _target_alive():
		var d := target.global_position - global_position
		if absf(d.x) <= body_size.x / 2.0 + 8.0 and absf(d.y) < body_size.y:
			_hit = true # once per charge
			target.take_damage(charge_damage, Vector2(_charge_dir, 0.0), centre_global(), self)
			target.knockback(Vector2(_charge_dir * charge_knockback, -knockback_hop), knockback_frames)
			_end_charge(hit_recover_time)
			return
	if absf(global_position.x - _run_from) >= charge_distance:
		_end_charge(stun_time)


func _end_charge(stun: float) -> void:
	action = Action.STUN
	_action_left = stun
	velocity.x = 0.0
	if stun >= stun_time:
		Sfx.play_at(&"impact_wall", centre_global())


## The closed door right ahead of it in dir (a Door of any kind), or null.
func _door_ahead(dir: float) -> Door:
	var y := global_position.y - body_size.y / 2.0
	var reach := global_position.x + dir * (body_size.x / 2.0 + DOOR_PROBE)
	var q := PhysicsRayQueryParameters2D.create(Vector2(global_position.x, y), Vector2(reach, y), MASK_WORLD, [get_rid()])
	return get_world_2d().direct_space_state.intersect_ray(q).get("collider") as Door


## Mob's hook, used by patrol and the walk toward you: a brute breaks the closed door in dir (true), but a door that
## refuses (the vault door) is a wall, so it turns back like any mob.
func _open_door_ahead(dir: float) -> bool:
	var door := _door_ahead(dir)
	return door != null and door.break_open(self)


func _make_body() -> LootContainer:
	return LootContainer.brute_body(loot_seed)


# --- placeholder art ------------------------------------------------------------

func _draw() -> void:
	if state == State.DEAD:
		draw_rect(Rect2(-16, -9, 32, 9), COLOR.darkened(0.5))
		draw_rect(Rect2(-12, -12, 12, 4), PLATE.darkened(0.5))
		draw_rect(Rect2(10 * facing - 4, -9, 8, 6), COLOR.darkened(0.3))
		return
	var tele := action == Action.WINDUP
	var off := Vector2(randf_range(-_shake, _shake), 0.0)
	if tele:
		off.x += randf_range(-1.0, 1.0) # it trembles as it winds up
	var col := Color.WHITE if _flash > 0.0 else (Color(0.75, 0.2, 0.2) if tele else COLOR)
	if action == Action.STUN:
		col = col.darkened(0.25)
	var lean := 3.0 * facing if (tele or action == Action.CHARGE) else 0.0
	# legs
	draw_rect(Rect2(Vector2(-12, -8) + off, Vector2(9, 8)), col.darkened(0.3))
	draw_rect(Rect2(Vector2(3, -8) + off, Vector2(9, 8)), col.darkened(0.3))
	# torso, hunched toward the way it faces
	draw_rect(Rect2(Vector2(-16 + lean, -28) + off, Vector2(32, 21)), col)
	# armor plates: shoulders and back
	draw_rect(Rect2(Vector2(-16 + lean, -30) + off, Vector2(32, 5)), PLATE)
	draw_rect(Rect2(Vector2(-10 * facing - 4 + lean, -22) + off, Vector2(8, 11)), PLATE.darkened(0.2))
	# head, low and forward
	draw_rect(Rect2(Vector2((6 if facing > 0 else -16) + lean, -27) + off, Vector2(10, 9)), col.lightened(0.1))
	var eye_col := Color(1, 0.85, 0.2) if state == State.PATROL else Color(1, 0.15, 0.1)
	draw_rect(Rect2(Vector2((11 if facing > 0 else -13) + lean, -24) + off, Vector2(3, 3)), eye_col)
	if tele: # the telegraph: warning bars over its head
		draw_rect(Rect2(-12, -40, 24, 2), Color(1, 0.3, 0.2))
	var pct := clampf(hp / max_hp, 0.0, 1.0)
	draw_rect(Rect2(-12, -36, 24, 3), Color(0.15, 0.15, 0.15))
	draw_rect(Rect2(-12, -36, 24.0 * pct, 3), Color(0.3, 0.9, 0.4))
