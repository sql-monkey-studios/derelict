extends SceneTree
## Headless tests for inventory management and the escape menu in space (#777): SpaceMap's ShipInventory overlay (hold,
## loadout, pouch, armor, attachments) and its PauseMenu. Keys and pad buttons go through Input.parse_input_event so
## they reach the game like real ones. Run: godot --headless --path . -s tests/test_space_inventory.gd

const SPACE := preload("res://scenes/space_map.tscn")
const TMP := "user://test_space_inventory_tmp.json"

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates: nothing moves or boards on its own
	Profile.save_path = TMP
	await test_inventory_opens_and_closes()
	await test_ship_held_and_combat_paused_while_open()
	await test_quick_move_between_hold_loadout_and_pouch()
	await test_armor_is_worn_from_and_taken_off_to_the_hold()
	await test_attachments_work_on_the_hold()
	await test_held_stack_goes_back_on_close()
	await test_no_raid_or_station_services_in_space()
	await test_inventory_fits_and_takes_pad_focus()
	await test_escape_menu_opens_and_closes()
	await test_escape_closes_only_the_sector_map()
	await test_open_menu_blocks_game_keys()
	await test_quit_from_space_saves_the_ship()
	await test_hud_key_hint()
	test_profile_defaults_still_use_the_stash()
	await test_window_close_with_no_room_keeps_the_last_save()
	await test_refused_pockets_swap_changes_nothing()
	test_refused_pockets_swap_at_the_hub()
	test_a_gun_in_the_hold_earns_no_scav_kit()
	await test_engaged_means_pirates_are_on_you()
	await test_no_inventory_while_pirates_are_on_you()
	await test_menu_panel_is_opaque_over_the_map_only()
	use_keyboard()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("space inventory tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


# --- helpers ------------------------------------------------------------------

func _send(e: InputEvent) -> void:
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func key_tap(code: Key) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = code
		e.physical_keycode = code
		e.pressed = pressed
		_send(e)


func pad_tap(b: JoyButton) -> void:
	for pressed in [true, false]:
		var e := InputEventJoypadButton.new()
		e.device = 0
		e.button_index = b
		e.pressed = pressed
		_send(e)


func use_keyboard() -> void:
	key_tap(KEY_SHIFT)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func make_space() -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	_went = ""
	Profile.current = Profile.new()
	var m: SpaceMap = SPACE.instantiate()
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	m.ship.place(Vector2(2500, 500), 0.0) # open space, no dock in reach
	return m


func finish(m: SpaceMap) -> void:
	for a in ["jet_up", "ship_fire"]:
		Input.action_release(a)
	use_keyboard()
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame
	await process_frame


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


## `id` placed in `inv`; returns the stack that holds it.
func put(inv: Inventory, id: StringName, n := 1) -> ItemStack:
	var s := stack(id, n)
	inv.auto_place(s)
	return s


func fill(inv: Inventory) -> void:
	while inv.auto_place(stack(&"battery", 4)):
		pass


func click(inv: ShipInventory, s: ItemStack, shift := false, ctrl := false) -> void:
	var grid := s.owner_inventory
	var cell := s.pos
	inv.on_cell_pressed(grid, cell, MOUSE_BUTTON_LEFT, shift, ctrl)
	inv.on_cell_released()


func open_inventory(m: SpaceMap) -> ShipInventory:
	key_tap(KEY_TAB)
	await process_frame
	return m.inventory


func button_of(node: Node, text: String) -> Button:
	for b: Button in node.find_children("*", "Button", true, false):
		if b.text == text:
			return b
	return null


# --- the inventory ------------------------------------------------------------

func test_inventory_opens_and_closes() -> void:
	var m := make_space()
	await process_frame
	check(m.inventory == null, "the space map starts with no inventory")
	var inv := await open_inventory(m)
	check(inv != null and inv.is_visible_in_tree(), "Tab opens the ship inventory")
	check((inv.get_parent() as CanvasLayer).layer > 1 and (inv.get_parent() as CanvasLayer).layer < m.pause_menu.layer, "it sits above the HUD and below the menu")
	check(not MouseCapture.captured, "opening it leaves the mouse free")
	var closed := [0]
	inv.closed.connect(func() -> void: closed[0] += 1)
	key_tap(KEY_TAB)
	await process_frame
	check(m.inventory == null and closed[0] == 1, "Tab closes it and it says so")
	await open_inventory(m)
	key_tap(KEY_ESCAPE)
	await process_frame
	check(m.inventory == null and not m.pause_menu.is_open, "Esc closes it, and the same Esc does not open the menu")
	pad_tap(JOY_BUTTON_BACK)
	await process_frame
	check(m.inventory != null, "pad View opens it")
	pad_tap(JOY_BUTTON_B)
	await process_frame
	check(m.inventory == null and not m.pause_menu.is_open, "pad B closes it without opening the menu")
	pad_tap(JOY_BUTTON_BACK)
	await process_frame
	pad_tap(JOY_BUTTON_START)
	await process_frame
	check(m.inventory == null and not m.pause_menu.is_open, "pad Menu closes it without opening the menu")
	use_keyboard()
	inv = await open_inventory(m)
	button_of(inv, "Close").pressed.emit()
	await process_frame
	check(m.inventory == null, "the Close button closes it")
	check(not MouseCapture.captured, "closing it never recaptures the mouse in space")
	await finish(m)


func test_ship_held_and_combat_paused_while_open() -> void:
	var m := make_space()
	await frames(2)
	m.ship.velocity = Vector2(60, 0)
	await open_inventory(m)
	var at := m.ship.position
	Input.action_press("jet_up")
	Input.action_press("ship_fire")
	await frames(10)
	check(m.ship.position == at, "the ship holds still while the inventory is open")
	check(m.combat.paused, "combat is paused")
	check(m.ship.bolts.is_empty() and m.ship.jet_power() == 0.0, "no jet fires and no shot leaves")
	Input.action_release("jet_up")
	Input.action_release("ship_fire")
	key_tap(KEY_TAB)
	await frames(5)
	check(m.ship.position != at and not m.combat.paused, "closing it lets the ship move again")
	await finish(m)


func test_quick_move_between_hold_loadout_and_pouch() -> void:
	var m := make_space()
	await process_frame
	var p := Profile.current
	var battery := put(p.hold, &"battery", 3)
	var ammo := put(p.pouch, &"ammo", 30)
	var stash_count := p.stash.items().size()
	var inv := await open_inventory(m)
	click(inv, battery, true)
	check(battery.owner_inventory == p.loadout, "shift-click moves a hold stack to the loadout")
	click(inv, battery, true)
	check(battery.owner_inventory == p.hold, "shift-click moves a loadout stack back to the hold")
	click(inv, ammo, true)
	check(ammo.owner_inventory == p.hold, "shift-click moves a pouch stack to the hold")
	click(inv, ammo, false, true)
	check(ammo.owner_inventory == p.pouch, "ctrl-click moves it to the pouch")
	check(p.stash.items().size() == stash_count, "the stash is untouched")
	check(Profile.load_profile().hold.count_of(&"battery") == 3, "the move is saved")
	await finish(m)


func test_armor_is_worn_from_and_taken_off_to_the_hold() -> void:
	var m := make_space()
	await process_frame
	var p := Profile.current
	var cap := put(p.hold, &"cap")
	var inv := await open_inventory(m)
	click(inv, cap)
	check(p.armor.piece(&"head") == cap and p.hold.items().is_empty(), "a click wears armor from the hold")
	var helmet := put(p.hold, &"helmet")
	click(inv, helmet)
	check(p.armor.piece(&"head") == helmet and cap.owner_inventory == p.hold, "swapping puts the old piece in the hold")
	inv.on_armor_slot_clicked(&"head")
	check(p.armor.piece(&"head") == null and helmet.owner_inventory == p.hold, "taking armor off puts it in the hold")
	check(p.stash.items().is_empty(), "the stash is untouched")
	# Worn from a full loadout, where the bigger old piece cannot take the new one's place: it goes to the hold.
	var plate := stack(&"plate") # 2x3, the vest is 2x2
	p.armor.wear(plate)
	var vest := put(p.loadout, &"vest")
	fill(p.loadout)
	click(inv, vest)
	check(p.armor.piece(&"chest") == vest and plate.owner_inventory == p.hold and p.stash.items().is_empty(), "with no room beside the new piece the old one goes to the hold")
	# A pockets chest swapped out of a full bag lands partly in the pocket row, which then goes: it ends in the hold.
	p.armor.clear()
	for inv_grid: Inventory in [p.hold, p.loadout]:
		for s in inv_grid.items():
			inv_grid.remove(s)
	var rig := put(p.hold, &"plate")
	rig.perk = &"pockets"
	click(inv, rig)
	var plain := stack(&"vest")
	p.loadout.place(plain, Vector2i(0, 4))
	for y in Profile.LOADOUT_SIZE.y:
		for x in Profile.LOADOUT_SIZE.x:
			p.loadout.place(stack(&"battery", 4), Vector2i(x, y))
	click(inv, plain)
	check(p.armor.piece(&"chest") == plain and rig.owner_inventory == p.hold and p.stash.items().is_empty(), "a pockets chest swapped out of a full bag goes to the hold, not the stash")
	click(inv, put(p.hold, &"cap"))
	fill(p.hold)
	inv.on_armor_slot_clicked(&"head")
	check(p.armor.piece(&"head") != null, "a full hold keeps the armor on")
	check(inv._notice.text.contains("hold"), "the notice names the hold ('%s')" % inv._notice.text)
	check(p.stash.items().is_empty(), "nothing went to the stash")
	await finish(m)


func test_attachments_work_on_the_hold() -> void:
	var m := make_space()
	await process_frame
	var p := Profile.current
	var gun := put(p.hold, &"pistol")
	var sup := put(p.hold, &"suppressor")
	var inv := await open_inventory(m)
	inv.note_focus(gun)
	check(inv.focus_gun() == gun, "a gun in the hold can be the gun in focus")
	click(inv, sup, true)
	check(Attachments.mounted(gun, Attachments.MUZZLE) != null and p.hold.items() == [gun], "shift-click mounts an attachment on a gun in the hold")
	inv.on_att_slot_clicked(Attachments.MUZZLE)
	check(Attachments.mounted(gun, Attachments.MUZZLE) == null and p.hold.count_of(&"suppressor") == 1, "the slot box removes it back to the hold")
	# A gun in a full loadout: the attachment falls back to the hold, not the stash.
	p.hold.remove(gun)
	p.loadout.auto_place(gun)
	click(inv, p.hold.items()[0], true)
	check(Attachments.mounted(gun, Attachments.MUZZLE) != null, "fixture: mounted on the loadout gun")
	fill(p.loadout)
	inv.on_att_slot_clicked(Attachments.MUZZLE)
	check(p.hold.count_of(&"suppressor") == 1 and p.stash.items().is_empty(), "with no room beside the gun it goes to the hold")
	await finish(m)


func test_held_stack_goes_back_on_close() -> void:
	var m := make_space()
	await process_frame
	var p := Profile.current
	var battery := put(p.hold, &"battery", 3)
	var inv := await open_inventory(m)
	click(inv, battery)
	check(inv.cursor.is_holding(), "fixture: holding a hold stack")
	key_tap(KEY_TAB)
	await process_frame
	check(m.inventory == null and p.hold.count_of(&"battery") == 3, "closing puts the held stack back")
	check(Profile.load_profile().hold.count_of(&"battery") == 3, "and it is saved")
	# Its origin taken: it goes to the hold, never the stash.
	p.hold.remove(p.hold.items()[0])
	var ammo := put(p.pouch, &"ammo", 30)
	inv = await open_inventory(m)
	click(inv, ammo)
	fill(p.pouch)
	key_tap(KEY_ESCAPE)
	await process_frame
	check(p.hold.count_of(&"ammo") == 30 and p.stash.items().is_empty(), "with its grid full the held stack goes to the hold")
	# Closing the window while holding must not lose the stack from the file.
	inv = await open_inventory(m)
	click(inv, p.hold.items()[0])
	m.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	check(Profile.load_profile().hold.count_of(&"ammo") == 30, "a window close while holding saves the stack")
	await finish(m)


func test_no_raid_or_station_services_in_space() -> void:
	var m := make_space()
	await process_frame
	var inv := await open_inventory(m)
	var buttons := inv.find_children("*", "Button", true, false).map(func(b: Button) -> String: return b.text)
	check(buttons == ["Close"], "the only button is Close: no Start Raid, trader, workbench, upgrade, undock or quit (%s)" % [buttons])
	check(inv.find_children("*", "CanvasLayer", true, false).is_empty() and inv.find_children("*", "ProgressBar", true, false).is_empty(), "no menu of its own and no level bar")
	var titles := inv.find_children("*", "Label", true, false).map(func(l: Label) -> String: return l.text)
	check(titles.has("HOLD") and titles.has("LOADOUT") and not titles.has("STASH"), "it shows the hold and the loadout, not the stash")
	key_tap(KEY_ENTER)
	key_tap(KEY_KP_ENTER)
	await process_frame
	check(_went == "" and m.inventory == inv and not Profile.current.raid_in_progress, "Enter starts no raid")
	await finish(m)


func test_inventory_fits_and_takes_pad_focus() -> void:
	var m := make_space()
	await process_frame
	pad_tap(JOY_BUTTON_BACK)
	await process_frame
	var inv := m.inventory
	check(inv.get_viewport().gui_get_focus_owner() is StashScreen.GridView, "a pad opens it with a grid focused")
	var close_btn := button_of(inv, "Close")
	var armor := inv.find_children("*", "Control", true, false).filter(func(c: Node) -> bool: return c is StashScreen.ArmorSlotView)
	armor[0].grab_focus()
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(inv.get_viewport().gui_get_focus_owner() == close_btn, "d-pad down from the armor reaches Close")
	pad_tap(JOY_BUTTON_A)
	await process_frame
	check(m.inventory == null, "A on Close closes it")
	use_keyboard()
	inv = await open_inventory(m)
	check(inv.get_viewport().gui_get_focus_owner() == null, "keyboard and mouse take no focus")
	var view := Rect2(0, 0, 640, 360)
	var bg: ColorRect = inv.get_child(0)
	check(inv.get_global_rect() == view and bg.get_global_rect() == view and bg.color.a == 1.0, "it is opaque over the whole screen (%s, %s)" % [inv.get_global_rect(), bg.get_global_rect()])
	for c: Control in inv.find_children("*", "Control", true, false):
		if c.visible and c != inv._held_view and not c is ItemTooltip:
			var r := Rect2(c.global_position, c.size)
			check(view.encloses(r), "%s at %s is inside 640x360" % [c.get_class(), r])
	var font := ThemeDB.fallback_font
	for pad in [false, true]:
		var text := ShipInventory.close_help_text(pad)
		var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
		check(12.0 + w <= 640.0, "the %s help line fits (%d px at x=12): %s" % ["pad" if pad else "keyboard", w, text])
	await finish(m)


# --- the escape menu ----------------------------------------------------------

func test_escape_menu_opens_and_closes() -> void:
	var m := make_space()
	await frames(2)
	m.ship.velocity = Vector2(60, 0)
	key_tap(KEY_ESCAPE)
	await process_frame
	check(m.pause_menu.is_open, "Esc opens the menu")
	check(not MouseCapture.captured, "with the mouse free")
	for text in ["Resume", "Settings", "Controls", "Quit to desktop"]:
		check(button_of(m.pause_menu, text) != null, "the menu has " + text)
	var at := m.ship.position
	Input.action_press("jet_up")
	Input.action_press("ship_fire")
	await frames(10)
	check(m.ship.position == at and m.combat.paused and m.ship.bolts.is_empty(), "the ship is held and combat paused under the menu")
	Input.action_release("jet_up")
	Input.action_release("ship_fire")
	key_tap(KEY_ESCAPE)
	await frames(5)
	check(not m.pause_menu.is_open and m.ship.position != at and not m.combat.paused, "Esc again closes it and flight goes on")
	check(not MouseCapture.captured, "closing it does not recapture the mouse")
	pad_tap(JOY_BUTTON_START)
	await process_frame
	check(m.pause_menu.is_open, "pad Menu opens it")
	button_of(m.pause_menu, "Resume").pressed.emit()
	check(not m.pause_menu.is_open and not MouseCapture.captured, "Resume closes it, mouse still free")
	await finish(m)


func test_escape_closes_only_the_sector_map() -> void:
	var m := make_space()
	await process_frame
	key_tap(KEY_M)
	await process_frame
	check(m._nav_map.visible, "fixture: the sector map is open")
	key_tap(KEY_ESCAPE)
	await process_frame
	check(not m._nav_map.visible and not m.pause_menu.is_open, "Esc closes the sector map only")
	key_tap(KEY_M)
	pad_tap(JOY_BUTTON_START)
	await process_frame
	check(not m._nav_map.visible and not m.pause_menu.is_open, "so does pad Menu")
	key_tap(KEY_M)
	key_tap(KEY_TAB)
	await process_frame
	check(m.inventory == null and m._nav_map.visible, "the inventory does not open over the sector map")
	await finish(m)


func test_open_menu_blocks_game_keys() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Sector.dock_by_id(&"hub").position + Vector2(20, 0), 0.0)
	var assist := m.ship.flight_assist
	key_tap(KEY_ESCAPE)
	await process_frame
	key_tap(KEY_E)
	key_tap(KEY_TAB)
	key_tap(KEY_M)
	key_tap(KEY_F)
	pad_tap(JOY_BUTTON_BACK)
	pad_tap(JOY_BUTTON_LEFT_STICK)
	key_tap(KEY_F7)
	await process_frame
	check(_went == "", "E does not dock and F7 does not join under the menu")
	check(m.inventory == null and not m._nav_map.visible, "no inventory or sector map under the menu")
	check(m.ship.flight_assist == assist, "F does not toggle flight assist")
	m.ship.fuel = 0.0
	key_tap(KEY_B)
	await process_frame
	check(not m._tow_panel.visible and m.pause_menu.is_open, "B sends no beacon, and the menu stays")
	await finish(m)


func test_quit_from_space_saves_the_ship() -> void:
	var m := make_space()
	await process_frame
	m.ship.place(Vector2(2100, 1700), 0.0)
	m.ship.fuel = 33.0
	var saved_at_quit := []
	m.pause_menu.quit_call = func() -> void: saved_at_quit.append(Profile.load_profile().ship)
	key_tap(KEY_ESCAPE)
	await process_frame
	button_of(m.pause_menu, "Quit to desktop").pressed.emit()
	check(saved_at_quit.size() == 1, "Quit to desktop quits once")
	var ship: Dictionary = saved_at_quit[0] if not saved_at_quit.is_empty() else {}
	check(ship.get("x") == 2100.0 and ship.get("y") == 1700.0 and ship.get("fuel") == 33.0, "the ship was already on disk when it quit (%s)" % ship)
	await finish(m)


func test_hud_key_hint() -> void:
	var m := make_space()
	await process_frame
	var hint := m._keys_hint
	check(hint.text == "Tab: inventory    Esc: menu", "the HUD names both keys ('%s')" % hint.text)
	var dock := Sector.dock_by_id(&"derelict_a")
	for pad in [false, true]:
		if pad:
			pad_tap(JOY_BUTTON_GUIDE)
			await process_frame
			check(hint.text == "View: inventory    Menu: menu", "it re-words for the pad ('%s')" % hint.text)
		var dev := hint.get_parent().get_node_or_null("DevJoinHint") as Label
		if dev != null:
			check(Rect2(0, 0, 640, 360).encloses(dev.get_global_rect()), "the debug hint under it is not clipped (%s)" % dev.get_global_rect())
		m.ship.place(dock.position, 0.0)
		m.ship.fuel = 0.0
		m._refresh_hud()
		m._notice.text = "Bought %d fuel for %d credits: tank not full" % [99, 99999]
		var r := text_rect(hint)
		check(Rect2(0, 0, 640, 360).encloses(r), "the key hint is inside the viewport (%s)" % r)
		for other: Label in hint.get_parent().get_children().filter(func(c: Node) -> bool: return c is Label and c != hint and c.visible and c.text != ""):
			check(not r.intersects(text_rect(other)), "it does not overlap '%s'" % other.text.get_slice("\n", 0))
	await finish(m)


## The pixels a HUD label's text takes (a right-aligned or centred label is wider than its text).
func text_rect(l: Label) -> Rect2:
	var size := l.get_minimum_size()
	for line in l.text.split("\n"):
		size.x = maxf(size.x, ThemeDB.fallback_font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x)
	var x := l.position.x
	if l.horizontal_alignment == HORIZONTAL_ALIGNMENT_RIGHT:
		x += l.size.x - size.x
	elif l.horizontal_alignment == HORIZONTAL_ALIGNMENT_CENTER:
		x += (l.size.x - size.x) * 0.5
	return Rect2(Vector2(x, l.position.y), size)


func test_profile_defaults_still_use_the_stash() -> void:
	var p := Profile.new()
	var battery := put(p.loadout, &"battery")
	p.quick_move(battery)
	check(battery.owner_inventory == p.stash, "with no home given a loadout stack quick-moves to the stash")
	p.armor.wear(stack(&"cap"))
	check(p.take_off_armor(&"head") and p.stash.count_of(&"cap") == 1 and p.hold.items().is_empty(), "and armor comes off into the stash")


# --- review fixes -------------------------------------------------------------

## Fills every free cell of `inv` with batteries, one stack per cell, without topping up anything.
func pack(inv: Inventory) -> void:
	for y in inv.height:
		for x in inv.width:
			inv.place(stack(&"battery", 4), Vector2i(x, y))


func test_window_close_with_no_room_keeps_the_last_save() -> void:
	var m := make_space()
	await process_frame
	var p := Profile.current
	var plate := put(p.hold, &"plate")
	var bandage := put(p.hold, &"bandage")
	for inv_grid: Inventory in [p.hold, p.loadout, p.pouch]:
		pack(inv_grid)
	p.save()
	var inv := await open_inventory(m)
	var plate_at := plate.pos
	click(inv, bandage)
	inv.on_cell_pressed(p.hold, plate_at, MOUSE_BUTTON_LEFT, false, false) # the swap: the plate comes into the hand
	inv.on_cell_released()
	check(inv.cursor.held == plate, "fixture: holding a plate no grid has room for")
	m.notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
	check(Profile.load_profile().hold.count_of(&"plate") == 1, "a window close with no room for the held stack leaves it on disk")
	m.pause_menu.quit_call = func() -> void: pass
	m.pause_menu.quit_to_desktop()
	check(Profile.load_profile().hold.count_of(&"plate") == 1, "so does the menu's quit hook")
	await finish(m) # the scene exit, still holding
	check(Profile.load_profile().hold.count_of(&"plate") == 1, "so does leaving the scene")


## A pockets plate worn over a plain vest at loadout (0,4) with the rest of the 10x6 bag full: taking the vest frees two
## columns of two rows, so the 2x3 plate only fits back by hanging into the pocket row, which the swap removes.
func pockets_setup(p: Profile) -> Array[ItemStack]:
	var rig := stack(&"plate")
	rig.perk = &"pockets"
	p.wear_armor(rig)
	var plain := stack(&"vest")
	p.loadout.place(plain, Vector2i(0, 4))
	for y in Profile.LOADOUT_SIZE.y:
		for x in Profile.LOADOUT_SIZE.x:
			p.loadout.place(stack(&"battery", 4), Vector2i(x, y))
	return [rig, plain]


func check_swap_undone(p: Profile, rig: ItemStack, plain: ItemStack, label: String) -> void:
	check(p.armor.piece(&"chest") == rig and rig.owner_inventory == null, label + ": the old piece is still worn")
	check(plain.owner_inventory == p.loadout and plain.pos == Vector2i(0, 4), label + ": the new one is back where it was")
	check(p.loadout.height == Profile.LOADOUT_SIZE.y + ArmorSet.POCKET_ROWS, label + ": the pocket row stays")


func test_refused_pockets_swap_changes_nothing() -> void:
	for stash_full in [false, true]:
		var label := "hold full, stash " + ("full" if stash_full else "free")
		var m := make_space()
		await process_frame
		var p := Profile.current
		var worn := pockets_setup(p)
		pack(p.hold)
		if stash_full:
			pack(p.stash)
		var stash_count := p.stash.items().size()
		var inv := await open_inventory(m)
		click(inv, worn[1])
		check_swap_undone(p, worn[0], worn[1], label)
		check(p.stash.items().size() == stash_count and p.hold.count_of(&"plate") == 0 and p.pouch.items().is_empty(), label + ": the old piece went nowhere else")
		check(inv._notice.text.contains("hold"), label + ": a notice says why ('%s')" % inv._notice.text)
		await finish(m)


func test_refused_pockets_swap_at_the_hub() -> void:
	var p := Profile.new()
	var worn := pockets_setup(p)
	pack(p.stash)
	check(not p.quick_move(worn[1]), "hub, stash full: the swap is refused")
	check_swap_undone(p, worn[0], worn[1], "hub, stash full")
	p = Profile.new()
	worn = pockets_setup(p)
	check(p.quick_move(worn[1]) and p.armor.piece(&"chest") == worn[1] and worn[0].owner_inventory == p.stash, "hub, stash free: the old piece goes to the stash")


func test_a_gun_in_the_hold_earns_no_scav_kit() -> void:
	var p := Profile.new()
	p.credits = 0
	check(p.can_issue_scav_kit(), "fixture: broke with no gun anywhere")
	put(p.hold, &"pistol")
	check(not p.is_broke() and not p.can_issue_scav_kit(), "a gun in the hold: not broke, no kit on offer")
	check(not p.begin_raid(1) and p.loadout.items().is_empty(), "and a raid start issues none")


func test_engaged_means_pirates_are_on_you() -> void:
	var m := make_space()
	await process_frame
	var c := m.combat
	check(not c.engaged(), "no pirates: not engaged")
	var pirate := PirateShip.new(Vector2(100, 100), Vector2(100, 100))
	c.pirates.append(pirate)
	check(not c.engaged(), "a roaming pirate engages nobody")
	for state in [PirateShip.State.CHASE, PirateShip.State.CLOSE_IN]:
		pirate.state = state
		check(c.engaged(), "a pirate in state %d is on you" % state)
	pirate.state = PirateShip.State.ROAM
	c.shots.append({"pos": Vector2.ZERO, "vel": Vector2.ZERO, "damage": 1.0, "life": 1.0})
	check(c.engaged(), "so is a pirate shot in flight")
	c.shots.clear()
	m.ship.hull_state.take_hit(m.ship.hull_state.shield_max)
	check(c.engaged(), "and stalled engines")
	await finish(m)


func test_no_inventory_while_pirates_are_on_you() -> void:
	var m := make_space()
	await frames(2)
	var at := m.ship.position + Vector2(200, 0)
	m.combat.pirates.append(PirateShip.new(at, at))
	await frames(3) # it sees the ship and gives chase
	var inv := await open_inventory(m)
	check(inv == null and not m.combat.paused, "Tab does not open the inventory on a chased ship")
	check(m._notice.text == "Pirates on you: cargo stays shut", "a notice says why ('%s')" % m._notice.text)
	check(Rect2(0, 0, 640, 360).encloses(text_rect(m._notice)), "it fits the screen (%s)" % text_rect(m._notice))
	check(not text_rect(m._notice).intersects(text_rect(m._keys_hint)), "clear of the key hint")
	pad_tap(JOY_BUTTON_BACK)
	await process_frame
	check(m.inventory == null, "nor does pad View")
	use_keyboard()
	key_tap(KEY_ESCAPE)
	await process_frame
	check(m.pause_menu.is_open, "the menu still opens")
	key_tap(KEY_ESCAPE)
	m.combat.pirates.clear()
	m.combat.shots.clear()
	await frames(int(SpaceMap.NOTICE_SECONDS * Engine.physics_ticks_per_second) + 5)
	check(m._notice.text == "", "the notice goes away")
	check(await open_inventory(m) != null, "with the pirates gone Tab opens it again")
	await finish(m)


func test_menu_panel_is_opaque_over_the_map_only() -> void:
	var m := make_space()
	await process_frame
	var panel: PanelContainer = m.pause_menu.find_children("*", "PanelContainer", true, false)[0]
	var box := panel.get_theme_stylebox("panel") as StyleBoxFlat
	check(box != null and box.bg_color.a == 1.0 and box.bg_color.get_luminance() < 0.2, "the menu panel over the map is opaque and dark")
	var plain := PauseMenu.new()
	root.add_child(plain)
	var other: PanelContainer = plain.find_children("*", "PanelContainer", true, false)[0]
	check(not other.has_theme_stylebox_override("panel"), "the raid and stash menus keep the theme's panel")
	plain.queue_free()
	await finish(m)
