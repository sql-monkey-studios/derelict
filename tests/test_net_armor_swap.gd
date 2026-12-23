extends SceneTree
## A refused armor swap keeps the bag open in a networked raid (#434; design.md "Changing armor in a raid"). Run:
## godot --headless --path . -s tests/test_net_armor_swap.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, no mobs. A
## logs in with a vest (a 2x2 chest piece) in its raid bag and the rest of the bag full of 1x1 cards, and the server
## puts a plate (2x3, also chest) on A's avatar: the vest's cells are too small for the plate, so swapping the vest in
## has no room for the piece it replaces and is refused. A's client builds the real LootPanel and sends real
## input to it.
## A started swap leaves the bag open too (#773): neither the server nor the panel closes it.
##   (a) shift-click on the vest in the bag grid, refused: the server avatar does not equip, the server's bag and then
##       A's mirrored bag stay open
##   (b) pad A on the vest, refused: the same
##   (c) the vest dropped on the chest slot with the mouse (WEAR_HELD), refused: the same
##   (d) with the plate off, a shift-click on the vest starts the equip, and the server's bag and A's stay
##       open (#773)
##   (e) the same plate-off swap by dropping the held vest on the chest slot with the mouse (WEAR_HELD)
##   (f) fire in the open bag during the swap cancels nothing and draws no shot; a fresh press after closing cancels (#773)

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 150.0
## Server ticks watched after a refused press, and further ticks for the mirror to reach A.
const WATCH_TICKS := 12
const MIRROR_TICKS := 30

var H: NetHarness
var S: NetRaid
var A: NetRaid
var a_id := 0
## The intents A's panel sent, in order.
var sent: Array = []


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	H.loadouts["a"] = _fixture_a
	if await _start():
		await scenario_shift_click_refused()
		await scenario_pad_a_refused()
		await scenario_drop_on_slot_refused()
		await scenario_shift_click_accepted()
		await scenario_drop_on_slot_accepted()
		await scenario_fire_in_the_open_bag()
	H.cleanup()
	print("net armor swap tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


## A's profile fixture: an SMG (#773, (f) needs an automatic gun) and a vest in the bag, then 1x1 cards until nothing
## more fits.
func _fixture_a(p: Profile) -> void:
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"smg")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"vest")))
	while p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"captain_id"))):
		pass


func _start() -> bool:
	var started: bool = await H.start(SEED, false)
	S = H.S
	A = H.A
	if not started:
		return false
	a_id = H.a_id
	if not await H.wait(func() -> bool: return A.client.own_tick >= 0, "A's own-state mirror"):
		return false
	if not await H.settle():
		return false
	A.build_loot_ui()
	A.looting.net_send = func(i: Dictionary) -> void:
		sent.append(i.duplicate(true))
		A.send_raid_intent(i)
	_pad(JOY_BUTTON_GUIDE, true) # wakes the pad; Guide is bound to nothing
	_pad(JOY_BUTTON_GUIDE, false)
	var av := H.avatar(a_id)
	var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
	av.armor.wear(plate) # the server's fixture change: the plate is on A's chest
	return check(A.loot_panel != null and A.looting.is_networked() and av.armor.piece(&"chest") == plate,
			"fixture: A has its loot UI, the plate on its server avatar's chest")


# --- input ------------------------------------------------------------------------------------------------------------

## A joypad button event, fed through the real Input pipeline.
func _pad(b: JoyButton, pressed: bool) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.device = 0
	e.button_index = b
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	return e


## A left mouse button event straight into A's loot panel.
func _mouse(pos: Vector2, pressed: bool, shift := false) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	e.position = pos
	e.shift_pressed = shift
	A.loot_panel._gui_input(e)


## A press and release on a cell of A's bag grid.
func _click_cell(cell: Vector2i, shift: bool) -> void:
	var pos: Vector2 = A.loot_panel.grid_origin(0) + (Vector2(cell) + Vector2(0.5, 0.5)) * LootPanel.CELL
	_mouse(pos, true, shift)
	_mouse(pos, false, shift)


# --- helpers ----------------------------------------------------------------------------------------------------------

## The server's Looting session for A (the intent actor).
func _server_looting() -> Looting:
	return (S.server.peers[a_id] as NetServer.Peer).looting


## Opens A's bag and waits for the server and A to show it open.
func _open_bag() -> bool:
	A.looting.open_bag()
	var open := func() -> bool:
		return A.looting.bag_open and _server_looting().bag_open and A.loot_panel.visible
	return await H.wait(open, "A's bag to open, on the server and on A")


## A's mirrored vest, in A's bag grid.
func _vest() -> ItemStack:
	for s: ItemStack in A.client.bag.items():
		if s.def.id == &"vest":
			return s
	return null


## The refusal precondition, on the server, for the vest in the avatar's bag.
func _refused_fixture() -> bool:
	var av := H.avatar(a_id)
	var found := av.inventory.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"vest")
	return check(not found.is_empty() and not av.can_equip(found[0]) and not av.equipping,
			"fixture: the server avatar cannot equip the vest (no room for the plate it replaces)")


## After a refused press: the server avatar never starts equipping, its bag and then A's mirrored bag stay open.
func _expect_still_open(what: String) -> void:
	var av := H.avatar(a_id)
	var equipped := false
	for i in WATCH_TICKS:
		await H.ticks(1)
		equipped = equipped or av.equipping
	await H.ticks(MIRROR_TICKS) # the server's OWN reaches A when its bag changes: a closed one would show by now
	check(not equipped and not av.equipping, "%s: the server avatar does not start equipping" % what)
	check(_server_looting().bag_open, "%s: the server's bag is still open" % what)
	check(A.looting.bag_open and A.loot_panel.visible, "%s: A's bag is still open" % what)


## After an accepted press: the server's bag and then A's mirrored bag stay open while the swap runs (#773).
func _expect_open_while_swapping(what: String) -> void:
	await H.ticks(MIRROR_TICKS) # a closed bag would have reached A by now
	check(H.avatar(a_id).equipping, "%s: the swap is running" % what)
	check(_server_looting().bag_open, "%s: the server's bag is still open" % what)
	check(A.looting.bag_open and A.loot_panel.visible, "%s: A's bag is still open" % what)


## The intents A sent since `sent.clear()`, as actions.
func _actions() -> Array:
	return sent.map(func(i: Dictionary) -> StringName: return i.action)


## Closes A's bag and waits for the server and A to show it closed.
func _close_bag() -> void:
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open and not _server_looting().bag_open, "the bag to close")


# --- scenarios --------------------------------------------------------------------------------------------------------

func scenario_shift_click_refused() -> void:
	print("-- (a) shift-click on bag armor with no room for the replaced piece")
	if not await _open_bag() or not _refused_fixture():
		return
	var vest := _vest()
	if not check(vest != null, "fixture: the vest in A's bag mirror"):
		return
	var applied := _server_looting().intents_applied
	sent.clear()
	_click_cell(vest.pos, true)
	check(_actions() == [RaidIntents.WEAR], "(a) A's panel sent exactly the WEAR intent (%s)" % [_actions()])
	await _expect_still_open("(a)")
	check(_server_looting().intents_applied == applied + 1, "(a) the server took the WEAR intent")
	await _close_bag()


func scenario_pad_a_refused() -> void:
	print("-- (b) pad A on bag armor with no room for the replaced piece")
	if not await _open_bag() or not _refused_fixture():
		return
	var vest := _vest()
	if not check(vest != null, "fixture: the vest in A's bag mirror"):
		return
	A.loot_panel.pad_att = -1
	A.loot_panel.pad_grid = 0
	A.loot_panel.pad_cursor = vest.pos
	var applied := _server_looting().intents_applied
	sent.clear()
	var used: bool = A.loot_panel._pad_gui_input(_pad(JOY_BUTTON_A, true))
	_pad(JOY_BUTTON_A, false)
	check(used and _actions() == [RaidIntents.WEAR],
			"(b) A's panel used pad A and sent exactly WEAR (%s)" % [_actions()])
	await _expect_still_open("(b)")
	check(_server_looting().intents_applied == applied + 1, "(b) the server took the WEAR intent")
	await _close_bag()


func scenario_drop_on_slot_refused() -> void:
	print("-- (c) the vest dropped on its slot with the mouse, refused")
	if not await _open_bag() or not _refused_fixture():
		return
	var vest := _vest()
	if not check(vest != null, "fixture: the vest in A's bag mirror"):
		return
	var uid := vest.uid
	_click_cell(vest.pos, false) # picks the vest up
	var held := func() -> bool: return A.loot_panel.cursor.held != null and A.loot_panel.cursor.held.uid == uid
	if not check(await H.wait(held, "the vest in A's hand"), "fixture: the vest is in A's hand"):
		return
	var i := ArmorSet.SLOTS.find(&"chest")
	var applied := _server_looting().intents_applied
	sent.clear()
	_mouse(A.loot_panel.slot_rect(i).get_center(), true)
	_mouse(A.loot_panel.slot_rect(i).get_center(), false)
	check(_actions() == [RaidIntents.WEAR_HELD], "(c) A's panel sent exactly the WEAR_HELD intent (%s)" % [_actions()])
	await _expect_still_open("(c)")
	check(_server_looting().intents_applied == applied + 1, "(c) the server took the WEAR_HELD intent")
	await _close_bag()


func scenario_shift_click_accepted() -> void:
	print("-- (d) shift-click on bag armor that fits: the swap starts and the bag stays open")
	var av := H.avatar(a_id)
	av.armor = ArmorSet.new() # the plate comes off: nothing to put back, so the vest fits
	if not await _open_bag():
		return
	var vest := _vest()
	var held := av.inventory.with_uid(vest.uid) if vest != null else []
	if not check(not held.is_empty() and av.can_equip(held[0]), "fixture: the server avatar can equip the vest"):
		return
	sent.clear()
	_click_cell(vest.pos, true)
	check(_actions() == [RaidIntents.WEAR], "(d) A's panel sent exactly the WEAR intent (%s)" % [_actions()])
	var started := await H.wait(func() -> bool: return av.equipping, "the server avatar to start equipping")
	check(started, "(d) the server avatar starts equipping the vest")
	await _expect_open_while_swapping("(d)")


func scenario_drop_on_slot_accepted() -> void:
	print("-- (e) the vest dropped on its slot with the mouse, accepted: the swap starts and the bag stays open")
	var av := H.avatar(a_id)
	av.cancel_equip() # (d)'s swap is still running: abort it, the vest stays in the bag
	if not await _open_bag():
		return
	var vest := _vest()
	if not check(vest != null and not av.equipping, "fixture: the vest in A's bag mirror, the avatar idle"):
		return
	var uid := vest.uid
	_click_cell(vest.pos, false) # picks the vest up
	var holding := func() -> bool: return A.loot_panel.cursor.held != null and A.loot_panel.cursor.held.uid == uid
	if not check(await H.wait(holding, "the vest in A's hand"), "fixture: the vest is in A's hand"):
		return
	var i := ArmorSet.SLOTS.find(&"chest")
	sent.clear()
	_mouse(A.loot_panel.slot_rect(i).get_center(), true)
	_mouse(A.loot_panel.slot_rect(i).get_center(), false)
	check(_actions() == [RaidIntents.WEAR_HELD], "(e) A's panel sent exactly the WEAR_HELD intent (%s)" % [_actions()])
	check(await H.wait(func() -> bool: return av.equipping, "the server avatar to start equipping"),
			"(e) the server avatar starts equipping the vest")
	await _expect_open_while_swapping("(e)")


## #773: A's frames carry fire while the bag is open (a click on the panel): neither the server nor A's prediction
## cancels the swap, nor while that press is still held after closing; a fresh press does.
func scenario_fire_in_the_open_bag() -> void:
	print("-- (f) fire in the open bag during the swap")
	var av := H.avatar(a_id)
	av.cancel_equip()
	await H.ticks(MIRROR_TICKS)
	if not await _open_bag():
		return
	var vest := _vest()
	if not check(vest != null, "fixture: the vest in A's bag mirror"):
		return
	_click_cell(vest.pos, true)
	if not check(await H.wait(func() -> bool: return av.equipping, "the server avatar to start equipping"),
			"(f) the swap starts"):
		return
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await H.ticks(6)
	A.client.input_override.buttons = NetInput.FIRE_HELD
	await H.ticks(6)
	check(av.equipping, "(f) fire with the bag open does not cancel the server's swap")
	check(A.client.local.equipping, "(f) nor does A see it cancelled")
	check(A.client.local.gun != null and A.client.local.gun.auto, "(f) fixture: A holds an automatic gun")
	A.client.local._switch_timer = 0.0 # nothing ticks it here: a client still "switching" would predict no shot anyway
	var shots := [0]
	var count := func(_dir: Vector2) -> void: shots[0] += 1
	A.client.local.shot_fired.connect(count)
	await _close_bag()
	await H.ticks(6)
	check(av.equipping, "(f) the press still held as the bag closed does not cancel it either")
	check(shots[0] == 0, "(f) nor does A draw shots the server does not fire (%d)" % shots[0])
	A.client.local.shot_fired.disconnect(count)
	A.client.input_override.buttons = 0
	await H.ticks(6)
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	check(await H.wait(func() -> bool: return not av.equipping, "the fresh press to cancel", 1.0),
			"(f) a fresh fire press after closing cancels it")
	check(av.armor.piece(&"chest") == null, "(f) the vest was not worn: cancelled, not completed")
	A.client.input_override.buttons = 0
