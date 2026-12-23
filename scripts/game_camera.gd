class_name GameCamera
extends Camera2D
## Follows the target with smoothing and looks ahead toward the cursor.
## Look-ahead uses the cursor's screen offset (not world position) so the
## camera does not chase its own movement.

## Covers vertical_offset (24) plus the scoped look-ahead cap (160, #380) plus slack, so neither pushes the view into
## the limit.
const VERTICAL_LIMIT_MARGIN := 200

@export var target_path: NodePath
@export var vertical_offset := -24.0
## Fraction of the cursor's offset from screen centre to lead by.
@export var look_ahead := 0.22
@export var max_look_ahead := 80.0
@export var follow_speed := 9.0
@export var max_shake := 4.0
@export var shake_decay := 30.0

var _target: Node2D
var _shake := 0.0


func _ready() -> void:
	process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS # follow on the same tick as player and bullets (#13)
	_target = get_node_or_null(target_path) as Node2D
	if _target:
		global_position = _target.global_position + Vector2(0, vertical_offset)


## Left/right clamp to the map; top/bottom are loosened by half the view plus margin so the player keeps
## its normal framing (and clear of the HUD) right up to the map's edge (#116). Hull or black shows past it.
func apply_limits(r: Rect2) -> void:
	var pad := int(get_viewport_rect().size.y / 2.0) + VERTICAL_LIMIT_MARGIN
	limit_left = int(r.position.x)
	limit_right = int(r.end.x)
	limit_top = int(r.position.y) - pad
	limit_bottom = int(r.end.y) + pad


func add_shake(amount: float) -> void:
	_shake = minf(_shake + amount, max_shake)


func current_shake() -> float:
	return _shake


## The camera's lead for a cursor `offset` from screen centre: look_ahead of it, capped at max_look_ahead. A Player
## target with a scope on the gun in hand leads further (#380: Player.look_ahead_factor / look_ahead_cap).
func lead(offset: Vector2) -> Vector2:
	var factor := look_ahead
	var cap := max_look_ahead
	var p := _target as Player
	if p != null:
		factor = maxf(factor, p.look_ahead_factor())
		cap = maxf(cap, p.look_ahead_cap())
	return (offset * factor).limit_length(cap)


func _physics_process(delta: float) -> void:
	if _target == null:
		return
	var vp := get_viewport()
	var half := vp.get_visible_rect().size / 2.0
	var look := vp.get_mouse_position()
	if _target is Player and _target.pad_aiming: # right-stick aim (#102): lead toward the stick's aim point
		look = vp.get_canvas_transform() * (_target as Player).aim_target()
	var goal := _target.global_position + Vector2(0, vertical_offset) + lead(look - half)
	global_position = global_position.lerp(goal, 1.0 - exp(-follow_speed * delta))
	_shake = move_toward(_shake, 0.0, shake_decay * delta)
	offset = Vector2(randf_range(-_shake, _shake), randf_range(-_shake, _shake)).round()
