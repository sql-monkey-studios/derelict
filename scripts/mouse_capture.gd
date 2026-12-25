class_name MouseCapture
extends RefCounted
## Whether the game owns the mouse. Esc / focus-out release it (OS cursor visible, no firing);
## a left click recaptures it and that click does not fire. Pad buttons (#102) never release it (B / Start are
## ui_cancel for menus); a pad button press recaptures it. Once the raid is over (end_raid) nothing takes it back until
## the next raid's reset.

static var captured := true
static var _swallow_fire := false
static var _click_taken := false
static var _raid_over := false


## A raid starts: the game takes the mouse.
static func reset() -> void:
	_raid_over = false
	captured = true
	_swallow_fire = false
	_click_taken = false
	_apply()


static func release() -> void:
	captured = false
	_apply()


## The raid's result screen is up: releases the mouse for good (#827). A networked raid goes on under that screen, so
## the avatar still hears its clicks.
static func end_raid() -> void:
	_raid_over = true
	release()


static func recapture() -> void:
	if _raid_over:
		return
	captured = true
	_swallow_fire = true # the click that recaptured must not fire, even while held
	_apply()


## Feed every input event here (Player._input does).
static func handle_event(event: InputEvent) -> void:
	if _swallow_fire and event is InputEventMouseButton and not event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		_swallow_fire = false # recapture click released; later clicks fire
	if captured:
		if event.is_action_pressed("ui_cancel") and not InputDevice.is_pad_event(event):
			release()
	elif event is InputEventJoypadButton and event.pressed:
		recapture()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		recapture()


## True when a held fire button counts as a trigger pull (no side effects; used for the empty-click sound).
static func trigger_live() -> bool:
	return captured and not _swallow_fire


## True when the player may fire this frame (caller still checks the fire action itself).
static func can_fire() -> bool:
	if not captured:
		return false
	if _swallow_fire:
		if Input.is_action_pressed("fire"):
			return false
		_swallow_fire = false
	return true


## A button over the game took this click (the call recorder's Stop, #790): it is not the trigger.
static func take_click() -> void:
	_click_taken = true


## True while that click is still down, or was pressed this tick.
static func click_taken() -> bool:
	if _click_taken and not Input.is_action_pressed("fire") and not Input.is_action_just_pressed("fire"):
		_click_taken = false
	return _click_taken


static func _apply() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN if captured else Input.MOUSE_MODE_VISIBLE
