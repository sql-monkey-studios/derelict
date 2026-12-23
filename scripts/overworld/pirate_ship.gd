class_name PirateShip
extends RefCounted
## One roaming pirate (#161): roams around its anchor, chases the player inside CHASE_RADIUS, fires within FIRE_RANGE and,
## when the player's shield is 0, stops firing and closes in to board (they aim to disable, not destroy; D11/D12).
## Pure simulation, no node: SpaceCombat owns the pirates and spawns their shots.

enum State { ROAM, CHASE, CLOSE_IN }

const SHIELD := 30.0
const HULL := 40.0
const SPEED := 110.0
const ACCEL := 200.0
const CLOSE_IN_SPEED := 240.0
const CLOSE_IN_ACCEL := 400.0
const ROAM_RADIUS := 400.0
const CHASE_RADIUS := 500.0
const LEASH_RADIUS := 750.0
const FIRE_RANGE := 260.0
const FIRE_COOLDOWN := 0.8
const DAMAGE := 8.0
const SHOT_SPEED := 260.0
const SHOT_LIFE := 1.1
const SPREAD_DEG := 4.0
## A chasing pirate holds this far off the player instead of ramming.
const STANDOFF := 120.0

var position := Vector2.ZERO
var velocity := Vector2.ZERO
var anchor := Vector2.ZERO
var state := State.ROAM
var cooldown := 0.0
var hull_state := ShipHull.new(SHIELD, HULL)
var bounds := Rect2(0, 0, Sector.SIZE.x, Sector.SIZE.y)
var _roam_target := Vector2.ZERO
var _has_target := false


func _init(p_pos := Vector2.ZERO, p_anchor := Vector2.ZERO) -> void:
	position = p_pos
	anchor = p_anchor


## One tick. `player_disabled` = the player's shield is 0: the pirate stops firing and closes in.
## Returns true on a tick that fires (SpaceCombat spawns the shot).
func think(delta: float, player_pos: Vector2, player_disabled: bool, rng: RandomNumberGenerator) -> bool:
	hull_state.step(delta)
	cooldown = maxf(0.0, cooldown - delta)
	if hull_state.is_stalled(): # a stalled pirate coasts: no thrust, no fire
		_move(delta)
		return false
	var hub := Sector.dock_by_id(Sector.HUB).position
	var safe := player_pos.distance_to(hub) < Sector.HUB_SAFE_RADIUS
	var dist := position.distance_to(player_pos)
	_update_state(dist, safe, player_disabled)
	var want := Vector2.ZERO
	var accel := ACCEL
	match state:
		State.ROAM:
			if not _has_target or position.distance_to(_roam_target) < 24.0:
				_roam_target = anchor + Vector2.from_angle(rng.randf() * TAU) * rng.randf() * ROAM_RADIUS
				_has_target = true
			want = (_roam_target - position).normalized() * SPEED * 0.6
		State.CHASE:
			if dist > STANDOFF:
				want = (player_pos - position).normalized() * SPEED
		State.CLOSE_IN:
			want = (player_pos - position).normalized() * CLOSE_IN_SPEED
			accel = CLOSE_IN_ACCEL
	velocity = velocity.move_toward(want, accel * delta)
	_move(delta)
	_keep_out_of_safe_zone(hub)
	if state == State.CHASE and not player_disabled and dist <= FIRE_RANGE and cooldown <= 0.0:
		cooldown = FIRE_COOLDOWN
		return true
	return false


## ROAM <-> CHASE by radius (500 in, 750 leash), never in the hub safe zone; CLOSE_IN while the player is disabled.
func _update_state(dist: float, safe: bool, disabled: bool) -> void:
	if safe or dist > LEASH_RADIUS:
		state = State.ROAM
	elif disabled:
		state = State.CLOSE_IN
	elif state != State.ROAM or dist <= CHASE_RADIUS:
		state = State.CHASE


func _move(delta: float) -> void:
	position += velocity * delta
	var c := Vector2(clampf(position.x, bounds.position.x, bounds.end.x), clampf(position.y, bounds.position.y, bounds.end.y))
	if c != position:
		position = c
		velocity = Vector2.ZERO


func _keep_out_of_safe_zone(hub: Vector2) -> void:
	var off := position - hub
	if off.length() < Sector.HUB_SAFE_RADIUS:
		position = hub + (off.normalized() if off.length() > 0.001 else Vector2.RIGHT) * Sector.HUB_SAFE_RADIUS
		velocity = Vector2.ZERO
