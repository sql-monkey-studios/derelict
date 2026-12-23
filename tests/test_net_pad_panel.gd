extends SceneTree
## A pad press the open bag or loot panel uses never reaches the game, networked (#394, #433; design.md "Pad UI"). Run:
## godot --headless --path . -s tests/test_net_pad_panel.gd
## In process on tests/net_harness.gd (server S, clients A and B over real ENet on 127.0.0.1), seed 4242, no mobs. A
## logs in with a plate, a medkit, a bandage, a frag, a pistol and spare ammo in its loadout (its raid bag) and
## builds the real loot UI (NetRaid.build_loot_ui). A's client has no input_override: every tick it samples the
## real Input (NetInput.sample_local), as a game does. A pad press goes through Input (so the action state, jump
## included, sees it) and, since A's panel sits in a SubViewport the root's events never reach, through the panel's
## own handler (LootPanel._pad_gui_input) with the same event, as the viewport would deliver it in the same dispatch.
##   (a) pad A on the plate in A's bag grid: the server avatar starts the equip, is still equipping WATCH_TICKS later
##       and never hops; A's client never has to move its avatar (no snap); the plate is worn once EQUIP_TIME has passed
##   (b) pad A on the medkit in the open bag quick-moves it to the pouch on the server; no frame A's client sent carries
##       a jump press, the server avatar does not jump and A's client never has to move its avatar (#433); the same
##       for the bandage with the press parsed between two ticks, not inside one
##   (c) pad A on an item in an open container panel moves it to the bag (the transfer path): no jump press is sent and
##       the server avatar does not hop
##   (d) pad Y with the gun's magazine low and ammo in reserve, so a reload could start: in the open bag it drops the
##       frag, in a container-only panel it does nothing; no RELOAD_PRESSED is sent and the server avatar never
##       reloads. Control: with no panel open the same Y does reload
##   (e) with no panel open, pad A and the keyboard's Space each make the server avatar jump

const NetHarness := preload("res://tests/net_harness.gd")
const SEED := NetHarness.SEED
const WATCHDOG_SEC := 150.0
## Server ticks watched once the equip started (0.5 s of the 2.5 s EQUIP_TIME), and after a press with no equip.
const WATCH_TICKS := 30
## Ticks a pad A may take to reach the server as an intent before the test gives up on the equip starting.
const START_TICKS := 120
## A rise of more than this many px is a jump; a drift under SETTLE_PX is no hop.
const JUMP_PX := 4.0
const SETTLE_PX := 0.5
## The magazine the server avatar's pistol is set to before a reload check, short of full (12).
const LOW_MAG := 3

var H: NetHarness
var S: NetRaid
var A: NetRaid
var a_id := 0
## The crate A opens in (c) and (d): the one nearest the spawn that holds a stack.
var crate: LootContainer


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	H.loadouts["a"] = _fixture_a
	if await _start():
		await scenario_wear()
		await scenario_quick_move(&"medkit", false)
		await scenario_quick_move(&"bandage", true)
		if _pick_crate():
			await scenario_container_transfer()
			await scenario_y_does_not_reload()
		await scenario_jump_still_jumps()
	H.cleanup()
	print("net pad panel tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


## A's profile fixture: a plate (chest armor), a medkit, a bandage and a frag in the loadout, nothing worn, and a pistol
## with 24 rounds in reserve.
func _fixture_a(p: Profile) -> void:
	for id: StringName in [&"plate", &"medkit", &"bandage", &"frag", &"pistol"]:
		p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(id)))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"ammo"), 24))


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
	A.client.input_override = null # A's client samples the real Input from here on
	_pad(JOY_BUTTON_GUIDE, true) # wakes the pad; Guide is bound to nothing
	_pad(JOY_BUTTON_GUIDE, false)
	return check(InputDevice.is_pad() and A.loot_panel != null,
			"fixture: the pad is the active device, A has its loot UI")


## The crate nearest the spawn that holds a stack.
func _pick_crate() -> bool:
	var spawn := S.level.player_spawn
	var best: LootContainer = null
	for c in S.level.get_children():
		if c is LootContainer and (c as LootContainer).kind == LootContainer.Kind.CRATE \
				and not (c as LootContainer).inventory.items().is_empty():
			if best == null or c.global_position.distance_to(spawn) < best.global_position.distance_to(spawn):
				best = c
	crate = best
	return check(crate != null, "fixture: a crate with loot near the spawn")


# --- input ------------------------------------------------------------------------------------------------------------

func _pad(b: JoyButton, pressed: bool) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.device = 0
	e.button_index = b
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	return e


## A pad tap of `b`: through Input, and the press to A's panel handler as its viewport would hand it over. True when the
## panel used it.
func _pad_tap(b: JoyButton) -> bool:
	var used: bool = A.loot_panel._pad_gui_input(_pad(b, true))
	_pad(b, false)
	return used


func _pad_a() -> bool:
	return _pad_tap(JOY_BUTTON_A)


func _pad_y() -> bool:
	return _pad_tap(JOY_BUTTON_Y)


func _space() -> void:
	for pressed: bool in [true, false]:
		var e := InputEventKey.new()
		e.keycode = KEY_SPACE
		e.physical_keycode = KEY_SPACE
		e.pressed = pressed
		Input.parse_input_event(e)
		Input.flush_buffered_events()


# --- helpers ----------------------------------------------------------------------------------------------------------

## Wait for A's server avatar to stand still on the floor.
func _rest() -> void:
	var av := H.avatar(a_id)
	await H.wait(func() -> bool: return av.is_on_floor() and absf(av.velocity.y) < 0.01, "A's server avatar at rest")
	await H.ticks(6)


## Open A's bag (its BAG intent, on the server's word) with the pad active; true once A's panel shows it and holds
## focus.
func _open_bag() -> bool:
	A.looting.open_bag()
	if not await H.wait(func() -> bool: return A.looting.bag_open and A.loot_panel.visible, "A's bag to open"):
		return false
	return check(A.loot_panel.has_focus(), "fixture: A's open bag panel holds the pad focus")


## Stand A's server avatar at the crate and open it from A's client (the OPEN intent, on the server's word), with the
## bag closed; true once A's panel shows the crate's contents and holds the pad focus.
func _open_crate() -> bool:
	var av := H.avatar(a_id)
	av.global_position = crate.global_position
	av.velocity = Vector2.ZERO
	await H.ticks(12)
	await _rest()
	if not await H.wait(func() -> bool: return A.client.container_views.has(crate.uid), "the crate's view on A"):
		return false
	A.looting.interact()
	var shown := func() -> bool:
		return A.loot_panel.visible and A.looting.current != null and not A.looting.bag_open \
				and A.client.contents_id != 0
	if not await H.wait(shown, "A's panel to open on the crate"):
		return false
	return check(A.loot_panel.has_focus(), "fixture: A's open container panel holds the pad focus")


func _close_panel() -> void:
	A.looting.close()
	await H.wait(func() -> bool: return not A.loot_panel.visible and A.looting.current == null, "A's panel to close")


## A's own-bag mirror stack of item `id`, or null.
func _mirror(id: StringName) -> ItemStack:
	for s: ItemStack in A.client.bag.items():
		if s.def.id == id:
			return s
	return null


## Put A's pad cursor on `s` in the bag grid.
func _cursor_on(s: ItemStack) -> void:
	A.loot_panel.pad_att = -1
	A.loot_panel.pad_grid = 0 # the bag grid while the bag is open (LootPanel.grids)
	A.loot_panel.pad_cursor = s.pos


## One server tick of watching: note the server avatar's highest point, any upward speed, whether it reloaded (a reload
## under way or a magazine that changed), the buttons of every frame A's client sampled after `seq0`, and the largest
## position error A's client found reconciling those frames.
func _note(w: Dictionary, seq0: int) -> void:
	var av := H.avatar(a_id)
	w.top = minf(w.top, av.global_position.y)
	w.rose = w.rose or av.velocity.y < 0.0
	w.reloaded = w.reloaded or av.reloading or av.ammo != w.ammo0
	for f: NetInput in A.client.pending:
		if f.seq > seq0:
			w.buttons |= f.buttons
	for r: Array in A.client.reconcile_log:
		if int(r[1]) > seq0 and is_finite(float(r[3])): # a row is [s0, ack, matched, err]
			w.err = maxf(w.err, float(r[3]))


## The start of a watch of `av`: where it stands, and its magazine.
func _watch_start(av: Player) -> Dictionary:
	return {"y0": av.global_position.y, "top": av.global_position.y, "rose": false, "buttons": 0, "err": 0.0,
			"reloaded": false, "ammo0": av.ammo}


## True when the watched avatar never rose and never left its floor by more than SETTLE_PX.
func _no_hop(w: Dictionary) -> bool:
	return not w.rose and w.top >= w.y0 - SETTLE_PX


## Watch `ticks` server ticks.
func _watch(w: Dictionary, seq0: int, ticks: int) -> void:
	for i in ticks:
		await H.ticks(1)
		_note(w, seq0)


## Set the server avatar's magazine short of full, with its reload finished, so a Y could start one.
func _low_mag() -> void:
	var av := H.avatar(a_id)
	await H.wait(func() -> bool: return not av.reloading, "the server avatar's reload to finish")
	av.ammo = LOW_MAG
	await H.ticks(2)
	check(av.gun != null and av.ammo < av.gun.magazine_size and av.reserve_ammo() > 0 and not av.reloading,
			"fixture: the magazine is low with ammo in reserve, so a reload could start (%d of %d)"
			% [av.ammo, av.gun.magazine_size if av.gun != null else -1])


# --- scenarios --------------------------------------------------------------------------------------------------------

## (a) pad A on bag-grid armor wears it: the server equips, keeps equipping, never hops; A's client never corrects.
func scenario_wear() -> void:
	print("-- (a) pad A wears the plate from A's bag")
	var av := H.avatar(a_id)
	await _rest()
	if not await _open_bag():
		return
	var plate := _mirror(&"plate")
	if not check(plate != null and av.armor.piece(plate.def.armor_slot) == null,
			"fixture: the plate in A's bag mirror, nothing worn on its slot"):
		return
	var u := plate.uid
	var slot := plate.def.armor_slot
	_cursor_on(plate)
	await H.ticks(1)
	var w := _watch_start(av)
	var seq0 := A.client.seq
	check(_pad_a(), "A's panel uses the pad A on the plate")
	var started := false
	var held := true
	var left := WATCH_TICKS
	for i in START_TICKS + WATCH_TICKS:
		await H.ticks(1)
		_note(w, seq0)
		if started:
			held = held and av.equipping
			left -= 1
			if left == 0:
				break
		elif av.equipping:
			started = true
	check(started, "the server avatar starts equipping the plate")
	check(A.looting.bag_open and A.loot_panel.visible, "A's bag stays open during the swap (#773)")
	check(started and held,
			"the server avatar is still equipping %d ticks later (the A did not cancel it)" % WATCH_TICKS)
	check(_no_hop(w), "the server avatar never hops (rose %s, top %.2f from %.2f)" % [w.rose, w.top, w.y0])
	check(w.buttons & NetInput.JUMP_PRESSED == 0, "no frame A's client sent carries a jump press")
	check(w.err < NetClient.VISIBLE_CORRECTION_PX,
			"A's client never has to move its avatar: no snap (max error %.2f px)" % w.err)
	await H.wait(func() -> bool: return not av.equipping, "the equip to finish", Player.EQUIP_TIME + 2.0)
	var worn := av.armor.piece(slot)
	check(worn != null and worn.uid == u, "the server avatar wears the plate after EQUIP_TIME")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open, "A's bag to close")


## (b) #433: pad A quick-moving item `id` in the open bag never jumps on the server, and A's client sends no jump press.
## `between`: the press is parsed between two physics ticks (after a process frame), not inside one.
func scenario_quick_move(id: StringName, between: bool) -> void:
	var where := "between ticks" if between else "inside a tick"
	print("-- (b) pad A quick-moves the %s (%s)" % [id, where])
	var av := H.avatar(a_id)
	await _rest()
	if not await _open_bag():
		return
	var item := _mirror(id)
	if not check(item != null, "fixture: the %s in A's bag mirror" % id):
		return
	var u := item.uid
	_cursor_on(item)
	await H.ticks(1)
	var w := _watch_start(av)
	var seq0 := A.client.seq
	if between:
		await process_frame
	check(_pad_a(), "A's panel uses the pad A on the %s (%s)" % [id, where])
	var pouch: Inventory = (S.server.peers[a_id] as NetServer.Peer).looting.pouch
	for i in START_TICKS:
		await H.ticks(1)
		_note(w, seq0)
		if pouch.with_uid(u).size() == 1:
			break
	await _watch(w, seq0, WATCH_TICKS)
	check(av.inventory.with_uid(u).is_empty() and pouch.with_uid(u).size() == 1,
			"the server moved the %s from A's bag to its pouch" % id)
	check(w.buttons & NetInput.JUMP_PRESSED == 0, "no frame A's client sent carries a jump press (%s)" % where)
	check(_no_hop(w), "the server avatar does not jump (rose %s, top %.2f from %.2f)" % [w.rose, w.top, w.y0])
	check(w.err < NetClient.VISIBLE_CORRECTION_PX,
			"A's client never has to move its avatar: no snap (max error %.2f px)" % w.err)
	check(A.looting.bag_open, "the bag stays open after a quick-move")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open, "A's bag to close")


## (c) pad A on an item in an open container panel moves it to the bag (the transfer path) and never jumps.
func scenario_container_transfer() -> void:
	print("-- (c) pad A moves a crate item to the bag")
	var av := H.avatar(a_id)
	if not await _open_crate():
		return
	var ms: ItemStack = A.client.contents.items()[0]
	var u := ms.uid
	A.loot_panel.pad_att = -1
	A.loot_panel.pad_grid = 0 # the container grid (LootPanel.grids)
	A.loot_panel.pad_cursor = ms.pos
	await H.ticks(1)
	var w := _watch_start(av)
	var seq0 := A.client.seq
	check(_pad_a(), "A's container panel uses the pad A on the crate's %s" % ms.def.id)
	for i in START_TICKS:
		await H.ticks(1)
		_note(w, seq0)
		if av.inventory.with_uid(u).size() == 1:
			break
	await _watch(w, seq0, WATCH_TICKS)
	check(av.inventory.with_uid(u).size() == 1 and crate.inventory.with_uid(u).is_empty(),
			"the server moved the %s from the crate to A's bag" % ms.def.id)
	check(w.buttons & NetInput.JUMP_PRESSED == 0, "no frame A's client sent carries a jump press")
	check(_no_hop(w), "the server avatar does not hop (rose %s, top %.2f from %.2f)" % [w.rose, w.top, w.y0])
	await _close_panel()


## (d) pad Y never reloads while a panel uses it: not in the open bag (it drops the frag), not in a container-only panel
## (it does nothing). Control: with no panel open the same Y reloads.
func scenario_y_does_not_reload() -> void:
	print("-- (d) pad Y with a low magazine")
	var av := H.avatar(a_id)
	await _rest()
	if not await _open_bag():
		return
	var frag := _mirror(&"frag")
	if not check(frag != null, "fixture: the frag in A's bag mirror"):
		return
	var u := frag.uid
	await _low_mag()
	_cursor_on(frag)
	await H.ticks(1)
	var w := _watch_start(av)
	var seq0 := A.client.seq
	check(_pad_y(), "A's bag panel uses the pad Y on the frag")
	await _watch(w, seq0, WATCH_TICKS)
	check(av.inventory.with_uid(u).is_empty(), "the server dropped the frag from A's bag")
	check(w.buttons & NetInput.RELOAD_PRESSED == 0, "Y in the bag: no frame A's client sent carries a reload press")
	check(not w.reloaded and not av.reloading, "Y in the bag: the server avatar does not reload")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.looting.bag_open, "A's bag to close")

	if not await _open_crate():
		return
	await _low_mag()
	await H.ticks(1)
	w = _watch_start(av)
	seq0 = A.client.seq
	check(_pad_y(), "A's container-only panel uses the pad Y (consumed, though nothing drops)")
	await _watch(w, seq0, WATCH_TICKS)
	check(w.buttons & NetInput.RELOAD_PRESSED == 0, "Y in a container: no frame A's client sent carries a reload press")
	check(not w.reloaded and not av.reloading, "Y in a container: the server avatar does not reload")
	await _close_panel()

	await _rest()
	await _low_mag()
	await H.ticks(1)
	w = _watch_start(av)
	seq0 = A.client.seq
	check(not _pad_y(), "control: A's closed panel does not use the pad Y")
	await _watch(w, seq0, WATCH_TICKS)
	check(w.buttons & NetInput.RELOAD_PRESSED != 0,
			"control: with no panel open A's client sends the Y as a reload press")
	check(w.reloaded, "control: with no panel open the server avatar reloads")


## (e) with no panel open a jump press is a jump on the server, from the pad's A and from Space.
func scenario_jump_still_jumps() -> void:
	print("-- (e) a jump with no panel open")
	var av := H.avatar(a_id)
	for keyboard: bool in [false, true]:
		var what := "Space" if keyboard else "pad A"
		await _rest()
		await H.ticks(1)
		var w := _watch_start(av)
		var seq0 := A.client.seq
		if keyboard:
			_space()
		else:
			check(not _pad_a(), "A's closed panel does not use the pad A")
		await _watch(w, seq0, WATCH_TICKS)
		check(w.buttons & NetInput.JUMP_PRESSED != 0, "A's client sends the %s as a jump press" % what)
		check(w.rose and w.top < w.y0 - JUMP_PX,
				"%s with no panel open makes the server avatar jump (top %.2f from %.2f)" % [what, w.top, w.y0])
