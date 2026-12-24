class_name FlashlightBattery
extends RefCounted
## The flashlight's battery (#143). Simulation side: the Player owns one and ticks it; the Flashlight node and the HUD
## only read it. A full charge (1.0) is LightTuning.BATTERY_LIFE_SEC of beam. It drains only while the flashlight is
## on and fitted (a Flashlight node exists, so dark raids only; a networked server fits its avatars in dark raids
## without a node, #326); the headlamp never touches it. At 0 the light dies and will not turn back on. Below
## LightTuning.BATTERY_LOW the beam fades (beam_scale) and flickers, and a spare `battery` item from the bag can be
## swapped in: BATTERY_SWAP_TIME seconds, then one item is used and the charge is full. The swap is automatic (#347):
## the tick starts it the moment a fitted battery is empty and a real spare is in the bag (there is no manual action).
## The charge is saved in the Profile between raids.
##
## Debug builds (while `debug_free`): like reloads with an empty bag (infinite reserve), a swap with no spare in the
## bag still refills, without using an item, when start_swap is called directly. The auto-swap never uses the freebie,
## so the low/empty states stay testable in debug.

const ITEM := &"battery"

## 0..1.
var charge := 1.0
## True once a Flashlight node is attached (Flashlight._ready), or, on a networked server, for an avatar in a dark raid
## (#326). Unfitted (lit raids), the battery never drains.
var fitted := false
## Debug builds give a free spare (see above). A networked SERVER avatar sets this false: the server never hands one
## out (#326).
var debug_free := true
## A networked SERVER avatar's battery plays nothing (#814): its client plays the swap from the combat state.
var silent := false
var swapping := false
## 0..1 while swapping.
var swap_progress := 0.0
var _swap_left := 0.0


func is_empty() -> bool:
	return charge <= 0.0


func is_low() -> bool:
	return charge < LightTuning.BATTERY_LOW


## Multiplier on the cone's range and energy for a charge: 1.0 at or above BATTERY_LOW, fading linearly to
## BATTERY_EMPTY_SCALE at 0.
static func beam_scale(p_charge: float) -> float:
	if p_charge >= LightTuning.BATTERY_LOW:
		return 1.0
	return lerpf(LightTuning.BATTERY_EMPTY_SCALE, 1.0, clampf(p_charge, 0.0, 1.0) / LightTuning.BATTERY_LOW)


## The first battery stack in `inv`, or null.
static func spare(inv: Inventory) -> ItemStack:
	if inv == null:
		return null
	for s in inv.items():
		if s.def.id == ITEM:
			return s
	return null


## True when a swap could start with a spare: a battery item in the bag, or the debug freebie (`debug_free` in a debug
## build).
func has_spare(inv: Inventory) -> bool:
	return spare(inv) != null or (debug_free and DebugGate.on())


## True when a swap may start: not already swapping, the charge low, and a spare (see has_spare).
func can_swap(inv: Inventory) -> bool:
	return not swapping and is_low() and has_spare(inv)


## Starts a swap. Refused unless can_swap: while swapping, above the low threshold, or with no spare in the bag (the
## debug freebie counts only while `debug_free`).
func start_swap(inv: Inventory) -> bool:
	if not can_swap(inv):
		return false
	swapping = true
	swap_progress = 0.0
	_swap_left = LightTuning.BATTERY_SWAP_TIME
	if not silent:
		Sfx.play(&"reload_start")
	return true


## Advances drain and any swap by `delta`; an empty fitted battery with a real spare in `inv` starts its swap (#347,
## decided here so a networked server's avatar does it, never a client). Returns true when a fitted light is on with nothing left (it ran out this
## tick, or a raid started on an empty battery): the caller turns the light off.
func tick(delta: float, light_on: bool, inv: Inventory) -> bool:
	var died := false
	if fitted and light_on:
		charge = maxf(charge - delta / LightTuning.BATTERY_LIFE_SEC, 0.0)
		died = charge <= 0.0
	if fitted and is_empty() and not swapping and spare(inv) != null:
		start_swap(inv)
	if swapping:
		_swap_left -= delta
		swap_progress = clampf(1.0 - _swap_left / LightTuning.BATTERY_SWAP_TIME, 0.0, 1.0)
		if _swap_left <= 0.0:
			_finish_swap(inv)
	return died


func _finish_swap(inv: Inventory) -> void:
	swapping = false
	swap_progress = 0.0
	var s := spare(inv)
	if s != null:
		s.count -= 1
		if s.count <= 0:
			inv.remove(s)
		else:
			inv.changed.emit()
	elif not (debug_free and DebugGate.on()):
		return # the spare left the bag mid-swap: nothing to put in
	charge = 1.0
	if not silent:
		Sfx.play(&"reload_finish")
