extends SceneTree
## Headless gamepad tests (#102): InputMap pad bindings, last-used device switching, right-stick aim and pad
## focus in the stash and bag. Run: godot --headless --path . -s tests/test_pad.gd. Exits 1 on any failed check.
## Pad and keyboard events go through Input.parse_input_event so they reach the game like real ones.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TILE := 16
const GROUND := 66
const LADDER_COL := 96 # Level.fixed's ground-storey ladder, rows 44..65
const TMP := "user://test_pad_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	_cleanup()
	test_gameplay_actions_have_pad_bindings()
	test_dpad_is_weapon_switching_not_movement()
	test_device_switching()
	await test_stick_aim_beats_a_still_mouse()
	await test_mouse_movement_takes_aim_back()
	await test_pad_b_does_not_release_the_mouse()
	await test_dpad_selects_a_weapon()
	await test_stash_pad_focus_only_while_pad_active()
	await test_trader_pad_reachable()
	await test_workbench_and_replay_pad_reachable()
	await test_bag_pad_focus_only_while_pad_active()
	await test_pad_a_mounts_an_attachment_on_the_gun_in_focus()
	await test_bag_pad_reaches_the_attachment_boxes()
	await test_stash_pad_attachment_boxes()
	await test_pad_a_wears_bag_armor()
	await test_pad_a_still_moves_pouch_armor_and_other_items()
	await test_pad_a_on_bag_armor_with_no_room_keeps_the_bag_open()
	test_pad_bag_hint_mentions_wearing_armor()
	await test_pad_a_wear_on_a_ladder_keeps_the_player_on_it()
	await test_a_later_jump_still_cancels_the_wear()
	await test_a_jump_with_no_panel_open_still_jumps()
	await test_a_pad_press_is_just_pressed_in_exactly_the_next_tick()
	await test_pad_y_in_the_bag_does_not_reload()
	_cleanup()
	Sfx.sink = null
	print("pad tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


# --- input helpers ----------------------------------------------------------

func _send(e: InputEvent) -> void:
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func pad_button(b: JoyButton, pressed := true) -> void:
	var e := InputEventJoypadButton.new()
	e.device = 0
	e.button_index = b
	e.pressed = pressed
	_send(e)


func pad_tap(b: JoyButton) -> void:
	pad_button(b, true)
	pad_button(b, false)


func pad_axis(axis: JoyAxis, value: float) -> void:
	var e := InputEventJoypadMotion.new()
	e.device = 0
	e.axis = axis
	e.axis_value = value
	_send(e)


func key_tap(k: Key) -> void:
	for pressed in [true, false]:
		var e := InputEventKey.new()
		e.keycode = k
		e.physical_keycode = k
		e.pressed = pressed
		_send(e)


func mouse_move(relative: Vector2, at := Vector2(40, 40)) -> void:
	var e := InputEventMouseMotion.new()
	e.position = at
	e.global_position = at
	e.relative = relative
	_send(e)


## Wakes the pad without triggering any gameplay action (Guide is unbound).
func use_pad() -> void:
	pad_tap(JOY_BUTTON_GUIDE)


func use_keyboard() -> void:
	key_tap(KEY_SHIFT)


func has_button(action: StringName, b: JoyButton) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadButton and e.button_index == b:
			return true
	return false


func has_axis(action: StringName, axis: JoyAxis, sign_: float) -> bool:
	for e in InputMap.action_get_events(action):
		if e is InputEventJoypadMotion and e.axis == axis and signf(e.axis_value) == sign_:
			return true
	return false


# --- worlds -----------------------------------------------------------------

func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	player.inventory = Inventory.new(10, 6)
	root_node.add_child(player)
	var looting := Looting.new()
	looting.setup(player)
	looting.pouch = Inventory.secure_pouch(4, 3)
	root_node.add_child(looting)
	var hud := CanvasLayer.new()
	var panel := LootPanel.new()
	panel.setup(looting, player)
	hud.add_child(panel)
	root_node.add_child(hud)
	root.add_child(root_node)
	player.global_position = Vector2(20 * TILE + 8, GROUND * TILE)
	MouseCapture.reset()
	return {"root": root_node, "player": player, "looting": looting, "panel": panel}


func teardown(w: Dictionary) -> void:
	pad_axis(JOY_AXIS_RIGHT_X, 0.0)
	pad_axis(JOY_AXIS_RIGHT_Y, 0.0)
	w.root.queue_free()
	MouseCapture.reset()
	use_keyboard()
	await frames(1)


func mouse_angle(p: Player) -> float:
	return (p.get_global_mouse_position() - (p.global_position + p.shoulder_local())).angle()


# --- bindings -----------------------------------------------------------------

func test_gameplay_actions_have_pad_bindings() -> void:
	check(has_axis(&"move_left", JOY_AXIS_LEFT_X, -1.0) and has_axis(&"move_right", JOY_AXIS_LEFT_X, 1.0)
			and has_axis(&"move_up", JOY_AXIS_LEFT_Y, -1.0) and has_axis(&"move_down", JOY_AXIS_LEFT_Y, 1.0),
			"left stick moves")
	check(has_axis(&"aim_left", JOY_AXIS_RIGHT_X, -1.0) and has_axis(&"aim_right", JOY_AXIS_RIGHT_X, 1.0)
			and has_axis(&"aim_up", JOY_AXIS_RIGHT_Y, -1.0) and has_axis(&"aim_down", JOY_AXIS_RIGHT_Y, 1.0),
			"right stick aims")
	check(has_button(&"jump", JOY_BUTTON_A), "A jumps")
	check(has_button(&"move_down", JOY_BUTTON_B), "B crouches / drops")
	check(has_button(&"interact", JOY_BUTTON_X), "X interacts")
	check(has_button(&"reload", JOY_BUTTON_Y), "Y reloads")
	check(has_button(&"fire", JOY_BUTTON_RIGHT_SHOULDER), "RB fires")
	check(has_button(&"throw_grenade", JOY_BUTTON_LEFT_SHOULDER), "LB throws a grenade")
	check(has_button(&"use_med", JOY_BUTTON_DPAD_DOWN), "d-pad down uses a med")
	check(has_button(&"flashlight", JOY_BUTTON_RIGHT_STICK), "right stick click toggles the flashlight")
	check(has_button(&"inventory", JOY_BUTTON_BACK), "Back opens the bag")
	check(has_button(&"restart", JOY_BUTTON_START) and has_button(&"ui_cancel", JOY_BUTTON_START),
			"Start is the menu button (closes panels, continues from the result screen)")
	check(has_button(&"ui_accept", JOY_BUTTON_A) and has_button(&"ui_cancel", JOY_BUTTON_B),
			"A accepts and B backs out in menus")
	check(InputMap.action_get_events(&"ui_cancel").any(func(e: InputEvent) -> bool:
			return e is InputEventKey and e.keycode == KEY_ESCAPE), "Esc still cancels")
	check(InputMap.action_get_events(&"ui_accept").any(func(e: InputEvent) -> bool:
			return e is InputEventKey and e.keycode == KEY_SPACE), "Space still accepts")


func test_dpad_is_weapon_switching_not_movement() -> void:
	check(has_button(&"weapon_1", JOY_BUTTON_DPAD_LEFT) and has_button(&"weapon_2", JOY_BUTTON_DPAD_UP)
			and has_button(&"weapon_3", JOY_BUTTON_DPAD_RIGHT), "d-pad left / up / right pick weapons 1 / 2 / 3")
	var dpad := [JOY_BUTTON_DPAD_LEFT, JOY_BUTTON_DPAD_RIGHT, JOY_BUTTON_DPAD_UP, JOY_BUTTON_DPAD_DOWN]
	var moves := false
	for a in [&"move_left", &"move_right", &"move_up", &"move_down"]:
		for b in dpad:
			moves = moves or has_button(a, b)
	check(not moves, "the d-pad is not bound to movement")


# --- device switching ----------------------------------------------------------

func test_device_switching() -> void:
	use_keyboard()
	check(not InputDevice.is_pad(), "a key press makes keyboard/mouse the active device")
	var seen: Array = []
	var rec := func(d: int) -> void: seen.append(d)
	InputDevice.hub.device_changed.connect(rec)
	use_pad()
	check(InputDevice.is_pad(), "a pad button makes the pad the active device")
	check(seen == [InputDevice.PAD], "device_changed fires once with PAD")
	use_pad()
	check(seen.size() == 1, "a second pad press does not re-fire device_changed")
	use_keyboard()
	check(not InputDevice.is_pad() and seen == [InputDevice.PAD, InputDevice.KBM], "a key press switches back to KBM")
	pad_axis(JOY_AXIS_LEFT_X, 0.1)
	check(not InputDevice.is_pad(), "stick drift below the deadzone does not switch to the pad")
	pad_axis(JOY_AXIS_LEFT_X, 0.8)
	check(InputDevice.is_pad(), "a stick pushed past the deadzone switches to the pad")
	pad_axis(JOY_AXIS_LEFT_X, 0.0)
	mouse_move(Vector2.ZERO)
	check(InputDevice.is_pad(), "a mouse event with no movement does not switch")
	mouse_move(Vector2(6, 0))
	check(not InputDevice.is_pad(), "moving the mouse switches back to KBM")
	InputDevice.hub.device_changed.disconnect(rec)


# --- aim ------------------------------------------------------------------------

func test_stick_aim_beats_a_still_mouse() -> void:
	var w := make_world()
	var p: Player = w.player
	use_keyboard()
	await frames(2)
	var m := mouse_angle(p)
	check(is_equal_approx(p.aim_angle, m), "keyboard/mouse: the mouse aims")
	check(absf(angle_difference(m, PI / 2.0)) > 0.2, "precondition: the mouse is not straight below the player")
	pad_axis(JOY_AXIS_RIGHT_Y, 1.0) # straight down
	await frames(2)
	check(InputDevice.is_pad(), "the right stick makes the pad active")
	check(is_equal_approx(p.aim_angle, PI / 2.0), "the right stick aims straight down over a still mouse")
	var shoulder := p.global_position + p.shoulder_local()
	check(is_equal_approx(p.aim_target().distance_to(shoulder), Player.PAD_AIM_RADIUS)
			and p.aim_target().y > shoulder.y, "the stick aim point sits at a fixed radius below the player")
	pad_axis(JOY_AXIS_RIGHT_Y, 0.0)
	await frames(2)
	check(is_equal_approx(p.aim_angle, PI / 2.0), "a released stick keeps its aim; the still mouse stays ignored")
	pad_axis(JOY_AXIS_RIGHT_X, -0.2)
	await frames(2)
	check(is_equal_approx(p.aim_angle, PI / 2.0), "stick movement inside the 0.25 deadzone does not aim")
	pad_axis(JOY_AXIS_RIGHT_X, -1.0)
	await frames(2)
	check(is_equal_approx(absf(p.aim_angle), PI) and p.facing < 0.0, "the stick pushed left aims and faces left")
	await teardown(w)


func test_mouse_movement_takes_aim_back() -> void:
	var w := make_world()
	var p: Player = w.player
	await frames(1)
	pad_axis(JOY_AXIS_RIGHT_Y, 1.0)
	await frames(2)
	pad_axis(JOY_AXIS_RIGHT_Y, 0.0)
	await frames(1)
	check(is_equal_approx(p.aim_angle, PI / 2.0), "precondition: aiming down with the stick")
	mouse_move(Vector2(8, 0))
	await frames(2)
	check(not InputDevice.is_pad(), "moving the mouse makes keyboard/mouse active")
	check(is_equal_approx(p.aim_angle, mouse_angle(p)) and not is_equal_approx(p.aim_angle, PI / 2.0),
			"moving the mouse takes the aim back to the cursor")
	check(p.aim_target() == p.get_global_mouse_position(), "the aim point is the cursor again")
	await teardown(w)


func test_pad_b_does_not_release_the_mouse() -> void:
	var w := make_world()
	await frames(1)
	pad_button(JOY_BUTTON_B)
	await frames(1)
	pad_button(JOY_BUTTON_B, false)
	check(MouseCapture.captured, "pad B (ui_cancel) does not release the mouse in a raid")
	await teardown(w)


func test_dpad_selects_a_weapon() -> void:
	var w := make_world()
	var p: Player = w.player
	p.equip([GunRegistry.get_def(&"smg"), GunRegistry.get_def(&"pistol")])
	await frames(1)
	check(p.slot == 0, "precondition: slot 1 selected")
	pad_tap(JOY_BUTTON_DPAD_UP)
	await frames(1)
	check(p.slot == 1, "d-pad up selects weapon 2")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	await frames(1)
	check(p.slot == 0, "d-pad left selects weapon 1")
	await teardown(w)


# --- pad UI focus ------------------------------------------------------------------

func test_stash_pad_focus_only_while_pad_active() -> void:
	var profile := Profile.new()
	Profile.current = profile
	var scrap := ItemStack.new(ItemRegistry.get_def(&"scrap"))
	profile.stash.place(scrap, Vector2i.ZERO)
	use_keyboard()
	var screen := StashScreen.new()
	root.add_child(screen)
	await process_frame
	var vp := screen.get_viewport()
	check(vp.gui_get_focus_owner() == null, "keyboard/mouse: the stash screen grants no focus")
	use_pad()
	await process_frame
	var f := vp.gui_get_focus_owner()
	check(f is StashScreen.GridView and (f as StashScreen.GridView).inv == profile.stash,
			"the pad becoming active focuses the stash grid")
	pad_button(JOY_BUTTON_A)
	pad_button(JOY_BUTTON_A, false)
	check(scrap.owner_inventory == profile.loadout, "A on the focused stash cell moves the item to the loadout")
	for i in profile.stash_size().x:
		pad_tap(JOY_BUTTON_DPAD_RIGHT)
	f = vp.gui_get_focus_owner()
	check(f is StashScreen.GridView and (f as StashScreen.GridView).inv == profile.loadout,
			"d-pad right walks the stash cells, then its focus neighbour is the loadout")
	var first := profile.loadout.item_at(Vector2i.ZERO)
	check(first != null, "precondition: the loadout's first cell holds an item")
	pad_button(JOY_BUTTON_A)
	pad_button(JOY_BUTTON_A, false)
	check(first != null and first.owner_inventory == profile.stash, "A on the loadout's first cell moves its item to the stash")
	use_keyboard()
	await process_frame
	check(vp.gui_get_focus_owner() == null, "a key press takes the pad focus away")
	screen.queue_free()
	Profile.current = null
	await process_frame


func pad_a() -> void:
	pad_button(JOY_BUTTON_A)
	pad_button(JOY_BUTTON_A, false)


## #298: the Trader tab, stock rows and Repair rows are reachable and usable with the pad alone.
func test_trader_pad_reachable() -> void:
	await frames(2)
	var worn := ItemStack.new(ItemRegistry.get_def(&"pistol"))
	worn.durability = 300.0
	var profile := Profile.new()
	Profile.current = profile
	profile.stash.place(worn, Vector2i.ZERO)
	profile.credits = 500
	profile.xp = Profile.xp_for_level(Profile.unlock_level(Profile.TRADER_STOCK.back())) # the last row is buyable (#380: a Lvl 7 attachment)
	use_keyboard()
	var screen := StashScreen.new()
	root.add_child(screen)
	await process_frame
	var vp := screen.get_viewport()
	var tab: Button = screen._trader_tab
	var stock: Array = screen._stock_buttons
	var all: Array = [tab] + stock
	check(all.all(func(c: Control) -> bool: return c.focus_mode == Control.FOCUS_NONE), "keyboard/mouse: the trader tab and stock are FOCUS_NONE")
	use_pad()
	await process_frame
	check(all.all(func(c: Control) -> bool: return c.focus_mode == Control.FOCUS_ALL), "pad: the trader tab and every stock button are FOCUS_ALL")
	var loadout: Control = screen.find_children("*", "Control", true, false).filter(
			func(c: Node) -> bool: return c is StashScreen.GridView and c.inv == profile.loadout)[0]
	loadout.grab_focus()
	for i in profile.loadout.width:
		pad_tap(JOY_BUTTON_DPAD_RIGHT)
	check(vp.gui_get_focus_owner() == tab, "d-pad Right from the loadout grid focuses the Trader tab")
	pad_a()
	check(screen._trader_on, "A on the tab opens the trader")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == stock[0], "Down from the tab focuses the first stock row")
	var repair_row: Button = screen.repair_button(worn)
	check(repair_row != null and repair_row.focus_mode == Control.FOCUS_ALL, "the worn gun's repair row is pad-focusable")
	for i in stock.size() - 1:
		pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == stock.back(), "Down walks to the last stock row")
	var id: StringName = Profile.TRADER_STOCK.back()
	var before := profile.credits
	var count_before := profile.stash.items().size()
	pad_a()
	check(profile.credits == before - Profile.buy_price(id) and profile.stash.items().size() == count_before + 1, "A on a stock row buys it")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == screen.repair_button(worn), "Down from the last stock row reaches the repair row")
	var cost := Profile.repair_cost(worn)
	before = profile.credits
	pad_a()
	check(worn.durability > 300.0 and profile.credits == before - cost, "A on the repair row repairs it")
	var f := vp.gui_get_focus_owner()
	check(f != null and is_instance_valid(f) and f.is_inside_tree(), "focus is on a live control after the repair rows rebuild")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	check(vp.gui_get_focus_owner() == loadout, "Left returns to the loadout grid")
	use_keyboard()
	await process_frame
	check(all.all(func(c: Control) -> bool: return c.focus_mode == Control.FOCUS_NONE) and vp.gui_get_focus_owner() == null,
			"keyboard/mouse releases pad focus from the trader controls")
	screen.queue_free()
	Profile.current = null
	await process_frame


## Spy on the raid hand-off so pressing Replay tutorial does not change scene (same seam as test_flow's SpyStash).
class RaidSpyStash extends StashScreen:
	var raids := 0

	func _enter_raid() -> void:
		raids += 1


## #299: the Workbench toggle and Replay tutorial button are reachable and usable with the pad alone.
func test_workbench_and_replay_pad_reachable() -> void:
	await frames(2)
	var profile := Profile.new()
	Profile.current = profile
	use_keyboard()
	var screen := RaidSpyStash.new()
	root.add_child(screen)
	await process_frame
	var vp := screen.get_viewport()
	var bench: Button = screen._bench_btn
	var replay: Button = screen._replay_btn
	var wb: WorkbenchPanel = screen._workbench
	check(bench.focus_mode == Control.FOCUS_NONE and replay.focus_mode == Control.FOCUS_NONE, "keyboard/mouse: bench and replay are FOCUS_NONE")
	use_pad()
	await process_frame
	check(bench.focus_mode == Control.FOCUS_ALL and replay.focus_mode == Control.FOCUS_ALL, "pad: bench and replay are FOCUS_ALL")
	# AC 2: d-pad reaches the toggle; A opens the Workbench and closes the Trader.
	screen._trader_tab.grab_focus()
	pad_a()
	check(screen._trader_panel.visible, "A on the Trader tab opens the trader first")
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	check(vp.gui_get_focus_owner() == bench, "d-pad Right from the Trader tab focuses Workbench")
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	pad_tap(JOY_BUTTON_DPAD_UP)
	check(vp.gui_get_focus_owner() == bench, "Right and Up from Workbench stay on it")
	pad_a()
	await process_frame
	check(bench.button_pressed and wb.visible, "A on Workbench opens the panel")
	check(not screen._trader_panel.visible and not screen._trader_tab.button_pressed, "opening the Workbench closes the Trader")
	# AC 3: a row short of inputs is skipped; with 2 scrap the ammo row crafts on A.
	var ammo := wb.row(0)
	check(ammo.disabled and ammo.focus_mode == Control.FOCUS_NONE, "a row short of inputs takes no focus")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == wb._mode_btn, "Down with no usable rows reaches the header's Salvage button (#379)")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == wb._mode_btn, "and stays there")
	pad_tap(JOY_BUTTON_DPAD_UP)
	check(vp.gui_get_focus_owner() == bench, "Up from the Salvage button returns to the toggle")
	for x in 2: # scrap does not stack: two 1x2 stacks
		check(profile.stash.place(ItemStack.new(ItemRegistry.get_def(&"scrap")), Vector2i(6 + x, 0)), "scrap placed in the stash")
	await process_frame
	check(not ammo.disabled and ammo.focus_mode == Control.FOCUS_ALL, "a craftable row takes focus")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	var first: Control = vp.gui_get_focus_owner()
	check(first == ammo, "Down, Down from Workbench walks the header button, then the first usable recipe row")
	pad_tap(JOY_BUTTON_DPAD_UP)
	check(vp.gui_get_focus_owner() == wb._mode_btn, "Up from the first row is the header button above it")
	ammo.grab_focus()
	pad_tap(JOY_BUTTON_B)
	check(vp.gui_get_focus_owner() == bench, "B from a recipe row returns to the Workbench toggle")
	ammo.grab_focus()
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	check(vp.gui_get_focus_owner() == bench, "Left from a recipe row returns to the Workbench toggle")
	ammo.grab_focus()
	var ammo_before := Workbench.have(profile, &"ammo")
	pad_a()
	await process_frame
	check(Workbench.have(profile, &"scrap") == 0, "A on the ammo row spends 2 scrap")
	check(Workbench.have(profile, &"ammo") == ammo_before + 60, "A on the ammo row adds 60 ammo")
	check(ammo.disabled and ammo.focus_mode == Control.FOCUS_NONE, "with 0 scrap the row is disabled and unfocusable")
	check(vp.gui_get_focus_owner() == bench, "focus leaves a row that just became disabled, onto the toggle")
	# #379: salvage with the pad alone. A on the header button switches modes; a rifle (700 cr) needs A twice.
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	check(profile.stash.auto_place(rifle), "a rifle in the stash")
	await process_frame
	wb._mode_btn.grab_focus()
	pad_a()
	await process_frame
	check(wb.salvage_mode, "A on the header button opens Salvage")
	var rifle_row: Button
	for i in wb._rows:
		if wb._entries[i].get("salvage") == rifle:
			rifle_row = wb.row(i)
	check(rifle_row != null and rifle_row.focus_mode == Control.FOCUS_ALL, "the rifle's salvage row takes pad focus")
	rifle_row.grab_focus()
	pad_a()
	await process_frame
	check(rifle.owner_inventory == profile.stash and rifle_row.text.begins_with("Sure?"), "first A only arms the rifle")
	pad_a()
	await process_frame
	await process_frame # the freed row's refocus is deferred
	check(rifle.owner_inventory == null and Workbench.have(profile, &"scrap") == 11, "second A salvages it into 11 scrap")
	var after := vp.gui_get_focus_owner()
	check(after != null and wb.is_ancestor_of(after), "focus stays in the panel after the row is freed (%s)" % after)
	wb._mode_btn.grab_focus()
	pad_a()
	await process_frame
	check(not wb.salvage_mode, "A on the header button returns to the recipes")
	bench.grab_focus()
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	check(vp.gui_get_focus_owner() == screen._trader_tab, "Left from Workbench returns to the Trader tab")
	# AC 4: Replay tutorial hangs off the exit as on screen (left of Undock, above Start Raid); A replays the tutorial.
	var armor: Control = screen._pad_nav.filter(func(c: Control) -> bool: return c is StashScreen.ArmorSlotView)[0]
	var exit: Control = screen._start_btn if screen._start_btn.visible else screen._undock_btn
	armor.grab_focus()
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == exit, "Down from the armor slots still lands on the exit, never on Replay tutorial")
	pad_tap(JOY_BUTTON_DPAD_UP if exit == screen._start_btn else JOY_BUTTON_DPAD_LEFT)
	check(vp.gui_get_focus_owner() == replay, "from the exit, Replay tutorial is one d-pad press away (Up or Left)")
	pad_tap(JOY_BUTTON_DPAD_UP)
	check(vp.gui_get_focus_owner() == armor, "Up from Replay tutorial returns to the armor slots")
	replay.grab_focus()
	check(profile.tutorial_done, "tutorial done before the replay")
	pad_a()
	await process_frame
	check(not profile.tutorial_done and screen.raids == 1, "A on Replay tutorial resets the tutorial and starts the raid")
	# AC 5: switching to keyboard/mouse releases pad focus.
	use_keyboard()
	await process_frame
	check(bench.focus_mode == Control.FOCUS_NONE and replay.focus_mode == Control.FOCUS_NONE, "keyboard/mouse releases bench and replay focus")
	check(wb.row(0).focus_mode == Control.FOCUS_NONE and wb._mode_btn.focus_mode == Control.FOCUS_NONE, "keyboard/mouse releases recipe row and header button focus")
	screen.queue_free()
	Profile.current = null
	await process_frame


func test_bag_pad_focus_only_while_pad_active() -> void:
	# The previous test's A tap (press and release inside one frame) still reads as just_pressed("jump") until a
	# physics frame passes, so a Player spawned right after would take it as a real jump. Drain it first.
	await frames(2)
	var w := make_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	p.inventory.place(med, Vector2i.ZERO)
	await frames(10) # settle on the floor
	use_keyboard()
	lt.open_bag()
	await process_frame
	check(not panel.has_focus(), "keyboard/mouse: the bag opens without pad focus")
	lt.close_bag()
	use_pad()
	lt.open_bag()
	await process_frame
	check(panel.has_focus(), "pad: the bag takes focus when it opens")
	var y0 := p.global_position.y
	pad_button(JOY_BUTTON_A)
	await frames(6)
	pad_button(JOY_BUTTON_A, false)
	check(med.owner_inventory == lt.pouch, "A moves the item under the pad cursor to the pouch")
	check(p.global_position.y >= y0 - 0.5, "A in the bag does not make the player jump")
	use_keyboard()
	await process_frame
	check(lt.bag_open and not panel.has_focus(), "a key press takes the pad focus away from the bag")
	use_pad()
	await process_frame
	check(panel.has_focus(), "the pad becoming active again focuses the open bag")
	pad_tap(JOY_BUTTON_B)
	await frames(1)
	check(not lt.bag_open and MouseCapture.captured, "B closes the bag without releasing the mouse")
	await teardown(w)


## #380 O2: A on an attachment in the bag grid mounts it on the gun in focus (the one the pad cursor last rested on).
func test_pad_a_mounts_an_attachment_on_the_gun_in_focus() -> void:
	await frames(2)
	var w := make_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	var scope := ItemStack.new(ItemRegistry.get_def(&"scope"))
	var junk := ItemStack.new(ItemRegistry.get_def(&"suppressor"))
	p.inventory.place(rifle, Vector2i.ZERO)
	p.inventory.place(scope, Vector2i(8, 3))
	p.inventory.place(junk, Vector2i(9, 3))
	await frames(10)
	use_pad()
	lt.open_bag()
	await process_frame
	pad_tap(JOY_BUTTON_DPAD_DOWN) # the cursor moves down the (1x4) rifle's cells and the rifle comes into focus
	check(panel.focus_gun() == rifle, "the pad cursor resting on a gun puts it in focus")
	panel.pad_cursor = scope.pos
	pad_tap(JOY_BUTTON_A)
	check(p.attaching and lt.bag_open, "A on a scope starts the mount swap; the bag stays open")
	check(panel.focus_gun() == rifle and scope.owner_inventory == p.inventory, "the scope stays in the bag until the swap ends")
	for i in 3: # the A tap also reads as just_pressed(jump) on the next physics frame: it must not cancel the swap
		await physics_frame
	check(p.attaching, "the swap survives the physics frames after the pad A that started it")
	panel.pad_cursor = scope.pos
	pad_tap(JOY_BUTTON_A)
	await frames(2)
	check(p.attaching and scope.owner_inventory == p.inventory, "a repeat A leaves the scope being mounted in the bag")
	await teardown(w)


## #380: in the bag the pad cursor reaches the three attachment boxes (Left off the bag grid's first column); B or
## Right backs out; A on an empty box does nothing; A on a filled box starts the removal swap, which survives the
## physics frames after that A (it also reads as jump) and applies 3 s later.
func test_bag_pad_reaches_the_attachment_boxes() -> void:
	await frames(2)
	var w := make_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	rifle.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	p.inventory.place(rifle, Vector2i(1, 0))
	await frames(10)
	use_pad()
	lt.open_bag()
	await process_frame
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	check(panel.focus_gun() == rifle and panel.pad_att == -1, "the cursor on the rifle puts it in focus")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	check(panel.pad_att == 0, "Left off the bag grid's first column lands on the MUZ box")
	pad_tap(JOY_BUTTON_B)
	await frames(1)
	check(panel.pad_att == -1 and lt.bag_open and panel.pad_cursor == Vector2i.ZERO, "B backs out to the bag grid, the bag stays open")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	check(panel.pad_att == -1 and lt.bag_open, "Right backs out to the bag grid too")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	pad_tap(JOY_BUTTON_DPAD_UP)
	check(panel.pad_att == 0, "Up on the first box stays there")
	pad_tap(JOY_BUTTON_A)
	for i in 3:
		await physics_frame
	check(lt.bag_open and not p.attaching and Attachments.key(rifle) == "scope", "A on the empty MUZ box does nothing")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(panel.pad_att == 1 and panel.focus_gun() == rifle, "Down walks to the OPT box, the rifle still in focus")
	pad_tap(JOY_BUTTON_A)
	check(p.attaching and lt.bag_open, "A on the filled OPT box starts the removal swap; the bag stays open")
	for i in 3: # the A tap also reads as just_pressed(jump) on the next physics frame: it must not cancel the swap
		await physics_frame
	check(p.attaching and Attachments.key(rifle) == "scope", "the swap survives the physics frames after that A; nothing moved yet")
	await frames(roundi(Player.ATTACH_TIME * Engine.physics_ticks_per_second) + 5)
	check(not p.attaching and rifle.attachments.is_empty() and p.inventory.count_of(&"scope") == 1,
			"after 3 s the scope is off the rifle and in the bag")
	await teardown(w)


## #380: on the stash screen the three attachment boxes are pad focus targets only while the pad is active; A on a
## filled box detaches at once, A on an empty box does nothing, and A on an attachment in a grid mounts it on the gun
## in focus.
func test_stash_pad_attachment_boxes() -> void:
	await frames(2)
	var profile := Profile.new()
	Profile.current = profile
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	rifle.attachments[Attachments.MUZZLE] = ItemRegistry.get_def(&"suppressor")
	profile.loadout.place(rifle, Vector2i.ZERO)
	var scope := ItemStack.new(ItemRegistry.get_def(&"scope"))
	profile.stash.place(scope, Vector2i.ZERO)
	use_keyboard()
	var screen := StashScreen.new()
	root.add_child(screen)
	await process_frame
	var vp := screen.get_viewport()
	var boxes: Array[Control] = screen._att_boxes
	check(boxes.size() == 3 and boxes.all(func(b: Control) -> bool: return b.focus_mode == Control.FOCUS_NONE),
			"keyboard/mouse: the three attachment boxes take no focus")
	use_pad()
	await process_frame
	check(boxes.all(func(b: Control) -> bool: return b.focus_mode == Control.FOCUS_ALL), "pad: the attachment boxes are focusable")
	var armor: Array = screen._pad_nav.filter(func(c: Control) -> bool: return c is StashScreen.ArmorSlotView)
	(armor.back() as Control).grab_focus()
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	check(vp.gui_get_focus_owner() == boxes[0], "Right from the last armor box reaches the MUZ box")
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	pad_tap(JOY_BUTTON_DPAD_DOWN)
	check(vp.gui_get_focus_owner() == boxes[2], "Down walks the boxes to MAG")
	pad_tap(JOY_BUTTON_DPAD_RIGHT)
	var f := vp.gui_get_focus_owner()
	check(f is StashScreen.GridView and (f as StashScreen.GridView).inv == profile.pouch, "Right from a box reaches the pouch")
	pad_tap(JOY_BUTTON_DPAD_LEFT)
	check(vp.gui_get_focus_owner() == boxes[0], "Left from the pouch returns to the boxes")
	check(screen.focus_gun() == rifle, "the gun in focus is the loadout's rifle")
	boxes[1].grab_focus()
	pad_a()
	await frames(3)
	check(Attachments.key(rifle) == "suppressor" and profile.stash.count_of(&"scope") == 1, "A on the empty OPT box does nothing")
	boxes[0].grab_focus()
	pad_a()
	await frames(3)
	check(rifle.attachments.is_empty() and profile.loadout.count_of(&"suppressor") == 1,
			"A on the filled MUZ box detaches the suppressor at once, into the rifle's grid")
	var stash_grid: StashScreen.GridView = screen._pad_nav.filter(
			func(c: Control) -> bool: return c is StashScreen.GridView and c.inv == profile.stash)[0]
	stash_grid.grab_focus()
	stash_grid.cursor = scope.pos
	pad_a()
	await frames(3)
	check(Attachments.mounted(rifle, Attachments.OPTIC) == ItemRegistry.get_def(&"scope") and scope.owner_inventory == null,
			"A on the scope in the stash mounts it on the rifle in focus")
	check(Attachments.key(Profile.load_profile().loadout.items().filter(
			func(s: ItemStack) -> bool: return s.def.id == &"rifle")[0]) == "scope", "and the change is saved")
	use_keyboard()
	await process_frame
	check(boxes.all(func(b: Control) -> bool: return b.focus_mode == Control.FOCUS_NONE), "a key press makes the boxes unfocusable again")
	screen.queue_free()
	Profile.current = null
	await process_frame


# --- #394: pad A wears armor from the raid bag -------------------------------------

## A raid world for the armor tests: an empty armor set, a bag grid of `bag_size`, the player settled on the floor. The
## bag is still closed (open_bag_with_pad opens it).
func armor_bag_world(bag_size := Vector2i(10, 6)) -> Dictionary:
	await frames(2) # drain the previous test's A tap (it still reads as just_pressed("jump"))
	var w := make_world()
	var p: Player = w.player
	p.armor = ArmorSet.new()
	p.inventory = Inventory.new(bag_size.x, bag_size.y)
	await frames(10) # settle on the floor
	return w


## Wakes the pad and opens the bag, so the bag panel holds the pad focus.
func open_bag_with_pad(w: Dictionary) -> void:
	use_pad()
	w.looting.open_bag()
	await process_frame


func test_pad_a_wears_bag_armor() -> void:
	var w := await armor_bag_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
	p.inventory.place(plate, Vector2i.ZERO)
	await open_bag_with_pad(w)
	var y0 := p.global_position.y
	pad_a()
	check(p.equipping, "pad A on bag-grid armor starts the equip")
	check(lt.bag_open, "pad A on bag-grid armor leaves the bag open (#773)")
	await frames(3)
	check(p.equipping, "the equip survives the next physics frames (the same A press is also jump)")
	check(p.global_position.y >= y0 - 0.5 and p.velocity.y >= 0.0, "the starting A press does not make the player hop")
	await teardown(w)


func test_pad_a_still_moves_pouch_armor_and_other_items() -> void:
	var w := await armor_bag_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	check(lt.pouch.place(vest, Vector2i.ZERO), "precondition: armor in the pouch")
	await open_bag_with_pad(w)
	panel.pad_grid = 1
	panel.pad_cursor = Vector2i.ZERO
	pad_a()
	check(not p.equipping and vest.owner_inventory == p.inventory, "A on pouch armor moves it to the bag, no equip")
	check(lt.bag_open, "the bag stays open after moving pouch armor")
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	var cell := Vector2i(5, 3)
	check(p.inventory.place(med, cell), "precondition: medkit in the bag")
	panel.pad_grid = 0
	panel.pad_cursor = cell
	pad_a()
	check(not p.equipping and med.owner_inventory == lt.pouch, "A on a non-armor bag item moves it to the pouch")
	await teardown(w)


func test_pad_a_on_bag_armor_with_no_room_keeps_the_bag_open() -> void:
	var w := await armor_bag_world(Vector2i(2, 4))
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var old := ItemStack.new(ItemRegistry.get_def(&"plate")) # 2x3 worn
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest")) # 2x2 in the bag
	p.armor.wear(old)
	check(p.inventory.place(vest, Vector2i.ZERO), "precondition: vest in the bag")
	check(p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"cap"))), "precondition: filler in the bag")
	check(not p.can_equip(vest), "precondition: no room in the bag for the worn plate")
	await open_bag_with_pad(w)
	check(panel.has_focus(), "precondition: the bag panel holds the pad focus")
	panel.pad_grid = 0
	panel.pad_cursor = Vector2i.ZERO
	pad_a()
	check(not p.equipping and lt.bag_open, "a refused swap does not equip and keeps the bag open")
	check(p.armor.piece(&"chest") == old and vest.owner_inventory == p.inventory, "nothing moved")
	await teardown(w)


func test_pad_bag_hint_mentions_wearing_armor() -> void:
	var h := LootPanel.hint_text(true, true)
	check("wear" in h and "{" not in h,
			"hint_text(bag, pad) says A wears armor (%s)" % h)
	check(LootPanel.hint_text(true, false) ==
			"click: hold  right: half  shift-click: pouch/wear/attach  drop on gun: attach  Shift+right: drop",
			"keyboard/mouse bag hint is unchanged")
	check(LootPanel.hint_text(false, true) ==
			InputGlyphs.fill_for("{ui_accept}: move  {ui_cancel}/{interact}: close", true),
			"pad container hint is unchanged")
	check(LootPanel.hint_text(false, false) ==
			InputGlyphs.fill_for("click: hold  right-click: half  shift-click: move  {interact}/{menu}: close", false),
			"keyboard/mouse container hint is unchanged")


## Pad A wearing armor on a ladder does not throw the player off it. The bag used that A, so its jump edge is
## stripped from the input frame and no ladder jump is buffered once the bag closes (#394). The bag stays open until the
## player closes it (#773), here right after the A.
func test_pad_a_wear_on_a_ladder_keeps_the_player_on_it() -> void:
	var w := await armor_bag_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	p.global_position = Vector2(LADDER_COL * TILE + 8, GROUND * TILE)
	p.velocity = Vector2.ZERO
	await frames(3)
	Input.action_press("move_up")
	await frames(8)
	Input.action_release("move_up")
	await frames(2)
	check(p.on_ladder, "precondition: the player holds the ladder")
	var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
	check(p.inventory.place(plate, Vector2i.ZERO), "precondition: plate in the bag")
	await open_bag_with_pad(w)
	pad_a()
	check(p.equipping and lt.bag_open, "pad A on bag armor starts the equip on the ladder; the bag stays open")
	lt.close_bag()
	var thrown := false
	for i in 6:
		await frames(1)
		thrown = thrown or not p.on_ladder or p.velocity.y < 0.0
	check(not thrown and p.on_ladder, "the A that started the wear does not throw the player off the ladder")
	check(p.equipping, "the equip survives on the ladder")
	await teardown(w)


## A jump pressed after the wear started is the player's own: only the physics tick that saw the bag's A loses it, so a
## Space press on a later tick still cancels the swap (#394), and so does a pad A once the bag is closed. In the open
## bag another A is the panel's: it neither cancels nor moves the piece (#773).
func test_a_later_jump_still_cancels_the_wear() -> void:
	for keyboard: bool in [false, true]:
		var what := "Space" if keyboard else "pad A"
		var w := await armor_bag_world()
		var p: Player = w.player
		var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
		check(p.inventory.place(plate, Vector2i.ZERO), "precondition: plate in the bag")
		await open_bag_with_pad(w)
		pad_a()
		await frames(2) # the tick that saw the bag's A has run; the next press lands on the tick after it
		check(p.equipping, "the wear survives the tick of the A that started it (%s case)" % what)
		if keyboard:
			key_tap(KEY_SPACE)
		else:
			pad_a()
			await frames(2)
			check(p.equipping and plate.owner_inventory == p.inventory, "another A in the open bag changes nothing")
			w.looting.close_bag()
			pad_a()
		await frames(2)
		check(not p.equipping, "a later %s press cancels the wear" % what)
		await teardown(w)


## With no panel open a jump press still jumps, from the pad's A and from Space (#394, #433).
func test_a_jump_with_no_panel_open_still_jumps() -> void:
	for keyboard: bool in [false, true]:
		var what := "Space" if keyboard else "pad A"
		var w := await armor_bag_world()
		var p: Player = w.player
		if keyboard:
			use_keyboard()
		else:
			use_pad()
		var y0 := p.global_position.y
		if keyboard:
			key_tap(KEY_SPACE)
		else:
			pad_a()
		var rose := false
		for i in 6:
			await frames(1)
			rose = rose or p.velocity.y < 0.0
		check(rose and p.global_position.y < y0 - 1.0,
				"%s with no panel open jumps (y %.1f from %.1f)" % [what, p.global_position.y, y0])
		await teardown(w)


## Pins the assumption under NetInput.consume_press (#394, #433): a pad A parsed between ticks or inside one is just
## pressed in exactly the physics tick counted Engine.get_physics_frames() + 1 when it was parsed, and in no other.
func test_a_pad_press_is_just_pressed_in_exactly_the_next_tick() -> void:
	for between: bool in [true, false]:
		var where := "between ticks" if between else "inside a tick"
		await frames(3)
		if between:
			await process_frame
		else:
			await physics_frame
		var seen := {Engine.get_physics_frames(): Input.is_action_just_pressed("jump")} # before the press: false
		var expect := Engine.get_physics_frames() + 1
		pad_button(JOY_BUTTON_A)
		for i in 4:
			await physics_frame
			seen[Engine.get_physics_frames()] = Input.is_action_just_pressed("jump")
		pad_button(JOY_BUTTON_A, false)
		var hits: Array = []
		for tick: int in seen:
			if seen[tick]:
				hits.append(tick)
		check(hits == [expect], "a pad A parsed %s is just pressed in tick %d only (saw %s)" % [where, expect, hits])
		await frames(2)


## Y in the bag drops the item and never starts a reload, though one could start; with no panel open the same Y reloads
## (the positive control, so the check is not vacuous) (#394, #433).
func test_pad_y_in_the_bag_does_not_reload() -> void:
	var w := await armor_bag_world()
	var p: Player = w.player
	var lt: Looting = w.looting
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	check(p.inventory.place(med, Vector2i.ZERO), "precondition: a medkit in the bag")
	check(p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 24)), "precondition: ammo in reserve")
	p.ammo = 1
	check(p.gun != null and p.ammo < p.gun.magazine_size and p.reserve_ammo() > 0, "precondition: a reload could start")
	await open_bag_with_pad(w)
	pad_tap(JOY_BUTTON_Y)
	await frames(3)
	check(p.inventory.with_uid(med.uid).is_empty(), "pad Y in the bag drops the item")
	check(not p.reloading and p.ammo == 1, "pad Y in the bag does not start a reload")
	lt.close_bag()
	await frames(3)
	use_pad()
	pad_tap(JOY_BUTTON_Y)
	await frames(3)
	check(p.reloading, "control: pad Y with no panel open reloads")
	await teardown(w)
