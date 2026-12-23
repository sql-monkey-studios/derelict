extends SceneTree
## #772 (design.md "Networking" N8) with real processes: a dev join with no server running starts one and gets into the
## raid, and that server is stopped when the client leaves (in this process) or the game quits (a child game process,
## this same script after `-- --child <port> <result file>`). Random ports, never 24600.
## Run: godot --headless --path . -s tests/test_dev_server_processes.gd

const JOIN_SEC := 45.0
const CHILD_SEC := 60.0
## Every started server gets this safety net, so a broken run still leaves no process behind.
const SERVER_QUITS_AFTER_SEC := 90

var _failures := 0
var _checks := 0
var _started: Array[int] = []


func _initialize() -> void:
	await process_frame
	DevServer.spawner = _spawn
	var args := OS.get_cmdline_user_args()
	if args.size() == 3 and args[0] == "--child":
		await _child(int(args[1]), args[2])
		return
	await _leaving_stops_the_server()
	await _quitting_stops_the_server()
	for pid in _started:
		if OS.is_process_running(pid):
			OS.kill(pid)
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


## Real process creation, with the safety net added to the server's flags.
func _spawn(exe: String, args: PackedStringArray) -> int:
	args.append_array(["--net-quit-after", str(SERVER_QUITS_AFTER_SEC)])
	var pid := OS.create_process(exe, args)
	_started.append(pid)
	return pid


## The dev join as the button runs it, on `port`, up to the client being in the raid.
func _join(standalone: bool, port: int) -> NetRaid:
	NetLaunch.start_dev_join(self, func(_path: String) -> void: pass, true)
	NetLaunch.pending.port = port
	var raid := NetRaid.new()
	raid.standalone = standalone
	raid.scene_changer = func(_path: String) -> void: pass
	root.add_child(raid)
	var until := Time.get_ticks_msec() + int(JOIN_SEC * 1000.0)
	while Time.get_ticks_msec() < until and not _joined(raid):
		await create_timer(0.1, true, false, true).timeout
	return raid


func _joined(raid: NetRaid) -> bool:
	return raid.client != null and raid.profiles_received > 0


func _leaving_stops_the_server() -> void:
	var port := randi_range(20000, 45000)
	for join in ["a dev join", "a later dev join"]:
		var raid := await _join(false, port)
		check(_joined(raid), "AC-1: with no server running, %s logs in and gets into the raid" % join)
		var server: int = _started.back() if not _started.is_empty() else -1
		check(server > 0 and OS.is_process_running(server), "on a server it started")
		raid.leave_to_menu() # closes the connection, as Continue does
		raid.free()
		check(server > 0 and not OS.is_process_running(server), "AC-3: which is stopped when its client leaves the raid")
	check(_started.size() == 2 and _started[0] != _started[1], "each of the two joins started its own server")
	_print_server_log()


func _child(port: int, result_path: String) -> void:
	var raid := await _join(true, port)
	var f := FileAccess.open(result_path, FileAccess.WRITE)
	f.store_line("%d %d" % [DevServer.pid, 1 if _joined(raid) else 0])
	f.close()
	DevServer.spawner = Callable()
	quit(0) # with the raid still open, as closing the window does


func _quitting_stops_the_server() -> void:
	var port := randi_range(20000, 45000)
	var result := ProjectSettings.globalize_path("user://dev_child_%d.txt" % OS.get_process_id())
	var child := OS.create_process(OS.get_executable_path(), ["--headless", "--path",
		ProjectSettings.globalize_path("res://"), "--log-file", result + ".log", "-s",
		"res://tests/test_dev_server_processes.gd", "--", "--child", str(port), result])
	var until := Time.get_ticks_msec() + int(CHILD_SEC * 1000.0)
	while OS.is_process_running(child) and Time.get_ticks_msec() < until:
		await create_timer(0.25, true, false, true).timeout
	var exited := not OS.is_process_running(child)
	if not exited:
		OS.kill(child)
	check(exited, "the child game quit")
	var said := FileAccess.get_file_as_string(result).strip_edges().split(" ")
	check(said.size() == 2 and said[1] == "1", "after getting into the raid on a server it started")
	var up := await DevServer.answers(self, port)
	check(not up, "AC-3: and that server is stopped when the game quits")
	if up and said.size() == 2 and int(said[0]) > 0:
		OS.kill(int(said[0]))
	if _failures > 0:
		print(FileAccess.get_file_as_string(result + ".log"))
	for path in [result, result + ".log"]:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)


## The started server logs to its own file; surface it so the suite sees any script error in it.
func _print_server_log() -> void:
	var text := FileAccess.get_file_as_string("user://dev_server.log")
	print("---- dev_server.log ----")
	print(text.strip_edges())
	print("---- end dev_server.log ----")
	check(text.contains("NET: server listening") and not text.contains("SCRIPT ERROR") and not text.contains("Parse Error"),
		"the started server listened, with no script or parse errors")
