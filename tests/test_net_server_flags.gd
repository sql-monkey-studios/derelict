extends SceneTree
## The playtest server's three flags (#821): --net-idle-exit, --net-restart-when-done and --net-stop-file.
## Run: godot --headless --path . -s tests/test_net_server_flags.gd
## In process on tests/net_harness.gd (idle exit, the voided raid: the requested exit code is NetRaid.requested_exit, as a
## harness server never quits), then real server processes for the exit codes the machine's script reads.

const NetHarness := preload("res://tests/net_harness.gd")
const IDLE := 1.5

var H: NetHarness
var _dir := "user://test_server_flags_%d" % OS.get_process_id()


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(150.0)
	await process_frame
	test_flags()
	await scenario_idle()
	H.cleanup()
	await scenario_void()
	H.cleanup()
	test_token_limit()
	test_window()
	H.cleanup()
	await scenario_addresses()
	H.cleanup()
	await scenario_restart()
	H.cleanup()
	await scenario_processes()
	_wipe()
	print("net server flag tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	H.check(ok, what)


func test_flags() -> void:
	print("-- flags")
	var r := NetLaunch.parse(PackedStringArray(["--server", "--net-idle-exit", "300", "--net-restart-when-done",
		"--net-stop-file", "/tmp/stop", "--port", "24700"]), true)
	check(r.error == "" and r.idle_exit == 300.0 and r.restart_when_done and r.stop_file == "/tmp/stop" and r.port == 24700,
		"a debug build reads the three flags; the switch swallows nothing")
	var rel := NetLaunch.parse(PackedStringArray(["--server", "--net-idle-exit", "300", "--net-restart-when-done",
		"--net-stop-file", "/tmp/stop", "--port", "24700"]), false)
	check(rel.error == "" and rel.idle_exit == 0.0 and not rel.restart_when_done and rel.stop_file == "" and rel.port == 24700,
		"a release build ignores them")
	for bad: Array in [["--net-idle-exit"], ["--net-idle-exit", "0"], ["--net-stop-file"]]:
		check(NetLaunch.parse(PackedStringArray(bad), true).error != "", "%s is an error" % [bad])


## A server with `extra` added to its config, on a random port, profiles in this test's own dir.
func _server(extra: Dictionary) -> NetRaid:
	var s := H.branch("S")
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	s.profiles.dir = _dir
	s.spawn_mobs = false
	s.config.merge(extra, true)
	for attempt in 2:
		H.port = randi_range(20000, 45000)
		if s.start_server("127.0.0.1", H.port, NetHarness.SEED) == OK:
			break
	return s


func _client(who: String) -> NetRaid:
	var c := H.branch(who)
	c.start_client("127.0.0.1", H.port)
	return c


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await process_frame


func scenario_idle() -> void:
	print("-- idle exit")
	var s := _server({"idle_exit": IDLE})
	await _sleep(IDLE * 0.5)
	check(s.requested_exit == -1, "a fresh server is not quitting yet")
	var a := _client("A")
	if not await H.wait(func() -> bool: return a.client != null, "A to join"):
		return
	await _sleep(IDLE * 1.5)
	check(s.requested_exit == -1, "a logged-in player keeps it up past the idle time")
	# A connection that never logs in does not count.
	var probe := ENetConnection.new()
	probe.create_host(1)
	probe.connect_to_host("127.0.0.1", H.port)
	a.multiplayer.multiplayer_peer.close()
	a.multiplayer.multiplayer_peer = null
	var held := s.server.peers.size()
	var t0 := Time.get_ticks_msec()
	while s.requested_exit == -1 and Time.get_ticks_msec() - t0 < int(IDLE * 4000.0):
		probe.service(0)
		await process_frame
	probe.destroy()
	var waited := (Time.get_ticks_msec() - t0) / 1000.0
	check(s.requested_exit == 0 and held == 1 and waited >= IDLE * 0.8,
		"it quits 0 %.1f s after the last player leaves, with their held avatar and a silent connection still there" % waited)
	H.cleanup()
	s = _server({"idle_exit": IDLE})
	await _sleep(IDLE * 2.0)
	check(s.requested_exit == 0, "a server nobody ever joins quits 0")


func _file(id: String) -> Dictionary:
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string("%s/%s.json" % [_dir, id]))
	return d if typeof(d) == TYPE_DICTIONARY else {}


func scenario_void() -> void:
	print("-- the stop file voids the raid")
	_wipe()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_dir))
	var seeded := Profile.load_profile(_dir + "/dev_t_a.json") # A brings a rifle and credits; B has nothing: the loaner kit
	seeded.credits = 400
	seeded.loadout.auto_place(ItemStack.new(ItemRegistry.get_def(&"rifle")))
	seeded.pouch.auto_place(ItemStack.new(ItemRegistry.get_def(&"scrap"), 1))
	seeded.save()
	var stop := _dir + "/stop"
	var s := _server({"stop_file": stop})
	var a := _client("A")
	var b := _client("B")
	if not await H.wait(func() -> bool: return a.client != null and b.client != null, "both to join"):
		return
	var joined_a := _file("dev_t_a")
	var joined_b := _file("dev_t_b")
	check(joined_a.get("raid_in_progress") == true and joined_b.get("raid_in_progress") == true, "both files are mid-raid")
	var pa: NetServer.Peer = s.server.peers[a.my_id]
	var pb: NetServer.Peer = s.server.peers[b.my_id]
	# Mid-raid changes that a save would bank: the pouch (saved at once, #806) and the credits.
	for stack in pa.pouch.items():
		pa.pouch.remove(stack)
	pa.profile.credits = 1
	pa.profile.save()
	b.multiplayer.multiplayer_peer.close() # B's avatar is held in the raid
	b.multiplayer.multiplayer_peer = null
	await H.wait(func() -> bool: return pb.disconnected, "B's avatar to be held")
	await H.ticks(5)
	check(_file("dev_t_a") != joined_a and s.requested_exit == -1, "setup: A's file changed mid-raid; no stop file yet")
	FileAccess.open(stop, FileAccess.WRITE).close()
	await H.wait(func() -> bool: return s.requested_exit != -1, "the server to see the stop file")
	check(s.requested_exit == 0, "it quits 0")
	await H.wait(func() -> bool: return s.multiplayer.get_peers().is_empty(), "everyone to be disconnected")
	joined_a["raid_in_progress"] = false
	joined_b["raid_in_progress"] = false
	check(_file("dev_t_a") == joined_a, "A's file is as it was at the join, the raid mark cleared")
	check(_file("dev_t_b") == joined_b, "so is the held B's: no death, and no loaner kit in the file")
	pa.avatar.take_damage(1.0e6, Vector2.LEFT, pa.avatar.global_position, null)
	await H.ticks(30)
	pa.profile.save()
	check(_file("dev_t_a") == joined_a, "nothing later overwrites it")
	check(s.server.peers.values().all(func(p: NetServer.Peer) -> bool: return p.run.stats.outcome != Raid.Outcome.MIA),
		"no run is settled as MIA")


## Wrong join codes from one address are counted: past the limit even the right one is refused, others are not.
func test_token_limit() -> void:
	print("-- join code guesses")
	var s := NetRaid.new()
	for i in NetRaid.WRONG_TOKEN_LIMIT - 1:
		s._token_accepted("1.1.1.1", false)
	check(s._token_accepted("1.1.1.1", true), "the right code is still taken below the limit")
	s._token_accepted("1.1.1.1", false)
	check(not s._token_accepted("1.1.1.1", true), "at the limit that address is refused, right code or not")
	check(s._token_accepted("2.2.2.2", true), "another address is not")
	s._wrong_tokens["1.1.1.1"] = s._wrong_tokens["1.1.1.1"].map(
		func(t: int) -> int: return t - NetRaid.WRONG_TOKEN_WINDOW_MSEC)
	check(s._token_accepted("1.1.1.1", true), "a minute later it is taken again")
	s.free()


func test_window() -> void:
	print("-- reconnect window")
	var r := NetLaunch.parse(PackedStringArray(["--server", "--net-reconnect-window", "3600"]), true)
	check(r.error == "" and r.reconnect_window == 3600.0, "a debug build reads --net-reconnect-window")
	check(NetLaunch.parse(PackedStringArray(["--server", "--net-reconnect-window", "3600"]), false).reconnect_window == 0.0,
		"a release build ignores it")
	var s := _server({"reconnect_window": 3600.0})
	var p := NetServer.Peer.new()
	p.run = RaidRun.new()
	p.disconnected = true
	p.disconnected_tick = 0
	s.server.tick = int((NetRaid.RECONNECT_WINDOW_SEC + 60.0) * Engine.physics_ticks_per_second)
	check(s._reattachable(p), "the playtest server gives the avatar back after the default window has passed")


## ENet only ever sees the packet relay (127.0.0.1), so the guess limit asks the relay who is really there. Over
## loopback the lookup itself is checked; over one of the machine's own network addresses, that it is not ENet's answer.
## Which of those a machine can reach itself on differs (a CI runner lists some it cannot), so each is tried.
func scenario_addresses() -> void:
	print("-- remote addresses")
	check(await _address_seen("127.0.0.1") == "127.0.0.1", "the relay knows who is behind ENet's loopback port")
	for a in IP.get_local_addresses():
		if a.count(".") != 3 or a.begins_with("127.") or a.begins_with("169.254."):
			continue
		var seen := await _address_seen(a)
		if seen.is_empty():
			continue
		check(seen == a, "a client at %s is seen as %s" % [a, seen])
		return
	print("   (this machine reaches itself on no network address: that part is skipped)")


## The relay's answer for a client that connected to `address`, "" when it could not connect within 3 s.
func _address_seen(address: String) -> String:
	var port := randi_range(20000, 45000)
	var hosted := SmallPackets.host("*", port, 4)
	var joined := SmallPackets.join(address, port)
	if hosted[1] != OK or joined[1] != OK:
		return ""
	var server: ENetMultiplayerPeer = hosted[0]
	var client: ENetMultiplayerPeer = joined[0]
	var ids: Array[int] = []
	server.peer_connected.connect(func(id: int) -> void: ids.append(id))
	var until := Time.get_ticks_msec() + 3000
	while ids.is_empty() and Time.get_ticks_msec() < until:
		server.poll()
		client.poll()
		await process_frame
	var seen := ""
	if not ids.is_empty():
		var peer := server.get_peer(ids[0])
		check(peer.get_remote_address() == "127.0.0.1", "ENet itself sees the relay")
		check(SmallPackets.remote_ip(server, 1) == "", "a port no link uses has no address")
		seen = SmallPackets.remote_ip(server, peer.get_remote_port())
	client.close()
	server.close()
	return seen


## A raid that ends after everyone who played has gone stops the machine; with a player still there it asks for the next.
func scenario_restart() -> void:
	print("-- the next raid only when somebody is there")
	for stays: bool in [true, false]:
		var s := _server({"restart_when_done": true})
		var a := _client("A")
		if not await H.wait(func() -> bool: return a.client != null, "A to join"):
			return
		if not stays:
			a.multiplayer.multiplayer_peer.close()
			a.multiplayer.multiplayer_peer = null
			await H.wait(func() -> bool: return s.server.links.is_empty(), "the server to see A leave")
		s._end_process()
		await H.wait(func() -> bool: return s.requested_exit != -1, "the exit code")
		check(s.requested_exit == (NetRaid.RESTART_EXIT if stays else 0),
			"a player %s: exit %d" % ["still there" if stays else "gone", s.requested_exit])
		H.cleanup()


func _wipe() -> void:
	for f in DirAccess.get_files_at(_dir):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(_dir + "/" + f))


## The exit codes of a real server, as raid.sh reads them.
func scenario_processes() -> void:
	print("-- real processes")
	var stop := ProjectSettings.globalize_path("user://test_server_flags_stop_%d" % OS.get_process_id())
	FileAccess.open(stop, FileAccess.WRITE).close()
	var cases := [
		["the raid ends with --net-restart-when-done", ["--net-raid-duration", "1", "--net-restart-when-done"], 75],
		["the raid ends without it", ["--net-raid-duration", "1"], 0],
		["--net-idle-exit passes", ["--net-idle-exit", "1"], 0],
		["the stop file is there", ["--net-stop-file", stop], 0],
	]
	var pids: Array[int] = []
	for c: Array in cases:
		var args := PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--",
			"--server", "--bind", "127.0.0.1", "--port", str(randi_range(20000, 45000)), "--net-quit-after", "90"])
		args.append_array(PackedStringArray(c[1]))
		pids.append(OS.create_process(OS.get_executable_path(), args))
	var until := Time.get_ticks_msec() + 60000
	while Time.get_ticks_msec() < until and pids.any(func(p: int) -> bool: return OS.is_process_running(p)):
		await process_frame
	for i in cases.size():
		var running := OS.is_process_running(pids[i])
		if running:
			OS.kill(pids[i])
		var code := -1 if running else OS.get_process_exit_code(pids[i])
		check(code == cases[i][2], "%s: exit code %d (got %d)" % [cases[i][0], cases[i][2], code])
	DirAccess.remove_absolute(stop)
