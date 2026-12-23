extends SceneTree
## #772 (design.md "Networking" N8): when a dev join starts a server, and with what, and what the waiting client shows.
## No process is started here: the creation seam only records. The real-process proof is
## tests/test_dev_server_processes.gd.
## Run: godot --headless --path . -s tests/test_dev_server.gd

const WAIT_TEXT := "Starting local server..."
## Longer than the 2 s first probe, so a server that is going to be started has been.
const PAST_PROBE_SEC := 3.0

var _failures := 0
var _checks := 0
var _spawned: Array = [] # [executable, arguments] per call of the seam


func _initialize() -> void:
	await process_frame
	DevServer.spawner = func(exe: String, args: PackedStringArray) -> int:
		_spawned.append([exe, args])
		return -1
	test_exit_when_empty_is_a_debug_flag()
	await test_dev_join_with_no_server_starts_one()
	await test_dev_join_with_a_server_up_starts_none()
	await test_a_server_slow_to_answer_is_waited_for()
	await test_a_client_gone_during_the_probe_starts_none()
	await test_a_window_never_stops_a_server_it_did_not_start()
	await test_connect_flags_start_none()
	NetLaunch.pending = {}
	DevServer.spawner = Callable() # a lambda still held by a static var crashes the engine at exit
	print("dev server tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


## Never 24600, so a developer's own server is not mistaken for the test's.
func free_port() -> int:
	return randi_range(30000, 45000)


func wait(seconds: float) -> void:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0) # wall clock: a long first frame would end a timer early
	while Time.get_ticks_msec() < until:
		await process_frame


func start_client(config: Dictionary) -> NetRaid:
	_spawned.clear()
	var raid := NetRaid.new()
	raid.standalone = false
	raid.config = config
	raid.scene_changer = func(_path: String) -> void: pass
	root.add_child(raid)
	return raid


## A client NetRaid for `config`, given `seconds` to look for a server.
func run_client(config: Dictionary, seconds: float) -> void:
	var raid := start_client(config)
	await wait(seconds)
	raid.free()


func dev_config(port: int) -> Dictionary:
	NetLaunch.start_dev_join(self, func(_path: String) -> void: pass, true)
	var c := NetLaunch.current()
	c.port = port
	return c


func says_waiting(raid: NetRaid) -> bool:
	for label: Label in raid.find_children("*", "Label", true, false):
		if label.text == WAIT_TEXT and label.is_visible_in_tree():
			return true
	return false


func test_exit_when_empty_is_a_debug_flag() -> void:
	var args := PackedStringArray(["--server", "--net-exit-when-empty", "60", "--port", "5000"])
	var r := NetLaunch.parse(args, true)
	check(r.get("exit_when_empty", 0.0) == 60.0 and r.port == 5000 and r.error == "",
		"a debug parse reads --net-exit-when-empty; the next flag survives")
	r = NetLaunch.parse(args, false)
	check(r.get("exit_when_empty", 0.0) == 0.0 and r.port == 5000 and r.error == "",
		"a release parse ignores it and does not eat the next flag")
	for bad: Array in [["--net-exit-when-empty"], ["--net-exit-when-empty", "0"], ["--net-exit-when-empty", "soon"]]:
		check(NetLaunch.parse(PackedStringArray(bad), true).error != "", "%s is an error" % " ".join(PackedStringArray(bad)))


func test_dev_join_with_no_server_starts_one() -> void:
	var port := free_port()
	var raid := start_client(dev_config(port))
	await wait(0.3)
	check(says_waiting(raid), "a dev join waiting for its server says so on screen")
	await wait(PAST_PROBE_SEC)
	check(not says_waiting(raid), "and stops saying so once it has stopped waiting")
	raid.free()
	check(_spawned.size() == 1, "a dev join with nothing listening starts one server (%d)" % _spawned.size())
	if _spawned.size() != 1:
		return
	check(_spawned[0][0] == OS.get_executable_path(), "from the running executable")
	var args: PackedStringArray = _spawned[0][1]
	var split := args.find("--")
	var engine := args.slice(0, split)
	check("--headless" in engine, "headless")
	var path := engine.find("--path")
	check(path >= 0 and engine[path + 1] == ProjectSettings.globalize_path("res://"), "from the project directory")
	check(args.slice(split + 1) == PackedStringArray(["--server", "--bind", "127.0.0.1", "--port", str(port), "--allow-dev-login",
		"--net-exit-when-empty", "60"]),
		"as a loopback server that accepts dev logins and exits when empty: %s" % " ".join(args.slice(split + 1)))


func listen(bind: String, port: int) -> ENetMultiplayerPeer:
	var server := ENetMultiplayerPeer.new()
	server.set_bind_ip(bind)
	check(server.create_server(port, 8) == OK, "a hand-started server listens on %s" % bind)
	return server


func test_dev_join_with_a_server_up_starts_none() -> void:
	for bind: String in ["127.0.0.1", "*"]:
		var port := free_port()
		var server := listen(bind, port)
		var poll := func() -> void: server.poll() # a bare peer: nothing answers the client that joins after the probe
		process_frame.connect(poll)
		await run_client(dev_config(port), 1.5)
		check(_spawned.is_empty(), "AC-2: with a server up on %s, no second one is started" % bind)
		check(server.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED, "and it is left running")
		process_frame.disconnect(poll)
		server.close()


func test_a_server_slow_to_answer_is_waited_for() -> void:
	var port := free_port()
	var raid := start_client(dev_config(port))
	await wait(1.0)
	var server := listen("127.0.0.1", port)
	var poll := func() -> void: server.poll()
	process_frame.connect(poll)
	await wait(2.0)
	check(_spawned.is_empty(), "AC-2: a server that answers only after a second is still found: none is started")
	raid.free()
	process_frame.disconnect(poll)
	server.close()


func test_a_client_gone_during_the_probe_starts_none() -> void:
	var raid := start_client(dev_config(free_port()))
	await wait(0.5)
	raid.free()
	await wait(PAST_PROBE_SEC)
	check(_spawned.is_empty(), "AC-3: a client freed while it was still probing starts no server")
	raid = start_client(dev_config(free_port()))
	await wait(0.5)
	root.remove_child(raid)
	await wait(PAST_PROBE_SEC)
	check(_spawned.is_empty(), "AC-3: nor does one taken out of the tree")
	raid.free()


## A server started by an earlier join (another window may be in it) is not this join's to stop.
func test_a_window_never_stops_a_server_it_did_not_start() -> void:
	var earlier := OS.create_process(OS.get_executable_path(), ["--headless", "--path",
		ProjectSettings.globalize_path("res://"), "--max-fps", "30", "--quit-after", "600"]) # stands in for that server
	DevServer.pid = earlier
	var raid := start_client(dev_config(free_port()))
	await wait(0.5)
	raid.free()
	await wait(0.5)
	check(OS.is_process_running(earlier), "a join that started no server stops none")
	DevServer.stop()


func test_connect_flags_start_none() -> void:
	var config := NetLaunch.parse(PackedStringArray(["--connect", "127.0.0.1", "--port", str(free_port()),
		"--dev-login", "plain"]), true)
	await run_client(config, PAST_PROBE_SEC)
	check(_spawned.is_empty(), "a --connect client starts no server")
