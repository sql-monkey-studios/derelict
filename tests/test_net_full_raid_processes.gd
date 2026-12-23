extends SceneTree
## Full networked raid with three real Godot processes (#269, #36 S7.1; design.md "Full networked raid test").
## Run: godot --headless --path . -s tests/test_net_full_raid_processes.gd
## A headless server (seed 4242, --net-raid-duration 90, --net-mob-ignore-peers, no --net-quit-after) and two clients.
## Client 2 (the victim) joins first with a plain --connect and stands at the spawn. Client 1 runs the debug autopilot:
## hunt (aim at and shoot the victim through its ordinary input frames), then follow tests/data/net_route_4242.json to the
## fixture's extract and stand in it. Checks, all read from the logs: the victim ended KIA killed by another player, the
## hunter EXTRACTED at the fixture's zone (both by the server's rules), the server logged both results and "raid finished",
## and the server process exited by itself with code 0 (OS.get_process_exit_code on its pid). Children are killed on every
## exit path; the logs are printed, then deleted.
## #512: the three processes run with their own HOME, XDG_DATA_HOME and APPDATA (set around OS.create_process, then restored; no production change), so their
## user:// (and the server's server_profiles) is this run's own dir, user://fullraid_home_<stamp>, removed afterwards on
## every exit path including the watchdog. The shared user://server_profiles is never written.

const WATCHDOG_SEC := 180.0
const SEED := 4242
const RAID_SEC := 90
const ROUTE := "res://tests/data/net_route_4242.json"
const HUNTER := "fr_hunter"
const VICTIM := "fr_victim"

var _pids: Array[int] = []
var _files: Array[String] = []
var _home := "" # the children's private HOME (absolute); empty when not isolated
var _checks := 0
var _failures := 0
var _done := false


func _initialize() -> void:
	create_timer(WATCHDOG_SEC, true, false, true).timeout.connect(func() -> void:
		if _done:
			return
		print("FAIL: watchdog (%.0f s)" % WATCHDOG_SEC)
		_kill_all()
		_print_logs(_files)
		_delete_files()
		quit(1))
	await process_frame
	var ok := await _run()
	_done = true
	_kill_all()
	_delete_files()
	print("net full raid process tests: %d checks, %d failed" % [_checks, _failures])
	quit(0 if ok and _failures == 0 else 1)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func _run() -> bool:
	var dir := ProjectSettings.globalize_path("user://")
	var proj := ProjectSettings.globalize_path("res://")
	var exe := OS.get_executable_path()
	var started := Time.get_ticks_msec()
	var route := NetAutopilot.load_route(ROUTE)
	var zone := str(route.get("zone", ""))
	var token := "t%d" % randi()
	var stamp := "%d_%d" % [OS.get_process_id(), randi() % 100000]
	var uniq := "%d" % (randi() % 1000000)
	var hunter := "%s_%s" % [HUNTER, uniq]
	var victim := "%s_%s" % [VICTIM, uniq]
	_home = dir.path_join("fullraid_home_%s" % stamp)
	DirAccess.make_dir_recursive_absolute(_home)
	# A file under a dot directory, where Linux puts user://: the search below must see it on every OS.
	var dotted := _home.path_join(".local/share")
	DirAccess.make_dir_recursive_absolute(dotted)
	FileAccess.open(dotted.path_join("probe.txt"), FileAccess.WRITE).close()
	check(not _find_files(_home, "probe.txt").is_empty(), "#785: the private HOME search looks inside dot directories")
	var slog := dir.path_join("fullraid_server_%s.log" % stamp)
	var hlog := dir.path_join("fullraid_hunter_%s.log" % stamp)
	var vlog := dir.path_join("fullraid_victim_%s.log" % stamp)
	_files.assign([slog, hlog, vlog])
	var port := 0
	var server_pid := -1
	for attempt in 2: # one retry on a bind failure
		port = randi_range(20000, 45000)
		server_pid = _spawn(exe, ["--headless", "--path", proj, "--log-file", slog, "--server", "--allow-dev-login",
			"--bind", "127.0.0.1", "--port", str(port), "--seed", str(SEED), "--net-raid-duration", str(RAID_SEC),
			"--net-mob-ignore-peers", "--net-token", token])
		_pids.append(server_pid)
		if await _wait_for_text(slog, "NET: server listening", 10.0):
			break
		OS.kill(server_pid)
		server_pid = -1
	check(server_pid > 0, "server started (port %d)" % port)
	if server_pid <= 0:
		_print_logs([slog])
		return false
	# The victim joins first and stands at the spawn.
	_pids.append(_spawn(exe, ["--headless", "--path", proj, "--log-file", vlog,
		"--connect", "127.0.0.1", "--port", str(port), "--net-token", token, "--dev-login", victim]))
	check(await _wait_for_text(vlog, "NET: joined as peer", 15.0), "the victim joined")
	_pids.append(_spawn(exe, ["--headless", "--path", proj, "--log-file", hlog,
		"--connect", "127.0.0.1", "--port", str(port), "--net-token", token, "--dev-login", hunter,
		"--net-autopilot-hunt", "--net-autopilot-route", ROUTE]))
	check(await _wait_for_text(hlog, "NET: joined as peer", 15.0), "the hunter joined")
	# The server ends the raid by itself (both runs over, or the 90 s clock) and exits 0.
	var server_exited := false
	# Capped so this wait and the 5 s stop and the log reads that follow stay under the watchdog.
	var until := mini(Time.get_ticks_msec() + int((RAID_SEC + 60) * 1000.0), started + int((WATCHDOG_SEC - 20.0) * 1000.0))
	while Time.get_ticks_msec() < until:
		await create_timer(0.5, true, false, true).timeout
		if not OS.is_process_running(server_pid):
			server_exited = true
			break
	check(server_exited, "the server exited by itself after the raid")
	var exit_code := OS.get_process_exit_code(server_pid) if server_exited else -2
	check(exit_code == 0, "the server's exit code is 0 (OS.get_process_exit_code: %d)" % exit_code)
	# Let the clients see the disconnect and print their results, then stop them.
	var stop_until := Time.get_ticks_msec() + 5000
	while Time.get_ticks_msec() < stop_until and _any_running():
		await create_timer(0.25, true, false, true).timeout
	_kill_all()
	await create_timer(0.5, true, false, true).timeout
	check(not _any_running(), "all three children have exited")

	_print_logs([slog, hlog, vlog])
	var server_text := FileAccess.get_file_as_string(slog)
	var hunter_text := FileAccess.get_file_as_string(hlog)
	var victim_text := FileAccess.get_file_as_string(vlog)
	check(victim_text.contains("NET: my result KILLED IN ACTION") and victim_text.contains("killer %s" % NetServer.PVP_KILLER),
		"the victim ended KIA, killed by %s (the server's damage rules)" % NetServer.PVP_KILLER)
	check(hunter_text.contains("NET: my result EXTRACTED, extract %s" % zone),
		"the hunter EXTRACTED at %s (the server's 8 s rule)" % zone)
	check(server_text.contains("NET: raid result KILLED IN ACTION") and server_text.contains("NET: raid result EXTRACTED, extract %s" % zone),
		"the server logged both results")
	check(server_text.contains("NET: raid finished"), "the server logged raid finished")
	var shared := dir.path_join("server_profiles")
	var leaked := false
	for who in [hunter, victim]:
		leaked = leaked or FileAccess.file_exists(shared.path_join("dev_%s.json" % who))
	check(not leaked, "#512: the run's dev profiles did not land in the shared user://server_profiles")
	check(DirAccess.dir_exists_absolute(_home) and not _find_files(_home, "dev_%s.json" % hunter).is_empty(),
		"#512: the server wrote the hunter's profile under its private HOME")
	return true


## Start `exe args` as a child with HOME, XDG_DATA_HOME and APPDATA pointing at _home, so the child's user:// is private
## to this run (#512; APPDATA is what Windows' user:// uses). The children inherit this process's environment, so the
## variables are set just around OS.create_process and the previous values restored right after.
func _spawn(exe: String, args: Array) -> int:
	var vars := {"HOME": _home, "XDG_DATA_HOME": _home.path_join(".local/share"), "APPDATA": _home}
	var prev := {}
	for k: String in vars:
		prev[k] = OS.get_environment(k)
		OS.set_environment(k, vars[k])
	var pid := OS.create_process(exe, PackedStringArray(args))
	for k: String in vars:
		if str(prev[k]).is_empty():
			OS.unset_environment(k)
		else:
			OS.set_environment(k, prev[k])
	return pid


func _wait_for_text(path: String, text: String, timeout: float) -> bool:
	var until := Time.get_ticks_msec() + int(timeout * 1000.0)
	while Time.get_ticks_msec() < until:
		if FileAccess.file_exists(path) and FileAccess.get_file_as_string(path).contains(text):
			return true
		await create_timer(0.1, true, false, true).timeout
	return false


func _print_logs(paths: Array) -> void:
	for path: String in paths:
		var label := path.get_file()
		if not FileAccess.file_exists(path):
			check(false, "log %s exists" % label)
			continue
		var text := FileAccess.get_file_as_string(path)
		print("---- %s ----" % label)
		print(text.strip_edges())
		print("---- end %s ----" % label)
		check(not text.contains("SCRIPT ERROR") and not text.contains("Parse Error"), "%s has no script or parse errors" % label)


func _any_running() -> bool:
	for pid in _pids:
		if pid > 0 and OS.is_process_running(pid):
			return true
	return false


func _kill_all() -> void:
	for pid in _pids:
		if pid > 0 and OS.is_process_running(pid):
			OS.kill(pid)


func _delete_files() -> void:
	for path in _files:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	if not _home.is_empty():
		_remove_tree(_home)


## Every file named `name` under `path`.
func _find_files(path: String, name: String) -> Array[String]:
	var out: Array[String] = []
	var da := _open_all(path)
	if da == null:
		return out
	for d in da.get_directories():
		out.append_array(_find_files(path.path_join(d), name))
	if FileAccess.file_exists(path.path_join(name)):
		out.append(path.path_join(name))
	return out


## Remove `path` and everything under it (the children's private HOME).
func _remove_tree(path: String) -> void:
	var da := _open_all(path)
	if da == null:
		return
	for d in da.get_directories():
		_remove_tree(path.path_join(d))
	for f in da.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)


## `path` opened so dot-named entries are listed too. On Linux the children's user:// is under .local/, which the static
## DirAccess.get_directories_at skips.
func _open_all(path: String) -> DirAccess:
	var da := DirAccess.open(path)
	if da != null:
		da.include_hidden = true
	return da
