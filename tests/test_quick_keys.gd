extends SceneTree
## Headless quick-use key tests (#182): Heal / Throw / Use tap, hold-wheel selection, mouse and pad aim, HUD state.
## Run: godot --headless --path . -s tests/test_quick_keys.gd
## Real Player under the real physics loop; keys go through the Input singleton, the wheel is aimed with synthesized
## InputEventMouseMotion / joypad events, items live in the real Inventory.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const T := Level.TILE
const HEAL := ItemDef.QUICK_HEAL
const THROW := ItemDef.QUICK_THROW
const USE := ItemDef.QUICK_USE

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_categories_and_entries()
	test_index_for()
	await test_auto_follows_best_med()
	await test_hold_and_tap()
	await test_selected_med_overrides_auto()
	await test_wheel_mouse()
	await test_wheel_stick()
	await test_throw_lists_throwables()
	await test_use_key_is_empty()
	await test_stack_checks()
	await test_looting_and_other_keys()
	await test_hud_helpers()
	await test_hold_switch_off()
	await test_consumed_item_leaves_open_wheel()
	await test_wheel_gated_on_mouse_capture()
	await test_failed_open_does_not_retry()
	test_input_map_and_controls()
	test_entry_pos()
	test_point_stick()
	test_sample_keys()
	await test_quick_wheel_visibility_centre_and_filter()
	print("quick keys tests: %d checks, %d failed" % [_checks, _failures])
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


func _send(e: InputEvent) -> void:
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func pad_button(b: JoyButton, pressed := true) -> void:
	var e := InputEventJoypadButton.new()
	e.device = 0
	e.button_index = b
	e.pressed = pressed
	_send(e)


func pad_axis(axis: JoyAxis, value: float) -> void:
	var e := InputEventJoypadMotion.new()
	e.device = 0
	e.axis = axis
	e.axis_value = value
	_send(e)


func stick_to(dir: Vector2) -> void:
	pad_axis(JOY_AXIS_RIGHT_X, dir.x)
	pad_axis(JOY_AXIS_RIGHT_Y, dir.y)


func mouse_move(relative: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.position = Vector2(100, 100)
	e.relative = relative
	_send(e)


## The direction of sector `i` of `n` (0 at the top, clockwise).
func sector_dir(i: int, n: int) -> Vector2:
	return Vector2.from_angle(-PI / 2.0 + TAU * i / n)


func make_world(ids: Array, hp := 100.0) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	root_node.add_child(level)
	root_node.add_child(player)
	root.add_child(root_node)
	player.global_position = Vector2(6 * T + 8, 66 * T)
	var inv := Inventory.new(6, 6)
	for id in ids:
		var d: ItemDef = id if id is ItemDef else ItemRegistry.get_def(id)
		inv.auto_place(ItemStack.new(d))
	player.inventory = inv
	player.hp = hp
	return {"root": root_node, "player": player, "inv": inv}


func teardown(w: Dictionary) -> void:
	for a in ["fire", "jump", "use_med", "throw_grenade", "use_item", "move_right"]:
		Input.action_release(a)
	pad_button(JOY_BUTTON_DPAD_DOWN, false)
	pad_button(JOY_BUTTON_LEFT_SHOULDER, false)
	stick_to(Vector2.ZERO)
	Sfx.sink = null
	QuickSlots.THROW_HOLD_CHARGES = true
	QuickSlots.HOLD_OPENS_WHEEL = true # the H2 switch and the capture are restored on every path, pass or fail
	MouseCapture.captured = true
	w.root.queue_free()
	await frames(2)


func press(action: String, n: int) -> void:
	Input.action_press(action)
	await frames(n)
	Input.action_release(action)
	await frames(1)


func count_of(inv: Inventory, id: StringName) -> int:
	return QuickSlots.count_of(inv, id)


# --- pure logic -----------------------------------------------------------

func test_categories_and_entries() -> void:
	check(ItemRegistry.get_def(&"bandage").quick_category == HEAL and ItemRegistry.get_def(&"medkit").quick_category == HEAL,
			"meds are in the Heal category")
	check(ItemRegistry.get_def(&"frag").quick_category == THROW, "frag is in the Throw category")
	check(ItemRegistry.get_def(&"scrap").quick_category == &"", "scrap is in no quick category")
	var inv := Inventory.new(6, 6)
	check(QuickSlots.entries(HEAL, inv) == [QuickSlots.AUTO], "Heal always lists Auto, even with no meds")
	check(QuickSlots.entries(THROW, inv).is_empty() and QuickSlots.entries(USE, inv).is_empty(), "Throw and Use are empty with nothing in the bag")
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	check(QuickSlots.entries(HEAL, inv) == [QuickSlots.AUTO, &"bandage", &"medkit"],
			"Heal entries: Auto, then one per item id in registry order (two medkits are one entry)")
	var q := QuickSlots.new()
	q.select(HEAL, &"medkit")
	check(q.effective_id(HEAL, inv) == &"medkit", "a selected item in the bag applies")
	inv.remove(QuickSlots.stack_of(inv, &"medkit"))
	check(q.effective_id(HEAL, inv) == &"medkit", "one medkit left: still applies")
	inv.remove(QuickSlots.stack_of(inv, &"medkit"))
	check(q.effective_id(HEAL, inv) == QuickSlots.AUTO, "the last medkit gone: Heal falls back to Auto (read-only lookup)")
	check(q.selection(HEAL) == &"medkit", "the lookup alone does not mutate the selection")
	q.prune(inv)
	check(q.selection(HEAL) == QuickSlots.AUTO, "prune clears the stale selection")
	var q2 := QuickSlots.new()
	var inv2 := Inventory.new(6, 6)
	inv2.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag")))
	q2.select(THROW, &"gone")
	check(q2.effective_id(THROW, inv2) == &"frag", "Throw falls back to the first available item")
	check(QuickSlots.HOLD_OPENS_WHEEL, "HOLD_OPENS_WHEEL (the H2 switch) exists and defaults to true")


func test_index_for() -> void:
	for n in [1, 2, 3, 4, 6]:
		var ok := true
		for i in n:
			ok = ok and QuickSlots.index_for(sector_dir(i, n), n) == i
		check(ok, "index_for maps every sector direction back to its entry for n = %d" % n)
	check(QuickSlots.index_for(Vector2.UP, 4) == 0 and QuickSlots.index_for(Vector2.RIGHT, 4) == 1
			and QuickSlots.index_for(Vector2.DOWN, 4) == 2 and QuickSlots.index_for(Vector2.LEFT, 4) == 3,
			"four sectors: up, right, down, left clockwise from the top")
	check(QuickSlots.index_for(Vector2.UP, 0) == -1, "no entries: no sector")


# --- AC1: Auto -------------------------------------------------------------

func test_auto_follows_best_med() -> void:
	var cases := [[20.0, &"bandage"], [30.0, &"medkit"], [70.0, &"medkit"]]
	for c in cases:
		var w := make_world([&"bandage", &"medkit"], 100.0 - c[0])
		var p: Player = w.player
		await frames(2)
		check(p.best_med().def.id == c[1], "best_med at %d missing is the %s (unchanged)" % [c[0], c[1]])
		check(p.quick_stack(HEAL).def.id == c[1], "Auto picks the %s at %d HP missing" % [c[1], c[0]])
		check(QuickKeyBar.item_def(p, HEAL).id == c[1] and QuickKeyBar.is_auto(p, HEAL),
				"the HUD cell shows the %s, marked Auto, at %d missing" % [c[1], c[0]])
		await teardown(w)
	var w2 := make_world([&"bandage", &"medkit"], 80.0)
	await frames(2)
	await press("use_med", 2)
	check(w2.player.med_using and w2.player._med_stack.def.id == &"bandage", "a tap on Auto starts the bandage at 20 missing")
	await teardown(w2)


# --- AC3: hold opens, tap does not --------------------------------------------

func test_hold_and_tap() -> void:
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	Input.action_press("use_med")
	await frames(2)
	check(not p.quick.is_open(), "a short press does not open the wheel")
	Input.action_release("use_med")
	await frames(1)
	check(p.med_using and not p.quick.is_open(), "the tap acts on release: a med starts and no wheel opened")
	p.cancel_med()
	await frames(1)
	Input.action_press("use_med")
	await frames(20)
	check(p.quick.is_open() and p.quick.open_category == HEAL, "a hold opens the Heal wheel")
	check(not p.med_using, "opening the wheel starts no med")
	check(p.quick.open_entries == [QuickSlots.AUTO, &"bandage", &"medkit"], "the wheel lists Auto, bandage, medkit")
	mouse_move(sector_dir(1, 3) * 60.0)
	await frames(1)
	check(p.quick.highlight == 1, "mouse motion toward sector 1 lights the bandage")
	Input.action_release("use_med")
	await frames(2)
	check(not p.quick.is_open(), "release closes the wheel")
	check(p.quick.selection(HEAL) == &"bandage", "release over an entry selects it")
	check(not p.med_using and count_of(w.inv, &"bandage") == 1, "release only selects: nothing was used")
	Input.action_press("use_med")
	await frames(20)
	mouse_move(Vector2(3, 3))
	await frames(1)
	check(p.quick.highlight == -1, "inside the deadzone nothing is lit")
	Input.action_release("use_med")
	await frames(2)
	check(p.quick.selection(HEAL) == &"bandage" and not p.med_using, "release with nothing lit keeps the old selection (cancel)")
	await teardown(w)


# --- AC2: selection overrides Auto, last item falls back ----------------------

func test_selected_med_overrides_auto() -> void:
	var w := make_world([&"bandage", &"medkit"], 80.0)
	var p: Player = w.player
	await frames(2)
	check(p.quick_stack(HEAL).def.id == &"bandage", "at 20 missing Auto would pick the bandage")
	Input.action_press("use_med")
	await frames(20)
	mouse_move(sector_dir(2, 3) * 60.0)
	await frames(1)
	Input.action_release("use_med")
	await frames(2)
	check(p.quick.selection(HEAL) == &"medkit", "the medkit was selected on the wheel")
	check(QuickKeyBar.item_def(p, HEAL).id == &"medkit" and not QuickKeyBar.is_auto(p, HEAL), "the HUD cell now shows the medkit, not Auto")
	await press("use_med", 2)
	check(p.med_using and p._med_stack.def.id == &"medkit", "a tap uses the selected medkit where Auto would use the bandage")
	await frames(330) # the medkit takes 5 s
	check(not p.med_using and p.hp == 100.0, "the medkit finished and healed to full")
	check(count_of(w.inv, &"medkit") == 0 and count_of(w.inv, &"bandage") == 1, "the medkit was consumed, the bandage untouched")
	check(p.quick.selection(HEAL) == QuickSlots.AUTO, "with the last medkit gone the selection fell back to Auto")
	p.hp = 80.0
	await frames(2)
	check(QuickKeyBar.item_def(p, HEAL).id == &"bandage" and QuickKeyBar.is_auto(p, HEAL), "the HUD is back on Auto's pick (bandage)")
	await teardown(w)
	# remove() of a selected item mid-raid (dropped, stolen) falls back too
	var w2 := make_world([&"bandage", &"medkit"], 50.0)
	var p2: Player = w2.player
	await frames(2)
	p2.quick.select(HEAL, &"medkit")
	check(p2.quick_stack(HEAL).def.id == &"medkit", "selected medkit applies at 50 HP")
	w2.inv.remove(QuickSlots.stack_of(w2.inv, &"medkit"))
	check(p2.quick_stack(HEAL).def.id == &"bandage", "removing the selected item falls back to Auto at once")
	await teardown(w2)


# --- AC4: mouse and controller ------------------------------------------------

func test_wheel_mouse() -> void:
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	Input.action_press("use_med")
	await frames(20)
	var lit: Array[int] = []
	for i in 3:
		p.quick.close()
		p.quick.open(HEAL, w.inv)
		mouse_move(sector_dir(i, 3) * 60.0)
		await frames(1)
		lit.append(p.quick.highlight)
	check(lit == [0, 1, 2], "mouse motion lights each of the three sectors in turn")
	check(p.quick.mouse_used, "the wheel noted the mouse was used (the cursor is warped back on close)")
	await teardown(w)


func test_wheel_stick() -> void:
	QuickSlots.THROW_HOLD_CHARGES = false # these cases exercise the Throw wheel; by default a Throw hold charges the throw (#183)
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	pad_button(JOY_BUTTON_DPAD_DOWN) # Heal on the pad
	await frames(20)
	check(p.quick.is_open() and p.quick.open_category == HEAL, "holding the pad's Heal button opens the wheel")
	stick_to(sector_dir(2, 3))
	await frames(2)
	check(p.quick.highlight == 2, "the right stick toward sector 2 lights the medkit")
	stick_to(Vector2.ZERO)
	await frames(2)
	check(p.quick.highlight == 2, "the stick back at centre keeps the last entry lit")
	pad_button(JOY_BUTTON_DPAD_DOWN, false)
	await frames(2)
	check(not p.quick.is_open() and p.quick.selection(HEAL) == &"medkit", "releasing the button selects the lit entry")
	await teardown(w)
	QuickSlots.THROW_HOLD_CHARGES = false # teardown restored the default
	# Throw on LB, same gesture
	var w2 := make_world([&"frag", ItemRegistry.get_def(&"frag")], 100.0)
	var rock := ItemDef.make(&"test_rock", "Rock", Vector2i(1, 1), 0.1, 1, 1)
	rock.quick_category = THROW
	w2.inv.auto_place(ItemStack.new(rock))
	var p2: Player = w2.player
	await frames(2)
	pad_button(JOY_BUTTON_LEFT_SHOULDER)
	await frames(20)
	check(p2.quick.is_open() and p2.quick.open_category == THROW, "holding LB opens the Throw wheel")
	stick_to(sector_dir(1, p2.quick.open_entries.size()))
	await frames(2)
	pad_button(JOY_BUTTON_LEFT_SHOULDER, false)
	await frames(2)
	check(p2.quick.selection(THROW) == &"test_rock", "the stick picked the second throwable")
	await teardown(w2)


# --- AC5: Throw lists every throwable --------------------------------------------

func test_throw_lists_throwables() -> void:
	QuickSlots.THROW_HOLD_CHARGES = false # the Throw wheel is the non-default switch position (#183)
	var rock := ItemDef.make(&"test_rock", "Rock", Vector2i(1, 1), 0.1, 3, 1)
	rock.quick_category = THROW
	var w := make_world([&"frag", &"scrap", rock], 100.0)
	var p: Player = w.player
	await frames(2)
	check(QuickSlots.entries(THROW, w.inv) == [&"frag", &"test_rock"], "Throw lists every throwable in the bag (and not scrap)")
	check(p.quick_stack(THROW).def.id == &"frag", "with no selection a tap throws the first listed throwable")
	Input.action_press("throw_grenade")
	await frames(20)
	check(p.quick.is_open() and p.quick.open_category == THROW, "holding Q opens the Throw wheel")
	mouse_move(sector_dir(1, 2) * 60.0)
	await frames(1)
	Input.action_release("throw_grenade")
	await frames(2)
	check(p.quick.selection(THROW) == &"test_rock" and count_of(w.inv, &"frag") == 1, "the rock was selected; nothing was thrown")
	await press("throw_grenade", 2)
	await frames(1)
	check(count_of(w.inv, &"test_rock") == 0 and count_of(w.inv, &"frag") == 1, "a tap throws the selected throwable (the rock), not the frag")
	check(p.quick.selection(THROW) == QuickSlots.AUTO, "the rock is gone: the selection fell back")
	await press("throw_grenade", 2)
	check(count_of(w.inv, &"frag") == 0, "the next tap throws the frag")
	await teardown(w)
	var w2 := make_world([&"scrap"], 100.0)
	await frames(2)
	Input.action_press("throw_grenade")
	await frames(20)
	check(not w2.player.quick.is_open(), "no throwables: holding Q opens no wheel")
	Input.action_release("throw_grenade")
	await frames(2)
	check(count_of(w2.inv, &"scrap") == 1, "no throwables: the release throws nothing")
	await teardown(w2)


func test_use_key_is_empty() -> void:
	var w := make_world([&"bandage", &"frag"], 50.0)
	var p: Player = w.player
	await frames(2)
	await press("use_item", 2)
	check(not p.med_using and count_of(w.inv, &"frag") == 1, "a tap on the empty Use key does nothing")
	Input.action_press("use_item")
	await frames(20)
	check(not p.quick.is_open(), "an empty Use category opens no wheel")
	Input.action_release("use_item")
	await frames(2)
	var stim := ItemDef.make(&"test_stim", "Stim", Vector2i(1, 1), 0.1, 1, 1)
	stim.quick_category = USE
	w.inv.auto_place(ItemStack.new(stim))
	await frames(1)
	check(QuickSlots.entries(USE, w.inv) == [&"test_stim"], "a Use item lists on the Use wheel (the category is read from ItemDef)")
	Input.action_press("use_item")
	await frames(20)
	check(p.quick.is_open() and p.quick.open_category == USE, "a hold on Use opens its wheel once an item exists")
	Input.action_release("use_item")
	await frames(2)
	await teardown(w)


# --- D4: the simulation re-checks the stack -------------------------------------

func test_stack_checks() -> void:
	var w := make_world([&"bandage", &"scrap", &"frag"], 50.0)
	var p: Player = w.player
	await frames(2)
	var scrap := QuickSlots.stack_of(w.inv, &"scrap")
	check(not p.start_med(scrap) and not p.med_using, "start_med refuses a stack that is not a med")
	var ghost := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	check(not p.start_med(ghost) and not p.med_using, "start_med refuses a med that is not in the bag")
	check(p.throw_grenade(-1.0, scrap) == null and count_of(w.inv, &"scrap") == 1, "throw_grenade refuses a non-throwable stack")
	var ghost_frag := ItemStack.new(ItemRegistry.get_def(&"frag"))
	check(p.throw_grenade(-1.0, ghost_frag) == null and count_of(w.inv, &"frag") == 1, "throw_grenade refuses a throwable not in the bag")
	check(p.start_med(QuickSlots.stack_of(w.inv, &"bandage")), "start_med accepts a med in the bag")
	await teardown(w)


# --- long press rules --------------------------------------------------------------

func test_looting_and_other_keys() -> void:
	var w := make_world([&"bandage", &"frag"], 50.0)
	var p: Player = w.player
	await frames(2)
	p.looting = true
	Input.action_press("use_med")
	await frames(20)
	check(not p.quick.is_open(), "no wheel while looting")
	Input.action_release("use_med")
	await frames(2)
	check(p.med_using, "a long F press while looting still starts a med on release (as before)")
	p.cancel_med()
	p.looting = false
	await frames(2)
	Input.action_press("use_med")
	await frames(20)
	check(p.quick.is_open(), "Heal wheel open")
	await press("throw_grenade", 2)
	check(count_of(w.inv, &"frag") == 1 and p.quick.open_category == HEAL, "a Q tap during the Heal wheel throws nothing and opens no second wheel")
	p.looting = true
	await frames(2)
	check(not p.quick.is_open(), "opening the loot panel closes the wheel without committing")
	p.looting = false
	Input.action_release("use_med")
	await frames(2)
	check(not p.med_using, "releasing the key after a forced close is not a tap")
	await teardown(w)


# --- HUD helpers -----------------------------------------------------------------------

func test_hud_helpers() -> void:
	var vp := Vector2(640, 360)
	var heal := QuickKeyBar.cell_rect(0, vp)
	var wb := WeaponBar.cell_rect(Player.MAX_SLOTS - 1, vp)
	check(heal.position.x > wb.end.x and heal.end.y == wb.end.y, "quick cells sit right of the weapon bar, bottom-aligned")
	check(QuickKeyBar.cell_rect(2, vp).end.x <= vp.x, "all three cells fit on screen")
	check(QuickKeyBar.key_text(HEAL) == "F" and QuickKeyBar.key_text(THROW) == "Q" and QuickKeyBar.key_text(USE) == "X", "cells show F, Q and X")
	var w := make_world([&"bandage"], 50.0)
	await frames(2)
	check(QuickWheel.entry_label(w.player, QuickSlots.AUTO) == "AUTO: Bandage", "the Auto entry names the med it would pick")
	check(QuickWheel.entry_label(w.player, &"medkit") == "Medkit", "an item entry shows its name")
	check(QuickKeyBar.item_def(w.player, THROW) == null and QuickKeyBar.item_def(w.player, USE) == null, "empty cells have no item")
	var world_root: Node = w.player.get_parent()
	var wheel := QuickWheel.new()
	wheel.player = w.player
	world_root.add_child(wheel)
	await process_frame
	await process_frame
	check(not wheel.visible, "the wheel is hidden while closed")
	Input.action_press("use_med")
	await frames(20)
	await process_frame
	check(wheel.visible, "the wheel shows while a quick key is held")
	Input.action_release("use_med")
	await teardown(w)


func test_hold_switch_off() -> void:
	QuickSlots.HOLD_OPENS_WHEEL = false
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	Input.action_press("use_med")
	await frames(20)
	check(not p.quick.is_open(), "HOLD_OPENS_WHEEL off: a hold opens no wheel")
	Input.action_release("use_med")
	await frames(2)
	check(p.med_using, "HOLD_OPENS_WHEEL off: the hold acts as a tap on release")
	await teardown(w)


# --- review fixes (#218) ---------------------------------------------------------

func test_consumed_item_leaves_open_wheel() -> void:
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	var wheel := QuickWheel.new()
	wheel.player = p
	p.get_parent().add_child(wheel)
	Input.action_press("use_med")
	await frames(20)
	mouse_move(sector_dir(2, 3) * 60.0)
	await frames(1)
	check(p.quick.open_entries == [QuickSlots.AUTO, &"bandage", &"medkit"] and p.quick.highlight == 2, "the medkit is lit on an open wheel")
	var kit := QuickSlots.stack_of(w.inv, &"medkit")
	w.inv.remove(kit)
	await frames(2)
	await process_frame
	check(p.quick.open_entries == [QuickSlots.AUTO, &"bandage"], "a consumed item is pruned from the open wheel")
	check(p.quick.highlight == -1, "the highlight on a pruned entry clears")
	p.quick.open_entries = [QuickSlots.AUTO, &"medkit"] # a stale snapshot (the old crash: stack_of(...).def on a consumed item)
	p.quick.highlight = 1
	wheel.queue_redraw()
	await process_frame
	await process_frame
	check(QuickWheel.entry_label(p, &"medkit") == "Medkit", "_draw and entry_label survive a stale entry")
	p.quick.prune(w.inv)
	check(QuickWheel.entry_label(null, &"medkit") == "", "entry_label tolerates a null player")
	Input.action_release("use_med")
	await frames(2)
	check(p.quick.selection(HEAL) == QuickSlots.AUTO, "release after the prune selects nothing dead")
	await teardown(w)


func test_wheel_gated_on_mouse_capture() -> void:
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	MouseCapture.captured = false
	Input.action_press("use_med")
	await frames(20)
	check(not p.quick.is_open(), "a hold in the Esc menu (mouse released) opens no wheel")
	Input.action_release("use_med")
	await frames(2)
	check(not p.med_using, "a tap in the Esc menu starts no med")
	MouseCapture.captured = true
	Input.action_press("use_med")
	await frames(20)
	check(p.quick.is_open(), "captured again: the hold opens the wheel")
	MouseCapture.captured = false
	await frames(2)
	check(not p.quick.is_open(), "releasing the capture closes an open wheel")
	check(p.quick.selection(HEAL) == QuickSlots.AUTO and not p.med_using, "closing on release of capture commits and uses nothing")
	Input.action_release("use_med")
	await frames(2)
	MouseCapture.captured = true
	await frames(2)
	check(not p.med_using, "a key released in the menu does not tap when the capture returns")
	await teardown(w)


func test_failed_open_does_not_retry() -> void:
	QuickSlots.THROW_HOLD_CHARGES = false # the Throw wheel is the non-default switch position (#183)
	var w := make_world([&"bandage"], 50.0)
	var p: Player = w.player
	await frames(2)
	Input.action_press("throw_grenade")
	await frames(20)
	check(not p.quick.is_open(), "a hold with nothing to throw opens no wheel")
	w.inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"frag")))
	await frames(5)
	check(not p.quick.is_open(), "a frag picked up mid-hold does not pop the wheel")
	Input.action_release("throw_grenade")
	await frames(2)
	Input.action_press("throw_grenade")
	await frames(20)
	check(p.quick.is_open() and p.quick.open_category == THROW, "a fresh hold after the release opens the wheel")
	Input.action_release("throw_grenade")
	await frames(2)
	await teardown(w)


# --- AC6: input map and Controls ------------------------------------------------

func test_input_map_and_controls() -> void:
	check(InputMap.has_action("use_item"), "use_item is in the input map")
	var has_x := false
	var has_lt := false
	for e in InputMap.action_get_events("use_item"):
		if e is InputEventKey and (e as InputEventKey).physical_keycode == KEY_X:
			has_x = true
		if e is InputEventJoypadMotion and (e as InputEventJoypadMotion).axis == JOY_AXIS_TRIGGER_LEFT \
				and (e as InputEventJoypadMotion).axis_value > 0.0:
			has_lt = true
	check(has_x and has_lt, "use_item is bound to X and the left trigger")
	var clash := false
	for a in InputMap.get_actions():
		if a == &"use_item" or String(a).begins_with("ui_"):
			continue
		for e in InputMap.action_get_events(a):
			if e is InputEventKey and (e as InputEventKey).physical_keycode == KEY_X:
				clash = true
	check(not clash, "no other action is bound to X")
	var rows := {}
	for r in PauseMenu.controls(false):
		rows[r[0]] = r[1]
	check(String(rows.get("Heal (hold: pick)", "")).begins_with("F"), "Controls lists Heal on F")
	check(String(rows.get("Throw (hold: pick)", "")).begins_with("Q"), "Controls lists Throw on Q")
	check(String(rows.get("Use item (no items yet)", "")).begins_with("X"), "Controls lists Use item on X")
	check(PauseMenu.controls(true).any(func(r: Array) -> bool: return r[0] == "Use item (no items yet)" and String(r[1]).contains("LT")), "Controls shows the pad trigger for Use item")


# --- direct QuickSlots coverage (#469) -------------------------------------------------

func test_entry_pos() -> void:
	var c := Vector2(200, 150)
	check(QuickSlots.entry_pos(0, 1, c, 40.0) == c and QuickSlots.entry_pos(0, 0, c, 40.0) == c,
			"entry_pos: n <= 1 returns the centre")
	var top_ok := true
	for n in range(2, 9):
		top_ok = top_ok and QuickSlots.entry_pos(0, n, c, 40.0) == Vector2(200, 110)
	check(top_ok, "entry_pos: entry 0 of n is straight above the centre")
	check(QuickSlots.entry_pos(1, 4, c, 40.0) == Vector2(240, 150) and QuickSlots.entry_pos(2, 4, c, 40.0) == Vector2(200, 190)
			and QuickSlots.entry_pos(3, 4, c, 40.0) == Vector2(160, 150), "entry_pos: four entries go right, down, left clockwise")
	var snapped := true
	for n in range(2, 9):
		for i in n:
			var p := QuickSlots.entry_pos(i, n, Vector2(10.4, 20.6), 37.3)
			snapped = snapped and p == p.round()
	check(snapped, "entry_pos: positions are pixel-snapped even for a fractional centre and radius")
	var consistent := true
	for n in range(2, 9):
		for i in n:
			consistent = consistent and QuickSlots.index_for(QuickSlots.entry_pos(i, n, c, 40.0) - c, n) == i
	check(consistent, "entry_pos: agrees with index_for for n = 2..8")


func test_point_stick() -> void:
	var inv := Inventory.new(6, 6)
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"bandage")))
	inv.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	var q := QuickSlots.new()
	q.point_stick(Vector2.RIGHT)
	check(q.highlight == -1, "point_stick: ignored while the wheel is closed")
	check(q.open(HEAL, inv) and q.open_entries.size() == 3, "point_stick: the Heal wheel opens with three entries")
	q.point_stick(sector_dir(1, 3) * (QuickSlots.STICK_DEADZONE * 0.5))
	check(q.highlight == -1, "point_stick: below the deadzone nothing is lit")
	q.point_stick(sector_dir(1, 3))
	check(q.highlight == 1, "point_stick: past the deadzone lights index_for(v, n)")
	q.point_stick(sector_dir(2, 3) * (QuickSlots.STICK_DEADZONE * 0.5))
	check(q.highlight == 1, "point_stick: below the deadzone keeps the last highlight")
	q.point_stick(sector_dir(2, 3))
	check(q.highlight == 2, "point_stick: a new direction past the deadzone re-lights")
	q.point_stick(Vector2.ZERO)
	check(q.highlight == 2, "point_stick: back at centre keeps the last one")


func test_sample_keys() -> void:
	var keys := QuickSlots.sample_keys()
	check(keys.has("down") and keys.has("pressed") and keys.has("stick"), "sample_keys: returns down, pressed and stick")
	var all_present := true
	var none_held := true
	for cat in QuickSlots.CATEGORIES:
		var act: StringName = QuickSlots.ACTIONS[cat]
		all_present = all_present and keys.down.has(act) and keys.pressed.has(act)
		none_held = none_held and keys.down.get(act, true) == false and keys.pressed.get(act, true) == false
	check(all_present and keys.down.size() == 3 and keys.pressed.size() == 3, "sample_keys: the three quick-key actions are present")
	check(none_held, "sample_keys: nothing down or pressed when no input is held")
	check(keys.stick is Vector2 and (keys.stick as Vector2) == Vector2.ZERO, "sample_keys: the stick is a zero Vector2 at rest")


# --- direct QuickWheel coverage (#639) -------------------------------------------------

func test_quick_wheel_visibility_centre_and_filter() -> void:
	var lone := QuickWheel.new()
	root.add_child(lone)
	await process_frame
	await process_frame
	check(lone.mouse_filter == Control.MOUSE_FILTER_IGNORE, "QuickWheel: _ready sets MOUSE_FILTER_IGNORE")
	check(not lone.visible, "QuickWheel: with player == null the wheel is hidden after _process")
	lone.queue_free()
	var w := make_world([&"bandage", &"medkit"], 50.0)
	var p: Player = w.player
	await frames(2)
	var wheel := QuickWheel.new()
	wheel.player = p
	p.get_parent().add_child(wheel)
	await process_frame
	await process_frame
	check(not wheel.visible, "QuickWheel: with a player and a closed quick state it stays hidden")
	check(p.quick.open(HEAL, w.inv), "QuickWheel: the quick state opens for the visibility check")
	await process_frame
	check(wheel.visible, "QuickWheel: opening the quick state makes _process show the wheel")
	p.quick.close()
	await process_frame
	check(not wheel.visible, "QuickWheel: closing the quick state hides the wheel again")
	await teardown(w)
	check(QuickWheel.centre(Vector2(641, 361)) == Vector2(320, 180), "QuickWheel.centre floors an odd viewport")
	check(QuickWheel.centre(Vector2(640, 360)) == Vector2(320, 180), "QuickWheel.centre of 640x360 is (320, 180)")
