extends SceneTree
## #772 (design.md "Networking" N8) with real processes: a dev join with no server running starts one and gets into the
## raid; that server exits once nobody is connected to it (its client left, quit or was killed) and not while a second
## window is in it; a hand-started server is never stopped. Child game processes are this same script after
## `-- --child <port> <result file> <quit|hold>`. Random ports, never 24600.
## Run: godot --headless --path . -s tests/test_dev_server_processes.gd

const JOIN_SEC := 45.0
const CHILD_SEC := 60.0
## A started server exits about a second after its last client's connection closes.
const GONE_SEC := 8.0
## ENet may take about 30 s to notice a killed client.
const KILLED_SEC := 60.0
## Every started process gets a safety net, so a broken run still leaves none behind. Longer than any wait here, so it
## cannot make a check pass.
const SERVER_QUITS_AFTER_SEC := 180
const CHILD_QUITS_AFTER_SEC := 150

var _failures := 0
var _checks := 0
## Every process this one started, and the servers among them that a dev join started.
var _started: Array[int] = []
var _spawned: Array[int] = []
## Servers the child games started: [pid, port].
var _grandchildren: Array = []
## Non-zero: a dev join's server is started on this port instead, so its client never connects.
var _redirect_port := 0


func _initialize() -> void:
	await process_frame
	DevServer.spawner = _spawn
	var args := OS.get_cmdline_user_args()
	if args.size() == 4 and args[0] == "--child":
		await _child(int(args[1]), args[2], args[3] == "hold")
		return
	await _leaving_stops_the_server()
	await _quitting_stops_the_server()
	await _killing_the_client_stops_the_server()
	await _a_second_window_keeps_the_server_up()
	await _a_hand_started_server_survives()
	await _a_client_that_never_connected_stops_its_server()
	await _a_server_nobody_joins_exits()
	for pid in _started:
		if OS.is_process_running(pid):
			OS.kill(pid)
	for server: Array in _grandchildren:
		if await DevServer.answers(self, server[1]):
			OS.kill(server[0])
	DevServer.spawner = Callable()
	print("dev server process tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _free_port() -> int:
	return randi_range(30000, 45000)


func _sleep(seconds: float) -> void:
	await create_timer(seconds, true, false, true).timeout


## True once no server answers on `port` and, when `pid` is this process's child, it has exited; false after `seconds`.
func _gone(port: int, seconds: float, pid := 0) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while await DevServer.answers(self, port) or (pid > 0 and OS.is_process_running(pid)):
		if Time.get_ticks_msec() >= until:
			return false
		await _sleep(0.25)
	return true


## True once a server answers on `port`.
func _up(port: int) -> bool:
	var until := Time.get_ticks_msec() + int(JOIN_SEC * 1000.0)
	while Time.get_ticks_msec() < until:
		if await DevServer.answers(self, port):
			return true
		await _sleep(0.1)
	return false


## Real process creation, with the safety net added to the server's flags.
func _spawn(exe: String, args: PackedStringArray) -> int:
	if _redirect_port > 0:
		args[args.find("--port") + 1] = str(_redirect_port)
	args.append_array(["--net-quit-after", str(SERVER_QUITS_AFTER_SEC)])
	var pid := OS.create_process(exe, args)
	_started.append(pid)
	_spawned.append(pid)
	return pid


## A server started as a developer would by hand, with `extra` flags.
func _hand_start(port: int, log_path: String, extra: Array = []) -> int:
	var args := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--log-file",
		ProjectSettings.globalize_path(log_path), "--", "--server", "--bind", "127.0.0.1", "--port", str(port),
		"--allow-dev-login", "--net-quit-after", str(SERVER_QUITS_AFTER_SEC)])
	args.append_array(extra)
	var pid := OS.create_process(OS.get_executable_path(), args)
	_started.append(pid)
	return pid


## The dev join as the button runs it, on `port`, up to the client being in the raid.
func _join(standalone: bool, port: int) -> NetRaid:
	NetLaunch.start_dev_join(self, func(_path: String) -> void: pass, true)
	NetLaunch.pending.port = port
	NetLaunch.pending.quit_after = float(CHILD_QUITS_AFTER_SEC) # read only by a standalone (child game) raid
	var raid := NetRaid.new()
	raid.standalone = standalone
	raid.scene_changer = func(_path: String) -> void: pass
	root.add_child(raid)
	var until := Time.get_ticks_msec() + int(JOIN_SEC * 1000.0)
	while Time.get_ticks_msec() < until and not _joined(raid):
		await _sleep(0.1)
	return raid


func _joined(raid: NetRaid) -> bool:
	return raid.client != null and raid.profiles_received > 0


func _leave(raid: NetRaid) -> void:
	raid.leave_to_menu() # closes the connection, as Continue does
	raid.free()


func _leaving_stops_the_server() -> void:
	var port := _free_port()
	for join in ["a dev join", "a later dev join"]:
		var raid := await _join(false, port)
		check(_joined(raid), "AC-1: with no server running, %s logs in and gets into the raid" % join)
		var server: int = _spawned.back() if not _spawned.is_empty() else -1
		check(server > 0 and OS.is_process_running(server), "on a server it started")
		_leave(raid)
		var gone := await _gone(port, GONE_SEC, server)
		check(gone, "AC-3: which exits once its client leaves the raid")
	check(_spawned.size() == 2 and _spawned[0] != _spawned[1], "each of the two joins started its own server")
	_print_server_log("user://dev_server.log")


## The child game: join, report "<pid of the server it started, -1 when none> <joined>", then quit or stay until killed.
func _child(port: int, result_path: String, hold: bool) -> void:
	var raid := await _join(true, port)
	DevServer.spawner = Callable()
	var f := FileAccess.open(result_path, FileAccess.WRITE)
	f.store_line("%d %d" % [DevServer.pid, 1 if _joined(raid) else 0])
	f.close()
	if not hold:
		quit(0) # with the raid still open, as closing the window does


func _start_child(port: int, mode: String) -> Dictionary:
	var result := ProjectSettings.globalize_path("user://dev_child_%d_%d.txt" % [OS.get_process_id(), port])
	var pid := OS.create_process(OS.get_executable_path(), ["--headless", "--path",
		ProjectSettings.globalize_path("res://"), "--log-file", result + ".log", "-s",
		"res://tests/test_dev_server_processes.gd", "--", "--child", str(port), result, mode])
	_started.append(pid)
	return {"pid": pid, "result": result, "port": port}


## Waits for the child's report: [server pid, joined], empty when it never made one.
func _child_report(child: Dictionary) -> PackedStringArray:
	var until := Time.get_ticks_msec() + int(CHILD_SEC * 1000.0)
	var text := ""
	while not text.ends_with("\n") and OS.is_process_running(child.pid) and Time.get_ticks_msec() < until:
		await _sleep(0.25)
		text = FileAccess.get_file_as_string(child.result) if FileAccess.file_exists(child.result) else ""
	text = FileAccess.get_file_as_string(child.result) if FileAccess.file_exists(child.result) else ""
	var said := text.strip_edges().split(" ", false)
	if said.size() != 2:
		return PackedStringArray()
	if int(said[0]) > 0:
		_grandchildren.append([int(said[0]), child.port])
	return said


func _end_child(child: Dictionary) -> void:
	if OS.is_process_running(child.pid):
		OS.kill(child.pid)
	if _failures > 0:
		print(FileAccess.get_file_as_string(child.result + ".log"))
	for path: String in [child.result, child.result + ".log"]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)


func _quitting_stops_the_server() -> void:
	var port := _free_port()
	var child := _start_child(port, "quit")
	var said := await _child_report(child)
	check(said.size() == 2 and said[1] == "1" and int(said[0]) > 0, "a child game got into the raid on a server it started")
	var until := Time.get_ticks_msec() + int(CHILD_SEC * 1000.0)
	while OS.is_process_running(child.pid) and Time.get_ticks_msec() < until:
		await _sleep(0.25)
	check(not OS.is_process_running(child.pid), "the child game quit")
	var gone := await _gone(port, GONE_SEC)
	check(gone, "AC-3: and that server exits after the game quits")
	_end_child(child)


func _killing_the_client_stops_the_server() -> void:
	var port := _free_port()
	var child := _start_child(port, "hold")
	var said := await _child_report(child)
	check(said.size() == 2 and said[1] == "1" and int(said[0]) > 0, "a child game got into the raid on a server it started")
	var up := await DevServer.answers(self, port)
	check(up and OS.is_process_running(child.pid), "both are running")
	OS.kill(child.pid)
	var killed_at := Time.get_ticks_msec()
	var gone := await _gone(port, KILLED_SEC)
	check(gone, "AC-3: after the game is killed, its server exits (%.1f s)" % ((Time.get_ticks_msec() - killed_at) / 1000.0))
	_end_child(child)


func _a_second_window_keeps_the_server_up() -> void:
	var port := _free_port()
	var raid := await _join(false, port)
	var server: int = _spawned.back() if not _spawned.is_empty() else -1
	var servers := _spawned.size()
	var child := _start_child(port, "hold")
	var said := await _child_report(child)
	check(_joined(raid) and said.size() == 2 and said[1] == "1" and said[0] == "-1" and _spawned.size() == servers,
		"AC-2: a second window joins the server the first one started, starting none")
	_leave(raid)
	await _sleep(3.0)
	var up := await DevServer.answers(self, port)
	check(up and OS.is_process_running(server), "the server stays up for the second window after the first one leaves")
	_end_child(child)
	if server > 0 and OS.is_process_running(server):
		OS.kill(server)


func _a_hand_started_server_survives() -> void:
	var port := _free_port()
	var log_path := "user://dev_hand_server.log"
	var server := _hand_start(port, log_path)
	check(await _up(port), "a hand-started server is up")
	var servers := _spawned.size()
	var raid := await _join(false, port)
	check(_joined(raid) and _spawned.size() == servers, "AC-2: a dev join gets into its raid and starts no server")
	_leave(raid)
	await _sleep(3.0)
	var up := await DevServer.answers(self, port)
	check(up and OS.is_process_running(server), "AC-2: and it is still running after that client leaves")
	OS.kill(server)
	_print_server_log(log_path)


func _a_client_that_never_connected_stops_its_server() -> void:
	var port := _free_port()
	_redirect_port = port + 1
	var servers := _spawned.size()
	NetLaunch.start_dev_join(self, func(_path: String) -> void: pass, true)
	NetLaunch.pending.port = port
	var raid := NetRaid.new()
	raid.standalone = false
	raid.scene_changer = func(_path: String) -> void: pass
	root.add_child(raid)
	check(await _up(_redirect_port) and _spawned.size() == servers + 1, "a dev join's server is up where its client cannot reach it")
	var server: int = _spawned.back() if _spawned.size() > servers else -1
	raid.free()
	var gone := await _gone(_redirect_port, GONE_SEC, server)
	check(gone, "AC-3: a client that leaves without ever connecting stops the server it started")
	_redirect_port = 0


func _a_server_nobody_joins_exits() -> void:
	var port := _free_port()
	var log_path := "user://dev_unjoined_server.log"
	var server := _hand_start(port, log_path, ["--net-exit-when-empty", "4"])
	check(await _up(port), "a server given --net-exit-when-empty 4 is up")
	var gone := await _gone(port, GONE_SEC + 4.0, server)
	check(gone, "AC-3: and exits when nobody connects (the probes do not count)")
	_print_server_log(log_path)


## A started server logs to its own file; surface it so the suite sees any script error in it.
func _print_server_log(path: String) -> void:
	var text := FileAccess.get_file_as_string(path)
	print("---- %s ----" % path)
	print(text.strip_edges())
	print("---- end %s ----" % path)
	check(text.contains("NET: server listening") and not text.contains("SCRIPT ERROR") and not text.contains("Parse Error"),
		"the server listened, with no script or parse errors")
