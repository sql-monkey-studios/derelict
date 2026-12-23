extends SceneTree
## A refused attachment swap keeps the bag open in a networked raid (#444; design.md "Weapon attachments"). Run:
## godot --headless --path . -s tests/test_net_attachment_swap.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, no mobs. A
## logs in with an SMG, a scope and an extended mag in its raid bag. A's client builds the real LootPanel (the SMG in
## focus) and sends real input to it. A swap is refused by making the server avatar busy with a reload first
## (RaidIntents: STATE). A started swap leaves the bag open too (#773): neither the server nor the panel closes it.
##   (a) shift-click on the scope in the bag grid, refused: no swap, the server's bag and then A's stay open
##   (b) pad A on the scope, refused: the same
##   (c) the scope dropped on the OPT box with the mouse, refused: the same
##   (d) with the avatar idle, a shift-click on the scope starts the swap and the bag stays open (server and A)
##   (e) the same by pad A, and (f) the same by dropping the held scope on the OPT box
##   (h) with the scope mounted and the avatar busy, a click on the filled OPT box is refused: bag open, scope stays
##   (g) once the scope is mounted, a click on the filled OPT box with an empty hand starts the removal, bag still open
##   (i) fire in the open bag during a swap cancels nothing; a fresh press after closing does (#773)
##   (j) jump or up with fire held in the swap's grace cancels nothing and A predicts no shot; after it, jump does (#793)

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 150.0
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
		await scenario_refused(&"shift")
		await scenario_refused(&"pad")
		await scenario_refused(&"drop")
		await scenario_accepted(&"shift")
		await scenario_accepted(&"pad")
		await scenario_accepted(&"drop")
		await scenario_removal()
		await scenario_fire_in_the_open_bag()
		await scenario_jump_in_the_grace()
	H.cleanup()
	print("net attachment swap tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _fixture_a(p: Profile) -> void:
	for id: StringName in [&"smg", &"scope", &"ext_mag"]:
		p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(id)))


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
	return check(A.loot_panel != null and A.looting.is_networked(), "fixture: A has its loot UI")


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

func _server_looting() -> Looting:
	return (S.server.peers[a_id] as NetServer.Peer).looting


func _open_bag() -> bool:
	A.looting.open_bag()
	var open := func() -> bool:
		return A.looting.bag_open and _server_looting().bag_open and A.loot_panel.visible
	return await H.wait(open, "A's bag to open, on the server and on A")


func _server_stack(id: StringName) -> ItemStack:
	for s: ItemStack in H.avatar(a_id).inventory.items():
		if s.def.id == id:
			return s
	return null


## A's mirrored stack of `id`, in A's bag grid.
func _mirror(id: StringName) -> ItemStack:
	for s: ItemStack in A.client.bag.items():
		if s.def.id == id:
			return s
	return null


## Points A's panel at its mirrored SMG (the gun the three boxes show).
func _focus_smg() -> void:
	A.loot_panel._focus_gun = _mirror(&"smg")


## The intents a gesture sends: a drop first puts the held scope back (RELEASE), then ATTACH.
func _want(how: StringName) -> Array:
	return [RaidIntents.RELEASE, RaidIntents.ATTACH] if how == &"drop" else [RaidIntents.ATTACH]


func _actions() -> Array:
	return sent.map(func(i: Dictionary) -> StringName: return i.action)


func _close_bag() -> void:
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open and not _server_looting().bag_open, "the bag to close")


## Picks the scope up in A's hand and waits for it.
func _hold_scope() -> bool:
	var scope := _mirror(&"scope")
	if scope == null:
		return check(false, "fixture: the scope in A's bag mirror")
	var uid := scope.uid
	_click_cell(scope.pos, false)
	var held := func() -> bool: return A.loot_panel.cursor.held != null and A.loot_panel.cursor.held.uid == uid
	return check(await H.wait(held, "the scope in A's hand"), "fixture: the scope is in A's hand")


## Sends the mount gesture `how` for the scope; returns the actions A's panel sent.
func _gesture(how: StringName) -> void:
	var scope := _mirror(&"scope")
	sent.clear()
	match how:
		&"shift":
			_click_cell(scope.pos, true)
		&"pad":
			A.loot_panel.pad_att = -1
			A.loot_panel.pad_grid = 0
			A.loot_panel.pad_cursor = scope.pos
			A.loot_panel._pad_gui_input(_pad(JOY_BUTTON_A, true))
			_pad(JOY_BUTTON_A, false)
		&"drop":
			var c: Vector2 = A.loot_panel.att_rect(Attachments.SLOTS.find(Attachments.OPTIC)).get_center()
			_mouse(c, true)
			_mouse(c, false)


## Makes the server avatar busy with a long reload so any ATTACH is refused (STATE). Not with another swap: A mirrors
## that busy bit, and its panel then sends no repeat gesture at all (#773).
func _make_busy() -> bool:
	var av := H.avatar(a_id)
	av.cancel_attach()
	av.reloading = true
	av._reload_timer = 60.0
	return check(av.reloading and not av.attaching, "fixture: the server avatar is busy with a reload")


func _end_busy() -> void:
	H.avatar(a_id).reloading = false


## After an accepted gesture: the server's bag and then A's mirrored bag stay open while the swap runs (#773).
func _expect_open_while_swapping(what: String) -> void:
	await H.ticks(MIRROR_TICKS) # a closed bag would have reached A by now
	check(H.avatar(a_id).attaching, "%s: the swap is running" % what)
	check(_server_looting().bag_open, "%s: the server's bag is still open" % what)
	check(A.looting.bag_open and A.loot_panel.visible, "%s: A's bag is still open" % what)


# --- scenarios --------------------------------------------------------------------------------------------------------

func scenario_refused(how: StringName) -> void:
	print("-- refused (%s): the bag stays open, no swap" % how)
	if not await _open_bag() or not _make_busy():
		return
	var av := H.avatar(a_id)
	var scope_srv := _server_stack(&"scope")
	_focus_smg()
	if how == &"drop" and not await _hold_scope():
		return
	await H.ticks(MIRROR_TICKS)
	var applied := _server_looting().intents_applied + _server_looting().intents_rejected
	if how == &"drop":
		sent.clear()
		var c: Vector2 = A.loot_panel.att_rect(Attachments.SLOTS.find(Attachments.OPTIC)).get_center()
		_mouse(c, true)
		_mouse(c, false)
	else:
		await _gesture(how)
	check(_actions() == _want(how), "(%s) A's panel sent exactly the ATTACH intent (%s)" % [how, _actions()])
	for i in WATCH_TICKS + MIRROR_TICKS:
		await H.ticks(1)
	check(_server_stack(&"smg").attachments.get(Attachments.OPTIC) == null, "(%s): the scope is not mounted" % how)
	check(_server_looting().bag_open, "(%s): the server's bag is still open" % how)
	check(A.looting.bag_open and A.loot_panel.visible, "(%s): A's bag is still open" % how)
	check(_server_looting().intents_applied + _server_looting().intents_rejected == applied + _want(how).size(),
			"(%s) the server took the intents" % how)
	check(av.inventory.with_uid(scope_srv.uid).size() == 1, "(%s) the scope is still in the bag" % how)
	_end_busy()
	await _close_bag()


func scenario_accepted(how: StringName) -> void:
	print("-- accepted (%s): the swap starts and the bag stays open" % how)
	var av := H.avatar(a_id)
	av.cancel_attach() # the last scenario's swap, if one is still running
	if not await H.wait(func() -> bool: return not A.client.local.attaching, "A's mirror to show no swap"):
		return
	if not await _open_bag():
		return
	_focus_smg()
	if how == &"drop" and not await _hold_scope():
		return
	await _gesture(how)
	check(_actions() == _want(how), "(%s) A's panel sent exactly the ATTACH intent (%s)" % [how, _actions()])
	check(await H.wait(func() -> bool: return av.attaching, "the server avatar to start the swap"),
			"(%s) the server avatar starts the swap" % how)
	await _expect_open_while_swapping("(%s)" % how)
	if how != &"drop": # #773: the same gesture again, with the swap mirrored on A
		await _gesture(how)
		await H.ticks(MIRROR_TICKS)
		check(sent.is_empty(), "(%s) a repeat sends nothing (%s)" % [how, _actions()])
		check(av.attaching and _server_stack(&"scope") != null,
				"(%s) the swap runs on, the scope still in the bag" % how)


## The last accepted swap is left to run: the scope ends up mounted, then a click on the filled box removes it.
func scenario_removal() -> void:
	print("-- (g) removal: a click on the filled OPT box starts the swap and the bag stays open")
	var av := H.avatar(a_id)
	var mounted := func() -> bool:
		var g := _mirror(&"smg")
		return not av.attaching and g != null and g.attachments.has(Attachments.OPTIC)
	if not check(await H.wait(mounted, "the scope to be mounted", 15.0), "fixture: the scope is mounted on A's SMG"):
		return
	if not await _open_bag():
		return
	_focus_smg()
	var c: Vector2 = A.loot_panel.att_rect(Attachments.SLOTS.find(Attachments.OPTIC)).get_center()
	# (h) refused: the server avatar is busy with another swap, so the removal is rejected and the bag stays open
	if _make_busy():
		var lt := _server_looting()
		var applied := lt.intents_applied + lt.intents_rejected
		sent.clear()
		_mouse(c, true)
		_mouse(c, false)
		check(_actions() == [RaidIntents.ATTACH], "(h) A's panel sent exactly the ATTACH intent (%s)" % [_actions()])
		await H.ticks(WATCH_TICKS + MIRROR_TICKS)
		check(_server_stack(&"smg").attachments.has(Attachments.OPTIC), "(h) the scope is still mounted")
		check(lt.bag_open and A.looting.bag_open and A.loot_panel.visible, "(h) the bag is still open, server and A")
		check(lt.intents_applied + lt.intents_rejected == applied + 1, "(h) the server took the removal intent")
		_end_busy()
		await H.ticks(MIRROR_TICKS)
	sent.clear()
	_mouse(c, true)
	_mouse(c, false)
	check(_actions() == [RaidIntents.ATTACH], "(g) A's panel sent exactly the ATTACH intent (%s)" % [_actions()])
	check(await H.wait(func() -> bool: return av.attaching, "the server avatar to start the removal"),
			"(g) the server avatar starts the removal")
	await _expect_open_while_swapping("(g)")


## #773: A's frames carry fire while the bag is open (a click on the panel): neither the server nor A's prediction
## cancels the swap, nor while that press is still held after closing; a fresh press does, on both.
func scenario_fire_in_the_open_bag() -> void:
	print("-- (i) fire in the open bag during the swap")
	var av := H.avatar(a_id)
	av.cancel_attach() # (g)'s removal is still running: abort it, the scope stays mounted
	await H.ticks(MIRROR_TICKS)
	if not await _open_bag():
		return
	_focus_smg()
	var c: Vector2 = A.loot_panel.att_rect(Attachments.SLOTS.find(Attachments.OPTIC)).get_center()
	_mouse(c, true)
	_mouse(c, false)
	var both := func() -> bool: return av.attaching and A.client.local.attaching
	if not check(await H.wait(both, "the removal to start, server and A"), "(i) the swap starts"):
		return
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await H.ticks(6)
	A.client.input_override.buttons = NetInput.FIRE_HELD
	await H.ticks(6)
	check(av.attaching, "(i) fire with the bag open does not cancel the server's swap")
	check(A.client.local.attaching, "(i) nor does A predict a cancel")
	await _close_bag()
	await H.ticks(6)
	check(av.attaching and A.client.local.attaching, "(i) the press still held as the bag closed does not cancel it")
	A.client.input_override.buttons = 0
	await H.ticks(6)
	A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.FIRE_PRESSED
	await H.ticks(1)
	check(not A.client.local.attaching, "(i) a fresh fire press after closing: A predicts the cancel")
	check(await H.wait(func() -> bool: return not av.attaching, "the fresh press to cancel", 1.0),
			"(i) and it cancels the server's swap")
	check(_server_stack(&"smg").attachments.has(Attachments.OPTIC),
			"(i) the scope is still mounted: cancelled, not completed")
	A.client.input_override.buttons = 0


## #793: the server ignores jump and up in a swap's first ATTACH_JUMP_GRACE s, and A counts that from the ATTACH it
## sends, not from the later mirror (nor again from a repeat): A predicts no cancel and no shot the server never fires.
func scenario_jump_in_the_grace() -> void:
	print("-- (j) jump and up with fire held in the swap's grace, then jump after it")
	var av := H.avatar(a_id)
	var local: Player = A.client.local
	if not await _open_bag():
		return
	_focus_smg()
	# The SMG replaced A's kit pistol by OWN, and a predicted avatar never ticks that switch out (a separate gap), so
	# it would predict no shot at all: equip() clears it.
	local.equip(Main.carried_guns(A.client.bag))
	await H.ticks(MIRROR_TICKS)
	if not check(local.gun.id == &"smg" and local.gun.auto and local.ammo > 0 and not local.switching,
			"(j) fixture: A holds a loaded automatic gun, ready to fire"):
		return
	A.client.input_override.buttons = NetInput.FIRE_HELD # down before the swap, in the open bag: it cancels nothing
	await H.ticks(MIRROR_TICKS)
	var shots := [0]
	var count := func(_dir: Vector2) -> void: shots[0] += 1
	local.shot_fired.connect(count)
	var bullets: int = S.server.bullets
	var smg_uid := _mirror(&"smg").uid
	var c: Vector2 = A.loot_panel.att_rect(Attachments.SLOTS.find(Attachments.OPTIC)).get_center()
	var grace_ticks := ceili(Player.ATTACH_JUMP_GRACE * Engine.physics_ticks_per_second)
	var sent_tick: int = A.client.client_tick
	_mouse(c, true)
	_mouse(c, false)
	A.looting.close_bag()
	var closed := func() -> bool: return av.attaching and local.attaching and not local.looting and not av.looting
	if check(await H.wait(closed, "the removal running with the bag closed, server and A"), "(j) the swap starts"):
		A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.JUMP_HELD | NetInput.JUMP_PRESSED
		await H.ticks(1)
		A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.UP_HELD | NetInput.UP_PRESSED
		await H.ticks(1)
		A.client.input_override.buttons = NetInput.FIRE_HELD
		check(A.client.client_tick - sent_tick <= grace_ticks, "(j) fixture: those frames are inside the grace (%d of %d)"
				% [A.client.client_tick - sent_tick, grace_ticks])
		A.send_raid_intent({"action": RaidIntents.ATTACH, "gun": smg_uid, "item": 0, "slot": Attachments.OPTIC})
		while A.client.client_tick <= sent_tick + grace_ticks:
			await H.ticks(1)
		check(av.attaching, "(j) the server is still swapping")
		check(local.attaching, "(j) and so is A's prediction")
		check(shots[0] == 0 and S.server.bullets == bullets, "(j) A predicted no shot (%d), the server fired none (%d)"
				% [shots[0], S.server.bullets - bullets])
		A.client.input_override.buttons = NetInput.FIRE_HELD | NetInput.JUMP_HELD | NetInput.JUMP_PRESSED
		await H.ticks(1)
		A.client.input_override.buttons = NetInput.FIRE_HELD
		check(not local.attaching and shots[0] > 0, "(j) a jump after the grace: A predicts the cancel and the shot")
		check(await H.wait(func() -> bool: return not av.attaching, "the jump to cancel on the server", 1.0),
				"(j) and it cancels the server's swap")
		check(_server_stack(&"smg").attachments.has(Attachments.OPTIC), "(j) the scope is still mounted")
		# A second press before OWN shows the first swap (too short a window over loopback to hit with a click).
		A.client.input_override.buttons = 0
		var attach := {"action": RaidIntents.ATTACH}
		A.client.note_raid_intent(attach)
		await H.ticks(3)
		var left: float = A.client._attach_grace
		A.client.note_raid_intent(attach)
		check(left > 0.0 and A.client._attach_grace == left, "(j) a repeat before the mirror restarts no grace")
	local.shot_fired.disconnect(count)
	A.client.input_override.buttons = 0
