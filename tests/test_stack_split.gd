extends SceneTree
## Headless tests for Minecraft-style stack splitting (#179): left pick/place, right half / one, shift-click quick-move,
## drag-painting, on StackCursor + Inventory, then through the stash screen and the loot panel.
## Every gesture asserts that no unit is created or lost. Run: godot --headless --path . -s tests/test_stack_split.gd

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TMP := "user://test_stack_split_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	Profile.save_path = TMP
	await process_frame
	test_left_picks_up_and_places_the_whole_stack()
	test_left_merges_swaps_and_respects_the_stack_limit()
	test_right_picks_up_half_rounded_up()
	test_right_places_one()
	test_right_on_single_or_unstackable_acts_like_left()
	test_shift_click_quick_moves()
	test_drag_paint_spreads_evenly()
	test_right_drag_paints_one_each()
	test_paint_skips_other_items_and_respects_limit()
	test_release_puts_the_stack_back()
	await test_stash_screen_gestures()
	await test_stash_hint_fits_and_mentions_right_click()
	await test_loot_panel_gestures()
	await test_loot_panel_never_loses_a_held_stack()
	await test_freed_container_closes_panel()
	await test_transfer_with_freed_current()
	await test_stash_save_while_holding()
	test_failed_pick_keeps_origin()
	test_release_or_drop()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("stack split tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


## Units of `id` in every grid plus the cursor: the conserved quantity.
func total(id: StringName, invs: Array, cur: StackCursor = null) -> int:
	var n := 0
	for inv: Inventory in invs:
		n += inv.count_of(id)
	if cur != null and cur.held != null and cur.held.def.id == id:
		n += cur.held.count
	return n


func at(inv: Inventory, x: int, y := 0) -> ItemStack:
	return inv.item_at(Vector2i(x, y))


func test_left_picks_up_and_places_the_whole_stack() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	var s := stack(&"battery", 4)
	inv.place(s, Vector2i(0, 0))
	check(cur.left(inv, Vector2i(0, 0)) and cur.held == s and s.count == 4, "left click picks up the whole stack of 4")
	check(inv.items().is_empty() and total(&"battery", [inv], cur) == 4, "the grid is empty and the 4 are in hand")
	check(cur.left(inv, Vector2i(3, 1)) and cur.held == null and at(inv, 3, 1) == s, "left click on an empty cell places it")
	check(s.count == 4 and total(&"battery", [inv], cur) == 4, "count unchanged: 4")
	check(not cur.left(inv, Vector2i(5, 2)), "left click on an empty cell with an empty hand does nothing")


func test_left_merges_swaps_and_respects_the_stack_limit() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 3), Vector2i(0, 0))
	inv.place(stack(&"battery", 3), Vector2i(1, 0))
	cur.left(inv, Vector2i(0, 0))
	check(cur.left(inv, Vector2i(1, 0)), "left click on the same item merges")
	check(at(inv, 1).count == 4 and cur.held != null and cur.held.count == 2, "merge stops at the limit (4), 2 stay in hand")
	check(total(&"battery", [inv], cur) == 6, "merge at the limit conserves units (6)")
	check(not cur.left(inv, Vector2i(1, 0)), "a full same-item stack takes nothing more")
	check(total(&"battery", [inv], cur) == 6, "still 6")
	inv.place(stack(&"scrap", 1), Vector2i(3, 0))
	check(cur.left(inv, Vector2i(3, 0)) and cur.held.def.id == &"scrap", "left click on a different item swaps")
	check(at(inv, 3).def.id == &"battery" and at(inv, 3).count == 2, "the 2 batteries are now in the grid")
	check(total(&"battery", [inv], cur) == 6 and total(&"scrap", [inv], cur) == 1, "swap conserves both items")


func test_right_picks_up_half_rounded_up() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 4), Vector2i(0, 0))
	check(cur.right(inv, Vector2i(0, 0)) and cur.held.count == 2 and at(inv, 0).count == 2, "right-click on 4: 2 held, 2 left")
	check(total(&"battery", [inv], cur) == 4, "4 conserved")
	var inv2 := Inventory.new(6, 3)
	var cur2 := StackCursor.new()
	inv2.place(stack(&"ammo", 5), Vector2i(0, 0))
	cur2.right(inv2, Vector2i(0, 0))
	check(cur2.held.count == 3 and at(inv2, 0).count == 2, "half of 5 rounds up: 3 held, 2 left")
	check(cur2.held.owner_inventory == null, "the held half is a loose stack")


func test_right_places_one() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 4), Vector2i(0, 0))
	cur.right(inv, Vector2i(0, 0)) # holds 2
	check(cur.right(inv, Vector2i(4, 2)) and cur.held.count == 1 and at(inv, 4, 2).count == 1, "right-click on an empty cell places one")
	check(cur.right(inv, Vector2i(0, 0)) and at(inv, 0).count == 3 and cur.held == null, "the last held unit merges into the same item")
	check(total(&"battery", [inv], cur) == 4, "units conserved while placing one at a time (4)")
	# merging one into a full stack does nothing
	var full := Inventory.new(6, 3)
	var cur2 := StackCursor.new()
	full.place(stack(&"battery", 4), Vector2i(0, 0))
	full.place(stack(&"battery", 3), Vector2i(1, 0))
	cur2.left(full, Vector2i(1, 0))
	check(not cur2.right(full, Vector2i(0, 0)) and at(full, 0).count == 4 and cur2.held.count == 3, "right-click on a full stack places nothing")


func test_right_on_single_or_unstackable_acts_like_left() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	var one := stack(&"battery", 1)
	inv.place(one, Vector2i(0, 0))
	check(cur.right(inv, Vector2i(0, 0)) and cur.held == one and inv.items().is_empty(), "right-click on a 1-item stack picks it up whole")
	check(cur.right(inv, Vector2i(2, 2)) and cur.held == null and at(inv, 2, 2) == one, "right-click with a single held item places it whole")
	var gun := stack(&"pistol")
	inv.place(gun, Vector2i(4, 0))
	check(cur.right(inv, Vector2i(4, 0)) and cur.held == gun, "right-click on a non-stackable item picks it up whole, like a left click")
	check(cur.right(inv, Vector2i(5, 0)) and at(inv, 5, 0) == gun and cur.held == null, "and right-click places it whole")
	check(total(&"battery", [inv], cur) == 1 and total(&"pistol", [inv], cur) == 1, "nothing created or lost")


func test_shift_click_quick_moves() -> void:
	Profile.current = Profile.new()
	var p := Profile.current
	var s := stack(&"battery", 4)
	p.stash.place(s, Vector2i(0, 0))
	var all := [p.stash, p.loadout, p.pouch]
	check(p.quick_move(s, false), "shift-click (quick-move) on the stash stack of 4 succeeds")
	check(s.owner_inventory == p.loadout and s.count == 4, "the whole stack of 4 moved to the loadout")
	check(total(&"battery", all) == 4, "4 conserved")
	# a partial quick-move: the destination has a stack that tops up first, the rest keeps its own cell
	var q := stack(&"battery", 3)
	p.stash.place(q, Vector2i(2, 0))
	p.quick_move(q, false)
	check(total(&"battery", all) == 7, "quick-move onto an existing stack conserves units (7)")
	check(p.loadout.count_of(&"battery") + p.stash.count_of(&"battery") == 7 and p.loadout.items()[0].count <= 4, "no stack passes the limit")
	Profile.current = null


func test_drag_paint_spreads_evenly() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 4), Vector2i(0, 0))
	cur.left(inv, Vector2i(0, 0))
	check(cur.paint([{"inv": inv, "cell": Vector2i(2, 0)}, {"inv": inv, "cell": Vector2i(3, 0)}], false), "painting over 2 empty cells places something")
	check(at(inv, 2).count == 2 and at(inv, 3).count == 2 and cur.held == null, "drag-paint 4 over 2 empty slots gives 2+2")
	check(total(&"battery", [inv], cur) == 4, "4 conserved")
	var inv2 := Inventory.new(6, 3)
	var cur2 := StackCursor.new()
	inv2.place(stack(&"ammo", 7), Vector2i(0, 0))
	cur2.left(inv2, Vector2i(0, 0))
	cur2.paint([{"inv": inv2, "cell": Vector2i(1, 0)}, {"inv": inv2, "cell": Vector2i(2, 0)}, {"inv": inv2, "cell": Vector2i(3, 0)}], false)
	check(at(inv2, 1).count == 2 and at(inv2, 2).count == 2 and at(inv2, 3).count == 2 and cur2.held.count == 1, "7 over 3 slots: 2 each, the remainder 1 stays in hand")
	check(total(&"ammo", [inv2], cur2) == 7, "7 conserved")
	var a := Inventory.new(3, 1)
	var b := Inventory.new(3, 1)
	var cur3 := StackCursor.new()
	a.place(stack(&"ammo", 4), Vector2i(0, 0))
	cur3.left(a, Vector2i(0, 0))
	cur3.paint([{"inv": a, "cell": Vector2i(1, 0)}, {"inv": b, "cell": Vector2i(0, 0)}], false)
	check(at(a, 1).count == 2 and at(b, 0).count == 2, "painting spreads across two grids")
	check(total(&"ammo", [a, b], cur3) == 4, "4 conserved across grids")


func test_right_drag_paints_one_each() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 4), Vector2i(0, 0))
	cur.left(inv, Vector2i(0, 0))
	cur.paint([{"inv": inv, "cell": Vector2i(1, 0)}, {"inv": inv, "cell": Vector2i(2, 0)}, {"inv": inv, "cell": Vector2i(1, 0)}], true)
	check(at(inv, 1).count == 1 and at(inv, 2).count == 1 and cur.held.count == 2, "right-drag over 2 cells (one crossed twice) drops one in each, 2 left in hand")
	check(total(&"battery", [inv], cur) == 4, "4 conserved")


func test_paint_skips_other_items_and_respects_limit() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"scrap"), Vector2i(1, 0)) # 1x2 other item at (1,0)-(1,1)
	inv.place(stack(&"battery", 3), Vector2i(3, 0))
	inv.place(stack(&"battery", 4), Vector2i(0, 2))
	var held := stack(&"battery", 4)
	inv.place(held, Vector2i(5, 2))
	cur.left(inv, Vector2i(5, 2))
	cur.paint([{"inv": inv, "cell": Vector2i(1, 1)}, {"inv": inv, "cell": Vector2i(3, 0)}, {"inv": inv, "cell": Vector2i(0, 2)}, {"inv": inv, "cell": Vector2i(4, 2)}], false)
	check(at(inv, 3).count == 4 and at(inv, 0, 2).count == 4, "a stack with room is topped up to the limit; a full one is skipped")
	check(at(inv, 4, 2) != null and at(inv, 4, 2).count == 2 and cur.held != null and cur.held.count == 1, "the empty cell gets its share (2), the other item's cell is skipped, the unplaced 1 stays in hand")
	check(total(&"battery", [inv], cur) == 11, "11 batteries conserved with limits in play")
	check(not cur.paint([{"inv": inv, "cell": Vector2i(1, 1)}], false), "painting with an empty hand does nothing")


func test_release_puts_the_stack_back() -> void:
	var inv := Inventory.new(6, 3)
	var cur := StackCursor.new()
	inv.place(stack(&"battery", 4), Vector2i(2, 1))
	cur.right(inv, Vector2i(2, 1)) # 2 held, 2 stay
	check(cur.release() and cur.held == null, "release empties the hand")
	check(inv.items().size() == 1 and at(inv, 2, 1).count == 4, "the half merges back into its stack")
	var s := stack(&"pistol")
	inv.place(s, Vector2i(0, 0))
	cur.left(inv, Vector2i(0, 0))
	inv.place(stack(&"battery"), Vector2i(0, 0)) # something took its cell while held
	cur.release([inv])
	check(cur.held == null and s.owner_inventory == inv, "a stack whose cell was taken goes to the first fit")


# --- the screens -----------------------------------------------------------------

func click_event(button: int, pressed: bool, pos: Vector2, shift := false) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = pressed
	e.position = pos
	e.global_position = pos
	e.shift_pressed = shift
	return e


func grid_views(screen: Control) -> Array:
	return screen.find_children("*", "Control", true, false).filter(func(c: Node) -> bool: return c is StashScreen.GridView)


func test_stash_screen_gestures() -> void:
	Profile.current = Profile.new()
	var p := Profile.current
	var screen: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	var all := [p.stash, p.loadout, p.pouch]
	var base := total(&"battery", all)
	p.stash.place(stack(&"battery", 4), Vector2i(0, 5))
	var before := total(&"battery", all)
	check(before == base + 4, "fixture: a stack of 4 batteries in the stash")
	var grid: StashScreen.GridView = grid_views(screen).filter(func(g: StashScreen.GridView) -> bool: return g.inv == p.stash)[0]
	var cell_px := func(c: Vector2i) -> Vector2: return (Vector2(c) + Vector2(0.5, 0.5)) * StashScreen.CELL
	grid._gui_input(click_event(MOUSE_BUTTON_RIGHT, true, cell_px.call(Vector2i(0, 5))))
	grid._gui_input(click_event(MOUSE_BUTTON_RIGHT, false, cell_px.call(Vector2i(0, 5))))
	check(screen.cursor.held != null and screen.cursor.held.count == 2 and p.stash.item_at(Vector2i(0, 5)).count == 2, "stash: a real right-click event holds half (2 held, 2 left)")
	check(total(&"battery", all, screen.cursor) == before, "stash: units conserved after the half pick-up")
	grid._gui_input(click_event(MOUSE_BUTTON_LEFT, true, cell_px.call(Vector2i(3, 5))))
	grid._gui_input(click_event(MOUSE_BUTTON_LEFT, false, cell_px.call(Vector2i(3, 5))))
	check(not screen.cursor.is_holding() and p.stash.item_at(Vector2i(3, 5)).count == 2, "stash: a left click places the held stack")
	# drag-paint: pick the 2 at (3,5), press on (5,5), drag to (6,5), release
	screen.on_cell_pressed(p.stash, Vector2i(3, 5), MOUSE_BUTTON_LEFT)
	screen.on_cell_pressed(p.stash, Vector2i(5, 5), MOUSE_BUTTON_LEFT)
	screen.on_drag_motion(grid.position + cell_px.call(Vector2i(6, 5)))
	screen.on_cell_released()
	check(p.stash.item_at(Vector2i(5, 5)).count == 1 and p.stash.item_at(Vector2i(6, 5)).count == 1 and not screen.cursor.is_holding(), "stash: dragging a held 2 across 2 empty cells gives 1+1")
	check(total(&"battery", all, screen.cursor) == before, "stash: units conserved after the drag")
	# shift-click quick-moves a stack to the loadout
	screen.on_cell_pressed(p.stash, Vector2i(0, 5), MOUSE_BUTTON_LEFT, true)
	check(p.stash.item_at(Vector2i(0, 5)) == null and p.loadout.count_of(&"battery") >= 2, "stash: shift-click quick-moves the stack to the loadout")
	check(not screen.cursor.is_holding() and total(&"battery", all, screen.cursor) == before, "stash: shift-click holds nothing and conserves units")
	# a stack left in hand is put back when the screen is left
	screen.on_cell_pressed(p.stash, Vector2i(5, 5), MOUSE_BUTTON_LEFT)
	check(screen.cursor.is_holding(), "fixture: holding a battery")
	screen.release_held()
	check(not screen.cursor.is_holding() and total(&"battery", all) == before, "stash: release_held puts it back, nothing lost")
	screen.queue_free()
	await process_frame
	Profile.current = null


func test_stash_hint_fits_and_mentions_right_click() -> void:
	Profile.current = Profile.new()
	var screen: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	var font := ThemeDB.fallback_font
	# The text players see (templates filled), for both devices and both states (#152).
	for pad in [false, true]:
		for raid in [true, false]:
			var text := StashScreen.help_text(raid, pad)
			if not pad:
				check(text.to_lower().contains("right-click"), "stash controls hint mentions right-click: " + text)
			var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
			check(16.0 + w < 466.0, "the %s hint (raid %s: %d px at x=16) stops before the credits label at x=470" % ["pad" if pad else "keyboard", raid, w])
	screen.queue_free()
	await process_frame
	Profile.current = null


func test_loot_panel_gestures() -> void:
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
	await process_frame
	player.inventory.place(stack(&"battery", 4), Vector2i(0, 0))
	looting.open_bag()
	await process_frame
	var all := [player.inventory, looting.pouch]
	var px := func(i: int, c: Vector2i) -> Vector2: return panel.grid_origin(i) + (Vector2(c) + Vector2(0.5, 0.5)) * LootPanel.CELL
	var tap := func(button: int, pos: Vector2, shift := false) -> void:
		panel._gui_input(click_event(button, true, pos, shift))
		panel._gui_input(click_event(button, false, pos, shift))
	tap.call(MOUSE_BUTTON_RIGHT, px.call(0, Vector2i(0, 0)))
	check(panel.cursor.held != null and panel.cursor.held.count == 2 and player.inventory.item_at(Vector2i(0, 0)).count == 2, "loot panel: right-click holds half (2 held, 2 left)")
	tap.call(MOUSE_BUTTON_RIGHT, px.call(1, Vector2i(1, 1)))
	check(looting.pouch.item_at(Vector2i(1, 1)).count == 1 and panel.cursor.held.count == 1, "loot panel: right-click on an empty pouch cell places one")
	tap.call(MOUSE_BUTTON_LEFT, px.call(0, Vector2i(5, 5)))
	check(not panel.cursor.is_holding() and player.inventory.item_at(Vector2i(5, 5)).count == 1, "loot panel: a left click places the held stack")
	check(total(&"battery", all, panel.cursor) == 4, "loot panel: 4 conserved")
	# drag-paint: hold the 2 at (0,0), press (0,1) in the bag, drag to the pouch (0,0)
	tap.call(MOUSE_BUTTON_LEFT, px.call(0, Vector2i(0, 0)))
	panel._gui_input(click_event(MOUSE_BUTTON_LEFT, true, px.call(0, Vector2i(0, 1))))
	var move := InputEventMouseMotion.new()
	move.position = px.call(1, Vector2i(0, 0))
	panel._gui_input(move)
	panel._gui_input(click_event(MOUSE_BUTTON_LEFT, false, px.call(1, Vector2i(0, 0))))
	check(player.inventory.item_at(Vector2i(0, 1)).count == 1 and looting.pouch.item_at(Vector2i(0, 0)).count == 1 and not panel.cursor.is_holding(), "loot panel: dragging a held 2 over a bag cell and a pouch cell gives 1+1")
	check(total(&"battery", all, panel.cursor) == 4, "loot panel: 4 conserved after the drag")
	# shift-click quick-moves to the other grid
	tap.call(MOUSE_BUTTON_LEFT, px.call(0, Vector2i(5, 5)), true)
	check(player.inventory.item_at(Vector2i(5, 5)) == null and looting.pouch.count_of(&"battery") >= 2, "loot panel: shift-click quick-moves the stack")
	# a held stack goes back when the panel closes
	tap.call(MOUSE_BUTTON_LEFT, px.call(0, Vector2i(0, 1)))
	check(panel.cursor.is_holding(), "fixture: holding a battery")
	looting.close_bag()
	check(not panel.cursor.is_holding() and total(&"battery", all) == 4, "loot panel: closing returns the held stack, nothing lost")
	# the controls hint mentions right-click (the hint is drawn from _draw: check the source string)
	check(FileAccess.get_file_as_string("res://scripts/loot/loot_panel.gd").contains("right-click: half"), "loot panel controls hint mentions right-click")
	root_node.queue_free()
	await process_frame


func fill(inv: Inventory) -> void:
	while inv.auto_place(stack(&"battery", 1)):
		pass


## Every battery in the player's grids, the pouch, every container in the world (piles included) and the cursor.
func world_total(looting: Looting, panel: LootPanel) -> int:
	var n := panel.cursor.held.count if panel.cursor.held != null else 0
	n += looting.player.inventory.count_of(&"battery") + looting.pouch.count_of(&"battery")
	for c in looting.get_tree().get_nodes_in_group(LootContainer.GROUP):
		n += (c as LootContainer).inventory.count_of(&"battery")
	return n


## A raid-like world with a 4-battery stack picked up on the cursor, from the bag or from a crate.
func panel_world(bag: bool, full: bool, gone: bool) -> Dictionary:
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
	await process_frame
	var crate := LootContainer.crate(1)
	crate.inventory = Inventory.new(4, 3)
	root_node.add_child(crate)
	crate.global_position = player.global_position
	var src: Inventory = player.inventory
	if bag:
		looting.open_bag()
	else:
		src = crate.inventory
	src.place(stack(&"battery", 4), Vector2i(0, 0))
	if not bag:
		looting.try_open()
	await process_frame
	var px := panel.grid_origin(0) + Vector2(0.5, 0.5) * LootPanel.CELL
	panel._gui_input(click_event(MOUSE_BUTTON_LEFT, true, px))
	panel._gui_input(click_event(MOUSE_BUTTON_LEFT, false, px))
	if full:
		fill(player.inventory)
		fill(looting.pouch)
	if gone and not bag:
		root_node.remove_child(crate) # gone from the world (freed later by the test)
	return {"crate": crate, "root": root_node, "player": player, "looting": looting, "panel": panel, "hud": hud}


func piles(looting: Looting) -> int:
	return looting.get_tree().get_nodes_in_group(LootContainer.GROUP).filter(func(c: Node) -> bool: return (c as LootContainer).kind == LootContainer.Kind.PILE).size()


func test_loot_panel_never_loses_a_held_stack() -> void:
	# bag mode, grids full: closing the panel drops the held 4 at the player's feet as a pile
	var w: Dictionary = await panel_world(true, true, false)
	var looting: Looting = w.looting
	var panel: LootPanel = w.panel
	check(panel.cursor.is_holding(), "fixture: holding from the bag")
	var before := world_total(looting, panel)
	looting.close_bag()
	await process_frame
	check(not panel.cursor.is_holding(), "close with full grids: the hand is empty")
	check(world_total(looting, panel) == before and piles(looting) == 1, "close with full grids: all %d batteries conserved, dropped as a pile" % before)
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame
	# container mode, container gone, grids full
	w = await panel_world(false, true, true)
	looting = w.looting
	panel = w.panel
	check(panel.cursor.is_holding(), "fixture: holding from a crate")
	before = world_total(looting, panel)
	looting.close()
	await process_frame
	check(not panel.cursor.is_holding() and world_total(looting, panel) == before, "close with container gone and grids full: count conserved (%d)" % before)
	check(piles(looting) == 1, "...and the stack lies in a pile")
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame
	# container gone, room in the player's grid: it goes to the player
	w = await panel_world(false, false, true)
	looting = w.looting
	panel = w.panel
	before = world_total(looting, panel)
	looting.close()
	check(world_total(looting, panel) == before and piles(looting) == 0 and w.player.inventory.count_of(&"battery") == 4, "close with container gone: the stack goes to the player's grid")
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame
	# panel leaves the tree while holding (scene change), full grids and container gone
	w = await panel_world(false, true, true)
	looting = w.looting
	panel = w.panel
	before = world_total(looting, panel)
	w.root.remove_child(w.hud) # runs LootPanel._exit_tree
	await process_frame
	check(not panel.cursor.is_holding() and world_total(looting, panel) == before, "panel leaving the tree while holding: count conserved (%d)" % before)
	check(piles(looting) == 1, "...dropped as a pile")
	w.hud.free()
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame
	# bag mode, full grids, panel leaves the tree
	w = await panel_world(true, true, false)
	looting = w.looting
	panel = w.panel
	before = world_total(looting, panel)
	w.root.remove_child(w.hud)
	await process_frame
	check(not panel.cursor.is_holding() and world_total(looting, panel) == before, "bag: panel leaving the tree with full grids conserves the count")
	w.hud.free()
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame
	# extraction / death: the raid asks Looting to release the hold directly
	w = await panel_world(true, false, false)
	looting = w.looting
	panel = w.panel
	before = world_total(looting, panel)
	check(looting.release_hold() and not panel.cursor.is_holding() and world_total(looting, panel) == before, "release_hold (raid end) puts the stack back, count conserved")
	# a grid the player cannot reach refuses cursor gestures
	var stranger := Inventory.new(4, 3)
	stranger.place(stack(&"battery", 2), Vector2i(0, 0))
	check(not looting.hold_click(panel.cursor, stranger, Vector2i(0, 0), false) and stranger.count_of(&"battery") == 2, "a grid the player cannot reach refuses the click")
	w.root.queue_free()
	if w.has("crate") and not w.crate.is_inside_tree():
		w.crate.free()
	await process_frame


## #231: a container that is freed (not just removed) while its panel is open closes the panel, conserving items.
## Units per item id across the cursor, player, pouch and every container.
func world_counts(looting: Looting, panel: LootPanel) -> Dictionary:
	var d := {}
	var invs: Array = [looting.player.inventory, looting.pouch]
	for c in looting.get_tree().get_nodes_in_group(LootContainer.GROUP):
		invs.append((c as LootContainer).inventory)
	for inv: Inventory in invs:
		for s in inv.items():
			d[s.def.id] = d.get(s.def.id, 0) + s.count
	if panel.cursor.held != null:
		d[panel.cursor.held.def.id] = d.get(panel.cursor.held.def.id, 0) + panel.cursor.held.count
	return d


func crate_counts(crate: LootContainer) -> Dictionary:
	var d := {}
	for s in crate.inventory.items():
		d[s.def.id] = d.get(s.def.id, 0) + s.count
	return d


func test_freed_container_closes_panel() -> void:
	for held in [true, false]:
		for full in [false, true]:
			for how in ["free+tick", "free+close", "queue_free+tick", "queue_free+close"]:
				var via_tick: bool = how.ends_with("tick")
				var tag := "freed container (held %s, full %s, %s)" % [held, full, how]
				var w: Dictionary = await panel_world(false, full, false)
				var looting: Looting = w.looting
				var panel: LootPanel = w.panel
				if not held:
					panel.cursor.release() # back into the crate: the cursor is empty
				check(looting.is_open() and panel.visible, tag + ": fixture: panel open")
				var before := world_counts(looting, panel)
				var crate: LootContainer = w.crate
				var gone := crate_counts(crate) # a freed crate takes exactly its own contents with it
				var closed_hits := [0]
				looting.closed.connect(func(_c: LootContainer) -> void: closed_hits[0] += 1)
				if how.begins_with("free"):
					crate.free()
				else:
					crate.queue_free()
					await process_frame
				check(not is_instance_valid(crate), tag + ": fixture: crate freed")
				if via_tick:
					looting._physics_process(0.016)
					check(not looting.is_open() and not panel.visible, tag + ": panel closed within one physics tick")
				else:
					looting.close()
				await process_frame
				check(not looting.is_open() and not panel.visible, tag + ": panel closed")
				check(closed_hits[0] == 1, tag + ": closed emitted once")
				check(not panel.cursor.is_holding(), tag + ": hand empty")
				var after := world_counts(looting, panel)
				var ids := {}
				for id in before:
					ids[id] = true
				for id in after:
					ids[id] = true
				for id in ids:
					check(after.get(id, 0) == before.get(id, 0) - gone.get(id, 0), tag + ": %s conserved per id (%d - %d -> %d)" % [id, before.get(id, 0), gone.get(id, 0), after.get(id, 0)])
				w.root.queue_free()
				await process_frame


func test_transfer_with_freed_current() -> void:
	var w: Dictionary = await panel_world(false, false, false)
	var looting: Looting = w.looting
	var s := stack(&"battery", 1)
	looting.player.inventory.place(s, Vector2i(9, 5))
	w.crate.free()
	check(not looting.transfer(s), "transfer with a freed current returns false")
	check(looting.player.inventory.item_at(Vector2i(9, 5)) == s, "the stack stays put")
	w.root.queue_free()
	await process_frame


func test_failed_pick_keeps_origin() -> void:
	var a := Inventory.new(4, 3)
	var b := Inventory.new(4, 3)
	var cur := StackCursor.new()
	cur.origin = a
	check(not cur.left(b, Vector2i(3, 2)) and cur.origin == a, "a pick of an empty cell leaves origin untouched")


func test_stash_save_while_holding() -> void:
	Profile.current = Profile.new()
	var p := Profile.current
	var screen: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	var all := [p.stash, p.loadout, p.pouch]
	p.stash.place(stack(&"battery", 4), Vector2i(0, 5))
	p.stash.place(stack(&"helmet"), Vector2i(5, 5))
	var before := total(&"battery", all)
	screen.cursor.left(p.stash, Vector2i(0, 5))
	check(screen.cursor.is_holding(), "fixture: holding 4 batteries")
	screen.on_cell_pressed(p.stash, Vector2i(5, 5), MOUSE_BUTTON_LEFT, true) # shift-click saves: the hold is released first
	check(not screen.cursor.is_holding() and p.armor.piece(&"head") != null, "a shift-click while holding releases the stack, then acts")
	var loaded := Profile.load_profile()
	p.armor.take_off(&"head")
	p.stash.auto_place(stack(&"helmet"))
	screen.on_cell_pressed(p.stash, p.stash.items().filter(func(x: ItemStack) -> bool: return x.def.id == &"helmet")[0].pos, MOUSE_BUTTON_LEFT)
	check(p.armor.piece(&"head") != null, "a plain click on armor (empty hand) still wears it")
	check(total(&"battery", [loaded.stash, loaded.loadout, loaded.pouch]) == before, "stash: a save made while holding keeps all %d batteries after reload" % before)
	# _exit_tree: release, then save
	var cell := p.stash.items()[0].pos if not p.stash.items().is_empty() else Vector2i.ZERO
	screen.cursor.left(p.stash, cell)
	var held_before := screen.cursor.is_holding()
	root.remove_child(screen)
	loaded = Profile.load_profile()
	check(held_before and not screen.cursor.is_holding() and total(&"battery", [loaded.stash, loaded.loadout, loaded.pouch]) == before, "stash: leaving the tree while holding releases and saves")
	screen.free()
	Profile.current = null


func test_release_or_drop() -> void:
	var dropped: Array[ItemStack] = []
	var ok_drop := func(s: ItemStack) -> bool:
		dropped.append(s)
		return true
	var bad_drop := func(_s: ItemStack) -> bool: return false
	# fits: no drop call
	var inv := Inventory.new(6, 3)
	inv.place(stack(&"battery", 4), Vector2i(0, 0))
	var cur := StackCursor.new()
	cur.left(inv, Vector2i(0, 0))
	check(cur.release_or_drop([], ok_drop) and dropped.is_empty() and not cur.is_holding() and total(&"battery", [inv]) == 4, "release_or_drop: a stack that fits goes back and drop is never called")
	check(StackCursor.new().release_or_drop([], ok_drop) and dropped.is_empty(), "release_or_drop: an empty hand is true without dropping")
	# does not fit: the origin was refilled after the pick and there are no fallbacks
	var pebble := ItemDef.make(&"pebble_470", "Pebble", Vector2i.ONE, 0.1)
	var home := Inventory.new(1, 1)
	home.place(ItemStack.new(pebble, 1), Vector2i(0, 0))
	var cur2 := StackCursor.new()
	cur2.left(home, Vector2i(0, 0))
	home.place(ItemStack.new(pebble, 1), Vector2i(0, 0))
	check(cur2.is_holding() and not home.auto_place(ItemStack.new(pebble, 1)), "fixture: the held stack has nowhere to go")
	var held := cur2.held
	check(cur2.release_or_drop([], ok_drop) and dropped.size() == 1 and dropped[0] == held and not cur2.is_holding(), "release_or_drop: a stack that does not fit is dropped and the hand emptied")
	# invalid Callable / failing drop keep the stack (push_error is expected; run_all only greps SCRIPT ERROR/FAIL:)
	var cur3 := StackCursor.new()
	cur3.left(home, Vector2i(0, 0))
	home.place(ItemStack.new(pebble, 1), Vector2i(0, 0))
	var h3 := cur3.held
	check(cur3.is_holding() and not cur3.release_or_drop([], Callable()) and cur3.held == h3, "release_or_drop: an invalid Callable returns false and keeps the stack")
	check(not cur3.release_or_drop([], bad_drop) and cur3.held == h3 and cur3.is_holding(), "release_or_drop: a drop returning false returns false and keeps the stack")
