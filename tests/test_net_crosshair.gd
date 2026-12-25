extends SceneTree
## The networked client's crosshair, its stand-in for the hidden OS cursor (#815; design.md "Controls").
## Run: godot --headless --path . -s tests/test_net_crosshair.gd
## In process on tests/net_harness.gd (server S and clients A and B over real ENet on 127.0.0.1), mobs off. A's headless
## client gets the display client's HUD (build_hud, build_loot_ui, build_presentation) with the mouse released first, as
## the title screen leaves it. Headless has no OS cursor, so MouseCapture.captured stands for "system cursor hidden".
##   start: the game holds the mouse and the crosshair is shown, redrawn every frame
##   inventory: over the open bag the crosshair is still shown, on a layer above the loot panel and the rest of the HUD
##   release: Esc swaps it for the system cursor and a second Esc (the menu closing) swaps back; after focus loss, a left
##     click brings it back
##   wheel: hidden while a quick-use wheel is open
##   pad aim: it sits on the right stick's aim point, not on the mouse
##   result (#827): on the result screen the mouse stays released after a left click, a pad button and the Esc menu's
##     Resume, with the crosshair hidden; the next raid takes the mouse again

const NetHarness := preload("res://tests/net_harness.gd")

var H: NetHarness
var A: NetRaid
var draws := 0


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(60.0)
	await process_frame
	H.loadouts["a"] = _fixture_a
	if await H.start(NetHarness.SEED, false, false):
		A = H.A
		await scenario_start()
		await scenario_inventory()
		await scenario_release()
		await scenario_wheel()
		scenario_pad_aim()
		await scenario_result()
		await scenario_result_under_menu()
	H.cleanup()
	MouseCapture.reset()
	print("net crosshair tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


func _fixture_a(p: Profile) -> void:
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"pistol")))
	p.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"medkit")))


func _crosshair() -> Control:
	return A.raid_hud.crosshair


func _shown() -> bool:
	return _crosshair() != null and _crosshair().is_visible_in_tree()


## Two rendered frames, so the HUD has followed the latest state.
func _frames() -> void:
	await process_frame
	await process_frame


func scenario_start() -> void:
	print("-- start")
	MouseCapture.release() # the title screen (and the space map) leave the mouse released
	A.build_hud()
	A.build_loot_ui()
	A.build_presentation()
	await _frames()
	check(MouseCapture.captured, "a networked raid starts with the game holding the mouse (system cursor hidden)")
	check(_shown(), "and the crosshair is shown")
	_crosshair().draw.connect(func() -> void: draws += 1)
	await _frames()
	check(draws > 0, "the crosshair is redrawn as the mouse moves")


## The CanvasLayer number `n` draws on.
func _layer_of(n: Node) -> int:
	while n != null and not n is CanvasLayer:
		n = n.get_parent()
	return (n as CanvasLayer).layer if n != null else 0


func scenario_inventory() -> void:
	print("-- inventory")
	A.looting.open_bag()
	if not await H.wait(func() -> bool: return A.loot_panel.is_visible_in_tree(), "A's bag view to open"):
		return
	await _frames()
	check(_shown(), "the crosshair is shown over the open inventory")
	check(_layer_of(_crosshair()) > _layer_of(A.loot_panel), "and drawn above the loot panel")
	check(_layer_of(_crosshair()) > _layer_of(A.raid_hud) and _layer_of(_crosshair()) < _layer_of(A.pause_menu),
		"above the rest of the HUD and below the pause menu")
	check(_crosshair().mouse_filter == Control.MOUSE_FILTER_IGNORE, "and it takes no clicks from the panel")
	A.looting.close_bag()
	await H.wait(func() -> bool: return not A.loot_panel.is_visible_in_tree(), "A's bag view to close")


func _esc() -> void:
	for down in [true, false]:
		var ev := InputEventKey.new()
		ev.keycode = KEY_ESCAPE
		ev.physical_keycode = KEY_ESCAPE
		ev.pressed = down
		A.get_viewport().push_input(ev)
	await _frames()


func _left_click(at := Vector2(320, 180)) -> void:
	for down in [true, false]:
		var ev := InputEventMouseButton.new()
		ev.button_index = MOUSE_BUTTON_LEFT
		ev.pressed = down
		ev.position = at
		A.get_viewport().push_input(ev)
	await _frames()


func _pad_press(button: JoyButton) -> void:
	for down in [true, false]:
		var ev := InputEventJoypadButton.new()
		ev.button_index = button
		ev.pressed = down
		A.get_viewport().push_input(ev)
	await _frames()


func scenario_release() -> void:
	print("-- release")
	await _esc()
	check(A.pause_menu.is_open and not MouseCapture.captured, "Esc releases the mouse (and opens the menu)")
	check(not _shown(), "and hides the crosshair")
	await _esc()
	check(not A.pause_menu.is_open and MouseCapture.captured and _shown(), "Esc again closes the menu: the crosshair is back")
	A.propagate_notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
	await _frames()
	check(not MouseCapture.captured and not _shown(), "focus loss releases the mouse and hides the crosshair")
	await _left_click()
	check(MouseCapture.captured, "a click back takes the mouse again (system cursor hidden)")
	check(_shown(), "and the crosshair is still there")


func scenario_wheel() -> void:
	print("-- wheel")
	var quick: QuickSlots = A.client.local.quick
	check(quick.open(ItemDef.QUICK_HEAL, A.client.bag), "fixture: the Heal wheel opens over A's mirrored bag")
	await _frames()
	check(not _shown(), "the crosshair is hidden with the quick-use wheel open")
	quick.close()
	await _frames()
	check(_shown(), "and back when it closes")


## The headless client has no camera, so world and screen coordinates are the same.
func scenario_pad_aim() -> void:
	print("-- pad aim")
	var av: Player = A.client.local
	av.pad_aiming = true
	av.aim_angle = 0.0
	var want := (av.global_position + av.shoulder_local() + Vector2(Player.PAD_AIM_RADIUS, 0)).round()
	var got: Vector2 = A.raid_hud.HudScript.crosshair_point(_crosshair(), av)
	check(got == want, "with the right stick aiming, the crosshair sits on the stick's aim point (%s, want %s)" % [got, want])
	av.pad_aiming = false
	var mouse: Vector2 = A.raid_hud.HudScript.crosshair_point(_crosshair(), av)
	check(mouse == _crosshair().get_local_mouse_position().round(), "otherwise on the mouse")


## Kills `c`'s avatar on the server and waits for its result screen.
func _die(c: NetRaid, id: int, who: String) -> bool:
	c.show_summary = true
	H.avatar(id).take_damage(10000.0)
	var up: bool = await H.wait(func() -> bool: return c.summary != null, who + "'s result screen")
	await _frames()
	return up


func scenario_result() -> void:
	print("-- result")
	if not await _die(A, H.a_id, "A"):
		return
	check(not MouseCapture.captured and not _shown(), "the result screen releases the mouse and hides the crosshair")
	await _left_click(Vector2(4, 4)) # a corner: on none of the screen's buttons
	check(not MouseCapture.captured and not _shown(), "a left click on it leaves the mouse released, the crosshair hidden")
	MouseCapture.release() # so the pad button is checked on its own
	await _pad_press(JOY_BUTTON_X)
	check(not MouseCapture.captured and not _shown(), "and so does a pad button")


## B enters a raid after A's result (the same process, so the same mouse) and dies with its Esc menu open.
func scenario_result_under_menu() -> void:
	print("-- next raid, result under the Esc menu")
	H.B.build_hud()
	H.B.build_loot_ui()
	H.B.build_presentation()
	await _frames()
	check(MouseCapture.captured, "the next raid starts with the game holding the mouse")
	MouseCapture.release()
	MouseCapture.recapture()
	check(MouseCapture.captured, "and can take it back once released")
	H.B.pause_menu.open()
	if not await _die(H.B, H.b_id, "B"):
		return
	H.B.pause_menu.close() # Resume
	await _frames()
	check(not MouseCapture.captured, "Resume in a menu left open under the result screen leaves the mouse released")
