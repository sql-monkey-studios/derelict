class_name SpaceCombat
extends Node
## Ship combat in the overworld (#161): owns the pirates and their shots, resolves hits both ways and decides the one
## outcome (boarded or ship lost). No input, no drawing: SpaceMap draws it and reacts to the signals; a server can own it.

signal boarded(boarders: int, seed_value: int)
signal ship_lost

enum Outcome { NONE, BOARDED, SHIP_LOST }

const SHIP_RADIUS := 8.0
const BOARD_RANGE := 20.0
const SPAWN_RING := 300.0
const MIN_PLAYER_DISTANCE := 900.0
## Test hook: -1 rolls 1-3 pirates; 0 or more fixes the count for every SpaceCombat (so overworld tests stay deterministic).
static var test_spawn_count := -1

var ship: ShipState
var rng: RandomNumberGenerator
var pirates: Array[PirateShip] = []
## Pirate shots: {pos: Vector2, vel: Vector2, damage: float, life: float}.
var shots: Array[Dictionary] = []
var outcome := Outcome.NONE
var paused := false
var spawn_count_override := -1


func setup(p_ship: ShipState, p_rng: RandomNumberGenerator) -> void:
	ship = p_ship
	rng = p_rng


## Places 1-3 pirates at the sector's anchors, away from the player: anchors under 900 px from the player are skipped
## unless that leaves none (then the farthest is used), each pirate on a 300 px ring at the point farthest from the player.
func spawn_pirates(player_pos: Vector2) -> void:
	pirates.clear()
	var count := spawn_count_override if spawn_count_override >= 0 else (test_spawn_count if test_spawn_count >= 0 else rng.randi_range(1, 3))
	if count <= 0:
		return
	var far: Array[Vector2] = []
	var best := Vector2.ZERO
	var best_d := -1.0
	for a in Sector.pirate_anchors():
		var d := a.distance_to(player_pos)
		if d >= MIN_PLAYER_DISTANCE:
			far.append(a)
		if d > best_d:
			best_d = d
			best = a
	if far.is_empty():
		far.append(best)
	for i in range(far.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t := far[i]
		far[i] = far[j]
		far[j] = t
	for i in mini(count, far.size()):
		var anchor := far[i]
		var away := anchor - player_pos
		var dir := away.normalized() if away.length() > 0.001 else Vector2.UP
		var at := anchor + dir * SPAWN_RING
		at = Vector2(clampf(at.x, 16.0, Sector.SIZE.x - 16.0), clampf(at.y, 16.0, Sector.SIZE.y - 16.0))
		pirates.append(PirateShip.new(at, anchor))


## False while the player's engines are stalled or an outcome is latched (SpaceMap.dock asks).
func can_dock() -> bool:
	return outcome == Outcome.NONE and not ship.hull_state.is_stalled()


## Pirates are on the ship (#777: no inventory then): engines stalled, a pirate chasing or closing in, or a pirate shot in
## flight.
func engaged() -> bool:
	return engines_out() or not shots.is_empty() \
			or pirates.any(func(p: PirateShip) -> bool: return p.state != PirateShip.State.ROAM)


## The player's engines are out (the HUD and the dock rule read this, never the hull's own fields).
func engines_out() -> bool:
	return ship != null and ship.hull_state.is_stalled()


## Seconds of stall left (0 when the engines work).
func stall_time() -> float:
	return 0.0 if ship == null else ship.hull_state.stall_left


func step(delta: float) -> void:
	if paused or outcome != Outcome.NONE or ship == null:
		return
	var disabled := ship.hull_state.shield <= 0.0
	for p in pirates:
		if p.think(delta, ship.position, disabled, rng):
			var dir := (ship.position - p.position).normalized().rotated(deg_to_rad(rng.randf_range(-PirateShip.SPREAD_DEG, PirateShip.SPREAD_DEG)))
			shots.append({"pos": p.position, "vel": dir * PirateShip.SHOT_SPEED, "damage": PirateShip.DAMAGE, "life": PirateShip.SHOT_LIFE})
	var live: Array[Dictionary] = []
	for s in shots:
		s.pos += s.vel * delta
		s.life -= delta
		if s.pos.distance_to(ship.position) <= SHIP_RADIUS:
			ship.hull_state.take_hit(s.damage)
		elif s.life > 0.0:
			live.append(s)
	shots = live
	var bolts: Array[Dictionary] = []
	for b in ship.bolts:
		var hit := false
		for p in pirates:
			if b.pos.distance_to(p.position) <= SHIP_RADIUS:
				p.hull_state.take_hit(float(b.get("damage", ShipState.TURRET_DAMAGE)))
				hit = true
				break
		if not hit:
			bolts.append(b)
	ship.bolts = bolts
	pirates = pirates.filter(func(p: PirateShip) -> bool: return not p.hull_state.is_destroyed())
	if ship.hull_state.is_destroyed(): # ship_lost beats boarded
		outcome = Outcome.SHIP_LOST
		ship_lost.emit()
		return
	if ship.hull_state.is_stalled():
		for p in pirates:
			if not p.hull_state.is_stalled() and p.position.distance_to(ship.position) <= BOARD_RANGE:
				outcome = Outcome.BOARDED
				var seed_value := rng.randi()
				boarded.emit(Boarding.boarders_for(seed_value), seed_value)
				return
