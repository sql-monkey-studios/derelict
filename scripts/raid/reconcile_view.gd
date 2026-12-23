class_name ReconcileView
extends Control
## The reconcile step of the raid result screen (#689): an extract brought out more than the stash holds. Left, the stash
## grid (scrolls past STASH_VIEW_ROWS rows like the stash screen, #688); right, the overflow list. The player keeps an
## overflow stack (it goes into the stash if it fits), drops a stash or overflow stack for good, or leaves the whole rest
## behind. It decides nothing: it shows `profile` and emits what the player asked; the owner (RaidSummary) applies it to the
## local Profile or sends it to the server as an intent, then calls refresh().
## Mouse: left-click an overflow row keeps it, right-click drops it (a stash stack too). Keyboard: arrows move (right
## from the stash goes to the list, left comes back), Enter keeps, X or Delete drops, L leaves all behind. Pad: D-pad moves,
## A keeps, Y drops, X leaves all behind.

signal keep_requested(inv: String, cell: Vector2i)
signal discard_requested(inv: String, cell: Vector2i)
signal leave_all_requested

const CELL := 20
const STASH_VIEW_ROWS := 8
const ROW_H := 14
const LIST_ROWS := 10
const LIST_W := 280
const FONT := 8
const STASH_POS := Vector2(0, 16)
const LIST_POS := Vector2(232, 16)

var profile: Profile
var pane_stash := false # which pane the keyboard/pad cursor is in
var stash_cursor := Vector2i.ZERO
var stash_scroll := 0
var list_index := 0
var list_scroll := 0
## Shown under the panes (why a keep did nothing, what was dropped).
var note := ""


func _init() -> void:
	custom_minimum_size = Vector2(LIST_POS.x + LIST_W, STASH_POS.y + STASH_VIEW_ROWS * CELL)
	size = custom_minimum_size
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_NONE


func bind(p: Profile) -> void:
	profile = p
	refresh()


func overflow() -> Array[ItemStack]:
	return profile.overflow_items() if profile != null else []


func stash_rows() -> int:
	return mini(profile.stash.height, STASH_VIEW_ROWS)


## Re-clamp the cursors after the profile changed (an item left a pane, a push replaced the mirror).
func refresh() -> void:
	if profile != null:
		var n := overflow().size()
		list_index = clampi(list_index, 0, maxi(n - 1, 0))
		list_scroll = clampi(list_scroll, maxi(list_index - LIST_ROWS + 1, 0), list_index)
		stash_cursor = stash_cursor.clamp(Vector2i.ZERO, Vector2i(profile.stash.width - 1, profile.stash.height - 1))
		stash_scroll = clampi(stash_scroll, maxi(stash_cursor.y - stash_rows() + 1, 0), stash_cursor.y)
		if n == 0:
			pane_stash = true
	queue_redraw()


## The overflow stack under the list cursor, or null.
func selected_overflow() -> ItemStack:
	var items := overflow()
	return items[list_index] if list_index < items.size() else null


func _inv_of(s: ItemStack) -> String:
	if s.owner_inventory == profile.pouch:
		return "pouch"
	return "loadout" if s.owner_inventory == profile.loadout else "stash"


func keep_selected() -> void:
	var s := selected_overflow()
	if s != null:
		keep_requested.emit(_inv_of(s), s.pos)


func discard_selected() -> void:
	var s: ItemStack = profile.stash.item_at(stash_cursor) if pane_stash else selected_overflow()
	if s != null:
		discard_requested.emit(_inv_of(s), s.pos)


## Keyboard and pad input routed by RaidSummary. True when the event was used.
func handle_event(event: InputEvent) -> bool:
	if profile == null:
		return false
	var pad := event as InputEventJoypadButton
	if pad != null:
		if not pad.pressed:
			return false
		var step := InputDevice.nav_step(event)
		if step != Vector2i.ZERO:
			_move(step)
			return true
		if event.is_action_pressed("ui_accept"):
			_activate()
		elif event.is_action_pressed("ui_select"):
			discard_selected()
		elif pad.button_index == JOY_BUTTON_X:
			leave_all_requested.emit()
		else:
			return false
		return true
	var k := event as InputEventKey
	if k == null or not k.pressed or k.echo:
		return false
	match k.keycode:
		KEY_LEFT: _move(Vector2i.LEFT)
		KEY_RIGHT: _move(Vector2i.RIGHT)
		KEY_UP: _move(Vector2i.UP)
		KEY_DOWN: _move(Vector2i.DOWN)
		KEY_ENTER, KEY_KP_ENTER: _activate()
		KEY_X, KEY_DELETE: discard_selected()
		KEY_L: leave_all_requested.emit()
		_: return false
	return true


func _activate() -> void:
	if not pane_stash:
		keep_selected()


func _move(step: Vector2i) -> void:
	if pane_stash:
		var c := stash_cursor + step
		if step.x > 0 and c.x >= profile.stash.width and not overflow().is_empty():
			pane_stash = false
		elif c.x >= 0 and c.y >= 0 and c.x < profile.stash.width and c.y < profile.stash.height:
			stash_cursor = c
			stash_scroll = clampi(stash_scroll, maxi(c.y - stash_rows() + 1, 0), c.y)
	elif step.x < 0:
		pane_stash = true
	elif step.y != 0:
		list_index = clampi(list_index + step.y, 0, maxi(overflow().size() - 1, 0))
		list_scroll = clampi(list_scroll, maxi(list_index - LIST_ROWS + 1, 0), list_index)
	queue_redraw()


func _gui_input(event: InputEvent) -> void:
	var mb := event as InputEventMouseButton
	if mb == null or not mb.pressed or profile == null:
		return
	var at := mb.position
	if mb.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
		var d := -1 if mb.button_index == MOUSE_BUTTON_WHEEL_UP else 1
		if at.x < LIST_POS.x:
			stash_scroll = clampi(stash_scroll + d, 0, profile.stash.height - stash_rows())
		else:
			list_scroll = clampi(list_scroll + d, 0, maxi(overflow().size() - LIST_ROWS, 0))
		queue_redraw()
		return
	if mb.button_index != MOUSE_BUTTON_LEFT and mb.button_index != MOUSE_BUTTON_RIGHT:
		return
	if at.x >= LIST_POS.x:
		var i := list_scroll + int((at.y - LIST_POS.y) / ROW_H)
		if at.y >= LIST_POS.y and i < overflow().size():
			pane_stash = false
			list_index = i
			if mb.button_index == MOUSE_BUTTON_LEFT:
				keep_selected()
			else:
				discard_selected()
	else:
		var cell := Vector2i((at - STASH_POS) / CELL) + Vector2i(0, stash_scroll)
		if at.x >= STASH_POS.x and at.y >= STASH_POS.y and cell.x < profile.stash.width and cell.y < profile.stash.height:
			pane_stash = true
			stash_cursor = cell
			if mb.button_index == MOUSE_BUTTON_RIGHT:
				discard_selected()
	queue_redraw()


func _draw() -> void:
	if profile == null:
		return
	var font := ThemeDB.fallback_font
	var used := 0
	for s in profile.stash.items():
		used += s.footprint().x * s.footprint().y
	_text(font, "STASH %d/%d cells" % [used, profile.stash.width * profile.stash.height], Vector2(0, 8), Color(0.9, 0.95, 1.0))
	var items := overflow()
	_text(font, "DID NOT FIT (%d)" % items.size(), Vector2(LIST_POS.x, 8), Color(1.0, 0.7, 0.25))
	# stash grid, clipped to its visible rows
	var rows := stash_rows()
	for y in rows:
		for x in profile.stash.width:
			draw_rect(Rect2(STASH_POS + Vector2(x, y) * CELL, Vector2(CELL - 1, CELL - 1)), Color(0.14, 0.16, 0.2))
	for s in profile.stash.items():
		var fp := s.footprint()
		if s.pos.y + fp.y <= stash_scroll or s.pos.y >= stash_scroll + rows:
			continue
		var r := Rect2(STASH_POS + Vector2(s.pos.x, s.pos.y - stash_scroll) * CELL, Vector2(fp) * CELL - Vector2.ONE)
		draw_rect(r, Color(0.25, 0.4, 0.55))
		ItemIcons.draw_stack(self, s, r.grow(-1.0))
	if pane_stash:
		var c := Vector2(stash_cursor.x, stash_cursor.y - stash_scroll)
		draw_rect(Rect2(STASH_POS + c * CELL, Vector2(CELL, CELL) - Vector2.ONE), Color(1, 0.85, 0.3), false, 1.0)
	if profile.stash.height > rows: # scroll bar, as the stash screen's
		var track := float(rows * CELL)
		var bar := track * rows / profile.stash.height
		var top := (track - bar) * stash_scroll / (profile.stash.height - rows)
		draw_rect(Rect2(STASH_POS.x + profile.stash.width * CELL - 3, STASH_POS.y + top, 3, bar), Color(0.7, 0.75, 0.8, 0.8))
	# overflow list
	for row in mini(LIST_ROWS, items.size() - list_scroll):
		var s := items[list_scroll + row]
		var r := Rect2(LIST_POS + Vector2(0, row * ROW_H), Vector2(LIST_W, ROW_H - 1))
		draw_rect(r, Color(0.2, 0.26, 0.34) if not pane_stash and list_scroll + row == list_index else Color(0.12, 0.14, 0.18))
		ItemIcons.draw_stack(self, s, Rect2(r.position + Vector2(1, 1), Vector2(ROW_H - 3, ROW_H - 3)), 6)
		var label := s.def.name if s.count <= 1 else "%s x%d" % [s.def.name, s.count]
		var fp := s.footprint()
		_text(font, "%s  (%dx%d)" % [label, fp.x, fp.y], r.position + Vector2(ROW_H + 3, 9), Color(0.9, 0.95, 1.0))
	if not note.is_empty():
		_text(font, note, Vector2(0, STASH_POS.y + STASH_VIEW_ROWS * CELL + 10), Color(1.0, 0.8, 0.3))


func _text(font: Font, text: String, at: Vector2, col: Color) -> void:
	draw_string_outline(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, LIST_W, FONT, 2, Color.BLACK)
	draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, LIST_W, FONT, col)
