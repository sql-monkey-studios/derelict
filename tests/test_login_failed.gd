extends SceneTree
## Headless tests for the LoginFailed screen (#491). Run: godot --headless --path . -s tests/test_login_failed.gd
## Real scene instantiated in the tree; scene change is never triggered. Exits 1 on any failed check.

const SCENE_PATH := "res://scenes/login_failed.tscn"
const LONG_ERROR := "The server rejected the login because the token was issued for a different realm and has expired; please sign in again from the launcher and retry, and if the problem persists contact the host operator with the time of the attempt."

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	var saved_error := NetLaunch.login_error
	var saved_captured := MouseCapture.captured
	var saved_mode := Input.mouse_mode
	test_scene_resolves()
	await test_builds_ui()
	await test_message_text()
	await test_layout_fits()
	await test_back_to_title_wiring()
	await test_releases_mouse()
	await test_join_again()
	NetLaunch.login_error = saved_error
	MouseCapture.captured = saved_captured
	Input.mouse_mode = saved_mode
	print("login_failed tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func spawn() -> LoginFailed:
	var s: LoginFailed = load(SCENE_PATH).instantiate()
	root.add_child(s)
	await process_frame
	return s


func labels_of(n: Node) -> Array:
	return n.find_children("*", "Label", true, false)


func test_scene_resolves() -> void:
	check(NetRaid.LOGIN_FAILED_SCENE == SCENE_PATH, "NetRaid.LOGIN_FAILED_SCENE is the login_failed scene")
	check(ResourceLoader.exists(NetRaid.LOGIN_FAILED_SCENE), "login failed scene file exists")
	check(load(NetRaid.LOGIN_FAILED_SCENE) is PackedScene, "login failed scene loads as a PackedScene")


func test_builds_ui() -> void:
	NetLaunch.login_error = ""
	var s := await spawn()
	var labels := labels_of(s)
	check(labels.size() == 2, "two labels (title and message)")
	check(labels.size() > 0 and labels[0].text == "Could not join", "the default title is plain, never \"Login failed\"")
	var buttons := s.find_children("*", "Button", true, false)
	check(buttons.size() == 1 and buttons[0].text == "Back to title", "one Back to title button")
	check(s.get("_message") is Label and s.get("_button") is Button, "message and button members are set")
	s.queue_free()
	await process_frame


func test_message_text() -> void:
	NetLaunch.login_error = "Bad token"
	var s := await spawn()
	check(s._message.text == "Bad token", "message shows NetLaunch.login_error")
	s.queue_free()
	await process_frame
	NetLaunch.login_error = ""
	s = await spawn()
	check(s._message.text == "The login did not work.", "empty login_error shows the default message")
	s.queue_free()
	await process_frame


func test_layout_fits() -> void:
	NetLaunch.login_error = LONG_ERROR
	var s := await spawn()
	await process_frame
	check(s._button.has_focus(), "Back to title button is focused")
	check(s._message.autowrap_mode != TextServer.AUTOWRAP_OFF, "message label wraps")
	check(s._message.custom_minimum_size.x == 400.0, "message minimum width is 400")
	var box: Control = s._button.get_parent()
	var r := box.get_global_rect()
	var view := Rect2(Vector2.ZERO, Vector2(640, 360))
	check(view.encloses(r), "box fits inside 640x360 for a long error (rect %s)" % str(r))
	s.queue_free()
	await process_frame


func test_back_to_title_wiring() -> void:
	NetLaunch.login_error = ""
	var s := await spawn()
	check(LoginFailed.BOOT_SCENE == "res://scenes/boot.tscn", "BOOT_SCENE is the boot scene")
	check(ResourceLoader.exists(LoginFailed.BOOT_SCENE), "boot scene exists")
	check(s._button.pressed.is_connected(s.back_to_title), "button pressed is connected to back_to_title")
	s.queue_free()
	await process_frame


## #821: after a playtest join the screen has the given title and Join again, focused, to the join screen.
func test_join_again() -> void:
	NetLaunch.login_title = "Connection lost"
	NetLaunch.login_error = "The connection to the server was lost."
	NetLaunch.rejoin = true
	PlaytestJoin.rejoin = false
	var s := await spawn()
	check(labels_of(s)[0].text == "Connection lost", "the title is the session's")
	var buttons := s.find_children("*", "Button", true, false)
	check(buttons.size() == 2 and buttons[0].text == "Join again" and buttons[0].has_focus(), "Join again comes first, focused")
	var went: Array = []
	s.scene_changer = func(path: String) -> void: went.append(path)
	buttons[0].pressed.emit()
	check(went == [PlaytestJoin.SCENE] and PlaytestJoin.rejoin, "it goes to the join screen, which waits before probing")
	s.back_to_title()
	check(went.size() == 2 and went[1] == LoginFailed.BOOT_SCENE, "Back to title still works")
	PlaytestJoin.rejoin = false
	NetLaunch.rejoin = false
	NetLaunch.login_title = ""
	s.queue_free()
	await process_frame


func test_releases_mouse() -> void:
	NetLaunch.login_error = ""
	MouseCapture.captured = true
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	var s := await spawn()
	check(not MouseCapture.captured, "MouseCapture released after _ready")
	check(Input.mouse_mode != Input.MOUSE_MODE_CAPTURED, "mouse mode not captured after _ready")
	s.queue_free()
	await process_frame
