extends SceneTree
## Headless bag tests (#57): Tab opens your own inventory (raid grid + secure pouch) in a raid.
## Run: godot --headless --path . -s tests/test_bag.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const TILE := 16
const GROUND := 66

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_tab_opens_and_closes_the_bag()
	await test_tab_never_leaves_focus_on_a_button()
	await test_esc_closes_the_bag_without_releasing_the_mouse()
	await test_no_firing_while_the_bag_is_open()
	await test_clicking_moves_an_item_between_bag_and_pouch()
	await test_no_pouch_without_a_profile()
	await test_right_click_drops_a_pile_at_the_players_feet()
	await test_e_closes_the_bag_then_opens_a_container()
	await test_armor_slots_are_stacked_vertically_in_the_bag()
	await test_dragging_armor_onto_its_slot_starts_the_timed_swap()
	await test_shift_click_wears_armor_and_ctrl_click_no_longer_does()
	await test_a_click_in_the_open_bag_does_not_cancel_a_swap()
	await test_a_repeat_shift_click_during_an_armor_swap_moves_nothing()
	Sfx.sink = null
	print("bag tests: %d checks, %d failed" % [_checks, _failures])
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


func make_world(with_pouch := true) -> Dictionary:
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
	if with_pouch:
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


func press(action: StringName) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	var up := InputEventAction.new()
	up.action = action
	up.pressed = false
	Input.parse_input_event(up)
	Input.flush_buffered_events()


func click_at(pos: Vector2, button := MOUSE_BUTTON_LEFT, shift := true) -> void: # #179: a plain click now holds a stack; shift-click is the quick-move
	for down in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = button
		e.shift_pressed = shift
		e.pressed = down
		e.position = pos
		e.global_position = pos
		root.push_input(e)


## A real left button press or release through Input, as a mouse sends it, on an empty corner of the panel: the panel
## gets the click and "fire" reads it.
func mouse_fire(pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	e.position = Vector2(2, 2)
	e.global_position = e.position
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func hover_at(pos: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.position = pos
	e.global_position = pos
	root.push_input(e)


func teardown(w: Dictionary) -> void:
	Input.action_release("fire")
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	MouseCapture.reset()
	paused = false


func test_tab_opens_and_closes_the_bag() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	await frames(2)
	check(InputMap.has_action("inventory"), "there is an inventory action")
	check(not lt.bag_open and not panel.visible, "the bag starts closed")
	press(&"inventory")
	await frames(1)
	check(lt.bag_open and panel.visible, "Tab opens the bag and shows the panel")
	check(w.player.looting, "an open bag marks the player as busy")
	press(&"inventory")
	await frames(1)
	check(not lt.bag_open and not panel.visible and not w.player.looting, "Tab again closes it")
	await teardown(w)


func test_tab_never_leaves_focus_on_a_button() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var btn := Button.new()
	w.panel.get_parent().add_child(btn)
	await frames(2)
	btn.grab_focus()
	check(root.gui_get_focus_owner() == btn, "fixture: a button holds focus")
	press(&"inventory")
	await frames(1)
	check(lt.bag_open and root.gui_get_focus_owner() == null, "opening the bag leaves no focus on a button")
	btn.grab_focus()
	press(&"inventory")
	await frames(1)
	check(not lt.bag_open and root.gui_get_focus_owner() == null, "closing the bag leaves no focus on a button")
	await teardown(w)
	# The between-raid screen: Tab must not land on a stash or trader button either.
	Profile.current = Profile.new()
	var s := StashScreen.new()
	root.add_child(s)
	await process_frame
	var buttons := s.find_children("*", "Button", true, false)
	check(not buttons.is_empty() and buttons.all(func(x: Button) -> bool: return x.focus_mode == Control.FOCUS_NONE), "no stash screen button can take keyboard focus")
	s.set_trader_open(true)
	buttons[0].grab_focus()
	s.set_trader_open(false)
	check(root.gui_get_focus_owner() == null, "closing the trader panel leaves no focus behind")
	s.free()
	Profile.current = null


func test_esc_closes_the_bag_without_releasing_the_mouse() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	await frames(2)
	lt.open_bag()
	await frames(1)
	press(&"ui_cancel")
	await frames(1)
	check(not lt.bag_open, "Esc closes the bag")
	check(MouseCapture.captured, "that Esc does not release the mouse")
	press(&"ui_cancel")
	await frames(1)
	check(not MouseCapture.captured, "the next Esc releases the mouse as usual (control)")
	await teardown(w)


func test_no_firing_while_the_bag_is_open() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	await frames(2)
	lt.open_bag()
	var before := p.ammo
	Input.action_press("fire")
	await frames(10)
	check(p.ammo == before, "holding fire with the bag open fires nothing")
	Input.action_release("fire")
	lt.close_bag()
	Input.action_press("fire")
	await frames(10)
	check(p.ammo < before, "after closing, fire works again (control)")
	await teardown(w)


func test_clicking_moves_an_item_between_bag_and_pouch() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	p.inventory.place(med, Vector2i(2, 1))
	await frames(2)
	lt.open_bag()
	await process_frame
	var g := panel.grids()
	check(g[0] == p.inventory and g[1] == lt.pouch, "the bag panel shows the raid grid and the pouch")
	var origin := panel.get_global_rect().position
	click_at(origin + panel.grid_origin(0) + (Vector2(med.pos) + Vector2(0.5, 0.5)) * LootPanel.CELL)
	await frames(2)
	check(med.owner_inventory == lt.pouch, "clicking the medkit in the bag moves it to the pouch")
	click_at(origin + panel.grid_origin(1) + (Vector2(med.pos) + Vector2(0.5, 0.5)) * LootPanel.CELL)
	await frames(2)
	check(med.owner_inventory == p.inventory, "clicking it in the pouch moves it back to the bag")
	await teardown(w)


func test_no_pouch_without_a_profile() -> void:
	var w := make_world(false)
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	w.player.inventory.place(med, Vector2i(0, 0))
	await frames(2)
	lt.open_bag()
	await process_frame
	check(panel.grids()[1] == null, "with no profile the pouch section is hidden")
	check(not lt.bag_move(med) and med.owner_inventory == w.player.inventory, "nothing moves to a pouch that is not there")
	await teardown(w)


func test_right_click_drops_a_pile_at_the_players_feet() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	p.inventory.place(med, Vector2i(3, 2))
	await frames(2)
	lt.open_bag()
	await process_frame
	click_at(panel.get_global_rect().position + panel.grid_origin(0) + (Vector2(med.pos) + Vector2(0.5, 0.5)) * LootPanel.CELL, MOUSE_BUTTON_RIGHT) # shift + right-click drops (#179)
	await frames(2)
	check(p.inventory.items().is_empty(), "right-click takes the item out of the bag")
	var piles := get_nodes_in_group(LootContainer.GROUP).filter(func(n: Node) -> bool:
		return (n as LootContainer).kind == LootContainer.Kind.PILE and w.root.is_ancestor_of(n))
	check(piles.size() == 1, "and leaves one pile (%d)" % piles.size())
	if piles.size() == 1:
		var pile: LootContainer = piles[0]
		check(pile.global_position.is_equal_approx(p.global_position), "the pile is at the player's feet")
		check(pile.inventory.items().size() == 1 and pile.inventory.items()[0] == med, "the pile holds the dropped item")
		check(pile.is_in_group(FogOfWar.GROUP), "the pile joins the fog")
		check(lt.nearest() == pile, "E can pick the pile back up (nearest container)")
	await teardown(w)


func test_e_closes_the_bag_then_opens_a_container() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var c := LootContainer.crate(1)
	w.root.add_child(c)
	c.global_position = w.player.global_position + Vector2(8, 0)
	await frames(2)
	lt.open_bag()
	await frames(1)
	press(&"interact")
	await frames(1)
	check(not lt.bag_open and lt.is_open(), "E closes the bag and opens the container in range")
	check(w.player.looting, "the player stays busy while the container is open")
	await teardown(w)


func slot_center(panel: LootPanel, i: int) -> Vector2:
	return panel.get_global_rect().position + panel.slot_rect(i).get_center()


func cell_center(panel: LootPanel, s: ItemStack) -> Vector2:
	return panel.get_global_rect().position + panel.grid_origin(0) + (Vector2(s.pos) + Vector2(0.5, 0.5)) * LootPanel.CELL


func test_armor_slots_are_stacked_vertically_in_the_bag() -> void: # #309
	var w := make_world()
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	w.player.armor = ArmorSet.new()
	check(panel.slot_at(panel.slot_rect(0).get_center()) == &"", "no armor slots outside the bag")
	lt.open_bag()
	await process_frame
	for i in ArmorSet.SLOTS.size():
		var r := panel.slot_rect(i)
		check(panel.slot_at(r.get_center()) == ArmorSet.SLOTS[i], "slot %d (%s) is hit at its centre" % [i, ArmorSet.SLOTS[i]])
		if i > 0:
			var up := panel.slot_rect(i - 1)
			check(is_equal_approx(r.position.x, up.position.x) and r.position.y >= up.end.y,
				"slot %d sits straight below slot %d" % [i, i - 1])
	check(panel.slot_rect(3).end.x <= panel.grid_origin(0).x, "the slots sit left of the bag grid")
	await teardown(w)


func test_dragging_armor_onto_its_slot_starts_the_timed_swap() -> void: # #309
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	p.armor = ArmorSet.new()
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	p.inventory.place(vest, Vector2i(2, 1))
	await frames(2)
	lt.open_bag()
	await process_frame
	click_at(cell_center(panel, vest), MOUSE_BUTTON_LEFT, false)
	await frames(2)
	check(panel.cursor.held == vest, "a plain click picks the vest up")
	click_at(slot_center(panel, 0), MOUSE_BUTTON_LEFT, false) # head: wrong slot
	await frames(2)
	check(not p.equipping and panel.cursor.held == vest and lt.bag_open, "the vest on the head slot does nothing")
	click_at(slot_center(panel, 1), MOUSE_BUTTON_LEFT, false) # chest
	await frames(2)
	check(p.equipping, "dropping the vest on the chest slot starts the swap")
	check(panel.cursor.held == null and vest.owner_inventory == p.inventory, "the hand is empty and the vest is back in the bag until the swap ends")
	check(p.armor.piece(&"chest") == null and lt.bag_open, "nothing is worn yet and the bag stays open (#773)")
	p._equip_timer = 0.0 # the timer is the same one the old ctrl-click used: run it out
	p._update_equip(0.1)
	check(p.armor.piece(&"chest") == vest, "the swap completes into the chest slot")
	await teardown(w)


func test_shift_click_wears_armor_and_ctrl_click_no_longer_does() -> void: # #309
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	p.armor = ArmorSet.new()
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	p.inventory.place(vest, Vector2i(2, 1))
	await frames(2)
	lt.open_bag()
	await process_frame
	for down in [true, false]: # ctrl + left click: a plain hold now
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.ctrl_pressed = true
		e.pressed = down
		e.position = cell_center(panel, vest)
		e.global_position = e.position
		root.push_input(e)
	await frames(2)
	check(not p.equipping and panel.cursor.held == vest, "ctrl-click only picks the armor up; it does not equip")
	lt.release_hold()
	click_at(cell_center(panel, vest)) # shift-click
	await frames(2)
	check(p.equipping and vest.owner_inventory == p.inventory, "shift-click on armor starts the timed swap")
	await teardown(w)


## #773: the click that works the open bag is also the fire button. It never cancels the running swap, nor does the same
## press still held as the bag closes; a fresh press after closing does.
func test_a_click_in_the_open_bag_does_not_cancel_a_swap() -> void:
	for kind: String in ["armor", "attachment"]:
		var w := make_world()
		var lt: Looting = w.looting
		var p: Player = w.player
		var panel: LootPanel = w.panel
		p.armor = ArmorSet.new()
		var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
		var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
		var scope := ItemStack.new(ItemRegistry.get_def(&"scope"))
		p.inventory.place(vest, Vector2i(2, 1))
		p.inventory.place(rifle, Vector2i.ZERO)
		p.inventory.place(scope, Vector2i(8, 3))
		await frames(2)
		lt.open_bag()
		await process_frame
		hover_at(cell_center(panel, rifle))
		click_at(cell_center(panel, vest if kind == "armor" else scope))
		var swapping := func() -> bool: return p.equipping if kind == "armor" else p.attaching
		check(swapping.call() and lt.bag_open, "%s: the swap starts with the bag open" % kind)
		await frames(2)
		mouse_fire(true)
		check(Input.is_action_pressed("fire"), "%s: fixture: the click reads as fire" % kind)
		await frames(4)
		check(swapping.call(), "%s: a click held in the open bag does not cancel the swap" % kind)
		press(&"inventory")
		await frames(4)
		check(not lt.bag_open and swapping.call(), "%s: nor does that press, still held as the bag closes" % kind)
		mouse_fire(false)
		await frames(2)
		check(swapping.call(), "%s: closing the bag did not cancel the swap" % kind)
		mouse_fire(true)
		await frames(2)
		check(not swapping.call(), "%s: a fresh fire press after closing cancels it" % kind)
		mouse_fire(false)
		await teardown(w)


## #773: the bag stays open during the swap, so the gesture can be repeated: the armor piece stays in the bag, and an
## attachment that fits the gun in focus is left there too instead of quick-moving to the pouch.
func test_a_repeat_shift_click_during_an_armor_swap_moves_nothing() -> void:
	var w := make_world()
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	p.armor = ArmorSet.new()
	var vest := ItemStack.new(ItemRegistry.get_def(&"vest"))
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	var scope := ItemStack.new(ItemRegistry.get_def(&"scope"))
	p.inventory.place(vest, Vector2i(2, 1))
	p.inventory.place(rifle, Vector2i.ZERO)
	p.inventory.place(scope, Vector2i(8, 3))
	await frames(2)
	lt.open_bag()
	await process_frame
	hover_at(cell_center(panel, rifle))
	click_at(cell_center(panel, vest))
	check(p.equipping, "shift-click on the vest starts the swap")
	click_at(cell_center(panel, vest))
	check(p.equipping and vest.owner_inventory == p.inventory,
			"a repeat shift-click leaves the vest being worn in the bag")
	click_at(cell_center(panel, scope))
	check(p.equipping and not p.attaching and scope.owner_inventory == p.inventory,
			"shift-click on a scope for the gun in focus during the armor swap leaves it in the bag")
	p._equip_timer = 0.0
	p._update_equip(0.1)
	check(p.armor.piece(&"chest") == vest, "the armor swap completes")
	var helmet := ItemStack.new(ItemRegistry.get_def(&"helmet"))
	lt.pouch.place(helmet, Vector2i.ZERO)
	await frames(1)
	check(lt.wear(helmet), "a pouch helmet's swap starts")
	click_at(panel.get_global_rect().position + panel.grid_origin(1) + Vector2(0.5, 0.5) * LootPanel.CELL)
	check(p.equipping and helmet.owner_inventory == lt.pouch,
			"a repeat shift-click leaves the pouch helmet being worn in the pouch")
	await teardown(w)
