class_name NetLaunch
extends RefCounted
## Launch flags (#154, design.md "Networking" N8). One binary:
##   --server [--port N] [--bind IP] [--seed S]   a dedicated server for one raid (run it with --headless)
##   --connect <host> [--port N]                   join a server as a client
## No flag: single-player exactly as before. Flags work before or after `--` (both arg lists are read).
## Debug-only test hooks, honoured only when OS.is_debug_build(): --net-quit-after <seconds>, --net-token <t>,
## --net-autopilot right:<ticks>, --net-report <path>, --net-raid-duration <seconds> (#268: the server's raid clock
## runs that long instead of Raid.duration_for; the real clock still runs and still ends the raid). #269 (#36 S7):
## --net-autopilot-route <file> (a client follows that waypoint file by its input frames), --net-autopilot-hunt (no
## value: a client aims at and shoots the nearest visible avatar, then starts its route) and --net-mob-ignore-peers (no
## value, server: mobs never target an avatar). #772: --net-exit-when-empty <seconds> (a server quits when nobody has
## connected within that long of listening, or about a second after its last connected peer leaves).
## #821, the hosted playtest server (tools/raidserver): --net-idle-exit <seconds> (quits 0 after that long with no
## logged-in player), --net-restart-when-done (no value: the end of a raid quits 75, not 0) and --net-stop-file <path>
## (the file appearing voids the raid and quits 0), --net-reconnect-window <seconds> (how long a dropped player can take
## their avatar back). A client's `playtest` config is set only in-game (`pending`).
## #800, a server the raid director runs (design.md "Director-mode admission"): --director-link <port> (the director's
## instance link on 127.0.0.1) with --instance-id <n>, --instance-pool <derelict id> and --instance-min-left <s> (read
## only with the link); debug only: --director-orphan-sec <s>.
## Debug login (#156), DEBUG builds only (a release build reports an error instead of honouring them):
##   --dev-login <name>   a client logs in as `dev_<name>` instead of with Steam
##   --allow-dev-login    a server accepts dev logins (without it, it refuses them)

enum Mode { OFFLINE, SERVER, CLIENT }

const DEFAULT_PORT := 24600
const DEBUG_FLAGS := ["--net-quit-after", "--net-token", "--net-autopilot", "--net-report", "--net-raid-duration",
	"--net-autopilot-route", "--net-exit-when-empty", "--net-idle-exit", "--net-stop-file",
	"--net-reconnect-window", "--director-orphan-sec"]
## Debug-only flags with NO value (#269): read like DEBUG_FLAGS, but they never swallow the argument after them.
const DEBUG_SWITCHES := ["--net-autopilot-hunt", "--net-mob-ignore-peers", "--net-restart-when-done"]
## Set when a client login failed: Boot then ignores the net flags and starts single-player (the title route).
static var net_disabled := false
## The message the login-failed screen shows (#156).
static var login_error := ""
## #821: its title ("" = the default), and whether it offers Join again (the failed session was a playtest join).
static var login_title := ""
static var rejoin := false
## One-shot hand-off (#269): the CLIENT config set in-game (a debug build's "join dev server", or #821's "Join online" in
## any build); the NetRaid that starts takes it through current(), which clears it.
static var pending := {}


## Parse `args`. Returns {mode, host, port, bind, seed (-1 = roll one), error ("" when fine), and the debug hooks
## quit_after (0 = off), token, autopilot_ticks (0 = off), report ("" = off), raid_duration (0 = off), route ("" = off),
## hunt, mob_ignore_peers, exit_when_empty (0 = off), idle_exit (0 = off), restart_when_done, stop_file ("" = off),
## reconnect_window (0 = the #363 default), director_link (0 = none), instance_id, instance_pool, instance_min_left,
## orphan_sec (0 = the director's default)}. The debug hooks are read only when
## `debug` is true; otherwise they are skipped with their value.
static func parse(args: PackedStringArray, debug := OS.is_debug_build()) -> Dictionary:
	var r := {
		"mode": Mode.OFFLINE, "host": "", "port": DEFAULT_PORT, "bind": "*", "seed": -1, "error": "",
		"quit_after": 0.0, "token": "", "autopilot_ticks": 0, "report": "", "dev_login": "", "allow_dev_login": false,
		"raid_duration": 0.0, "route": "", "hunt": false, "mob_ignore_peers": false,
		"exit_when_empty": 0.0, "idle_exit": 0.0, "restart_when_done": false, "stop_file": "", "reconnect_window": 0.0,
		"director_link": 0, "instance_id": 0, "instance_pool": "",
		"instance_min_left": float(RaidInstances.MIN_JOIN_SECONDS), "orphan_sec": 0.0,
	}
	var i := 0
	while i < args.size():
		var a := args[i]
		var has_value := i + 1 < args.size()
		var value := args[i + 1] if has_value else ""
		match a:
			"--server":
				if r.mode == Mode.CLIENT:
					r.error = "--server and --connect are exclusive"
				r.mode = Mode.SERVER
			"--connect":
				if not has_value or value.begins_with("--"):
					r.error = "--connect needs a host"
				else:
					if r.mode == Mode.SERVER:
						r.error = "--server and --connect are exclusive" # stays SERVER: Boot exits instead of falling back
					else:
						r.mode = Mode.CLIENT
					r.host = value
					i += 1
			"--port":
				if not has_value or not value.is_valid_int() or int(value) < 1 or int(value) > 65535:
					r.error = "--port needs a number 1-65535"
				else:
					r.port = int(value)
				i += 1 if has_value else 0
			"--director-link", "--instance-id":
				var key := "director_link" if a == "--director-link" else "instance_id"
				if not has_value or not value.is_valid_int() or int(value) < 1 or (key == "director_link" and int(value) > 65535):
					r.error = "%s needs a positive number" % a
				else:
					r[key] = int(value)
				i += 1 if has_value else 0
			"--instance-pool":
				if not has_value or value.is_empty() or value.begins_with("--"):
					r.error = "--instance-pool needs a derelict id"
				else:
					r.instance_pool = value
					i += 1
			"--instance-min-left":
				if not has_value or not value.is_valid_float() or float(value) < 0.0:
					r.error = "--instance-min-left needs seconds"
				else:
					r.instance_min_left = float(value)
				i += 1 if has_value else 0
			"--bind":
				if not has_value or value.begins_with("--"):
					r.error = "--bind needs an address"
				else:
					r.bind = value
					i += 1
			"--seed":
				if not has_value or not value.is_valid_int():
					r.error = "--seed needs an integer"
				else:
					r.seed = int(value)
				i += 1 if has_value else 0
			"--dev-login":
				if not debug:
					r.error = "--dev-login is only available in debug builds"
				elif not has_value or NetAuth.dev_player_id(value).is_empty():
					r.error = "--dev-login needs 1-28 of A-Z a-z 0-9 _ -"
				else:
					r.dev_login = value
				i += 1 if has_value else 0
			"--allow-dev-login":
				if not debug:
					r.error = "--allow-dev-login is only available in debug builds"
				else:
					r.allow_dev_login = true
			_:
				if a in DEBUG_SWITCHES:
					if debug:
						_parse_debug_switch(r, a)
				elif a in DEBUG_FLAGS:
					if debug:
						_parse_debug(r, a, value, has_value)
					i += 1 if has_value else 0
		i += 1
	return r


static func _parse_debug_switch(r: Dictionary, flag: String) -> void:
	match flag:
		"--net-autopilot-hunt":
			r.hunt = true
		"--net-mob-ignore-peers":
			r.mob_ignore_peers = true
		"--net-restart-when-done":
			r.restart_when_done = true


static func _parse_debug(r: Dictionary, flag: String, value: String, has_value: bool) -> void:
	match flag:
		"--net-quit-after":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--net-quit-after needs seconds"
			else:
				r.quit_after = float(value)
		"--net-token":
			if not has_value or value.is_empty():
				r.error = "--net-token needs a value"
			else:
				r.token = value
		"--net-autopilot":
			var parts := value.split(":")
			if not has_value or parts.size() != 2 or parts[0] != "right" or not parts[1].is_valid_int() \
					or int(parts[1]) <= 0:
				r.error = "--net-autopilot needs right:<ticks>"
			else:
				r.autopilot_ticks = int(parts[1])
		"--net-report":
			if not has_value or value.is_empty():
				r.error = "--net-report needs a path"
			else:
				r.report = value
		"--net-autopilot-route":
			if not has_value or value.is_empty() or value.begins_with("--"):
				r.error = "--net-autopilot-route needs a file"
				return
			r.route = value
		"--net-raid-duration":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--net-raid-duration needs seconds"
			else:
				r.raid_duration = float(value)
		"--net-exit-when-empty":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--net-exit-when-empty needs seconds"
			else:
				r.exit_when_empty = float(value)
		"--net-idle-exit":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--net-idle-exit needs seconds"
			else:
				r.idle_exit = float(value)
		"--net-stop-file":
			if not has_value or value.is_empty() or value.begins_with("--"):
				r.error = "--net-stop-file needs a path"
			else:
				r.stop_file = value
		"--director-orphan-sec":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--director-orphan-sec needs seconds"
			else:
				r.orphan_sec = float(value)
		"--net-reconnect-window":
			if not has_value or not value.is_valid_float() or float(value) <= 0.0:
				r.error = "--net-reconnect-window needs seconds"
			else:
				r.reconnect_window = float(value)


## A client config exactly as parse() gives for `--connect <host> --port <port> --dev-login p<pid>` (#269): the name is
## unique per process, so two windows on one machine are two players. Empty when `debug` is false (a release build).
static func dev_join(host := "127.0.0.1", port := DEFAULT_PORT, debug := OS.is_debug_build()) -> Dictionary:
	if not debug:
		return {}
	return parse(PackedStringArray(["--connect", host, "--port", str(port), "--dev-login", "p%d" % OS.get_process_id()]), true)


## Sets `pending` and hands the scene change to `changer` (called with Boot.NET_SCENE; the default switches the real scene
## on `tree`). False, and nothing happens, when `debug` is false. The pending config is marked `dev_server`: the NetRaid
## that takes it starts a local server first when none answers (DevServer, #772).
static func start_dev_join(tree: SceneTree, changer := Callable(), debug := OS.is_debug_build()) -> bool:
	var config := dev_join("127.0.0.1", DEFAULT_PORT, debug)
	if config.is_empty():
		return false
	config.dev_server = true
	pending = config
	if changer.is_valid():
		changer.call(Boot.NET_SCENE)
	else:
		tree.change_scene_to_file.call_deferred(Boot.NET_SCENE)
	return true


## The flags this process was started with, from both arg lists (before and after `--`). A pending dev join (#269) is
## returned once, then cleared.
static func current() -> Dictionary:
	if not pending.is_empty():
		var p := pending
		pending = {}
		return p
	if net_disabled:
		return parse(PackedStringArray())
	var args := OS.get_cmdline_args()
	args.append_array(OS.get_cmdline_user_args())
	return parse(args)
