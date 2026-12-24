extends SceneTree
## A playtest session in the raid (#821): a client with a `playtest` config joins a token-protected server even as a
## release build (debug_build false), and every way it can end lands on a screen, never on a quit; the result screen's
## Join again; and the single-player profile is never written. In process on tests/net_harness.gd.
## Run: godot --headless --path . -s tests/test_net_playtest.gd

const NetHarness := preload("res://tests/net_harness.gd")
const TOKEN := "s3cret"
const SINGLE := "user://test_net_playtest_single.json"

var H: NetHarness
var S: NetRaid
var _dir := "user://test_net_playtest_%d" % OS.get_process_id()
var _went: Dictionary = {} # NetRaid -> [scene paths]


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(120.0)
	await process_frame
	var bytes := _single_player_profile()
	PlaytestJoin.path = "user://test_net_playtest.cfg"
	await scenario_login()
	H.cleanup()
	await scenario_failures()
	H.cleanup()
	await scenario_result_and_menu()
	H.cleanup()
	check(FileAccess.get_file_as_bytes(SINGLE) == bytes and Profile.current.save_count == 1
		and Profile.current.credits == 1234, "the single-player profile is unchanged after the playtest sessions")
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_dir + "/" + f))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(SINGLE))
	NetLaunch.net_disabled = false
	NetLaunch.login_error = ""
	NetLaunch.login_title = ""
	NetLaunch.rejoin = false
	PlaytestJoin.rejoin = false
	PlaytestJoin.ask_again = false
	print("net playtest tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


## The player's own save, loaded as the game holds it while they go online.
func _single_player_profile() -> PackedByteArray:
	Profile.save_path = SINGLE
	Profile.current = Profile.new()
	Profile.current.credits = 1234
	Profile.current.save()
	return FileAccess.get_file_as_bytes(SINGLE)


func _server() -> void:
	S = H.branch("S")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	S.profiles.dir = _dir
	S.spawn_mobs = false
	S.config["token"] = TOKEN
	for attempt in 2:
		H.port = randi_range(20000, 45000)
		if S.start_server("127.0.0.1", H.port, NetHarness.SEED) == OK:
			break


## A playtest client of a release build (debug_build false); its scene changes are recorded.
func _player(branch: String, who: String, code := TOKEN, tune := Callable()) -> NetRaid:
	var c := H.branch(branch)
	c.config = PlaytestJoin.config("127.0.0.1", H.port, who, code)
	c.debug_build = false
	_went[c] = []
	c.scene_changer = func(path: String) -> void: _went[c].append(path)
	if tune.is_valid():
		tune.call(c)
	NetLaunch.login_title = ""
	NetLaunch.login_error = ""
	NetLaunch.rejoin = false
	c.start_client("127.0.0.1", H.port)
	return c


func _failed(c: NetRaid, title: String, message: String, what: String) -> void:
	await H.wait(func() -> bool: return not _went[c].is_empty(), "%s: the failure screen" % what)
	await H.ticks(10)
	check(_went[c] == [NetRaid.LOGIN_FAILED_SCENE] and NetLaunch.login_title == title
		and NetLaunch.login_error == message and NetLaunch.rejoin and NetLaunch.net_disabled and c.requested_exit == -1,
		"%s: %s / %s, with Join again (got %s / %s)" % [what, title, message, NetLaunch.login_title, NetLaunch.login_error])


func scenario_login() -> void:
	print("-- login")
	_server()
	var c := _player("C", "tom")
	check(await H.wait(func() -> bool: return c.client != null, "the release client to join"),
		"a release build with a playtest config logs in with the code")
	check(S.server.peers.values().any(func(p: NetServer.Peer) -> bool: return p.player_id == "dev_tom"), "as dev_<name>")
	# The same release build with no playtest mark sends neither: it has only Steam.
	var codes: Array = []
	var other := H.branch("O")
	other.debug_build = false
	other.config["dev_login"] = "sneak"
	other.config["token"] = TOKEN
	other.ticket_provider = func() -> PackedByteArray: return PackedByteArray()
	other.login_failed.connect(func(code: String) -> void: codes.append(code))
	other.start_client("127.0.0.1", H.port)
	await H.ticks(20)
	check(codes == ["no_steam"] and other.client == null and S.server.peers.size() == 1,
		"without the mark a release build sends no debug login")
	check(not other.sends_debug_login() and c.sends_debug_login(), "one rule for both the login and the token")


func scenario_failures() -> void:
	print("-- failures")
	_server()
	PlaytestJoin.ask_again = false
	var wrong := _player("W", "eve", "nope")
	await _failed(wrong, "Wrong join code", "That join code is not right.", "a code the server refuses")
	check(PlaytestJoin.ask_again, "and Join again asks for the code")
	var stale := _player("V", "vic", TOKEN, func(n: NetRaid) -> void: n.hello_version = 1)
	await _failed(stale, "Different versions", PlaytestJoin.OTHER_VERSION, "another protocol")
	# Map mismatch: the raid_info names rooms this game did not build.
	var rooms := S.level.room_ids.duplicate()
	S.level.room_ids.append("nope")
	var m := _player("M", "mia")
	await _failed(m, "Different versions", PlaytestJoin.OTHER_MAP, "a map mismatch")
	S.level.room_ids = rooms
	var bad := _player("B2", "bob")
	await H.wait(func() -> bool: return bad.client != null, "bob to join")
	S._send(bad.my_id, &"event", ["junk"])
	await _failed(bad, "Different versions", PlaytestJoin.UNREADABLE, "malformed data mid-raid")
	# A player who already had a run while others are still in the raid.
	var stays := _player("X", "stays")
	var done := _player("Y", "done")
	await H.wait(func() -> bool: return stays.client != null and done.client != null, "two more to join")
	S.server.peers[done.my_id].avatar.take_damage(1.0e6, Vector2.LEFT, S.level.player_spawn, null)
	await H.wait(func() -> bool: return S.server.peers[done.my_id].run.is_over(), "the run to end")
	await H.ticks(5)
	done.multiplayer.multiplayer_peer.close()
	done.multiplayer.multiplayer_peer = null
	await H.ticks(30)
	var again := _player("Z", "done")
	await _failed(again, "Could not join", "Your team is still in the raid. Join again when it ends.", "a second run")
	# The server goes away mid-raid.
	_went[stays].clear()
	NetLaunch.rejoin = false
	S.set_physics_process(false) # nothing more to send to a peer being dropped
	for id: int in S.multiplayer.get_peers():
		(S.multiplayer as SceneMultiplayer).disconnect_peer(id)
	await _failed(stays, "Connection lost", "The connection to the server was lost.", "a lost connection")
	# Nobody listening.
	S.multiplayer.multiplayer_peer.close()
	var none := _player("N", "nan")
	await H.wait(func() -> bool: return not _went[none].is_empty(), "the connect timeout", 20.0)
	check(NetLaunch.login_title == "Could not join" and NetLaunch.rejoin and none.requested_exit == -1,
		"no server: %s / %s" % [NetLaunch.login_title, NetLaunch.login_error])


func scenario_result_and_menu() -> void:
	print("-- result screen and menu")
	_server()
	var c := _player("C", "rae", TOKEN, func(n: NetRaid) -> void: n.show_summary = true)
	var stay := _player("D", "dee")
	await H.wait(func() -> bool: return c.client != null and stay.client != null, "both to join")
	S.server.peers[c.my_id].avatar.take_damage(1.0e6, Vector2.LEFT, S.level.player_spawn, null)
	await H.wait(func() -> bool: return c.summary != null, "the result screen")
	var again := c.summary.join_again_button
	check(again != null and again.visible and not again.disabled and again.text == "Join again"
		and c.summary.continue_button != null, "a playtest result offers Join again beside Continue")
	check(c.summary.hint.text.contains("Join again") or c.summary.hint.text.contains("join again"),
		"and says which key: \"%s\"" % c.summary.hint.text)
	var seen: Array = []
	c.summary.continued.connect(func() -> void: seen.append("continued"))
	S.multiplayer.multiplayer_peer.close()
	S.set_physics_process(false)
	await H.ticks(30)
	check(_went[c].is_empty() and c.summary != null, "a connection lost on the result screen stays on it")
	var e := InputEventKey.new()
	e.keycode = KEY_J
	e.pressed = true
	c.summary._unhandled_input(e)
	check(_went[c] == [PlaytestJoin.SCENE] and PlaytestJoin.rejoin and NetLaunch.net_disabled and seen.is_empty(),
		"J joins again")
	PlaytestJoin.rejoin = false
	# The online Esc menu.
	var menu := PauseMenu.new()
	menu.net = stay
	stay.add_child(menu)
	menu.open()
	var buttons := menu.find_children("*", "Button", true, false)
	var back := buttons.filter(func(b: Button) -> bool: return b.text == "Back to single player")
	check(back.size() == 1 and not buttons.any(func(b: Button) -> bool: return b.text == "Join online"),
		"the online menu has Back to single player, not Join online")
	check(menu.find_children("*", "Label", true, false).any(func(l: Label) -> bool: return l.text.contains("stays in the raid")),
		"and says the avatar stays in the raid")
	var left: Array = []
	stay.left.connect(func() -> void: left.append(true))
	if back.size() == 1:
		(back[0] as Button).pressed.emit()
	check(left.size() == 1 and stay.multiplayer.multiplayer_peer == null, "which leaves")
