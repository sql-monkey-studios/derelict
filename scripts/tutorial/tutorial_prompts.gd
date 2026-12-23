class_name TutorialPrompts
extends CanvasLayer
## Contextual one-time prompts for the guided first raid (#103). It polls the player, level, raid and looting each
## physics tick and triggers a prompt when its situation first comes up (move at the start, a ladder, a crate, an
## enemy in sight, low HP, standing in an extract). One prompt shows at a time; the rest wait in order (low HP jumps
## the queue). A prompt goes away when you press any of its actions or after SHOW_TIME, and is saved in the profile
## as seen the moment it shows, so it never shows again. Debug builds can skip the tutorial with SKIP_KEY.

signal shown(id: StringName)
## The debug skip was used: the tutorial is finished; Main restarts into a normal raid.
signal skipped

## id -> [text template, dismissing input actions]. braced action names become the active device's button (InputGlyphs, #152).
const PROMPTS := {
	&"move": ["{move}  move      {jump}  jump", ["move_left", "move_right", "jump"]],
	&"ladder": ["{climb}  climb the ladder", ["move_up", "move_down"]],
	&"crate": ["{interact}  open the crate      {inventory}  your bag", ["interact", "inventory"]],
	&"enemy": ["Enemy!  {fire}  shoot      {reload}  reload", ["fire", "reload"]],
	&"low_hp": ["Low HP!  {use_med}  use meds", ["use_med"]],
	&"extract": ["Stay in the zone to extract", []],
	# How-it-works follow-ups (#313): each is queued behind the prompt that introduces it (FOLLOW_UPS).
	&"goal": ["Find an extract and leave alive.  Run out of time and you are MIA", []],
	&"weight": ["Heavy loot slows you: weight cuts jump, climb and run speed", []],
	&"enemy_armor": ["Armor soaks hits first; meds heal what gets through", []],
	&"durability": ["Guns and armor wear with use: repair them at the trader", []],
	&"loot_risk": ["Only what you carry out is kept. Die or go MIA and the loadout is lost", []],
}
## id -> prompts queued right behind it, so the how-it-works text still comes one at a time.
const FOLLOW_UPS := {
	&"move": [&"goal"],
	&"crate": [&"weight", &"loot_risk"], # loot risk while looting: behind the extract it would never show (an 8 s extraction ends the raid)
	&"enemy": [&"enemy_armor", &"durability"],
}
const SHOW_TIME := 8.0
const LOW_HP_FRACTION := 0.5
## How close (px) a visible living enemy must be to count as seen.
const ENEMY_RANGE := 220.0
## How far (px) to each side of the player a ladder counts as nearby.
const LADDER_REACH := 16.0
const SKIP_KEY := KEY_F8

var profile: Profile
## The prompt on screen, or &"".
var current := &""
## Triggered prompts waiting their turn.
var pending: Array[StringName] = []

var _player: Player
var _level: Level
var _raid: Raid
var _looting: Looting
var _left := 0.0
var _label: Label


## Any of the sources may be null (tests); a missing one never triggers its prompts.
func setup(p_profile: Profile, player: Player = null, level: Level = null, raid: Raid = null, looting: Looting = null) -> void:
	profile = p_profile
	_player = player
	_level = level
	_raid = raid
	_looting = looting


func _ready() -> void:
	layer = 5 # over the HUD, under the raid result
	_label = Label.new()
	_label.set_anchors_preset(Control.PRESET_CENTER_TOP)
	_label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_label.position.y = 60.0
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_font_size_override("font_size", 8)
	_label.add_theme_color_override("font_color", Color(1.0, 0.9, 0.5))
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 3)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.visible = false
	add_child(_label)
	if _raid != null:
		_raid.ended.connect(func(_o: Raid.Outcome) -> void: _label.visible = false)
	InputDevice.hub.device_changed.connect(_on_device_changed)
	trigger(&"move")


## Queues a prompt; false (and no change) if it is unknown, already seen, showing or waiting.
func trigger(id: StringName) -> bool:
	if not PROMPTS.has(id) or current == id or pending.has(id):
		return false
	var parent_new := profile == null or not profile.has_seen_prompt(id)
	if parent_new:
		if id == &"low_hp":
			pending.push_front(id)
		else:
			pending.append(id)
	# Follow-ups are queued even when the parent was already seen: if an earlier raid ended before a follow-up showed
	# (or the profile predates it), the situation coming up again still delivers it.
	var queued_follow := false
	for f: StringName in FOLLOW_UPS.get(id, []):
		if not pending.has(f) and current != f and (profile == null or not profile.has_seen_prompt(f)):
			pending.append(f)
			queued_follow = true
	if not parent_new and not queued_follow:
		return false
	if current == &"":
		_show_next()
	return parent_new or queued_follow


## Hides the current prompt and shows the next waiting one.
func dismiss() -> void:
	current = &""
	if _label != null:
		_label.visible = false
	_show_next()


## Debug skip: finishes the tutorial and asks for a normal raid.
func skip() -> void:
	pending.clear()
	current = &""
	if _label != null:
		_label.visible = false
	if profile != null:
		profile.finish_tutorial()
	skipped.emit()


## Input seam: the debug skip key, or one of the current prompt's actions. True if it did something.
func handle_event(event: InputEvent) -> bool:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == SKIP_KEY:
		if not DebugGate.on():
			return false
		skip()
		return true
	if current == &"":
		return false
	for a: String in PROMPTS[current][1]:
		if event.is_action_pressed(a):
			dismiss()
			return true
	return false


func _input(event: InputEvent) -> void:
	# Never consumes a gameplay action: the press still moves, opens or shoots.
	if NetInput.keys_taken(self):
		return # typing in the pause menu (#778) is not the player following the prompt
	if event is InputEventKey and event.keycode == SKIP_KEY:
		if handle_event(event):
			get_viewport().set_input_as_handled()
		return
	handle_event(event)


func _physics_process(delta: float) -> void:
	poll()
	if current != &"":
		_left -= delta
		if _left <= 0.0:
			dismiss()


## Checks every situation and triggers the prompts that apply.
func poll() -> void:
	if _player == null or _player.hp <= 0.0 or (_raid != null and _raid.is_over()):
		return
	if _near_ladder():
		trigger(&"ladder")
	if _looting != null and _looting.nearest() != null:
		trigger(&"crate")
	if _enemy_in_sight():
		trigger(&"enemy")
	if _player.hp <= _player.max_hp * LOW_HP_FRACTION:
		trigger(&"low_hp")
	if _raid != null and _raid.current_zone != null:
		trigger(&"extract")


func _show_next() -> void:
	if pending.is_empty():
		return
	current = pending.pop_front()
	_left = SHOW_TIME
	if profile != null:
		profile.mark_prompt_seen(current)
	if _label != null:
		_refresh_text()
		_label.visible = true
	shown.emit(current)


func _on_device_changed(_device: int) -> void:
	_refresh_text()


## A prompt's text for one device (the template with its buttons filled in).
static func text_for(id: StringName, pad: bool) -> String:
	return InputGlyphs.fill_for(PROMPTS[id][0], pad)


## Re-words the prompt on screen for the active device, so a device change shows at once.
func _refresh_text() -> void:
	if _label == null or current == &"":
		return
	_label.text = text_for(current, InputDevice.is_pad())
	if DebugGate.on():
		_label.text += "\ndebug: F8 skip tutorial"


func _near_ladder() -> bool:
	if _player.on_ladder:
		return true
	if _level == null:
		return false
	for dx in [-LADDER_REACH, 0.0, LADDER_REACH]:
		if _level.is_ladder_at(_player.global_position + Vector2(dx, -8.0)):
			return true
	return false


func _enemy_in_sight() -> bool:
	for n in get_tree().get_nodes_in_group(&"damageable"):
		var m := n as Mob
		if m == null or m.state == Mob.State.DEAD:
			continue
		var at := m.centre_global()
		if at.distance_to(_player.global_position) <= ENEMY_RANGE and FogOfWar.point_in_sight(at, _player):
			return true
	return false
