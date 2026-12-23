extends SceneTree
## The dev launch path (#269 D3): NetLaunch.dev_join / pending, the stash screen's "Join dev server" button, the space map's
## F7 key. No network. Run: godot --headless --path . -s tests/test_net_launch_path.gd

const SPACE := preload("res://scenes/space_map.tscn")
const STASH := preload("res://scenes/stash_screen.tscn")
const TMP := "user://test_net_launch_path_tmp.json"

var _failures := 0
var _checks := 0
var _went := ""


func _initialize() -> void:
	await process_frame
	SpaceCombat.test_spawn_count = 0 # no pirates (#161)
	Profile.save_path = TMP
	Profile.current = Profile.new()
	test_dev_join_shape()
	test_dev_join_release_is_empty()
	test_pending_is_returned_once()
	test_start_dev_join()
	await test_stash_button_debug()
	await test_stash_button_release()
	await test_stash_start_raid_unchanged()
	await test_space_f7_debug()
	await test_space_f7_release()
	await test_space_dock_unchanged()
	test_leave_to_menu_stays_offline()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	NetLaunch.pending = {}
	NetLaunch.net_disabled = false
	print("net launch path tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_dev_join_shape() -> void:
	var c := NetLaunch.dev_join("10.1.2.3", 24611, true)
	var expect := NetLaunch.parse(PackedStringArray(["--connect", "10.1.2.3", "--port", "24611", "--dev-login",
		"p%d" % OS.get_process_id()]), true)
	check(c == expect, "dev_join is what parse gives for --connect/--port/--dev-login p<pid>")
	check(c.mode == NetLaunch.Mode.CLIENT and c.host == "10.1.2.3" and c.port == 24611 and c.error == "",
		"dev_join is a clean client config for the host and port")
	check(not NetAuth.dev_player_id(c.dev_login).is_empty() and c.dev_login.begins_with("p"),
		"the dev-login name is valid for a player id")
	check(c.dev_login != "p%d" % (OS.get_process_id() + 1), "the name carries this process id, so another process differs")
	var d := NetLaunch.dev_join("127.0.0.1", NetLaunch.DEFAULT_PORT, true)
	check(d.host == "127.0.0.1" and d.port == 24600, "the defaults are 127.0.0.1:24600")


func test_dev_join_release_is_empty() -> void:
	check(NetLaunch.dev_join("127.0.0.1", 24600, false).is_empty(), "dev_join is empty in a release build")
	NetLaunch.pending = {}
	var changed := []
	var started := NetLaunch.start_dev_join(self, func(p: String) -> void: changed.append(p), false)
	check(not started and changed.is_empty() and NetLaunch.pending.is_empty(), "start_dev_join in release does nothing")


func test_pending_is_returned_once() -> void:
	NetLaunch.net_disabled = false
	NetLaunch.pending = NetLaunch.dev_join("127.0.0.1", 24600, true)
	var first := NetLaunch.current()
	check(first.mode == NetLaunch.Mode.CLIENT and first.dev_login.begins_with("p"), "current() returns the pending join")
	check(NetLaunch.pending.is_empty(), "pending is cleared by the first current()")
	check(NetLaunch.current().mode == NetLaunch.Mode.OFFLINE, "the next current() is the process flags (offline here)")


func test_start_dev_join() -> void:
	NetLaunch.pending = {}
	var went := []
	var ok := NetLaunch.start_dev_join(self, func(p: String) -> void: went.append(p), true)
	check(ok and went == ["res://scenes/net_raid.tscn"], "start_dev_join changes to the net scene")
	check(NetLaunch.pending.mode == NetLaunch.Mode.CLIENT, "and leaves the client config pending")
	NetLaunch.pending = {}


func make_stash(gate: int) -> StashScreen:
	_went = ""
	NetLaunch.pending = {}
	Profile.current = Profile.new()
	Profile.current.tutorial_done = true
	var s: StashScreen = STASH.instantiate()
	s.debug_gate_override = gate # the Start Raid gate, pinned as before
	s.dev_join_override = -1 if gate != 0 else 0
	s.dev_join_changer = func(path: String) -> void: _went = path
	root.add_child(s)
	return s


func dev_button(s: StashScreen) -> Button:
	for c in s.get_children():
		if c is Button and c.text == "Join dev server":
			return c
	return null


func test_stash_button_debug() -> void:
	var s := make_stash(1)
	var b := dev_button(s)
	check(OS.is_debug_build(), "this run is a debug build")
	check(b != null and b.visible, "the stash screen shows Join dev server in a debug build")
	check(b != null and b.position.x >= 0 and b.position.x + b.size.x <= 640 and b.position.y + b.size.y <= 360,
		"the button fits the viewport")
	s.profile.credits = 777
	if b != null:
		b.pressed.emit()
	check(_went == "res://scenes/net_raid.tscn", "pressing it changes to the net scene through the seam")
	check(NetLaunch.pending.mode == NetLaunch.Mode.CLIENT and NetLaunch.pending.host == "127.0.0.1",
		"with the dev-join config pending")
	check(Profile.load_profile().credits == 777, "and the profile is saved first")
	NetLaunch.pending = {}
	s.queue_free()
	await process_frame


func test_stash_button_release() -> void:
	var s := make_stash(0)
	check(dev_button(s) == null, "a release build has no Join dev server button")
	s.join_dev_server()
	check(_went == "" and NetLaunch.pending.is_empty(), "and calling the action does nothing")
	s.queue_free()
	await process_frame


func test_stash_start_raid_unchanged() -> void:
	var s := make_stash(1)
	check(s.can_start_raid(), "Start Raid is still available in the pinned debug screen")
	check(NetLaunch.pending.is_empty() and _went == "", "and nothing is pending or changed until a join is pressed")
	s.queue_free()
	await process_frame


func make_space(debug: bool) -> SpaceMap:
	ShipState.snapshot = {}
	ShipState.raid_from_space = false
	_went = ""
	NetLaunch.pending = {}
	Profile.current = Profile.new()
	var m: SpaceMap = SPACE.instantiate()
	m.debug_build = debug
	m.scene_changer = func(path: String) -> void: _went = path
	root.add_child(m)
	return m


func f7() -> InputEventKey:
	var e := InputEventKey.new()
	e.keycode = KEY_F7
	e.pressed = true
	return e


func has_hint(m: SpaceMap) -> bool:
	return m.find_child("DevJoinHint", true, false) != null


func test_space_f7_debug() -> void:
	var m := make_space(true)
	check(has_hint(m) and (m.find_child("DevJoinHint", true, false) as Label).text == "F7: join dev server (debug)",
		"the space map shows the F7 hint in debug")
	m._unhandled_input(f7())
	check(_went == "res://scenes/net_raid.tscn", "F7 changes to the net scene through scene_changer")
	check(NetLaunch.pending.mode == NetLaunch.Mode.CLIENT, "and sets pending")
	check(not Profile.current.ship.is_empty() and Profile.load_profile().ship == Profile.current.ship, "after persist()")
	NetLaunch.pending = {}
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func test_space_f7_release() -> void:
	var m := make_space(false)
	check(not has_hint(m), "no F7 hint in a release build")
	m._unhandled_input(f7())
	check(_went == "" and NetLaunch.pending.is_empty(), "F7 does nothing in a release build")
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func test_space_dock_unchanged() -> void:
	var m := make_space(true)
	var hub := Sector.dock_by_id(&"hub")
	m.ship.place(hub.position, 0.0)
	check(m.dock(), "docking at the hub still works")
	check(_went == SpaceMap.STASH_SCENE and NetLaunch.pending.is_empty(), "and goes to the stash, not the net scene")
	m.queue_free()
	ShipState.snapshot = {}
	await process_frame


func test_leave_to_menu_stays_offline() -> void:
	NetLaunch.net_disabled = false
	NetLaunch.pending = NetLaunch.dev_join("127.0.0.1", 24600, true)
	NetLaunch.current() # the NetRaid that starts consumes it
	var raid := NetRaid.new() # standalone: Continue sets the flags and changes scene
	raid.config = NetLaunch.current() # offline now (the dev join was consumed): _ready starts nothing
	root.add_child(raid)
	var changed: Array[String] = []
	raid.scene_changer = func(path: String) -> void: changed.append(path)
	raid.leave_to_menu()
	raid.free()
	check(changed == [NetRaid.MENU_SCENE], "Continue goes to the menu scene")
	check(NetLaunch.net_disabled and NetLaunch.pending.is_empty() and NetLaunch.current().mode == NetLaunch.Mode.OFFLINE,
		"after a dev join and Continue, net_disabled is set, nothing is pending and the mode is offline")
	NetLaunch.net_disabled = false
