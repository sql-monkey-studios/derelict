extends SceneTree
## Shared rig of the raid director's two process tests (#803, plan 81 C5; design.md "Director process tests"). Not a test
## itself: run_all.sh picks up test_*.gd only. A test extends it and overrides _run(), _title() and _watchdog_sec().
##
## The test spawns directors and headless --online clients; each director spawns its own raid instances, which are not
## the test's children. Every process runs with a private HOME, XDG_DATA_HOME and APPDATA (#512), so profiles, the
## director directory and every log stay under one directory, removed at the end. On every exit path, the watchdog
## included, the test kills its own children and then every instance named in a director log, proves each instance gone
## by binding its game port, prints the logs (the link secret redacted) and removes the directory. A test process that is
## itself killed (Ctrl-C, run_all.sh's TERM) runs none of that: so every director and client is also given
## --net-quit-after past the watchdog, and an instance ends by its orphan rule or raid clock. The children write to the
## test's stdout too, as they run, so the redaction covers the printed logs only, not that live output.

const POOL := "derelict_a"
const HOST := "127.0.0.1"
## The instance port range a director is given: this many ports.
const PORT_BLOCK := 8
## A Godot child's boot on a busy machine.
const BOOT_TIMEOUT_SEC := 30.0
## How long past the watchdog a director or client left behind quits by itself.
const LEFT_BEHIND_SEC := 30.0

var director_port := 0
var instance_first := 0
var lock_port := 0
var director_dir_name := "" ## the --director-dir, under the children's user://
var director_log := "" ## the newest director's log
var _home := "" ## the children's private HOME (absolute)
var _pids: Array[int] = [] ## the test's own children: directors and clients
var _logs: Array[String] = [] ## their logs, oldest first
var _director_logs: Array[String] = []
var _gone := {} ## instance number -> true, once proven ended
var _ended := {} ## own child pid -> true, once seen to have ended (the OS is not asked about it again)
var _checks := 0
var _failures := 0
var _done := false


func _run() -> bool:
	return false


func _title() -> String:
	return ""


func _watchdog_sec() -> float:
	return 0.0


func _initialize() -> void:
	create_timer(_watchdog_sec(), true, false, true).timeout.connect(func() -> void:
		if _done:
			return
		_done = true
		print("FAIL: watchdog (%.0f s)" % _watchdog_sec())
		_cleanup()
		quit(1))
	await process_frame
	var stamp := "%d_%d" % [OS.get_process_id(), randi() % 100000]
	_home = ProjectSettings.globalize_path("user://").path_join("director_home_%s" % stamp)
	director_dir_name = "test_director_%d" % (randi() % 1000000)
	DirAccess.make_dir_recursive_absolute(_home)
	var ok := await _run()
	if _done:
		return
	_done = true
	_cleanup()
	print("%s: %d checks, %d failed" % [_title(), _checks, _failures])
	quit(0 if ok and _failures == 0 else 1)


func check(ok: bool, what: String) -> bool:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)
	return ok


# --- processes ----------------------------------------------------------------

## A director on `director_port`, its log `<name>.log`. `fresh` picks random ports (20000-45000) and retries once with
## new ones; else it must come up on the ports of the one before it. Its pid, or -1.
func start_director(name: String, extra: Array, fresh := true) -> int:
	for attempt in (2 if fresh else 1):
		if fresh:
			_pick_ports()
		var path := _home.path_join("%s%s.log" % [name, "_retry" if attempt > 0 else ""])
		var args := ["--director", "--bind", HOST, "--allow-dev-login", "--director-dir", "user://" + director_dir_name,
				"--port", str(director_port), "--instance-ports", "%d-%d" % [instance_first, instance_first + PORT_BLOCK - 1],
				"--director-host-lock-port", str(lock_port), "--net-quit-after", _lifetime()]
		args.append_array(extra)
		var pid := _spawn_godot(path, args)
		_director_logs.append(path)
		var line := "NET: director listening on %s:%d" % [HOST, director_port]
		# A director that cannot bind exits at once: stop waiting, so the retry still has time to run.
		await wait_until(func() -> bool: return read(path).contains(line) or not running(pid), BOOT_TIMEOUT_SEC)
		if read(path).contains(line):
			director_log = path
			return pid
		kill_child(pid)
		if _done:
			break
	return -1


## A headless --online client that asks the director for POOL at boot, logged in as dev_`login`. Its pid.
func start_client(name: String, login: String, extra: Array = []) -> int:
	var args := ["--online", HOST, "--port", str(director_port), "--dev-login", login, "--net-dock", POOL,
			"--net-quit-after", _lifetime()]
	args.append_array(extra) # a later --net-quit-after wins
	return _spawn_godot(client_log(name), args)


func client_log(name: String) -> String:
	return _home.path_join("%s.log" % name)


## Whether this child of the test is still running.
func running(pid: int) -> bool:
	if pid <= 0 or _ended.has(pid):
		return false
	if OS.is_process_running(pid):
		return true
	_ended[pid] = true
	return false


func kill_child(pid: int) -> void:
	if running(pid) and OS.kill(pid) == OK: # OS.kill waits for the child; a failed one stays "running"
		_ended[pid] = true


func _lifetime() -> String:
	return str(_watchdog_sec() + LEFT_BEHIND_SEC)


## A headless Godot on this project with the private HOME. Children inherit this process's environment, so the variables
## are set just around OS.create_process and the previous values restored right after.
func _spawn_godot(log_path: String, args: Array) -> int:
	if _done: # the watchdog has cleaned up; a wait that expired in the same frame must not start anything
		return -1
	_logs.append(log_path)
	var all := ["--headless", "--path", ProjectSettings.globalize_path("res://"), "--log-file", log_path]
	all.append_array(args)
	var vars := {"HOME": _home, "XDG_DATA_HOME": _home.path_join(".local/share"), "APPDATA": _home}
	var prev := {}
	for k: String in vars:
		prev[k] = OS.get_environment(k)
		OS.set_environment(k, vars[k])
	var pid := OS.create_process(OS.get_executable_path(), PackedStringArray(all))
	for k: String in vars:
		if str(prev[k]).is_empty():
			OS.unset_environment(k)
		else:
			OS.set_environment(k, prev[k])
	_pids.append(pid)
	return pid


func _pick_ports() -> void:
	director_port = randi_range(20000, 44999) # the instance link takes director_port + 1
	instance_first = randi_range(20000, 45000 - PORT_BLOCK)
	while instance_first <= director_port + 1 and instance_first + PORT_BLOCK > director_port:
		instance_first = randi_range(20000, 45000 - PORT_BLOCK)
	lock_port = randi_range(20000, 45000)
	while lock_port == director_port or lock_port == director_port + 1 \
			or (lock_port >= instance_first and lock_port < instance_first + PORT_BLOCK):
		lock_port = randi_range(20000, 45000)


# --- where the children write -------------------------------------------------

## The children's user://: this process's, moved under their HOME (XDG_DATA_HOME on Linux, APPDATA on Windows).
func child_user_dir() -> String:
	var suffix := OS.get_user_data_dir().trim_prefix(OS.get_data_dir()).trim_prefix("/")
	var data: String = {"macOS": "Library/Application Support", "Windows": ""}.get(OS.get_name(), ".local/share")
	return _home.path_join(data).path_join(suffix)


func director_dir() -> String:
	return child_user_dir().path_join(director_dir_name)


func instance_log(n: int) -> String:
	return director_dir().path_join("logs/instance_%d.log" % n)


func link_secret() -> String:
	var path := director_dir().path_join("link_secret")
	return FileAccess.get_file_as_string(path).strip_edges() if FileAccess.file_exists(path) else ""


## Every instance any director of this run launched: number -> {pid, port}.
func launched() -> Dictionary:
	var out := {}
	var re := RegEx.create_from_string("NET: instance (\\d+) launched pid (\\d+) port (\\d+) ")
	for path in _director_logs:
		for m in re.search_all(read(path)):
			out[int(m.get_string(1))] = {"pid": int(m.get_string(2)), "port": int(m.get_string(3))}
	return out


## Whether a game port can be bound, which it cannot while an instance serves on it.
func port_free(port: int) -> bool:
	var udp := PacketPeerUDP.new()
	var ok := udp.bind(port, HOST) == OK
	udp.close()
	return ok


# --- waiting and reading ------------------------------------------------------

func read(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""


func count(path: String, text: String) -> int:
	return read(path).count(text)


func sleep(sec: float) -> void:
	await create_timer(sec, true, false, true).timeout


func wait_until(cond: Callable, timeout: float) -> bool:
	var until := Time.get_ticks_msec() + int(timeout * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() >= until:
			return false
		await sleep(0.1)
	return true


func wait_text(path: String, text: String, timeout: float) -> bool:
	return await wait_until(func() -> bool: return read(path).contains(text), timeout)


# --- the end ------------------------------------------------------------------

## Synchronous, so the watchdog can run it: kill the test's children (the directors launch nothing more), then every
## instance not yet proven ended, by the pid its director logged.
func _cleanup() -> void:
	for pid in _pids:
		kill_child(pid)
	var instances := launched()
	for n: int in instances:
		# An instance that said it was exiting and freed its port is gone: its pid may be another process's by now.
		var left := read(instance_log(n)).contains("NET: exiting with code") and port_free(instances[n].port)
		if not _gone.has(n) and not _exited(n) and not left:
			OS.kill(instances[n].pid)
	for n: int in instances:
		if _gone.has(n):
			continue
		var until := Time.get_ticks_msec() + 5000
		while not port_free(instances[n].port) and Time.get_ticks_msec() < until:
			OS.delay_msec(100)
		check(port_free(instances[n].port), "instance %d is gone: its game port %d binds" % [n, instances[n].port])
	check(not _pids.any(running), "every director and client the test started has exited")
	_print_logs()
	if not _home.is_empty():
		_remove_tree(_home)


func _exited(n: int) -> bool:
	return _director_logs.any(func(path: String) -> bool: return read(path).contains("NET: instance %d exited code" % n))


## Every log, the instances' included. The link secret is checked for in each and never printed.
func _print_logs() -> void:
	var secret := link_secret()
	check(secret.length() == 64, "the director wrote its link secret, to check the logs against")
	var paths := _logs.duplicate()
	var logs_dir := director_dir().path_join("logs")
	for file in (DirAccess.get_files_at(logs_dir) if DirAccess.dir_exists_absolute(logs_dir) else PackedStringArray()):
		if file.begins_with("instance_") and file.ends_with(".log"):
			paths.append(logs_dir.path_join(file))
	for path: String in paths:
		var label := path.get_file()
		if not check(FileAccess.file_exists(path), "log %s exists" % label):
			continue
		var text := read(path)
		if not secret.is_empty():
			check(not text.contains(secret), "%s does not carry the link secret" % label)
			text = text.replace(secret, "<link secret>")
		print("---- %s ----" % label)
		print(text.strip_edges())
		print("---- end %s ----" % label)
		check(not text.contains("SCRIPT ERROR") and not text.contains("Parse Error"), "%s has no script or parse errors" % label)


## Every file named `name` under `path`.
func find_files(path: String, name: String) -> Array[String]:
	var out: Array[String] = []
	var da := _open_all(path)
	if da == null:
		return out
	for d in da.get_directories():
		out.append_array(find_files(path.path_join(d), name))
	if FileAccess.file_exists(path.path_join(name)):
		out.append(path.path_join(name))
	return out


func _remove_tree(path: String) -> void:
	var da := _open_all(path)
	if da == null:
		return
	for d in da.get_directories():
		_remove_tree(path.path_join(d))
	for f in da.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)


## `path` opened so dot-named entries are listed too: on Linux the children's user:// is under .local/.
func _open_all(path: String) -> DirAccess:
	var da := DirAccess.open(path)
	if da != null:
		da.include_hidden = true
	return da
