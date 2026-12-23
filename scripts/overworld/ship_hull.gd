class_name ShipHull
extends RefCounted
## Shield and hull of one ship (#161), for the player's ship and every pirate. No rendering, no input: the combat
## outcome (hit, stall, destruction) is decided here so a server can own it later.
## take_hit drains the shield first and spills the rest into the hull. The shield reaching 0 starts a STALL_TIME stall
## (engines dead) once; it re-arms when the shield is above 0 again. The shield regenerates REGEN_DELAY s after a hit.

const STALL_TIME := 6.0
const REGEN_RATE := 8.0
const REGEN_DELAY := 3.0

var shield_max := 60.0
var hull_max := 100.0
var shield := 60.0
var hull := 100.0
var stall_left := 0.0
var _regen_wait := 0.0
var _stall_armed := true


func _init(p_shield := 60.0, p_hull := 100.0) -> void:
	shield_max = p_shield
	hull_max = p_hull
	shield = p_shield
	hull = p_hull


## Applies damage: shield first, the spill into the hull (never below 0).
func take_hit(damage: float) -> void:
	if damage <= 0.0 or is_destroyed():
		return
	_regen_wait = REGEN_DELAY
	var from_shield := minf(shield, damage)
	shield -= from_shield
	hull = maxf(0.0, hull - (damage - from_shield))
	if shield <= 0.0 and _stall_armed:
		stall_left = STALL_TIME
		_stall_armed = false


func step(delta: float) -> void:
	stall_left = maxf(0.0, stall_left - delta)
	_regen_wait = maxf(0.0, _regen_wait - delta)
	if _regen_wait <= 0.0 and shield < shield_max and not is_destroyed():
		shield = minf(shield_max, shield + REGEN_RATE * delta)
	if shield > 0.0:
		_stall_armed = true


func is_stalled() -> bool:
	return stall_left > 0.0


func is_destroyed() -> bool:
	return hull <= 0.0


## Shield full, stall cleared (a boarding start and win): the hull is kept.
func prepare_for_boarding() -> void:
	shield = shield_max
	stall_left = 0.0
	_regen_wait = 0.0
	_stall_armed = true


## Everything full (the free hub repair, a fresh ship).
func repair() -> void:
	prepare_for_boarding()
	hull = hull_max


func restore() -> void:
	repair()


func to_dict() -> Dictionary:
	return {"shield": shield, "hull": hull}


## Reads shield and hull when present and finite, else full. Clamped to the maxima.
func from_dict(d: Dictionary) -> void:
	shield = _read(d.get("shield"), shield_max, shield_max)
	hull = _read(d.get("hull"), hull_max, hull_max)
	stall_left = 0.0
	_regen_wait = 0.0
	_stall_armed = shield > 0.0


static func _read(v: Variant, default: float, maximum: float) -> float:
	if typeof(v) in [TYPE_INT, TYPE_FLOAT] and is_finite(float(v)):
		return clampf(float(v), 0.0, maximum)
	return default
