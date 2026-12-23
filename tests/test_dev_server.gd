extends SceneTree
## #772 (design.md "Networking" N8): when a dev join starts a server, and with what. No process is started here: the
## creation seam only records. The real-process proof is tests/test_dev_server_processes.gd.
## Run: godot --headless --path . -s tests/test_dev_server.gd

var _failures := 0
var _checks := 0
var _spawned: Array = [] # [executable, arguments] per call of the seam


func _initialize() -> void:
	await process_frame
	DevServer.spawner = func(exe: String, args: PackedStringArray) -> int:
		_spawned.append([exe, args])
		return -1
	await test_dev_join_with_no_server_starts_one()
	await test_dev_join_with_a_server_up_starts_none()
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


func free_port() -> int:
	return randi_range(20000, 45000)


## A client NetRaid for `config`, given `seconds` to look for a server.
func run_client(config: Dictionary, seconds: float) -> void:
	_spawned.clear()
	var raid := NetRaid.new()
	raid.standalone = false
	raid.config = config
	raid.scene_changer = func(_path: String) -> void: pass
	root.add_child(raid)
	var until := Time.get_ticks_msec() + int(seconds * 1000.0) # wall clock: a long first frame would end a timer early
	while Time.get_ticks_msec() < until:
		await process_frame
	raid.free()


func dev_config(port: int) -> Dictionary:
	NetLaunch.start_dev_join(self, func(_path: String) -> void: pass, true)
	var c := NetLaunch.current()
	c.port = port
	return c


func test_dev_join_with_no_server_starts_one() -> void:
	var port := free_port()
	await run_client(dev_config(port), 1.5)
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
	check(args.slice(split + 1) == PackedStringArray(["--server", "--bind", "127.0.0.1", "--port", str(port), "--allow-dev-login"]),
		"as a loopback server that accepts dev logins: %s" % " ".join(args.slice(split + 1)))


func test_dev_join_with_a_server_up_starts_none() -> void:
	for bind: String in ["127.0.0.1", "*"]:
		var port := free_port()
		var server := ENetMultiplayerPeer.new()
		server.set_bind_ip(bind)
		check(server.create_server(port, 8) == OK, "a hand-started server listens on %s" % bind)
		var poll := func() -> void: server.poll() # a bare peer: nothing answers the client that joins after the probe
		process_frame.connect(poll)
		await run_client(dev_config(port), 1.5)
		check(_spawned.is_empty(), "AC-2: with a server up on %s, no second one is started" % bind)
		check(server.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED, "and it is left running")
		process_frame.disconnect(poll)
		server.close()


func test_connect_flags_start_none() -> void:
	var config := NetLaunch.parse(PackedStringArray(["--connect", "127.0.0.1", "--port", str(free_port()),
		"--dev-login", "plain"]), true)
	await run_client(config, 1.5)
	check(_spawned.is_empty(), "a --connect client starts no server")
