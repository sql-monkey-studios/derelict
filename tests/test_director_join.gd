extends SceneTree
## The director's front door and the client join path (#801, plan 81 C3; design.md "Networking", "Director front door
## and online docking"). Run: godot --headless --path . -s tests/test_director_join.gd
##
## Checks are tagged with the acceptance criterion (C3.x) or the execution plan's check (E1-E8) they prove.

const NetHarness := preload("res://tests/net_harness.gd")
const WATCHDOG_SEC := 240.0
const POOL := "derelict_a"

var H: NetHarness
var _dir_root := "user://test_director_join_%d" % OS.get_process_id()
var _directors: Array[DirectorServer] = []
var _askers: Array = []
var _raws: Array = []
var _instances := {} # port -> the harness server the director "launched" there
var _offset := {} # director -> [seconds its clock runs ahead]
var _n := 0


## The director's launcher with the OS call replaced: its "children" are harness server branches, started from the very
## command line a real child would get.
class InProcessLauncher extends LocalProcessLauncher:
	var test: Object
	var lines: Array[PackedStringArray] = []
	var waiting: Array[PackedStringArray] = []
	var hold := false ## true: the child is slow to start
	var dead := {}

	func _spawn(args: PackedStringArray) -> int:
		lines.append(args)
		if hold:
			waiting.append(args)
		else:
			test._start_instance.call_deferred(args)
		return 1000 + lines.size()

	func release() -> void:
		hold = false
		for args in waiting:
			test._start_instance(args)
		waiting.clear()

	func is_running(pid: int) -> bool:
		return not dead.has(pid)

	func exit_code(_pid: int) -> int:
		return 0

	func kill(pid: int) -> void:
		dead[pid] = true


## One request through the real client class.
class Asker:
	var client := DirectorClient.new()
	var result := "" ## "assigned", a reject code, or "failed: <message>"
	var host := ""
	var port := 0

	func _init() -> void:
		client.assigned.connect(func(h: String, p: int) -> void:
			host = h
			port = p
			result = "assigned")
		client.refused.connect(func(code: String) -> void: result = code)
		client.failed.connect(func(message: String) -> void: result = "failed: " + message)


## A raw ENet client, as a forger would be.
class Raw:
	var peer: ENetMultiplayerPeer
	var got: Array[PackedByteArray] = []

	func _init(port: int) -> void:
		peer = SmallPackets.join("127.0.0.1", port)[0]

	func poll() -> void:
		if peer.get_connection_status() == MultiplayerPeer.CONNECTION_DISCONNECTED:
			return
		peer.poll()
		while peer.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED \
				and peer.get_available_packet_count() > 0:
			got.append(peer.get_packet())

	func connected() -> bool:
		return peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED

	func send(bytes: PackedByteArray) -> void:
		peer.set_target_peer(MultiplayerPeer.TARGET_PEER_SERVER)
		peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
		peer.put_packet(bytes)

	func reply() -> Dictionary:
		return {} if got.is_empty() else JSON.parse_string(got[0].get_string_from_utf8())


## A front door that answers every request with fixed bytes.
class FakeDoor:
	var peer: ENetMultiplayerPeer
	var port := 0
	var answer := PackedByteArray()

	func _init() -> void:
		for attempt in 3:
			port = randi_range(20000, 45000)
			var hosted := SmallPackets.host("127.0.0.1", port, 8)
			if hosted[1] == OK:
				peer = hosted[0]
				return

	func poll() -> void:
		peer.poll()
		while peer.get_available_packet_count() > 0:
			var id := peer.get_packet_peer()
			peer.get_packet()
			peer.set_target_peer(id)
			peer.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
			peer.put_packet(answer)


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(WATCHDOG_SEC)
	await process_frame
	physics_frame.connect(_step_clients)
	for scenario: Callable in [test_flags, test_pools, test_forged, test_front_door_limits, test_login_checks,
			test_start_and_args, test_frame_order, test_cancel]:
		var at := Time.get_ticks_msec()
		await scenario.call()
		_teardown()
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


# --- helpers -------------------------------------------------------------------

func _step_clients() -> void:
	for a: Asker in _askers:
		a.client.step(1.0 / 60.0)
	for r: Object in _raws:
		r.poll()


func _start_instance(args: PackedStringArray) -> void:
	var config := NetLaunch.parse(args, true)
	_n += 1
	var s := H.branch("S%d" % _n)
	s.profiles.dir = NetHarness.PROFILE_DIR
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	s.spawn_mobs = false
	s.config.merge(config, true)
	check(config.error == "" and s.start_server(config.bind, config.port, NetHarness.SEED) == OK,
			"server: instance %d starts from the director's command line" % config.instance_id)
	_instances[config.port] = s


## A started director on random ports, with an in-process launcher. `auth` and `debug` as DirectorServer's.
func _director(extra: Array = [], auth: AuthValidator = null, debug := true, allow_dev := true) -> DirectorServer:
	_n += 1
	var error := ""
	for attempt in 3:
		var launcher := InProcessLauncher.new()
		launcher.test = self
		var d := DirectorServer.new(launcher)
		d.debug_build = debug
		d.auth = auth
		var port := randi_range(20000, 39000)
		var first := randi_range(40000, 44000)
		var args := ["--director", "--port", str(port), "--director-dir", _dir_root.path_join("d%d" % _n),
				"--director-host-lock-port", str(randi_range(45000, 48000)),
				"--instance-ports", "%d-%d" % [first, first + 30]]
		if allow_dev:
			args.append("--allow-dev-login")
		args.append_array(extra)
		root.add_child(d)
		error = d.start(_parse(args))
		if error == "":
			var ahead := [0.0]
			_offset[d] = ahead
			d.director.clock = func() -> float: return Time.get_ticks_msec() / 1000.0 + ahead[0]
			_directors.append(d)
			return d
		d.free()
	check(false, "director: %s" % error)
	return null


func _advance(d: DirectorServer, sec: float) -> void:
	_offset[d][0] += sec


func _launcher(d: DirectorServer) -> InProcessLauncher:
	return d.launcher as InProcessLauncher


func _ask(d: DirectorServer, who: String, pool := POOL, config := {}) -> Asker:
	var a := Asker.new()
	var c := {"host": "127.0.0.1", "port": d.port, "dev_login": "t_" + who, "token": ""}
	c.merge(config, true)
	a.client.start(c, pool)
	_askers.append(a)
	return a


## Ask and wait for the answer.
func _answer(d: DirectorServer, who: String, pool := POOL, config := {}) -> Asker:
	var a := _ask(d, who, pool, config)
	await H.wait(func() -> bool: return a.result != "", "%s's answer about %s" % [who, pool])
	return a


func _raw(port: int) -> Raw:
	var r := Raw.new(port)
	_raws.append(r)
	await H.wait(r.connected, "a raw client to connect")
	return r


## Send `bytes` on a new connection; the reply.
func _forge(d: DirectorServer, bytes: PackedByteArray) -> Dictionary:
	var r := await _raw(d.port)
	r.send(bytes)
	await H.wait(func() -> bool: return not r.got.is_empty(), "the front door's reply")
	var reply := r.reply()
	r.peer.close()
	return reply


func _dev_request(who: String, pool := POOL, token := "") -> PackedByteArray:
	return DirectorProtocol.encode_request(NetAuth.KIND_DEV, ("t_" + who).to_utf8_buffer(), pool, token)


func _sleep(sec: float) -> void:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		await physics_frame


func _teardown() -> void:
	for a: Asker in _askers:
		a.client.close()
	_askers.clear()
	for r: Object in _raws:
		r.peer.close()
	_raws.clear()
	for d in _directors:
		d.free()
	_directors.clear()
	_offset.clear()
	for raid: NetRaid in H.raids.duplicate():
		H.free_branch(raid)
	_instances.clear()
	NetLaunch.online = {}
	NetLaunch.pending = {}
	NetLaunch.net_disabled = false
	NetLaunch.login_error = ""
	NetLaunch.login_title = ""
	Profile.current = null
	H._wipe_profiles()


func _finalize() -> void:
	OS.unset_environment(DirectorLink.SECRET_ENV)
	_remove_tree(ProjectSettings.globalize_path(_dir_root))


func _remove_tree(path: String) -> void:
	for sub in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(sub))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


# --- C3.1, C3.4, C3.7 ------------------------------------------------------------

func test_pools() -> void:
	print("-- pools, assignment, reply host")
	var d := _director()
	var a := _ask(d, "a")
	var b := _ask(d, "b")
	await H.wait(func() -> bool: return a.result != "" and b.result != "", "both answers")
	check(a.result == "assigned" and b.result == "assigned" and a.port == b.port and _launcher(d).lines.size() == 1,
			"C3.1 two requests for derelict_a are assigned the same instance")
	check(a.host == "127.0.0.1", "C3.7 with --bind 127.0.0.1 the reply host is 127.0.0.1")
	var c := await _answer(d, "c", "derelict_b")
	check(c.result == "assigned" and c.port != a.port, "C3.1 derelict_b gets a different instance")
	var far := _director(["--public-host", "203.0.113.5"])
	var reply := await _forge(far, _dev_request("e"))
	check(reply.get("host") == "203.0.113.5" and reply.keys().size() == 3 and reply.has_all(["result", "host", "port"]),
			"C3.3, C3.7 the reply carries only result, host and port; --public-host is that host")
	var line := " ".join(_launcher(far).lines[0])
	check(line.contains("--bind 127.0.0.1") and not line.contains("203.0.113.5"),
			"C3.7 the instance is launched with the director's --bind")
	var secret := OS.get_environment(DirectorLink.SECRET_ENV)
	check(secret.length() == 64 and not line.contains(secret) and not str(reply).contains(secret),
			"D5 the link secret is in no command line and no reply")


# --- C3.2: forged requests ------------------------------------------------------

func test_forged() -> void:
	print("-- forged requests")
	var d := _director()
	var good := {"v": 1, "kind": 0, "credential": "t_x".to_utf8_buffer().hex_encode(), "derelict": POOL, "token": ""}
	var cases := [["junk", "junk".to_utf8_buffer()], ["broken JSON", "{nope".to_utf8_buffer()],
			["oversized", JSON.stringify(good.merged({"credential": "ab".repeat(3000)}, true)).to_utf8_buffer()],
			["a missing field", JSON.stringify({"v": 1, "kind": 0, "derelict": POOL}).to_utf8_buffer()],
			["a wrong type", JSON.stringify(good.merged({"derelict": 5}, true)).to_utf8_buffer()]]
	for field: String in ["host", "port", "seed", "instance"]:
		cases.append(["a request naming a " + field, JSON.stringify(good.merged({field: 7})).to_utf8_buffer()])
	for case: Array in cases:
		var reply := await _forge(d, case[1])
		check(reply.get("code") == "bad_hello", "C3.2 %s is refused bad_hello" % case[0])
	check((await _forge(d, _dev_request("x", "derelict_zz"))).get("code") == "unknown_derelict",
			"C3.2 an unknown derelict is refused")
	check((await _forge(d, DirectorProtocol.encode_request(0, "t_x".to_utf8_buffer(), POOL, "", 99))).get("code")
			== "version", "another protocol version is refused")
	check((await _forge(d, DirectorProtocol.encode_request(0, "no spaces".to_utf8_buffer(), POOL))).get("code")
			== "bad_name", "C3.2 a bad dev name is refused")
	check(_launcher(d).lines.is_empty(), "C3.2 none of them launched anything")
	_launcher(d).hold = true
	var r := await _raw(d.port)
	r.send(_dev_request("a"))
	await H.wait(func() -> bool: return _launcher(d).lines.size() == 1, "the first request to launch")
	r.send(_dev_request("b", "derelict_b"))
	await H.wait(func() -> bool: return not r.got.is_empty(), "the second request's refusal")
	check(r.reply().get("code") == "bad_hello" and _launcher(d).lines.size() == 1,
			"C3.2 a second request on one connection is refused and launches nothing")
	var closed := _director([], null, true, false)
	check((await _forge(closed, _dev_request("a"))).get("code") == "dev_disabled" and _launcher(closed).lines.is_empty(),
			"C3.2 a dev login without --allow-dev-login is refused")
	var release := _director([], null, false)
	check((await _forge(release, _dev_request("a"))).get("code") == "dev_disabled" and _launcher(release).lines.is_empty(),
			"C3.2 a release build refuses a dev login")


# --- E4, E5, E7: the front door's limits --------------------------------------

func test_front_door_limits() -> void:
	print("-- front door limits")
	var d := _director()
	var answered := 0
	for i in 70:
		var a := await _answer(d, "a", "derelict_zz")
		answered += int(a.result == "unknown_derelict")
		_askers.erase(a)
		if a.result != "unknown_derelict":
			break
	check(answered == 70, "E4 70 requests one after another from one machine are all answered (%d)" % answered)
	await _sleep(1.5) # their places free
	var silent := await _raw(d.port)
	await _sleep(0.2)
	check(silent.got.is_empty(), "E7 a silent connection is left alone at first")
	_advance(d, DirectorServer.REQUEST_TIMEOUT_SEC)
	await H.wait(func() -> bool: return not silent.got.is_empty(), "the silent connection's refusal", 3.0)
	check(silent.reply().get("code") == "bad_hello", "E7 a connection silent for 5 s is refused bad_hello")
	silent.peer.close()
	await _sleep(1.5)
	var held: Array = []
	for i in DirectorServer.MAX_CONNECTIONS:
		held.append(Raw.new(d.port))
		_raws.append(held[i])
	await H.wait(func() -> bool: return held.all(func(r: Raw) -> bool: return r.connected()), "64 connections", 8.0)
	var over := Raw.new(d.port)
	_raws.append(over)
	await _sleep(1.0)
	check(not over.connected() and DirectorServer.MAX_CONNECTIONS == 64, "E7 a 65th connection at once is not taken")


# --- E2, E3, E5, E6, E7: login checks ------------------------------------------

func test_login_checks() -> void:
	print("-- join code and Steam")
	var coded := _director(["--net-token", "sesame"])
	var good := await _answer(coded, "a", POOL, {"token": "sesame"})
	check(good.result == "assigned" and " ".join(_launcher(coded).lines[0]).contains("--net-token sesame"),
			"E6 the right join code is taken and passed to the instance")
	var wrong := 0
	for i in NetRaid.WRONG_TOKEN_LIMIT:
		var a := await _answer(coded, "b", POOL, {"token": "guess%d" % i})
		wrong += int(a.result == "token")
	check(wrong == 10 and _launcher(coded).lines.size() == 1, "E6 a wrong join code is refused and launches nothing")
	check((await _answer(coded, "c", POOL, {"token": "sesame"})).result == "token",
			"E3 after 10 wrong codes that address is refused for a minute, the right code too")
	var steam := StubAuthValidator.new()
	steam.tree = self
	var ticket := PackedByteArray()
	ticket.resize(900)
	ticket.fill(7)
	steam.add(ticket, "76561198000000001")
	var d := _director([], steam)
	var big := _ask(d, "a", POOL, {"dev_login": ""})
	big.client.close()
	big = Asker.new()
	big.client.ticket_provider = func() -> PackedByteArray: return ticket
	_askers.append(big)
	big.client.start({"host": "127.0.0.1", "port": d.port}, POOL)
	check(DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket, POOL).size() > SmallPackets.MAX_PACKET,
			"E5 fixture: the request is larger than one packet")
	await H.wait(func() -> bool: return big.result != "", "the Steam player's answer")
	check(big.result == "assigned", "E5 a request over 500 bytes and its reply cross SmallPackets (%s)" % big.result)
	check(d.director._locks.has("steam_76561198000000001"), "L10 the player id is derived from the ticket")
	check((await _forge(d, DirectorProtocol.encode_request(NetAuth.KIND_STEAM, PackedByteArray([1]), POOL))).get("code")
			== "invalid_ticket", "a ticket Steam does not know is refused")
	# E7, E2: a slow Steam.
	steam.hold = true
	var ticket2 := PackedByteArray([2, 2])
	steam.add(ticket2, "76561198000000002")
	var request := DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket2, POOL)
	var calls := steam.calls
	var slow := await _raw(d.port)
	slow.send(request)
	await H.wait(func() -> bool: return steam.calls == calls + 1, "the check to start")
	_advance(d, DirectorServer.VALIDATE_TIMEOUT_SEC)
	await H.wait(func() -> bool: return not slow.got.is_empty(), "the check's timeout")
	check(slow.reply().get("code") == "unavailable", "E7 a Steam check is waited for 12 s, then refused unavailable")
	slow.peer.close()
	var gone := await _raw(d.port)
	gone.send(request)
	await H.wait(func() -> bool: return steam.calls == calls + 2, "the second check")
	gone.peer.close()
	await _sleep(0.5)
	steam.hold = false
	await _sleep(0.3)
	check(not d.director._locks.has("steam_76561198000000002"),
			"E2 a client that leaves during the check never becomes a request")
	# E2: the 60 s deadline counts from arrival, the check included.
	steam.hold = true
	d.validate_timeout = 1000.0
	var late := await _raw(d.port)
	_launcher(d).hold = true
	late.send(DirectorProtocol.encode_request(NetAuth.KIND_STEAM, ticket2, "derelict_b"))
	await H.wait(func() -> bool: return steam.calls == calls + 3, "the third check")
	_advance(d, 50.0)
	steam.hold = false
	await H.wait(func() -> bool: return d.director._locks.has("steam_76561198000000002"), "the request to be placed")
	check(late.got.is_empty(), "E2 fixture: the request is waiting for its instance")
	_advance(d, 10.5)
	await H.wait(func() -> bool: return not late.got.is_empty(), "the deadline")
	check(late.reply().get("code") == "busy", "E2 the request ends 60 s after it arrived at the front door")


# --- C3.7, C3.11: startup and instance arguments --------------------------------

func test_start_and_args() -> void:
	print("-- startup and instance arguments")
	var open := DirectorServer.new(InProcessLauncher.new())
	root.add_child(open)
	for bind: String in ["0.0.0.0", "::", "*"]:
		var error := open.start(_parse(["--director", "--bind", bind, "--director-dir", _dir_root.path_join("open")]))
		check(error.contains("--public-host"), "C3.7 --bind %s without --public-host refuses to start" % bind)
	open.free()
	var hooks := ["--net-mob-ignore-peers", "--director-raid-duration", "900", "--director-orphan-sec", "33",
			"--director-min-left", "100", "--director-seat-ttl", "5"]
	var d := _director(hooks)
	await _answer(d, "a")
	var line := " ".join(_launcher(d).lines[0])
	check(["--allow-dev-login", "--net-mob-ignore-peers", "--net-raid-duration 900", "--director-orphan-sec 33",
			"--instance-min-left 100"].all(func(flag: String) -> bool: return line.contains(flag)),
			"C3.11 every L11 hook reaches the instance's command line (%s)" % line)
	check(d.director.seat_ttl == 5.0 and d.director.min_left == 100.0 and d.director.raid_duration == 900
			and d.director.orphan_sec == 33.0, "L11 the director's own hooks apply")
	var plain := _director([], null, true, false)
	check((plain.launcher as LocalProcessLauncher).extra_args.is_empty()
			and DirectorServer.instance_args(_parse(["--director"]), true).is_empty(),
			"C3.11 without the hooks none is passed")
	var all := ["--director", "--allow-dev-login"] + hooks + ["--net-token", "t"]
	check(DirectorServer.instance_args(_parse(all), false).is_empty()
			and DirectorServer.instance_args(_parse(all, false), false).is_empty(),
			"C3.11 a release build passes none")
	var release := _director(hooks, null, false)
	check(release.director.seat_ttl == 30.0 and release.director.min_left == 480.0
			and (release.launcher as LocalProcessLauncher).extra_args.is_empty(),
			"C3.11, D4 a release build ignores the hooks even when they are given")


# --- E1: the frame order ---------------------------------------------------------

func test_frame_order() -> void:
	print("-- the director's frame order")
	var d := _director(["--max-instances", "1"])
	d.set_process(false) # this test steps the director by hand
	_launcher(d).hold = true
	var first := _ask(d, "a")
	await H.wait(func() -> bool:
		d.step()
		return _launcher(d).lines.size() == 1, "the first request to launch")
	# An instance that says hello, ready, and then nothing.
	var spec := NetLaunch.parse(_launcher(d).lines[0], true)
	var tcp := StreamPeerTCP.new()
	tcp.connect_to_host("127.0.0.1", d.port + 1)
	var instance := DirectorLink.Channel.new(tcp)
	await H.wait(func() -> bool:
		tcp.poll()
		return tcp.get_status() == StreamPeerTCP.STATUS_CONNECTED, "the link")
	instance.write({"type": "hello", "seq": 1, "id": spec.instance_id, "secret": OS.get_environment(
			DirectorLink.SECRET_ENV), "version": DirectorLink.VERSION, "port": spec.port, "pool": POOL, "ready": true,
			"time_left": 1200.0, "live": [], "held": [], "connected": 0, "waiting": 0, "accepting": true, "open": [],
			"seats": [], "played": []})
	var sent: Array[Dictionary] = []
	await H.wait(func() -> bool:
		d.step()
		sent.append_array(instance.read(DirectorLink.MAX_MESSAGE))
		return sent.any(func(m: Dictionary) -> bool: return m.type == "seat"), "the seat")
	instance.write({"type": "seated", "player_id": "dev_t_a"})
	await H.wait(func() -> bool:
		d.step()
		return first.result != "", "the first answer")
	check(first.result == "assigned", "E1 fixture: the instance is linked and takes a seat")
	var r := await _raw_stepped(d)
	r.send(_dev_request("b"))
	await _sleep(0.3) # the request waits in the socket
	sent.clear()
	_advance(d, InstanceDirector.LINK_TIMEOUT + 1.0)
	d.step()
	await H.wait(func() -> bool:
		d.step()
		return not r.got.is_empty(), "the second answer")
	sent.append_array(instance.read(DirectorLink.MAX_MESSAGE))
	check(r.reply().get("code") == "busy" and not sent.any(func(m: Dictionary) -> bool: return m.type == "seat"),
			"E1 a request arriving in the frame a link loss falls due is not seated on that instance")
	instance.close()


## A raw client of a director that the test steps itself.
func _raw_stepped(d: DirectorServer) -> Raw:
	var r := Raw.new(d.port)
	_raws.append(r)
	await H.wait(func() -> bool:
		d.step()
		return r.connected(), "a raw client to connect")
	for i in 5:
		d.step()
		await physics_frame
	return r


# --- C3.10: cancel ---------------------------------------------------------------

func test_cancel() -> void:
	print("-- a client that leaves")
	var d := _director(["--director-seat-ttl", "1", "--max-instances", "1"])
	_launcher(d).hold = true
	var a := _ask(d, "a")
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_a"), "the request to wait")
	a.client.close()
	await H.wait(func() -> bool: return d.director._locks.is_empty(), "the cancel", 3.0)
	check(d.director._requests.is_empty(), "C3.10 a client that leaves while waiting leaves no reservation or lock")
	var again := _ask(d, "a")
	await H.wait(func() -> bool: return d.director._locks.has("dev_t_a"), "the next dock")
	_launcher(d).release()
	await H.wait(func() -> bool: return again.result != "", "its answer")
	check(again.result == "assigned", "C3.10 and its next dock is served (%s)" % again.result)
	# Seat already sent: held until the instance acks `unseated` or the hold passes (L5).
	var s: NetRaid = _instances[again.port]
	await H.wait(func() -> bool: return s.instance.link.up(), "the link")
	s.set_physics_process(false) # the instance stops reading: no ack of anything
	var b := _ask(d, "b")
	await H.wait(func() -> bool: return d.director._locks.get("dev_t_b", {}).get("state") == "seat", "a seat for b")
	b.client.close()
	await H.wait(func() -> bool: return d.director._locks["dev_t_b"].state == "unseating", "the cancel")
	check((await _answer(d, "b")).result == "try_again", "C3.10 until the hold passes the next dock is told try_again")
	s.set_physics_process(true)
	await H.wait(func() -> bool: return not d.director._locks.has("dev_t_b"), "unseated")
	var after := await _answer(d, "b")
	check(after.result == "assigned", "C3.10 and afterwards it is not refused (%s)" % after.result)
