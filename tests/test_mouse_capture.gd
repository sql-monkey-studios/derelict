extends SceneTree
## Headless mouse-capture tests. Run: godot --headless --path . -s tests/test_mouse_capture.gd
## Events go through Input.parse_input_event so they reach Player._input like real ones; we check the
## MouseCapture state and Player behaviour, not the OS mouse mode.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const T := Level.TILE

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_esc_releases()
	await test_no_shot_while_released()
	await test_recapture_click_does_not_fire()
	await test_later_click_fires()
	await test_focus_out_releases()
	test_trigger_live()
	test_handle_event_direct()
	await test_released_after_raid_end()
	await test_released_on_stash_screen()
	print("mouse capture tests: %d checks, %d failed" % [_checks, _failures])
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


func make_world() -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	var player: Player = PLAYER_SCENE.instantiate()
	player.level_path = NodePath("../Level")
	var raid := Raid.new()
	raid.name = "Raid"
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	player.name = "Player"
	root_node.add_child(level)
	root_node.add_child(player)
	root_node.add_child(raid)
	root.add_child(root_node)
	player.global_position = Vector2(6 * T + 8, 66 * T)
	MouseCapture.reset()
	return {"root": root_node, "player": player, "raid": raid}


func teardown(w: Dictionary) -> void:
	Input.action_release("fire")
	w.root.queue_free()
	MouseCapture.reset()


func press_esc() -> void:
	var e := InputEventAction.new()
	e.action = "ui_cancel"
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func click(pressed: bool) -> void:
	var e := InputEventMouseButton.new()
	e.button_index = MOUSE_BUTTON_LEFT
	e.pressed = pressed
	Input.parse_input_event(e)
	Input.flush_buffered_events()


func test_esc_releases() -> void:
	var w := make_world()
	await frames(2)
	check(MouseCapture.captured, "cursor starts captured")
	press_esc()
	await frames(1)
	check(not MouseCapture.captured, "Esc releases the cursor")
	teardown(w)
	await frames(1)


func test_no_shot_while_released() -> void:
	var w := make_world()
	var p: Player = w.player
	await frames(2)
	var before := p.ammo
	press_esc()
	await frames(1)
	Input.action_press("fire")
	await frames(10)
	check(p.ammo == before, "no shot while the cursor is released")
	teardown(w)
	await frames(1)


func test_recapture_click_does_not_fire() -> void:
	var w := make_world()
	var p: Player = w.player
	await frames(2)
	var before := p.ammo
	press_esc()
	await frames(1)
	click(true)
	await frames(10) # click still held
	check(MouseCapture.captured, "left click recaptures the cursor")
	check(p.ammo == before, "the recapture click does not fire, even held")
	click(false)
	await frames(2)
	teardown(w)
	await frames(1)


func test_later_click_fires() -> void:
	var w := make_world()
	var p: Player = w.player
	await frames(2)
	var before := p.ammo
	press_esc()
	await frames(1)
	click(true)
	await frames(3)
	click(false)
	await frames(3)
	click(true)
	await frames(3)
	check(p.ammo < before, "a later click fires")
	click(false)
	teardown(w)
	await frames(1)


func test_focus_out_releases() -> void:
	var w := make_world()
	var p: Player = w.player
	await frames(2)
	p.notification(NOTIFICATION_APPLICATION_FOCUS_OUT)
	check(not MouseCapture.captured, "focus-out releases the cursor")
	teardown(w)
	await frames(1)


func test_trigger_live() -> void:
	MouseCapture.reset()
	check(MouseCapture.trigger_live(), "trigger is live while captured")
	MouseCapture.release()
	check(not MouseCapture.trigger_live(), "trigger is dead while released (no empty click)")
	MouseCapture.recapture()
	check(not MouseCapture.trigger_live(), "the recapture click is not a trigger pull (no empty click)")
	MouseCapture.reset()


func visible_cursor() -> bool:
	return not MouseCapture.captured and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE


func test_released_after_raid_end() -> void:
	for case in [["extract", Raid.Outcome.EXTRACTED], ["death", Raid.Outcome.KIA], ["MIA", Raid.Outcome.MIA]]:
		var w := make_world()
		await frames(2)
		check(MouseCapture.captured, "%s: cursor captured during the raid" % case[0])
		w.raid._end(case[1])
		check(visible_cursor(), "%s: OS cursor visible on the result screen" % case[0])
		MouseCapture.recapture() # Resume in an Esc menu left open when the raid ended (#827)
		check(visible_cursor(), "%s: and nothing takes it back there" % case[0])
		teardown(w)
		paused = false
		await frames(1)


func test_released_on_stash_screen() -> void:
	MouseCapture.reset()
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await frames(1)
	check(visible_cursor(), "OS cursor visible on the stash screen")
	screen.queue_free()
	await frames(1)
	MouseCapture.reset()


func _mouse_btn(button: int, pressed: bool) -> InputEventMouseButton:
	var e := InputEventMouseButton.new()
	e.button_index = button
	e.pressed = pressed
	return e


func _pad_btn(button: int, pressed := true) -> InputEventJoypadButton:
	var e := InputEventJoypadButton.new()
	e.button_index = button
	e.pressed = pressed
	return e


func _esc_key() -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = KEY_ESCAPE
	e.physical_keycode = KEY_ESCAPE
	e.pressed = true
	return e


## Direct handle_event calls (no Input.parse_input_event).
func test_handle_event_direct() -> void:
	# Left release while swallowing clears the swallow.
	MouseCapture.reset()
	MouseCapture.recapture()
	check(MouseCapture.captured and not MouseCapture.trigger_live(), "setup: recaptured and swallowing")
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, false))
	check(MouseCapture.trigger_live(), "left release while swallowing clears the swallow")
	check(MouseCapture.captured, "left release leaves the cursor captured")

	# Left release while not swallowing changes nothing.
	MouseCapture.reset()
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, false))
	check(MouseCapture.captured and MouseCapture.trigger_live(), "left release while not swallowing changes nothing (captured)")
	MouseCapture.release()
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, false))
	check(not MouseCapture.captured and not MouseCapture._swallow_fire, "left release while released and not swallowing changes nothing")
	# Swallow set and observable while released (release() keeps the flag); the left release clears it.
	MouseCapture.recapture()
	MouseCapture.release()
	check(not MouseCapture.captured and MouseCapture._swallow_fire, "setup: released with the swallow flag still set")
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, false))
	check(not MouseCapture.captured and not MouseCapture._swallow_fire, "left release while released clears a set swallow flag")

	# Non-left release does not clear the swallow.
	MouseCapture.reset()
	MouseCapture.recapture()
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_RIGHT, false))
	check(not MouseCapture.trigger_live(), "right release does not clear the swallow")
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, true))
	check(not MouseCapture.trigger_live(), "left press does not clear the swallow")
	MouseCapture.handle_event(_mouse_btn(MOUSE_BUTTON_LEFT, false))
	check(MouseCapture.trigger_live(), "the left release then clears it")

	# ui_cancel: pad B does not release, Esc key does.
	MouseCapture.reset()
	var b := _pad_btn(JOY_BUTTON_B)
	check(b.is_action_pressed("ui_cancel"), "fixture: pad B is ui_cancel")
	MouseCapture.handle_event(b)
	check(MouseCapture.captured, "ui_cancel from a pad event does not release")
	var k := _esc_key()
	check(k.is_action_pressed("ui_cancel"), "fixture: Esc key is ui_cancel")
	MouseCapture.handle_event(k)
	check(not MouseCapture.captured, "ui_cancel from a key releases")

	# Pad button press while released recaptures and sets the swallow flag; a pad release does not.
	MouseCapture.reset()
	MouseCapture.recapture()
	MouseCapture.release()
	check(not MouseCapture.captured and MouseCapture._swallow_fire, "setup: released with the swallow flag set")
	MouseCapture.handle_event(_pad_btn(JOY_BUTTON_A, false))
	check(not MouseCapture.captured, "pad button release while released does not recapture")
	check(MouseCapture._swallow_fire, "pad button release leaves the swallow flag set")
	MouseCapture.handle_event(_pad_btn(JOY_BUTTON_A, true))
	check(MouseCapture.captured, "pad button press while released recaptures")
	check(not MouseCapture.trigger_live(), "pad recapture sets the swallow flag")
	MouseCapture.reset()
	Input.action_release("fire")
