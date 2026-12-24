extends SceneTree
## The director's front door and the client join path (#801, plan 81 C3; design.md "Networking", "Director front door
## and online docking"). Run: godot --headless --path . -s tests/test_director_join.gd
##
## Checks are tagged with the acceptance criterion (C3.x) or the execution plan's check (E1-E8) they prove.

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 240.0

var H: NetHarness


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	for scenario: Callable in [test_flags]:
		var at := Time.get_ticks_msec()
		await scenario.call()
		print("   (%.1f s)" % ((Time.get_ticks_msec() - at) / 1000.0))
	H.cleanup()
	print("director join tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> bool:
	H.check(ok, what)
	return ok


func _parse(args: Array, debug := true) -> Dictionary:
	return NetLaunch.parse(PackedStringArray(args), debug)


# --- C3.8, C3.9: launch flags -------------------------------------------------

func test_flags() -> void:
	print("-- launch flags")
	var on := _parse(["--online", "h"])
	check(on.error == "" and on.online_host == "h" and on.port == 24590 and on.mode == NetLaunch.Mode.OFFLINE,
			"C3.9 --online without --port uses the director port 24590 and stays on the title path")
	check(_parse(["--port", "30000", "--online", "h"]).port == 30000 and _parse(["--online", "h", "--port", "30000"]).port
			== 30000, "C3.9 --online with --port 30000 uses 30000")
	var d := _parse(["--director"])
	check(d.error == "" and d.mode == NetLaunch.Mode.DIRECTOR and d.bind == "127.0.0.1" and d.port == 24590,
			"C3.9 a bare --director resolves to 127.0.0.1:24590")
	check(d.instance_first == 24601 and d.instance_last == 24640 and d.max_instances == 4,
			"the director's default instance ports and limit")
	var full := _parse(["--director", "--port", "1000", "--bind", "10.0.0.1", "--public-host", "203.0.113.5",
			"--instance-ports", "2000-2007", "--max-instances", "2"])
	check(full.error == "" and full.port == 1000 and full.bind == "10.0.0.1" and full.public_host == "203.0.113.5"
			and full.instance_first == 2000 and full.instance_last == 2007 and full.max_instances == 2,
			"the director's real flags parse")
	for bad: Array in [["--instance-ports", "9-3"], ["--instance-ports", "x"], ["--max-instances", "0"],
			["--public-host"]]:
		check(_parse(["--director"] + bad).error != "", "a bad %s is an error" % bad[0])
	var both := _parse(["--online", "h", "--connect", "x"])
	check(both.error != "" and Boot.net_decision(both) == "offline",
			"C3.9 --online with --connect is an error that starts single-player")
	for args: Array in [["--online", "h", "--server"], ["--server", "--online", "h"], ["--director", "--online", "h"],
			["--online", "h", "--director"], ["--director", "--server"], ["--director", "--connect", "x"]]:
		var p := _parse(args)
		check(p.error != "" and Boot.net_decision(p) == "exit", "C3.9 %s exits non-zero" % " ".join(args))
	check(Boot.net_decision(d) == "director" and Boot.net_decision(on) == "offline",
			"Boot: --director runs the director, --online takes the title path")
	var hooks := ["--director-min-left", "30", "--director-raid-duration", "90", "--director-seat-ttl", "5",
			"--director-orphan-sec", "3", "--director-dir", "user://x", "--director-host-lock-port", "2000",
			"--allow-dev-login", "--net-mob-ignore-peers", "--net-dock", "derelict_a"]
	var h := _parse(["--director"] + hooks)
	check(h.error == "" and h.director_min_left == 30.0 and h.director_raid_duration == 90.0 and h.director_seat_ttl == 5.0
			and h.orphan_sec == 3.0 and h.director_dir == "user://x" and h.director_lock_port == 2000 and h.net_dock
			== "derelict_a" and h.allow_dev_login and h.mob_ignore_peers, "the L11 hooks parse in a debug build")
	hooks.erase("--allow-dev-login") # an error in a release build, as before
	var rel := _parse(["--director"] + hooks, false)
	check(rel.error == "" and rel.mode == NetLaunch.Mode.DIRECTOR and rel.director_min_left == 0.0
			and rel.director_raid_duration == 0.0 and rel.director_seat_ttl == 0.0 and rel.orphan_sec == 0.0
			and rel.director_dir == "" and rel.director_lock_port == 0 and rel.net_dock == "" and not rel.mob_ignore_peers,
			"C3.8 a release build parses --director and ignores every L11 hook")
	var rel_on := _parse(["--online", "h", "--net-dock", "derelict_a"], false)
	check(rel_on.error == "" and rel_on.online_host == "h" and rel_on.port == 24590 and rel_on.net_dock == "",
			"C3.8 a release build parses --online and ignores --net-dock")
	NetLaunch.online = {}
	NetLaunch.mark_online(both)
	NetLaunch.mark_online(PlaytestJoin.config("h", 1, "n", "c"))
	check(NetLaunch.online.is_empty(), "a bad or a playtest config never marks an online session")
	NetLaunch.mark_online(on)
	NetLaunch.mark_online(_parse([]))
	NetLaunch.net_disabled = true
	check(NetLaunch.online.get("online_host") == "h" and not NetLaunch.online.get("playtest", false),
			"the online session is kept through net_disabled and later boots")
	NetLaunch.net_disabled = false
	NetLaunch.online = {}
	var generic := NetAuth.message_for("nothing")
	check(["busy", "in_raid", "try_again", "unknown_derelict"].all(func(c: String) -> bool:
		return NetAuth.message_for(c) != generic and NetAuth.encode_reject(c).size() <= 32), "the director's reject codes")
