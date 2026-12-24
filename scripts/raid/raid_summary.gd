class_name RaidSummary
extends CanvasLayer
## The raid summary screen (#139): shown when a raid ends, and at boot for a raid that was quit mid-way. It only
## displays a RaidStats; every number and sentence comes from there. One Continue button (also Enter, Space, Esc and R;
## Start, A and B on a pad, #344); the hint under it follows the active device.

signal continued

const FONT := 8
const MARGIN := 40 # px each side of the text column on the 640 px screen (#185)
const GREEN := Color(0.3, 1.0, 0.5)
const AMBER := Color(1.0, 0.7, 0.25)
const TUTORIAL_OVER := "Tutorial over. Next: sell your loot and gear up in the hub, then Undock to find a derelict."
const RED := Color(1.0, 0.3, 0.25)
const LOST_OVERFLOW := "Connection to the server was lost. What did not fit your stash is left behind."
const LOST_IN_FLIGHT := ("Connection to the server was lost. Your last keep or discard may not have reached it; "
		+ "what did not fit and was not kept is left behind.")

var continue_button: Button
## Join again (#821), only on a playtest session's result (add_join_again); J or pad X press it.
var join_again_button: Button
var _join_again := Callable()
## The text column (title and body lines); tests measure it against the Continue button.
var box: VBoxContainer
## The key/pad hint under Continue; re-worded when the active device changes (#344).
var hint: Label
## The "tutorial is over" line, null unless add_tutorial_over_line ran (#692).
var tutorial_over_label: Label
var _done := false
## The reconcile step (#689), present only while an extract's overflow is unresolved. The owner sets the three callables:
## offline they act on the local Profile (reconcile_local), online they send the server an intent (NetRaid).
var reconcile: ReconcileView
var reconcile_head: Label
var leave_button: Button
var on_keep := Callable() # (inv: String, cell: Vector2i)
var on_discard := Callable() # (inv: String, cell: Vector2i)
var on_leave_all := Callable()
var lost_label: Label ## why the step closed or never opened (#787), else null
var _link_lost := false
## #801: the raid was joined through the director, whose instance waits NetInstance.RECONCILE_MAX_SEC for the choices.
var online := false
var _unanswered := 0 # reconcile choices asked and not yet answered by a sync
var _keep_total := -1 # overflow count total when a keep was asked: unchanged on the next sync means it did not fit


func _init() -> void:
	layer = 10
	process_mode = Node.PROCESS_MODE_ALWAYS # the tree is paused when a raid ends


func setup(stats: RaidStats) -> void:
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0, 0.8)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var col := RED
	if stats.is_extracted():
		col = GREEN
	elif stats.outcome == Raid.Outcome.MIA:
		col = AMBER

	box = VBoxContainer.new()
	box.position = Vector2(MARGIN, 32)
	box.custom_minimum_size = Vector2(640 - 2 * MARGIN, 0)
	box.add_theme_constant_override("separation", 2)
	add_child(box)
	box.add_child(_label(stats.title(), 16, col, HORIZONTAL_ALIGNMENT_CENTER))
	box.add_child(_label("", FONT, col))
	for line in stats.lines():
		var l := _label(line, FONT, Color(0.9, 0.95, 1.0))
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART # long exit lines (zone names, #185) wrap inside the column
		box.add_child(l)

	continue_button = Button.new()
	continue_button.text = "Continue"
	continue_button.add_theme_font_size_override("font_size", FONT)
	continue_button.position = Vector2(280, 312)
	continue_button.size = Vector2(80, 20)
	continue_button.focus_mode = Control.FOCUS_NONE # Enter is handled here, not by a focused button (as the stash screen, #100)
	continue_button.pressed.connect(continue_now)
	add_child(continue_button)
	hint = _label(InputGlyphs.fill("{continue}"), FONT, Color(0.6, 0.65, 0.7), HORIZONTAL_ALIGNMENT_CENTER)
	hint.position = Vector2(160, 336)
	hint.custom_minimum_size = Vector2(320, 0)
	add_child(hint)
	InputDevice.hub.device_changed.connect(_apply_device)


## A playtest result (#821): Join again beside Continue. Off, like Continue, while the reconcile step is open.
func add_join_again(cb: Callable) -> void:
	_join_again = cb
	join_again_button = Button.new()
	join_again_button.text = "Join again"
	join_again_button.add_theme_font_size_override("font_size", FONT)
	join_again_button.position = Vector2(368, 312)
	join_again_button.size = Vector2(96, 20)
	join_again_button.focus_mode = Control.FOCUS_NONE # keys and pad are handled here, as Continue's
	join_again_button.pressed.connect(join_again)
	add_child(join_again_button)
	hint.text = _hint_text()


func join_again() -> void:
	if _done or reconcile != null or join_again_button == null:
		return
	_done = true
	_join_again.call()


## The guided raid's closing line (#692): the tutorial is over and what comes next. Main adds it once, after the guided raid.
func add_tutorial_over_line() -> void:
	box.add_child(_label("", FONT, GREEN))
	var l := _label(TUTORIAL_OVER, FONT, GREEN)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(l)
	tutorial_over_label = l


## The hint follows the active device (#152, #344).
func _apply_device(_device: int) -> void:
	hint.text = _hint_text()


func _hint_text() -> String:
	if reconcile == null:
		var text := InputGlyphs.fill("{continue}")
		if join_again_button != null:
			text += "   %s: join again" % ("X" if InputDevice.is_pad() else "J")
		return text
	if InputDevice.is_pad():
		return "D-pad: move   A: keep   Y: discard   X: leave all behind   Menu: continue when done"
	return "Click / Enter: keep   Right-click / X: discard   L: leave all behind   Enter: continue when done"


## The server is gone (#787), so no keep, discard or leave can reach it: close the step, say what happened and let the
## player continue. Nothing is changed here; the server's next open of the profile leaves the overflow behind
## (Profile.resolve_abandoned_raid). Without a step there is nothing to say, unless one is asked for later.
func connection_lost() -> void:
	_link_lost = true
	if reconcile != null:
		_close_reconcile()
		_say_lost()


func _say_lost() -> void:
	if lost_label != null:
		return
	lost_label = _label(LOST_IN_FLIGHT if _unanswered > 0 else LOST_OVERFLOW, FONT, AMBER)
	lost_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(lost_label)
	box.move_child(lost_label, 1) # under the title


## True while overflow from the extract is unresolved: the player cannot leave the screen (#689).
func reconciling() -> bool:
	return reconcile != null


## Offline: reconcile on `p` directly (Profile does every rule), then show its state.
func reconcile_local(p: Profile) -> void:
	on_keep = func(inv: String, cell: Vector2i) -> void:
		p.keep_overflow(NetIntent._stack(p, inv, cell))
		sync_reconcile(p)
	on_discard = func(inv: String, cell: Vector2i) -> void:
		p.discard_item(NetIntent._stack(p, inv, cell))
		sync_reconcile(p)
	on_leave_all = func() -> void:
		p.settle_overflow()
		sync_reconcile(p)
	sync_reconcile(p)


## Show `p`'s state: the reconcile step while its overflow is pending, the plain result once it is resolved. Online this runs
## on every profile the server pushes.
func sync_reconcile(p: Profile) -> void:
	if p == null or box == null:
		return
	_unanswered = maxi(_unanswered - 1, 0)
	if not p.overflow_pending:
		if reconcile != null:
			_close_reconcile()
		return
	if _link_lost: # a step opened now could never be answered (#787)
		_say_lost()
		return
	if reconcile == null:
		box.visible = false
		reconcile_head = _label("", 16, AMBER, HORIZONTAL_ALIGNMENT_CENTER)
		reconcile_head.position = Vector2(MARGIN, 16)
		reconcile_head.custom_minimum_size = Vector2(640 - 2 * MARGIN, 0)
		add_child(reconcile_head)
		reconcile = ReconcileView.new()
		reconcile.position = Vector2(MARGIN, 52)
		reconcile.keep_requested.connect(_view_keep)
		reconcile.discard_requested.connect(_view_discard)
		reconcile.leave_all_requested.connect(_view_leave_all)
		add_child(reconcile)
		leave_button = Button.new()
		leave_button.text = "Leave all behind"
		leave_button.add_theme_font_size_override("font_size", FONT)
		leave_button.focus_mode = Control.FOCUS_NONE
		leave_button.position = Vector2(MARGIN + 232, 252)
		leave_button.size = Vector2(110, 18)
		leave_button.pressed.connect(_view_leave_all)
		add_child(leave_button)
		continue_button.disabled = true
		if join_again_button != null:
			join_again_button.disabled = true
		hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART # the longer reconcile prompt wraps inside the screen
		hint.position = Vector2(20, 336)
		hint.custom_minimum_size = Vector2(600, 0)
		hint.size = hint.custom_minimum_size
		hint.text = _hint_text()
	if _keep_total >= 0 and _overflow_total(p) == _keep_total:
		reconcile.note = "No room for that: discard something from the stash first."
	elif _keep_total >= 0:
		reconcile.note = ""
	_keep_total = -1
	reconcile.bind(p)
	var n := p.overflow_items().size()
	reconcile_head.text = "STASH FULL: %d item%s did not fit" % [n, "" if n == 1 else "s"]
	if online:
		reconcile_head.text += ". Choose within %d minutes" % roundi(NetInstance.RECONCILE_MAX_SEC / 60.0)
	reconcile.size.y = 190


## Back to the plain result, with Continue on.
func _close_reconcile() -> void:
	reconcile.queue_free()
	reconcile_head.queue_free()
	leave_button.queue_free()
	reconcile = null
	box.visible = true
	continue_button.disabled = false
	if join_again_button != null:
		join_again_button.disabled = false
	hint.position = Vector2(160, 336)
	hint.custom_minimum_size = Vector2(320, 0)
	hint.size = hint.custom_minimum_size
	hint.text = _hint_text()


static func _overflow_total(p: Profile) -> int:
	var t := 0
	for s in p.overflow_items():
		t += s.count
	return t


func _view_keep(inv: String, cell: Vector2i) -> void:
	_keep_total = _overflow_total(reconcile.profile)
	if on_keep.is_valid():
		_unanswered += 1
		on_keep.call(inv, cell)


func _view_discard(inv: String, cell: Vector2i) -> void:
	if on_discard.is_valid():
		_unanswered += 1
		on_discard.call(inv, cell)


func _view_leave_all() -> void:
	if on_leave_all.is_valid():
		_unanswered += 1
		on_leave_all.call()


func _label(text: String, size: int, col: Color, align := HORIZONTAL_ALIGNMENT_LEFT) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = align
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 2)
	return l


func _unhandled_input(event: InputEvent) -> void:
	if reconcile != null: # the reconcile step owns the keys; none of them leaves the screen
		if reconcile.handle_event(event) and is_inside_tree():
			get_viewport().set_input_as_handled()
		return
	var pad := event as InputEventJoypadButton
	var key := event as InputEventKey
	if join_again_button != null and ((pad != null and pad.pressed and pad.button_index == JOY_BUTTON_X)
			or (key != null and key.pressed and not key.echo and key.keycode == KEY_J)):
		if is_inside_tree():
			get_viewport().set_input_as_handled()
		join_again()
		return
	if pad != null: # Start (restart), A (ui_accept) and B (ui_cancel) on a pad (#344)
		var go := (event.is_action_pressed("restart") or event.is_action_pressed("ui_accept")
				or event.is_action_pressed("ui_cancel"))
		if pad.pressed and go:
			if is_inside_tree():
				get_viewport().set_input_as_handled()
			continue_now()
		return
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return
	var plain_restart := event.is_action_pressed("restart") and not k.shift_pressed # Shift+R is the debug restart (Raid)
	if plain_restart or k.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_ESCAPE]:
		if is_inside_tree():
			get_viewport().set_input_as_handled()
		continue_now()


## The one way out of the summary (button, Enter, Space, Esc, R, pad Start/A/B): fires `continued` once.
func continue_now() -> void:
	if _done or reconcile != null: # unresolved overflow: no way out (#689)
		return
	_done = true
	continued.emit()
