class_name LootPanel
extends Control
## HUD loot panel (#5, and the Tab bag view #57): the open container's grid and the player's grid side by side, one cell per grid
## cell, items drawn as icons with the stack count (ItemIcons). Click an item to quick-move it to the other grid (Looting
## does the move). E or Esc closes it; it consumes that key in _input, before Player._input feeds
## MouseCapture, so the Esc that closes the panel never releases the mouse. Presentation only: every gesture goes to
## Looting, which sends it as a raid intent (#259, RaidIntents); the panel never touches a grid itself. On a networked
## client (#267 D3) the same panel draws the client's mirrors of the server's grids and hand, and its Looting sends each
## intent to the server instead of applying it: the view changes only when the server's next mirror arrives. A click or
## drag remembers each cell by its grid's name (RaidIntents: bag, pouch, container) and resolves it to the grid the
## session holds when the intent is sent (#267 R1), so a new mirror arriving mid-drag (every OWN or CONTENTS replaces
## the grid objects) keeps its cells. Offline the names resolve to the same grids as before.

## The panel's group, so the pause menu can shut it (#778).
const GROUP := &"loot_panel"
const CELL := 18 # item rect 16 px: icons draw 1:1 and an "x60" count in the 8 px pixel font fits (#56)
const GAP := 24
const PAD := 8
const TITLE_H := 12
const HINT_H := 12 # the controls hint line under the grids
const SLOT := 24 # one armor slot box's height (#309); the four sit stacked vertically left of the bag grid
const SLOT_W := 32 # its width, the attachment boxes' too: the longest label, "boots", is 29 px in the font (#773)
const SLOT_GAP := 2
const ARMOR_COL := SLOT_W + 10 # the armor column's width, with its gap to the bag grid
const ATT_LABEL_H := 10 # the "GUN" caption above the three attachment boxes (#380, under the four armor boxes)

var looting: Looting
var player: Player
var _tip: ItemTooltip
## Pad cell cursor (#102): grid index (0 or 1) and cell. Used only while the pad has focus.
var pad_grid := 0
var pad_cursor := Vector2i.ZERO
## Stack on the mouse cursor (#179) and a press made while holding: {button, targets}, resolved on release.
var cursor := StackCursor.new()
var _drag: Dictionary = {}
## Weapon attachments (#380): the last gun in the bag the mouse or pad cursor hovered; the three boxes show it.
var _focus_gun: ItemStack
## Pad cursor on the attachment boxes (#380): the box index (Attachments.SLOTS order), or -1 while it is on a grid.
var pad_att := -1


func setup(p_looting: Looting, p_player: Player) -> void:
	looting = p_looting
	player = p_player
	if looting != null:
		looting.register_hand(cursor) # the simulation releases it on extraction / death (#179)


## Shuts the bag or container (#778: the Dev call page is opening; this panel's _input runs before the text fields and
## would take E, Tab and Esc from them).
func dismiss() -> void:
	if looting != null:
		looting.close_bag()
		looting.close()


func _ready() -> void:
	add_to_group(GROUP)
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP # only while visible: hidden Controls get no input
	visible = false
	_tip = ItemTooltip.attach(self)
	mouse_exited.connect(_tip.hide_tip)
	if looting != null:
		looting.opened.connect(func(_c: LootContainer) -> void: _show(true))
		looting.closed.connect(func(_c: LootContainer) -> void: _show(false))
		looting.bag_opened.connect(func() -> void: _show(true))
		looting.bag_closed.connect(func() -> void: _show(false))
	InputDevice.hub.device_changed.connect(_pad_focus)


func _exit_tree() -> void:
	_release_held() # scene change, extraction, death: a held stack is in no grid and must not be freed with the panel


func _show(on: bool) -> void:
	visible = on
	if not on:
		_release_held() # #179
	if not on and _tip != null:
		_tip.hide_tip()
	queue_redraw()
	pad_grid = 0
	pad_cursor = Vector2i.ZERO
	pad_att = -1
	_pad_focus()


func _process(_delta: float) -> void:
	if visible:
		queue_redraw()


func _input(event: InputEvent) -> void:
	if not visible or looting == null:
		return
	if looting.bag_open:
		if pad_att >= 0 and has_focus() and event is InputEventJoypadButton and event.is_action_pressed("ui_cancel"):
			get_viewport().set_input_as_handled() # #380: B on an attachment box backs out to the bag grid
			pad_att = -1
		elif event.is_action_pressed("ui_cancel") or event.is_action_pressed("inventory"):
			get_viewport().set_input_as_handled()
			looting.close_bag()
		elif event.is_action_pressed("interact"):
			get_viewport().set_input_as_handled()
			looting.interact() # closes the bag, then opens a container in range
		return
	if event.is_action_pressed("ui_cancel") or event.is_action_pressed("interact"):
		get_viewport().set_input_as_handled()
		looting.close()


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and _tip != null:
		_tip.show_for(stack_at(event.position), event.position, size) # hover tooltip (#115)
	if event is InputEventMouseMotion:
		_note_focus(stack_at(event.position))
	if _pad_gui_input(event):
		return
	if event is InputEventMouseMotion and not _drag.is_empty():
		_drag_to(cell_at(event.position))
	var mb := event as InputEventMouseButton
	if mb == null or looting == null:
		return
	if mb.button_index != MOUSE_BUTTON_LEFT and mb.button_index != MOUSE_BUTTON_RIGHT:
		return
	if not mb.pressed:
		accept_event()
		_release_click()
		return
	var slot := slot_at(mb.position)
	if slot != &"": # #309: dropping armor on its slot wears it; any other click on a slot box does nothing
		accept_event()
		_tip.hide_tip()
		if mb.button_index == MOUSE_BUTTON_LEFT and cursor.is_holding():
			looting.wear_held(cursor, slot)
		return
	var aslot := att_slot_at(mb.position)
	if aslot != &"": # #380: a held attachment on its box mounts it; an empty hand on a filled box removes it
		accept_event()
		_tip.hide_tip()
		if mb.button_index == MOUSE_BUTTON_LEFT:
			_att_box_click(aslot)
		return
	var hit := cell_at(mb.position)
	if hit.is_empty() and not cursor.is_holding():
		return # empty hand, nothing under the click: leave the event alone, as before #179
	accept_event()
	_tip.hide_tip()
	if hit.is_empty():
		return
	if looting.bag_open and cursor.is_holding() and mb.button_index == MOUSE_BUTTON_LEFT and not mb.shift_pressed \
			and cursor.held.def.is_attachment():
		var target: ItemStack = hit.inv.item_at(hit.cell)
		if target != null and not Attachments.slots_for(target.def).is_empty(): # #380: dropped on a gun's cell
			_focus_gun = target if target.owner_inventory == _bag() else _focus_gun
			# A gun with no such slot refuses and the hand keeps the attachment; a fitting one puts it back in its grid
			# first, so a refused swap leaves it there (_mount_held).
			_mount_held(target)
			return
	if mb.shift_pressed: # #179: shift-click quick-moves (shift + right-click drops in the bag), as a plain click used to
		var s: ItemStack = hit.inv.item_at(hit.cell)
		if s == null:
			return
		if not looting.bag_open:
			if mb.button_index == MOUSE_BUTTON_LEFT:
				looting.transfer(s)
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if _locked_by_swap(s):
				return
			if s.def.is_attachment() and hit.grid == RaidIntents.GRID_BAG and _mount_on_focus(s): # #380
				return
			# #309: shift-click armor swaps it into its slot (2.5 s, a hit cancels); the bag grid only, pouch armor moves out
			if ArmorSet.fits(s) and hit.grid == RaidIntents.GRID_BAG:
				looting.wear(s)
			else:
				looting.bag_move(s)
		else:
			looting.drop(s)
		return
	if not cursor.is_holding():
		_cell_click(hit, mb.button_index)
	else:
		_drag = {"button": mb.button_index, "targets": [hit]}


# --- weapon attachments (#380) ---------------------------------------------

## Remembers a hovered gun of the bag as the gun in focus (anything else leaves the focus alone).
func _note_focus(s: ItemStack) -> void:
	if s != null and not Attachments.slots_for(s.def).is_empty() and s.owner_inventory == _bag():
		_focus_gun = s


## The gun the three boxes show: the last hovered bag gun while it is still in the bag, else the gun in hand.
func focus_gun() -> ItemStack:
	if _focus_gun != null and _focus_gun.owner_inventory == _bag() and _bag() != null:
		return _focus_gun
	return player.gun_stack() if player != null else null


## Where the attachment column starts: under the four armor boxes.
func att_origin() -> Vector2:
	return (layout().armor as Vector2) + Vector2(0, ArmorSet.SLOTS.size() * (SLOT + SLOT_GAP) + ATT_LABEL_H)


## Rect of attachment box `i` (Attachments.SLOTS order, muzzle first, top to bottom) in panel coordinates.
func att_rect(i: int) -> Rect2:
	return Rect2(att_origin() + Vector2(0, i * (SLOT + SLOT_GAP)), Vector2(SLOT_W, SLOT))


## The attachment slot box under a panel point (&"" when none, or outside the bag view).
func att_slot_at(pos: Vector2) -> StringName:
	if not _armor_shown():
		return &""
	for i in Attachments.SLOTS.size():
		if att_rect(i).has_point(pos):
			return Attachments.SLOTS[i]
	return &""


## A click on a box: a held attachment for that slot mounts on the gun in focus; an empty hand on a filled box removes it.
func _att_box_click(slot: StringName) -> void:
	var gun := focus_gun()
	if gun == null:
		return
	if cursor.is_holding():
		if cursor.held.def.is_attachment() and cursor.held.def.attach_slot == slot:
			_mount_held(gun)
	elif Attachments.mounted(gun, slot) != null:
		looting.attach(gun, null, slot)


## Puts the held attachment back in its grid, then sends the timed mount on `gun`. False with the hand untouched when it
## doesn't fit `gun`. Once it fits, the attachment is in a grid before the intent goes out, so a refused mount (busy, no
## room for the one it replaces; online the server's refusal comes later, asynchronously) leaves it in the bag or pouch,
## not in the hand.
func _mount_held(gun: ItemStack) -> bool:
	var held := cursor.held
	if held == null or not Attachments.fits(gun, held.def, held.def.attach_slot):
		return false
	if not looting.release_hold():
		return false
	return looting.attach(gun, held, held.def.attach_slot)


## Shift-click / pad A on an attachment in the bag: mount it on the gun in focus when it fits. False = not handled.
func _mount_on_focus(att: ItemStack) -> bool:
	var gun := focus_gun()
	if gun == null or not Attachments.fits(gun, att.def, att.def.attach_slot):
		return false
	return looting.attach(gun, att, att.def.attach_slot)


## #773: the bag stays open during a swap, so a shift-click or pad A can name an item again, maybe the one being worn or
## mounted. While any swap runs, armor and attachments stay where they are: a new swap is refused while busy, and the
## quick-move it would fall back to could take the item away and cancel the running one.
func _locked_by_swap(s: ItemStack) -> bool:
	return player != null and (player.attaching or player.equipping) and (ArmorSet.fits(s) or s.def.is_attachment())


# --- stack splitting (#179) -----------------------------------------------
# Same gestures as the stash screen, all decided by StackCursor / Inventory: left click holds / places a stack, right
# click holds half / places one, dragging with a held stack paints it over cells, shift-click quick-moves.

## {inv, cell, grid} for the grid cell under a panel point, or an empty Dictionary. `grid` is the grid's RaidIntents
## name (&"" when it is none of the session's grids).
func cell_at(pos: Vector2) -> Dictionary:
	var g := grids()
	for i in 2:
		var inv: Inventory = g[i]
		if inv == null:
			continue
		var cell := Vector2i(((pos - grid_origin(i)) / CELL).floor())
		if cell.x >= 0 and cell.y >= 0 and cell.x < inv.width and cell.y < inv.height:
			return {"inv": inv, "cell": cell, "grid": RaidIntents.grid_name(looting, inv) if looting != null else &""}
	return {}


## The grid a remembered hit names now: the session's grid by that name (a networked client's newest mirror), or the
## grid object itself for a hit that named none.
func _grid_of(hit: Dictionary) -> Inventory:
	if looting != null and hit.grid != &"":
		return RaidIntents.grid(looting, hit.grid)
	return hit.inv


func _cell_click(hit: Dictionary, button: int) -> void:
	looting.hold_click(cursor, _grid_of(hit), hit.cell, button == MOUSE_BUTTON_RIGHT)


func _drag_to(hit: Dictionary) -> void:
	if hit.is_empty() or _drag.targets.any(func(t: Dictionary) -> bool:
			return t.cell == hit.cell and (t.grid == hit.grid if t.grid != &"" else t.inv == hit.inv)):
		return
	_drag.targets.append(hit)


func _release_click() -> void:
	if _drag.is_empty():
		return
	var d := _drag
	_drag = {}
	if d.targets.size() == 1:
		_cell_click(d.targets[0], d.button)
	else:
		var targets: Array = []
		for t: Dictionary in d.targets:
			targets.append({"inv": _grid_of(t), "cell": t.cell})
		looting.hold_paint(cursor, targets, d.button == MOUSE_BUTTON_RIGHT)


## A stack still on the cursor goes back where it came from, else the player's grids, else the floor (Looting decides).
func _release_held() -> void:
	_drag = {}
	if cursor.is_holding() and looting != null and is_instance_valid(looting):
		looting.release_hold()


## The two grids shown (either may be null). Container mode: [container, player]. Bag mode (#57, Tab):
## [player, secure pouch], the pouch null (hidden) with no profile.
## On a networked client (#267 D3) every grid is a mirror of the server's: the bag from the session, the open container's
## contents on its view node.
func grids() -> Array:
	if looting != null and looting.bag_open:
		return [_bag(), looting.pouch]
	var c: Inventory = looting.current.inventory if looting != null and is_instance_valid(looting.current) else null
	return [c, _bag()]


func _bag() -> Inventory:
	if looting != null and looting.is_networked():
		return looting.bag()
	return player.inventory if player != null else null


## Top-left of grid i (0 = container, 1 = player) in panel coordinates; the pair is centred inside the box (#312).
func grid_origin(i: int) -> Vector2:
	var l := layout()
	return l.a if i == 0 else l.b


## Where everything sits, in panel coordinates (#312): `box` (the drawn background, centred in the panel and always inside
## it), the two grid origins `a` / `b` and the hint's baseline `hint_at`. The box is as wide as the wider of the grid pair
## and the controls hint, so a long hint (the bag's keyboard hint is wider than the grids) widens the box about its centre
## instead of running off the right edge of the 640x360 view.
func layout() -> Dictionary:
	var g := grids()
	var w0 := _grid_px(g[0]).x
	var total := w0 + GAP + _grid_px(g[1]).x
	var h := maxf(_grid_px(g[0]).y, _grid_px(g[1]).y)
	var armor_w := 0.0
	if _armor_shown():
		armor_w = ARMOR_COL
		total += armor_w
		h = maxf(h, (ArmorSet.SLOTS.size() + Attachments.SLOTS.size()) * (SLOT + SLOT_GAP) - SLOT_GAP + ATT_LABEL_H)
	var hint_w := ThemeDB.fallback_font.get_string_size(_hint(), HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	var content := Vector2(maxf(total, hint_w), TITLE_H + h + HINT_H + 1.0)
	var box_size := content + Vector2(PAD, PAD) * 2.0
	var pos := ((size - box_size) / 2.0).floor().clamp(Vector2.ZERO, (size - box_size).max(Vector2.ZERO))
	var inner := pos + Vector2(PAD, PAD + TITLE_H)
	var a := inner + Vector2(floorf((content.x - total) / 2.0), 0.0)
	return {
		"box": Rect2(pos, box_size),
		"armor": a, # the armor column's top-left (only drawn in the bag)
		"a": a + Vector2(armor_w, 0),
		"b": a + Vector2(armor_w + w0 + GAP, 0),
		"hint_at": Vector2(inner.x, inner.y + h + HINT_H),
	}


## The four armor slots are part of the open bag (#309), not of a container view.
func _armor_shown() -> bool:
	return looting != null and looting.bag_open


## Rect of armor slot `i` (ArmorSet.SLOTS order, head first, top to bottom) in panel coordinates.
func slot_rect(i: int) -> Rect2:
	var l := layout()
	return Rect2((l.armor as Vector2) + Vector2(0, i * (SLOT + SLOT_GAP)), Vector2(SLOT_W, SLOT))


## The armor slot under a panel point (&"" when none, or outside the bag view).
func slot_at(pos: Vector2) -> StringName:
	if not _armor_shown():
		return &""
	for i in ArmorSet.SLOTS.size():
		if slot_rect(i).has_point(pos):
			return ArmorSet.SLOTS[i]
	return &""


func _hint() -> String:
	if looting == null:
		return ""
	return hint_text(looting.bag_open, InputDevice.is_pad())


## Stack under a point in panel coordinates, or null.
func stack_at(pos: Vector2) -> ItemStack:
	var aslot := att_slot_at(pos)
	if aslot != &"":
		var gun := focus_gun()
		var m := Attachments.mounted(gun, aslot)
		return ItemStack.new(m) if m != null else null # a throwaway for the tooltip
	var slot := slot_at(pos)
	if slot != &"":
		return player.armor.piece(slot) if player != null and player.armor != null else null
	var g := grids()
	for i in 2:
		var inv: Inventory = g[i]
		if inv == null:
			continue
		var cell := Vector2i(((pos - grid_origin(i)) / CELL).floor())
		var s := inv.item_at(cell)
		if s != null:
			return s
	return null


func _grid_px(inv: Inventory) -> Vector2:
	return Vector2(inv.width, inv.height) * CELL if inv != null else Vector2.ZERO


func _draw() -> void:
	if looting == null or (not is_instance_valid(looting.current) and not looting.bag_open):
		return
	var g := grids()
	var l := layout()
	var a: Vector2 = l.a
	var b: Vector2 = l.b
	var box: Rect2 = l.box
	var font := ThemeDB.fallback_font
	# Short grid titles above each grid; the controls hint sits under the grids, and the box widens to fit it (layout).
	var hint := _hint()
	var titles := []
	if looting.bag_open:
		titles.append(["BAG", a, Color(0.6, 0.9, 1)])
		if g[1] != null:
			titles.append(["POUCH", b, Color(0.9, 0.85, 0.6)])
	else:
		var title := "BODY"
		if looting.current.kind == LootContainer.Kind.CRATE:
			title = "CRATE"
		elif looting.current.kind == LootContainer.Kind.PILE:
			title = "PILE"
		titles.append([title, a, Color(0.9, 0.85, 0.6)])
		titles.append(["YOU", b, Color(0.6, 0.9, 1)])
	var hint_at: Vector2 = l.hint_at
	draw_rect(box, Color(0.04, 0.05, 0.07, 0.88))
	draw_rect(box, Color(0.5, 0.55, 0.6), false, 1.0)
	for t in titles:
		draw_string(font, t[1] + Vector2(0, -4), t[0], HORIZONTAL_ALIGNMENT_LEFT, -1, 8, t[2])
	draw_string(font, hint_at, hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.6, 0.65, 0.7))
	_draw_armor_slots(font)
	_draw_attachment_slots(font)
	_draw_grid(g[0], a)
	_draw_grid(g[1], b)
	_draw_pad(g, box)
	_draw_held()


## Where an armor or attachment box's label starts (its baseline): centred across the box, on a whole pixel.
static func label_pos(font: Font, r: Rect2, text: String) -> Vector2:
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	return r.position + Vector2(floorf((r.size.x - w) / 2.0), 15)


## The 16 px item icon's rect, centred in an armor or attachment box.
static func icon_rect(r: Rect2) -> Rect2:
	return Rect2(r.get_center() - Vector2(8, 8), Vector2(16, 16))


## The four worn-armor boxes stacked down the left of the bag (#309): the piece in each, else the slot's name.
func _draw_armor_slots(font: Font) -> void:
	if not _armor_shown():
		return
	var origin: Vector2 = layout().armor
	draw_string(font, origin + Vector2(0, -4), "ARMOR", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.6, 0.9, 1))
	var mouse := get_local_mouse_position()
	var held := cursor.held
	for i in ArmorSet.SLOTS.size():
		var slot := ArmorSet.SLOTS[i]
		var r := slot_rect(i)
		draw_rect(r, Color(0.12, 0.14, 0.18, 0.9))
		var edge := Color(0.55, 0.6, 0.65)
		if held != null and ArmorSet.fits(held, slot) and r.has_point(mouse):
			edge = Color(1, 0.85, 0.3) # a valid drop target under the held piece
		draw_rect(r, edge, false, 1.0)
		var worn: ItemStack = player.armor.piece(slot) if player != null and player.armor != null else null
		if worn != null:
			ItemIcons.draw_stack(self, worn, icon_rect(r), 8)
		else:
			var text := String(slot) # the slot's full name (#773)
			draw_string(font, label_pos(font, r, text), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.45, 0.5, 0.55))


## True when the gun in focus has no such slot: its box is drawn crossed out (the pistol takes no optic).
func slot_crossed_out(slot: StringName) -> bool:
	var gun := focus_gun()
	return gun != null and not Attachments.slots_for(gun.def).has(slot)


## The three attachment boxes (#380) under the armor boxes, showing the gun in focus: what is mounted, else the slot's
## short name; a slot the gun lacks (the pistol's optic) is crossed out. A held attachment lights the box it fits.
func _draw_attachment_slots(font: Font) -> void:
	if not _armor_shown():
		return
	var gun := focus_gun()
	draw_string(font, att_origin() + Vector2(0, -2), "GUN", HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.6, 0.9, 1))
	var mouse := get_local_mouse_position()
	var held := cursor.held
	for i in Attachments.SLOTS.size():
		var slot := Attachments.SLOTS[i]
		var r := att_rect(i)
		draw_rect(r, Color(0.12, 0.14, 0.18, 0.9))
		var edge := Color(0.55, 0.6, 0.65)
		if held != null and Attachments.fits(gun, held.def, slot) and r.has_point(mouse):
			edge = Color(1, 0.85, 0.3)
		draw_rect(r, edge, false, 1.0)
		var m := Attachments.mounted(gun, slot)
		if m != null:
			ItemIcons.draw(self, m, icon_rect(r))
		else:
			var text: String = Attachments.SLOT_SHORT[slot]
			draw_string(font, label_pos(font, r, text), text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.45, 0.5, 0.55))
		if slot_crossed_out(slot): # this gun has no such slot
			draw_line(r.position + Vector2(2, 2), r.end - Vector2(2, 2), Color(0.9, 0.3, 0.3), 1.0)
			draw_line(r.position + Vector2(r.size.x - 2, 2), r.position + Vector2(2, r.size.y - 2), Color(0.9, 0.3, 0.3), 1.0)


func _draw_grid(inv: Inventory, o: Vector2) -> void:
	if inv == null:
		return
	for y in inv.height:
		for x in inv.width:
			draw_rect(Rect2(o + Vector2(x, y) * CELL, Vector2(CELL, CELL)), Color(0.3, 0.33, 0.38, 0.8), false, 1.0)
	for s in inv.items():
		var r := Rect2(o + Vector2(s.pos) * CELL, Vector2(s.footprint()) * CELL).grow(-1.0)
		draw_rect(r, Color(0.22, 0.3, 0.26, 0.95))
		draw_rect(r, Color(0.55, 0.75, 0.6), false, 1.0)
		ItemIcons.draw_stack(self, s, r, 8) # 8: the pixel font's em (#56)
		ItemIcons.draw_stack(self, s, r, 6)


## The controls hint line under the grids for one device (#152): mouse modifiers on keyboard/mouse, pad buttons on a pad.
static func hint_text(bag: bool, pad: bool) -> String:
	var t := ""
	if pad:
		t = "{ui_accept}: pouch/wear/attach  {ui_select}: drop  {ui_cancel}/{inventory}: close" if bag else "{ui_accept}: move  {ui_cancel}/{interact}: close"
	elif bag:
		t = "click: hold  right: half  shift-click: pouch/wear/attach  drop on gun: attach  Shift+right: drop"
	else:
		t = "click: hold  right-click: half  shift-click: move  {interact}/{menu}: close"
	return InputGlyphs.fill_for(t, pad)


# --- pad (#102) -----------------------------------------------------------
# While the pad is the active device the open panel holds focus: the d-pad moves a cell cursor across both grids,
# A acts like a shift-click on the item under it (in the bag it wears bag-grid armor and mounts attachments, #380,
# #394) and Y drops it (bag only). B / Back / X close it through _input. A press the panel uses never reaches the game
# as a jump, up or reload: NetInput.consume_press strips it from the tick's input frame (#394, #433), and Y is consumed
# in a container-only panel too (it drops only in the bag). Offline, Player._pad_in_panel also gates jump and reload
# while the panel is open; the strip covers the server and the tick after the bag closes.
# Left-stick motion still moves the player. No focus while keyboard/mouse is active, so Tab and Space are unchanged.
# Weapon attachments (#380): in the bag, Left off the bag grid's first column moves the cursor onto the three attachment
# boxes (pad_att); Up / Down walk them, Right or B returns to the grid. A on a filled box starts the removal swap, as a
# click does; A on an empty box does nothing. A on an attachment in the bag mounts it on the gun in focus (the cursor
# resting on a gun focuses it). A swap leaves the bag open (#773).

func _pad_focus(_device := 0) -> void:
	queue_redraw() # the hint text follows the device (#152)
	var on := visible and InputDevice.is_pad()
	if not on and has_focus():
		release_focus()
	focus_mode = Control.FOCUS_ALL if on else Control.FOCUS_NONE
	if on:
		grab_focus()


func _pad_gui_input(event: InputEvent) -> bool:
	if not has_focus() or not event is InputEventJoypadButton or looting == null:
		return false
	var step := InputDevice.nav_step(event)
	if step != Vector2i.ZERO:
		_pad_move(step)
	elif event.is_action_pressed(&"ui_accept") and pad_att >= 0:
		_att_box_click(Attachments.SLOTS[pad_att]) # a filled box: the removal swap; an empty one: nothing
	elif event.is_action_pressed(&"ui_accept"):
		var s := _pad_stack()
		if s != null and looting.bag_open:
			if _locked_by_swap(s):
				pass # #773: a repeat during the swap leaves it where it is
			elif s.def.is_attachment() and s.owner_inventory == _bag() and _mount_on_focus(s): # #380
				pass
			elif ArmorSet.fits(s) and RaidIntents.grid_name(looting, s.owner_inventory) == RaidIntents.GRID_BAG:
				# #394: A on bag-grid armor wears it (shift-click's path)
				looting.wear(s)
			else:
				looting.bag_move(s)
		elif s != null:
			looting.transfer(s)
	elif event.is_action_pressed(&"ui_select"):
		var s := _pad_stack() if looting.bag_open else null # Y is the panel's in a container too; it drops in the bag
		if s != null:
			looting.drop(s)
	else:
		return false
	NetInput.consume_press(event) # #394, #433: this A / Y is the panel's, never a jump or a reload
	accept_event()
	return true


## The grid the cursor is on, falling back to the other one when it is hidden.
func _pad_inv() -> Inventory:
	var g := grids()
	if g[pad_grid] == null:
		pad_grid = 1 - pad_grid
	return g[pad_grid]


func _pad_stack() -> ItemStack:
	if pad_att >= 0:
		return null # on an attachment box, not a grid cell
	var inv := _pad_inv()
	return inv.item_at(pad_cursor) if inv != null else null


func _pad_move(step: Vector2i) -> void:
	if pad_att >= 0: # #380: on the attachment boxes
		if step.x > 0:
			pad_att = -1 # back to the bag grid, at the cell it left
		elif step.y != 0:
			pad_att = clampi(pad_att + step.y, 0, Attachments.SLOTS.size() - 1)
		return
	var g := grids()
	var inv := _pad_inv()
	if inv == null:
		return
	var c := pad_cursor + step
	if c.x < 0 and pad_grid == 0 and _armor_shown(): # #380: off the bag's left edge, onto the attachment boxes
		pad_att = 0
		return
	if c.x < 0 and pad_grid == 1 and g[0] != null:
		pad_grid = 0
		c.x = (g[0] as Inventory).width - 1
	elif c.x >= inv.width and pad_grid == 0 and g[1] != null:
		pad_grid = 1
		c.x = 0
	inv = g[pad_grid]
	pad_cursor = c.clamp(Vector2i.ZERO, Vector2i(inv.width - 1, inv.height - 1))
	_note_focus(inv.item_at(pad_cursor)) # #380: the gun under the cursor is the one the boxes show


## Cursor and pad button hints, drawn only while the pad has focus.
func _draw_pad(g: Array, _box: Rect2) -> void:
	if not has_focus():
		return
	if pad_att >= 0 and _armor_shown():
		draw_rect(att_rect(pad_att).grow(1.0), Color(1, 0.85, 0.3), false, 1.0)
		return
	if g[pad_grid] == null:
		return
	var r := Rect2(grid_origin(pad_grid) + Vector2(pad_cursor) * CELL, Vector2(CELL, CELL))
	draw_rect(r, Color(1, 0.85, 0.3), false, 1.0)


## The stack on the cursor (#179), centred on the mouse.
func _draw_held() -> void:
	var s := cursor.held
	if s == null:
		return
	var fp := Vector2(s.footprint()) * CELL
	var r := Rect2(get_local_mouse_position() - fp / 2.0, fp).grow(-1.0)
	draw_rect(r, Color(0.22, 0.3, 0.26, 0.95))
	draw_rect(r, Color(1, 0.85, 0.3), false, 1.0)
	ItemIcons.draw_stack(self, s, r, 8)
