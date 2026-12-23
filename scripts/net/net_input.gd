class_name NetInput
extends RefCounted
## One input frame (#154, design.md "Networking" N3): the only gameplay message a client sends the server.
## Movement and combat read a NetInput instead of the global Input, so the server can drive an avatar from a peer's
## frames and a client can replay its unacked frames. An OFFLINE Player samples one per physics tick (sample_local).
## Wire form v2 (slice 1, protocol 2-4; encode / decode): [seq: int, move_x: float, move_y: float, buttons: int, aim: float].
## Wire form v3 (N3b, #262; encode_v3 / decode_v3): the same plus [slot: int], and the combat buttons. Sent from protocol 5
## (#264): clients send v3 frames and the server decodes them (decode_packet).

const JUMP_HELD := 1
const UP_HELD := 2
const DOWN_HELD := 4
const JUMP_PRESSED := 8
const UP_PRESSED := 16
const ALL_BUTTONS := JUMP_HELD | UP_HELD | DOWN_HELD | JUMP_PRESSED | UP_PRESSED
## v3 combat buttons (N3b): fire held, and "pressed this tick" edges for fire, reload, melee and the flashlight.
const FIRE_HELD := 32
const FIRE_PRESSED := 64
const RELOAD_PRESSED := 128
const MELEE_PRESSED := 256
const FLASHLIGHT_PRESSED := 512
const ALL_BUTTONS_V3 := ALL_BUTTONS | FIRE_HELD | FIRE_PRESSED | RELOAD_PRESSED | MELEE_PRESSED | FLASHLIGHT_PRESSED
## "Pressed this tick" edges: cleared when the server repeats a held frame, folded forward when it drops frames.
const PRESSED_MASK := JUMP_PRESSED | UP_PRESSED | FIRE_PRESSED | RELOAD_PRESSED | MELEE_PRESSED | FLASHLIGHT_PRESSED
const FIELDS := 5
const FIELDS_V3 := 6
## A packet holds 1..MAX_FRAMES frames; anything else is rejected whole.
const MAX_FRAMES := 8

var seq := 0
## Left/right axis, -1..1 (analog on a pad).
var move_x := 0.0
## Up/down axis, -1..1 (the ladder climbs by it; up is negative).
var move_y := 0.0
var buttons := 0
## Shoulder-relative aim angle (radians). Used only by network roles; OFFLINE aim stays Player._update_aim.
var aim := 0.0
## The selected weapon slot, 0..Player.MAX_SLOTS - 1 (v3).
var slot := 0

## The physics tick whose sample loses the consumed edges (#394, #433).
static var _consumed_frame := -1
## The jump, up and reload edges the consumed press made, cleared from that tick's sample (#394, #433).
static var _consumed_edges := 0


func jump_held() -> bool:
	return buttons & JUMP_HELD != 0


func up_held() -> bool:
	return buttons & UP_HELD != 0


func down_held() -> bool:
	return buttons & DOWN_HELD != 0


func jump_pressed() -> bool:
	return buttons & JUMP_PRESSED != 0


func up_pressed() -> bool:
	return buttons & UP_PRESSED != 0


func fire_held() -> bool:
	return buttons & FIRE_HELD != 0


func fire_pressed() -> bool:
	return buttons & FIRE_PRESSED != 0


func reload_pressed() -> bool:
	return buttons & RELOAD_PRESSED != 0


func melee_pressed() -> bool:
	return buttons & MELEE_PRESSED != 0


func flashlight_pressed() -> bool:
	return buttons & FLASHLIGHT_PRESSED != 0


## The v2 wire form (protocol 2-4): the v2 buttons only.
func encode() -> Array:
	return [seq, move_x, move_y, buttons & ALL_BUTTONS, aim]


## The v3 wire form (N3b, sent from protocol 5): the v2 fields plus the weapon slot.
func encode_v3() -> Array:
	return [seq, move_x, move_y, buttons, aim, slot]


func copy() -> NetInput:
	var f := NetInput.new()
	f.seq = seq
	f.move_x = move_x
	f.move_y = move_y
	f.buttons = buttons
	f.aim = aim
	f.slot = slot
	return f


## This frame held one more tick: the same axes, held buttons and slot, no "pressed this tick" edges.
func held() -> NetInput:
	var f := copy()
	f.buttons &= ~PRESSED_MASK
	return f


## This frame with the controls released: no movement, no buttons, same seq, aim and slot (a stalled peer's decayed
## input).
func neutral() -> NetInput:
	var f := copy()
	f.move_x = 0.0
	f.move_y = 0.0
	f.buttons = 0
	return f


## Fold the "pressed" edges of a dropped (older) frame into this one, so a trimmed jump press still jumps.
func merge_edges(older: NetInput) -> void:
	buttons |= older.buttons & PRESSED_MASK


## A v2 frame from the wire, or null when malformed. Numbers must be finite; move axes are clamped to -1..1, unknown
## button bits (the v3 combat bits too) are masked and aim is wrapped to -PI..PI.
static func decode(v: Variant) -> NetInput:
	return _decode(v, FIELDS, ALL_BUTTONS)


## A v3 frame from the wire (N3b), or null when malformed: decode's rules, plus an int slot clamped to the weapon slots.
static func decode_v3(v: Variant) -> NetInput:
	var f := _decode(v, FIELDS_V3, ALL_BUTTONS_V3)
	if f == null:
		return null
	var a: Array = v
	if typeof(a[5]) != TYPE_INT:
		return null
	f.slot = clampi(int(a[5]), 0, Player.MAX_SLOTS - 1)
	return f


static func _decode(v: Variant, fields: int, mask: int) -> NetInput:
	if typeof(v) != TYPE_ARRAY:
		return null
	var a: Array = v
	if a.size() != fields or typeof(a[0]) != TYPE_INT or typeof(a[3]) != TYPE_INT:
		return null
	for i in [1, 2, 4]:
		if not _is_finite_number(a[i]):
			return null
	if int(a[0]) < 0:
		return null
	var f := NetInput.new()
	f.seq = a[0]
	f.move_x = clampf(float(a[1]), -1.0, 1.0)
	f.move_y = clampf(float(a[2]), -1.0, 1.0)
	f.buttons = int(a[3]) & mask
	f.aim = wrapf(float(a[4]), -PI, PI)
	return f


## The v3 frames of one input packet (oldest first; protocol 5 sends v3), or an empty array when the packet is
## malformed: not an Array of 1..MAX_FRAMES frames, or any frame bad (decode_v3). A malformed packet is rejected whole.
static func decode_packet(v: Variant) -> Array[NetInput]:
	var out: Array[NetInput] = []
	if typeof(v) != TYPE_ARRAY:
		return out
	var a: Array = v
	if a.is_empty() or a.size() > MAX_FRAMES:
		return out
	for item: Variant in a:
		var f := decode_v3(item)
		if f == null:
			out.clear()
			return out
		out.append(f)
	return out


static func _is_finite_number(x: Variant) -> bool:
	if typeof(x) == TYPE_INT:
		return true
	return typeof(x) == TYPE_FLOAT and is_finite(float(x))


## The local player's input this physics tick, read from the global Input once (keyboard or pad). `player` is the
## Player whose shoulder the aim is measured from.
static func sample_local(player: Player) -> NetInput:
	var f := sample_controls(player)
	f.aim = aim_toward(player.aim_target(), player.global_position + player.shoulder_local(), player.aim_angle)
	return f


## A node in this group (the pause menu on its Dev call page) takes the keys and pad buttons for itself (#778).
const KEYS_TAKEN_GROUP := &"keys_taken"


## True while keys and pad buttons are not the game's: a node is in KEYS_TAKEN_GROUP, or a text field has the focus.
## Raid gameplay that polls Input, and the tutorial's _input, ask this; _unhandled_input handlers are blocked by
## PauseMenu._shortcut_input.
static func keys_taken(node: Node) -> bool:
	if node == null or not node.is_inside_tree():
		return false
	return node.get_viewport().gui_get_focus_owner() is LineEdit or node.get_tree().get_first_node_in_group(KEYS_TAKEN_GROUP) != null


## The local player's controls read from the global Input right now: axes, buttons and the selected slot, no aim. It
## also clears the edges `consume_press` stamped for this tick, so a press the open panel used is never sampled (#394,
## #433).
## The weapon keys and the flashlight still act through Player._unhandled_input offline, so `slot` is the slot those
## events already selected and the flashlight bit only records the press.
## While the keys are taken (#778, keys_taken: the raid runs on under the pause menu) the axes and buttons are neutral and
## only the slot is kept: Input is polled globally, so typed keys would drive the avatar.
static func sample_controls(player: Player) -> NetInput:
	var f := NetInput.new()
	if keys_taken(player):
		f.slot = player.slot
		return f
	f.move_x = Input.get_axis("move_left", "move_right")
	f.move_y = Input.get_axis("move_up", "move_down")
	if Input.is_action_pressed("jump"):
		f.buttons |= JUMP_HELD
	if Input.is_action_pressed("move_up"):
		f.buttons |= UP_HELD
	if Input.is_action_pressed("move_down"):
		f.buttons |= DOWN_HELD
	if Input.is_action_just_pressed("jump"):
		f.buttons |= JUMP_PRESSED
	if Input.is_action_just_pressed("move_up"):
		f.buttons |= UP_PRESSED
	if not MouseCapture.click_taken(): # a click a HUD button took is not the trigger (#790)
		if Input.is_action_pressed("fire"):
			f.buttons |= FIRE_HELD
		if Input.is_action_just_pressed("fire"):
			f.buttons |= FIRE_PRESSED
	if Input.is_action_just_pressed("reload"):
		f.buttons |= RELOAD_PRESSED
	if Input.is_action_just_pressed("melee"):
		f.buttons |= MELEE_PRESSED
	if Input.is_action_just_pressed("flashlight"):
		f.buttons |= FLASHLIGHT_PRESSED
	if Engine.get_physics_frames() == _consumed_frame:
		f.buttons &= ~_consumed_edges # the open panel used that press (consume_press)
	f.slot = player.slot
	return f


## The open bag or loot panel used `event`, a pad button press (LootPanel._pad_gui_input, #394, #433): the jump, up and
## reload edges it made (whichever of those actions it is bound to: A is jump, Y is reload) never reach the game. Godot
## 4.6 reports a press as just pressed to exactly one physics tick: the one counted Engine.get_physics_frames() + 1 when
## the press was parsed, whether that was between ticks or inside one (the count goes up before a tick's physics runs).
## The panel handles the press in that same dispatch, so it stamps that tick: sample_controls clears the edges from that
## tick's sample and never later, and a press on any later tick is a real one. Offline play, client prediction and the
## server all read that one sampled frame, so none of them jumps; nothing new is sent. The strip masks that action's
## edge for the whole tick, so a different real press of the same action in that same tick (~16 ms) is dropped too:
## Godot reports one just-pressed per action per tick, so the two cannot be told apart.
static func consume_press(event: InputEvent) -> void:
	if not event.is_pressed() or event.is_echo():
		return
	var edges := 0
	if event.is_action(&"jump"):
		edges |= JUMP_PRESSED
	if event.is_action(&"move_up"):
		edges |= UP_PRESSED
	if event.is_action(&"reload"):
		edges |= RELOAD_PRESSED
	if edges == 0:
		return
	var tick := Engine.get_physics_frames() + 1 # the tick that sees this press as just pressed
	if _consumed_frame != tick:
		_consumed_edges = 0
	_consumed_frame = tick
	_consumed_edges |= edges


## The aim angle from `shoulder` toward `target`, as Player._update_aim computes it: unchanged (`current`) when the
## target is within 1 px of the shoulder.
static func aim_toward(target: Vector2, shoulder: Vector2, current: float) -> float:
	var to := target - shoulder
	return to.angle() if to.length_squared() > 1.0 else current
