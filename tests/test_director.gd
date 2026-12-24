extends SceneTree
## Raid instance director core tests (#799, plan 81 C1.1-C1.7). Run: godot --headless --path . -s tests/test_director.gd
## Fake launcher and clock, except the real-process test (C1.6). Link and front-door messages are method calls.
## Exits 1 on any failed check.

const A := "derelict_a"
const B := "derelict_b"

var _failures := 0
var _checks := 0
var _dirs := 0
var _root := "user://test_director/%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]


class FakeLauncher:
	extends InstanceLauncher
	var running := {} # pid -> true
	var launches: Array[Dictionary] = []
	var kills: Array[int] = []
	var asked: Array[int] = [] # every pid passed to is_running
	var registry: DirectorRegistry
	var registered_before_launch := true
	var next_pid := 100

	func launch(spec: Dictionary) -> int:
		if registry != null and not registry.read()["instances"].any(
				func(e: Dictionary) -> bool: return e["id"] == spec["id"]):
			registered_before_launch = false
		launches.append(spec)
		next_pid += 1
		running[next_pid] = true
		return next_pid

	func is_running(pid: int) -> bool:
		asked.append(pid)
		return running.has(pid)

	func exit_code(_pid: int) -> int:
		return 0

	func kill(pid: int) -> void:
		kills.append(pid)


class CountingDirector:
	extends InstanceDirector
	var full_refusals := 0

	func _refuse_full(conn: int) -> void:
		full_refusals += 1
		super(conn)


class World:
	var t := 1000.0
	var fake := FakeLauncher.new()
	var d: CountingDirector
	var replies := {} # conn -> Array of replies
	var sent: Array[Dictionary] = [] # {to, type, player_id}
	var state := {} # instance id -> status fields it keeps reporting
	var error := ""

	func _init(dir: String, max_instances: int = 4, lock_port: int = 0) -> void:
		var registry := DirectorRegistry.new(dir)
		fake.registry = registry
		d = CountingDirector.new(fake, registry)
		d.clock = func() -> float: return t
		d.max_instances = max_instances
		d.raid_duration = 1200.0
		d.host_lock_port = lock_port if lock_port > 0 else randi_range(30000, 60000)
		d.reply.connect(_on_reply)
		d.send.connect(_on_send)
		error = d.start()

	func _on_reply(conn: int, msg: Dictionary) -> void:
		if not replies.has(conn):
			replies[conn] = []
		replies[conn].append(msg)

	func _on_send(id: int, msg: Dictionary) -> void:
		sent.append({"to": id, "type": msg["type"], "player_id": msg.get("player_id", "")})

	func req(conn: int, player: String, pool: String = "derelict_a") -> void:
		d.request(conn, player, pool)

	## The last answer to `conn` as one word: "", "assigned" or a refusal code.
	func answer(conn: int) -> String:
		if not replies.has(conn):
			return ""
		var m: Dictionary = replies[conn][-1]
		return "assigned" if m["result"] == "assigned" else m["code"]

	func port(conn: int) -> int:
		return replies[conn][-1].get("port", 0) if replies.has(conn) else 0

	func port_of(id: int) -> int:
		for spec in fake.launches:
			if spec["id"] == id:
				return spec["port"]
		return 0

	func count(type: String, player: String = "", to: int = 0) -> int:
		var n := 0
		for s in sent:
			if s["type"] == type and (player == "" or s["player_id"] == player) and (to == 0 or s["to"] == to):
				n += 1
		return n

	func hello(id: int, extra: Dictionary = {}) -> bool:
		var pool := "derelict_a"
		var p := 0
		for spec in fake.launches:
			if spec["id"] == id:
				pool = spec["pool"]
				p = spec["port"]
		var h := {"id": id, "port": p, "pool": pool, "ready": false}
		h.merge(extra, true)
		var ok := d.link_hello(h)
		if ok and not state.has(id):
			state[id] = {"time_left": 1200.0, "live": 0, "held": 0, "connected": 0, "waiting": 0, "accepting": true}
		return ok

	func up(id: int, fields: Dictionary = {}) -> void:
		hello(id)
		state[id].merge(fields, true)
		msg(id, "ready", "", state[id])

	func status(id: int, fields: Dictionary = {}) -> void:
		state[id].merge(fields, true)
		msg(id, "status", "", state[id])

	func msg(id: int, type: String, player: String = "", extra: Dictionary = {}) -> void:
		var m := {"type": type, "player_id": player}
		m.merge(extra)
		d.link_message(id, m)

	## Advance `seconds` in 1 s frames; the instances in `quiet` stop reporting.
	func advance(seconds: float, quiet: Array = []) -> void:
		var left := seconds
		while left > 0.001:
			var step := minf(1.0, left)
			left -= step
			t += step
			for id: int in state:
				if not quiet.has(id):
					msg(id, "status", "", state[id])
			d.tick()

	## Launch-and-seat `player` to the end: request, bring the new instance up if needed, ack.
	func place(conn: int, player: String, pool: String = "derelict_a") -> int:
		var before := sent.size()
		var launched := fake.launches.size()
		req(conn, player, pool)
		if fake.launches.size() > launched:
			up(fake.launches[-1]["id"])
		for s in sent.slice(before):
			if s["type"] == "seat" and s["player_id"] == player:
				msg(s["to"], "seated", player)
				return s["to"]
		return 0

	## `player` is seated, joins, and leaves with its lock released.
	func play_out(conn: int, player: String) -> int:
		var id := place(conn, player)
		msg(id, "joined", player)
		msg(id, "settled", player)
		msg(id, "released", player)
		status(id, {"live": 0, "connected": 0})
		return id

	func close() -> void:
		d.stop()


func _initialize() -> void:
	test_allocation()
	test_order_and_pools()
	test_concurrent()
	test_one_request_per_player()
	test_capacity_and_retire()
	test_lifetime()
	test_repeat_raider()
	test_reconnect()
	test_locks()
	test_ungranted()
	test_breach()
	test_breach_reconnect()
	test_breach_kicked_reports()
	test_lost_retire_and_hung_child()
	test_link_loss()
	test_restart()
	test_registry_safety()
	test_link_secret()
	test_reused_pid()
	test_open_instances()
	test_full_server()
	test_launcher_ports_and_args()
	test_real_processes()
	print("director tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


## Runs on every quit: this run's directories go, and their parent once no other run uses it.
func _finalize() -> void:
	_remove_tree(ProjectSettings.globalize_path(_root))
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_director")) # only when empty


func _remove_tree(path: String) -> void:
	for sub in DirAccess.get_directories_at(path):
		_remove_tree(path.path_join(sub))
	for file in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(file))
	DirAccess.remove_absolute(path)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _dir() -> String:
	_dirs += 1
	var dir := _root.path_join(str(_dirs))
	DirAccess.make_dir_recursive_absolute(dir)
	return dir


func _world(max_instances: int = 4) -> World:
	return World.new(_dir(), max_instances)


# C1.1
func test_allocation() -> void:
	var w := _world()
	w.req(1, "p1")
	_check(w.fake.launches.size() == 1 and w.answer(1) == "" and w.count("seat") == 0, "launches and waits")
	w.up(1)
	_check(w.count("seat", "p1", 1) == 1 and w.answer(1) == "", "seat after ready, no answer before seated")
	w.msg(1, "seated", "p1")
	_check(w.answer(1) == "assigned" and w.port(1) == w.port_of(1), "assigned after seated")
	w.place(2, "p2")
	_check(w.fake.launches.size() == 1 and w.port(2) == w.port_of(1), "second request joins")
	w.req(3, "x", "nowhere")
	_check(w.answer(3) == "unknown_derelict", "unknown derelict")
	w.close()

	w = _world()
	w.place(1, "p1")
	w.msg(1, "joined", "p1")
	w.status(1, {"live": 6, "connected": 3})
	w.place(2, "p2")
	w.place(3, "p3")
	_check(w.fake.launches.size() == 1, "live + seats = 7 is not full")
	w.req(4, "p4")
	_check(w.fake.launches.size() == 2, "live + seats = 8 is skipped, below the connection cap")
	w.close()

	for case: Array in [[511.0, 2], [512.0, 1]]:
		w = _world()
		w.d.raid_duration = case[0]
		w.req(1, "p1")
		w.req(2, "p2")
		_check(w.fake.launches.size() == case[1], "a starting instance counts as %d s left" % case[0])
		w.close()

	w = _world()
	w.play_out(1, "p0")
	w.status(1, {"live": 7, "connected": 7, "held": 1})
	w.req(2, "p2")
	_check(w.fake.launches.size() == 2, "connected + held + max(waiting, seats) = 8 is skipped")
	w.close()

	w = _world()
	w.place(1, "s1")
	for i in [2, 3, 4]:
		w.place(i, "s%d" % i)
	w.status(1, {"waiting": 4})
	w.place(5, "s5")
	_check(w.fake.launches.size() == 1 and w.port(5) == w.port_of(1), "waiting seated peers are not counted twice")
	w.close()

	for case: Array in [[479.0, 2], [511.0, 2], [512.0, 1]]:
		w = _world()
		w.play_out(1, "p1")
		w.status(1, {"time_left": case[0]})
		w.req(2, "p2")
		_check(w.fake.launches.size() == case[1], "%d s left -> %d launches" % [case[0], case[1]])
		w.close()

	w = _world()
	w.place(1, "p1")
	w.req(2, "p2")
	w.msg(1, "seat_refused", "p2")
	_check(w.fake.launches.size() == 2, "a refused seat is placed elsewhere")
	w.up(2)
	w.msg(2, "seated", "p2")
	_check(w.answer(2) == "assigned" and w.port(2) == w.port_of(2), "and assigned there")
	w.close()


func test_order_and_pools() -> void:
	var w := _world()
	w.place(1, "p1")
	w.status(1, {"live": 8, "connected": 8})
	w.place(2, "p2")
	w.status(2, {"live": 8, "connected": 8})
	w.place(3, "p3")
	_check(w.fake.launches.size() == 3, "three instances")
	for id in [1, 2, 3]:
		w.msg(id, "released", "p%d" % id)
	w.status(1, {"live": 2, "connected": 2, "time_left": 900.0})
	w.status(2, {"live": 5, "connected": 5, "time_left": 700.0})
	w.status(3, {"live": 2, "connected": 2, "time_left": 1000.0})
	_check(w.place(4, "q1") == 2, "fill first")
	w.status(2, {"live": 8, "connected": 8})
	_check(w.place(5, "q2") == 3, "then most time left")
	w.msg(3, "released", "q2")
	w.status(3, {"time_left": 900.0})
	_check(w.place(6, "q3") == 1, "then the oldest")
	w.req(7, "q4", B)
	_check(w.fake.launches.size() == 4 and w.fake.launches[-1]["pool"] == B, "pools never mix")
	w.close()


# C1.1b
func test_concurrent() -> void:
	var w := _world()
	for i in 8:
		w.req(i, "p%d" % i)
		if i == 4:
			_check(w.fake.launches.size() == 1, "five waiting requests, one launch")
	w.req(8, "p8")
	_check(w.fake.launches.size() == 2, "a ninth causes a second launch")
	w.up(1)
	_check(w.count("seat", "", 1) == 8, "each reservation gets a seat on ready")
	for i in 8:
		w.msg(1, "seated", "p%d" % i)
		_check(w.answer(i) == "assigned", "assigned %d on seated" % i)
	w.close()

	w = _world()
	w.req(1, "p1")
	w.req(2, "p2")
	w.advance(19.0)
	_check(w.answer(1) == "", "still waiting at 19 s")
	w.advance(1.0)
	_check(w.answer(1) == "busy" and w.answer(2) == "busy", "no ready within 20 s: busy")
	_check(w.fake.kills.size() == 1, "one kill of the own child")
	_check(w.d._slots() == 1, "slot held until reaped")
	w.fake.running.clear()
	w.advance(1.0)
	_check(w.d._slots() == 0 and w.fake.kills.size() == 1, "slot freed on reap")
	w.close()

	w = _world()
	w.req(1, "p1")
	w.fake.running.clear()
	w.advance(1.0)
	_check(w.fake.launches.size() == 2 and w.answer(1) == "", "exit before ready: placed again at once")
	_check(w.fake.launches[0]["port"] != w.fake.launches[1]["port"], "on another port")
	w.fake.running.clear()
	w.advance(1.0)
	_check(w.answer(1) == "busy" and w.fake.launches.size() == 2, "two such exits: busy")
	w.close()


# C1.1f
func test_one_request_per_player() -> void:
	var w := _world()
	w.req(1, "p")
	w.req(2, "p")
	w.req(3, "p", B)
	_check(w.answer(2) == "try_again" and w.answer(3) == "try_again", "waiting on a launch")
	w.up(1)
	_check(w.count("seat", "p") == 1, "one seat (launch)")
	w.close()

	w = _world(1)
	w.play_out(1, "x")
	w.req(2, "p", B)
	w.req(3, "p")
	w.req(4, "p", B)
	_check(w.count("retire") == 1, "retiring")
	_check(w.answer(3) == "try_again" and w.answer(4) == "try_again", "waiting on a retire")
	w.msg(1, "finished")
	w.state.erase(1)
	w.d.link_closed(1)
	w.up(2)
	_check(w.count("seat", "p") == 1 and w.count("seat", "p", 2) == 1, "one seat (retire)")
	w.close()

	w = _world()
	w.place(1, "other")
	w.req(2, "p")
	w.msg(1, "seat_refused", "p")
	w.req(3, "p")
	w.req(4, "p", B)
	_check(w.answer(3) == "try_again" and w.answer(4) == "try_again", "waiting on a re-placement")
	_check(w.count("seat", "p") == 1, "only the refused seat was sent")
	w.d.cancel(2)
	w.req(5, "p")
	_check(w.answer(5) == "", "a cancel frees the id")
	w.close()

	w = _world()
	w.req(1, "p")
	w.advance(20.0)
	w.req(2, "p")
	_check(w.answer(1) == "busy" and w.answer(2) == "", "a refusal frees the id")
	w.close()


# C1.1c
func test_capacity_and_retire() -> void:
	var w := _world(2)
	w.place(1, "a")
	w.msg(1, "joined", "a")
	w.place(2, "b", B)
	w.msg(2, "joined", "b")
	w.status(1, {"live": 8, "connected": 8})
	w.req(3, "c")
	_check(w.answer(3) == "busy" and w.count("retire") == 0, "full of live runs: busy")
	w.close()

	w = _world(2)
	w.play_out(1, "a")
	w.status(1, {"live": 8, "connected": 8})
	w.play_out(2, "b")
	w.status(1, {"live": 0, "connected": 0, "time_left": 900.0})
	w.status(2, {"time_left": 700.0})
	w.req(3, "c")
	_check(w.count("retire") == 0 and w.count("seat", "c") == 1, "an instance that can take the request is used")
	w.close()

	w = _world(2)
	w.place(1, "a")
	w.place(2, "b", B)
	for p: Array in [[1, "a"], [2, "b"]]:
		w.msg(p[0], "joined", p[1])
		w.msg(p[0], "released", p[1])
		w.status(p[0], {"live": 0, "connected": 0})
	w.status(1, {"time_left": 400.0})
	w.status(2, {"time_left": 300.0})
	w.req(3, "c")
	w.req(4, "d")
	_check(w.count("retire") == 1 and w.count("retire", "", 2) == 1, "retires the least time left, once")
	_check(w.fake.launches.size() == 2 and w.answer(3) == "", "waits for the slot")
	w.msg(2, "finished")
	w.state.erase(2)
	w.d.link_closed(2)
	_check(w.fake.launches.size() == 3, "launches after finished and the close")
	w.up(3)
	w.msg(3, "seated", "c")
	w.msg(3, "seated", "d")
	_check(w.port(3) == w.port_of(3) and w.port(4) == w.port_of(3), "both in the one new instance")
	w.close()

	w = _world(2)
	w.play_out(1, "a")
	w.status(1, {"time_left": 400.0})
	w.place(2, "b", B)
	w.msg(2, "joined", "b")
	w.msg(2, "released", "b")
	w.status(2, {"live": 0, "connected": 0, "time_left": 300.0})
	w.req(3, "c")
	w.msg(2, "retire_refused")
	_check(w.count("retire", "", 1) == 1 and w.answer(3) == "", "refused: moves to the next idle instance")
	w.msg(1, "retire_refused")
	_check(w.answer(3) == "busy" and w.count("retire") == 2, "no idle instance left to ask: busy")
	w.close()


	w = _world(2)
	w.play_out(1, "a")
	w.status(1, {"time_left": 400.0})
	w.place(2, "b", B)
	w.msg(2, "joined", "b")
	w.msg(2, "released", "b")
	w.status(2, {"live": 0, "connected": 0, "time_left": 300.0})
	w.req(3, "c")
	w.advance(10.0)
	_check(w.count("retire", "", 1) == 1 and w.answer(3) == "", "a 10 s retire moves to the next idle instance")
	w.advance(10.0)
	_check(w.answer(3) == "busy", "and then ends busy")
	w.close()


# C1.1d
func test_lifetime() -> void:
	var short := World.new(_dir())
	short.close()
	short.d.raid_duration = 531.0
	_check(short.d.start() != "", "a too short raid refuses to start")
	var port := randi_range(30000, 60000)
	var first := World.new(_dir(), 4, port)
	var second := World.new(_dir(), 4, port)
	_check(first.error == "" and second.error != "", "one director per host")
	first.close()
	second.close()

	var w := _world(8)
	w.req(1, "p")
	for i in 3:
		w.advance(19.0)
		var id: int = w.fake.launches[-1]["id"]
		w.up(id)
		w.msg(id, "seat_refused", "p")
		w.state.erase(id)
	_check(w.answer(1) == "", "still waiting at 57 s")
	w.advance(3.0)
	_check(w.answer(1) == "busy", "busy at the deadline")
	w.req(2, "p")
	_check(w.answer(2) != "try_again", "the deadline frees the id")
	w.close()

	w = _world()
	w.req(1, "p")
	w.d.cancel(1)
	w.up(1)
	_check(w.count("seat") == 0 and w.answer(1) == "", "a cancel drops the reservation")
	w.req(2, "p")
	w.d.cancel(2)
	_check(w.count("unseat", "p") == 1, "a cancel after the seat unseats")
	w.req(3, "p")
	_check(w.answer(3) == "try_again", "the lock holds while unseating")
	w.close()


# C1.2
func test_repeat_raider() -> void:
	var w := _world()
	w.play_out(1, "p")
	w.status(1, {"live": 6, "connected": 6})
	_check(w.place(2, "p") == 2, "never the played instance, though it is the busiest")
	w.close()

	w = _world()
	for i in 4:
		w.play_out(i, "p")
	_check(w.fake.launches.size() == 4, "four idle played instances")
	w.req(9, "p")
	_check(w.count("retire") == 1 and w.answer(9) == "", "retires one, never busy")
	var old: int = w.sent[-1]["to"]
	w.msg(old, "finished")
	w.state.erase(old)
	w.d.link_closed(old)
	w.up(5)
	w.msg(5, "seated", "p")
	_check(w.answer(9) == "assigned" and w.port(9) == w.port_of(5), "a new instance")
	w.close()


# C1.2b
func test_reconnect() -> void:
	var w := _world()
	var id := w.place(1, "p")
	w.msg(id, "joined", "p")
	w.req(2, "p")
	_check(w.answer(2) == "in_raid", "before any held")
	w.msg(id, "held", "p", {"window_left": 120.0})
	w.status(id, {"time_left": 100.0, "live": 8, "held": 1, "accepting": false})
	var seats := w.count("seat")
	w.req(3, "p")
	_check(w.answer(3) == "assigned" and w.port(3) == w.port_of(id), "back to the held run")
	_check(w.count("seat") == seats and w.fake.launches.size() == 1, "no seat, no launch")
	w.req(4, "p", B)
	_check(w.answer(4) == "in_raid", "another derelict")
	w.advance(121.0)
	w.req(5, "p")
	_check(w.answer(5) == "in_raid", "after the window")
	w.msg(id, "held", "p", {"window_left": 120.0})
	w.d.link_closed(id)
	w.req(6, "p")
	_check(w.answer(6) == "in_raid", "while the link is lost")
	w.hello(id, {"ready": true, "held": [{"player_id": "p", "window_left": 100.0}]})
	w.msg(id, "reattached", "p")
	w.req(7, "p")
	_check(w.answer(7) == "in_raid", "live again after reattached")
	w.close()


# C1.3
func test_locks() -> void:
	var w := _world()
	var id := w.place(1, "p")
	w.req(2, "p")
	_check(w.answer(2) == "try_again", "seat held")
	w.msg(id, "joined", "p")
	w.req(3, "p")
	_check(w.answer(3) == "in_raid", "live run")
	w.msg(id, "settled", "p")
	w.req(4, "p")
	_check(w.answer(4) == "try_again", "settled, not released")
	w.msg(id, "released", "p")
	w.req(5, "p")
	_check(w.answer(5) == "", "released frees")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.advance(36.0)
	w.req(2, "p")
	_check(w.answer(2) == "try_again", "unused seat held at 36 s")
	w.msg(id, "joined", "p")
	w.req(3, "p")
	_check(w.answer(3) == "in_raid" and w.count("kick") == 0, "a joined at 36 s counts as granted")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.advance(37.0)
	w.req(2, "p")
	_check(w.answer(2) == "", "an expired seat frees the lock")
	w.close()

	for acked: bool in [true, false]:
		w = _world(1)
		w.place(1, "x")
		w.msg(1, "joined", "x")
		w.status(1, {"live": 7, "connected": 3})
		w.req(2, "p")
		if acked:
			w.msg(1, "seated", "p")
		w.advance(2.0)
		w.req(3, "q")
		_check(w.answer(3) == "busy", "a %s seat keeps its slot" % ("held" if acked else "unseating"))
		w.advance(35.0)
		w.req(4, "r")
		_check(w.count("seat", "r", 1) == 1, "an expired seat frees its slot")
		w.close()

	w = _world()
	id = w.place(1, "other")
	w.req(2, "p")
	w.advance(2.0)
	_check(w.answer(2) == "busy" and w.count("unseat", "p") == 1, "no ack in 2 s: busy and unseat")
	w.req(3, "p")
	_check(w.answer(3) == "try_again", "unseating keeps the lock")
	w.msg(id, "unseated", "p")
	w.req(4, "p")
	_check(w.answer(4) == "", "unseated frees it")
	w.advance(2.0)
	w.msg(id, "joined", "p")
	w.req(5, "p")
	_check(w.answer(5) == "in_raid", "joined while unseating becomes a run")
	w.close()

	w = _world()
	id = w.place(1, "other")
	w.req(2, "p")
	w.advance(37.0)
	w.req(3, "p")
	_check(w.answer(3) == "", "unseating ends with SEAT_HOLD")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.advance(30.0)
	w.d.link_closed(id)
	w.advance(10.0, [id])
	w.hello(id, {"ready": true, "seats": [{"player_id": "p", "ttl_left": 5.0}]})
	w.advance(11.0)
	w.req(2, "p")
	_check(w.answer(2) == "try_again", "a seat restored by a re-link is held ttl_left + 7 s")
	w.advance(1.0)
	w.req(3, "p")
	_check(w.answer(3) == "", "then freed")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.t += 100.0
	w.d.frame([["link_message", id, {"type": "status"}], ["link_message", id, {"type": "joined", "player_id": "p"}]],
			[[2, "p", A]])
	_check(w.answer(2) == "in_raid" and w.count("close") == 0, "a stalled director reads buffers first")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.msg(id, "joined", "p")
	w.place(2, "q")
	w.fake.running.clear()
	w.state.clear()
	w.d.tick()
	w.req(3, "p")
	w.req(4, "q")
	_check(w.answer(3) == "" and w.answer(4) == "", "a reaped child frees its seats and locks")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.msg(id, "joined", "p")
	w.msg(id, "finished")
	w.state.clear()
	w.d.link_closed(id)
	w.req(2, "p")
	_check(w.answer(2) == "", "a close after finished frees at once")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.msg(id, "joined", "p")
	w.msg(id, "finished")
	w.advance(4.0, [id])
	w.req(2, "p")
	_check(w.answer(2) == "", "a silent link after finished counts as the exit too")
	w.close()


# C1.3b
func test_ungranted() -> void:
	var w := _world()
	w.play_out(1, "x")
	w.msg(1, "joined", "p")
	w.req(2, "p")
	_check(w.answer(2) == "in_raid" and w.count("kick") == 0, "a free id locks there")
	w.status(1, {"live": 8, "connected": 8})
	w.place(3, "y")
	w.msg(2, "joined", "p")
	_check(w.count("kick", "p", 2) == 1, "locked elsewhere: kick")
	w.msg(1, "released", "p")
	w.req(4, "p")
	_check(w.answer(4) == "in_raid", "one release is not enough")
	w.msg(2, "released", "p")
	w.req(5, "p")
	_check(w.answer(5) == "", "both released")
	w.close()

	w = _world()
	w.play_out(1, "x")
	w.msg(1, "joined", "p")
	w.status(1, {"live": 8, "connected": 8})
	w.place(2, "y")
	w.msg(2, "joined", "p")
	w.msg(1, "released", "p")
	w.fake.running.erase(102)
	w.state.erase(2)
	w.d.tick()
	w.req(3, "p")
	_check(w.answer(3) == "", "one released, the other reaped")
	w.close()


## Instances 1 and 2 are up; "p" gets a seat in 1 (request 3, acked or not); then 2 re-links naming "p" as live.
func _breached(acked: bool) -> World:
	var w := _world()
	w.place(1, "x")
	w.msg(1, "joined", "x")
	w.status(1, {"live": 8, "connected": 8})
	w.place(2, "y")
	w.d.link_closed(2)
	w.status(1, {"live": 1, "connected": 1})
	w.req(3, "p")
	if acked:
		w.msg(1, "seated", "p")
	w.hello(2, {"ready": true, "live": ["p"]})
	w.status(2, {"live": 8, "connected": 8}) # full, so that only instance 1 is in play
	return w


## A director restarted over two running instances, which re-link with `first` and `second` in their hellos.
func _adopted(first: Dictionary, second: Dictionary) -> World:
	var dir := _dir()
	var old := World.new(dir)
	old.place(1, "a")
	old.status(1, {"live": 8, "connected": 8})
	old.place(2, "b")
	var ports := [old.port_of(1), old.port_of(2)]
	old.close()
	var w := World.new(dir)
	for i in 2:
		var h := {"id": i + 1, "port": ports[i], "pool": A, "ready": true, "time_left": 900.0}
		h.merge([first, second][i])
		_check(w.d.link_hello(h), "adopted instance %d" % (i + 1))
		w.state[i + 1] = {"time_left": 900.0}
	w.d.tick()
	return w


# C1.3b, L4: an id two instances name stays locked until each has released it or been forgotten.
func test_breach() -> void:
	for acked: bool in [true, false]:
		var how := "assigned" if acked else "waiting"
		for end: String in ["unseated", "seat_refused"]:
			var w := _breached(acked)
			_check(w.count("kick", "p", 2) == 1 and w.answer(3) == ("assigned" if acked else "try_again"),
					"%s seat breached: kick the newcomer" % how)
			w.msg(1, end, "p")
			w.req(4, "p")
			_check(w.answer(4) == "in_raid", "%s: %s from the seat holder does not free the run elsewhere" % [how, end])
			w.msg(2, "released", "p")
			w.req(5, "p")
			_check(w.answer(5) == "", "%s: %s then released frees" % [how, end])
			w.close()

		var w := _breached(acked)
		w.advance(37.0)
		w.req(4, "p")
		_check(w.answer(4) == "in_raid", "%s: the seat's expiry does not free the run elsewhere" % how)
		w.msg(2, "released", "p")
		w.req(5, "p")
		_check(w.answer(5) == "", "%s: expired seat and released free" % how)
		w.close()

		w = _breached(acked)
		w.msg(2, "released", "p")
		w.advance(36.0)
		w.req(4, "p")
		_check(w.answer(4) == "in_raid", "%s: an unused seat still holds the lock at 36 s" % how)
		w.advance(1.0)
		w.req(5, "p")
		_check(w.answer(5) == "", "%s: and only until SEAT_HOLD" % how)
		w.close()

		w = _breached(acked)
		w.d.link_closed(1)
		w.msg(2, "released", "p")
		w.advance(40.0, [1])
		w.req(4, "p")
		_check(w.answer(4) == "in_raid", "%s: a lost link keeps the seat holder" % how)
		w.close()

		for load: Array in [[6, 2, "live"], [1, 6, "connected"]]:
			w = _breached(acked)
			w.status(1, {"live": load[0], "connected": load[1]})
			w.msg(1, "joined", "p")
			_check(w.place(6, "q") == 1, "%s: room for one more" % how)
			var before := w.fake.launches.size()
			w.req(7, "r")
			_check(w.fake.launches.size() == before + 1, "%s: a late joined counts in %s" % [how, load[2]])
			w.msg(2, "released", "p")
			w.advance(37.0)
			w.req(8, "p")
			_check(w.answer(8) == "in_raid", "%s: a joined seat holder is not seat-only" % how)
			w.msg(1, "released", "p")
			w.status(1, {"live": 0, "connected": 0})
			w.req(9, "p")
			_check(w.answer(9) == "" and w.count("seat", "p", 1) == 1, "%s: and it is in the played set" % how)
			w.close()

	var w := _breached(true)
	w.status(1, {"live": 7, "connected": 3})
	w.req(6, "q")
	_check(w.fake.launches.size() == 3, "an unused seat in a breached lock keeps its slot")
	w.close()

	var seats := {"seats": [{"player_id": "p", "ttl_left": 10.0}]}
	w = _adopted(seats, {"live": ["p"]})
	_check(w.count("kick", "p", 2) == 1, "restart: seats[] then live[] kicks the second")
	w.msg(2, "released", "p")
	w.advance(16.0)
	w.req(1, "p")
	_check(w.answer(1) == "in_raid", "restart: the restored seat holds at 16 s")
	w.advance(1.0)
	w.req(2, "p")
	_check(w.answer(2) == "", "restart: and only for ttl_left + 7 s")
	w.close()

	w = _adopted(seats, {"live": ["p"]})
	w.msg(1, "joined", "p")
	w.msg(2, "released", "p")
	w.advance(17.0)
	w.req(1, "p")
	_check(w.answer(1) == "in_raid", "restart: a joined on the restored seat keeps the lock")
	w.close()

	w = _adopted({"live": ["p"]}, seats)
	w.msg(2, "unseated", "p")
	w.req(1, "p")
	_check(w.answer(1) == "in_raid", "a newcomer's seat ends, the run stays locked")
	w.msg(1, "released", "p")
	w.req(2, "p")
	_check(w.answer(2) != "in_raid", "and the newcomer is no longer named")
	w.close()

	w = _adopted({"live": ["p"]}, seats)
	w.msg(2, "joined", "p")
	_check(w.count("kick", "p", 2) == 2, "a join on a kicked newcomer's seat is kicked again")
	w.close()


func test_lost_retire_and_hung_child() -> void:
	var w := _world(1)
	w.play_out(1, "p")
	w.req(2, "p")
	w.advance(10.0)
	_check(w.answer(2) == "busy", "a lost retire ends busy")
	w.req(3, "q")
	_check(w.count("seat", "q", 1) == 1, "and the instance takes requests again")
	w.msg(1, "seated", "q")
	w.msg(1, "joined", "q")
	w.msg(1, "released", "q")
	w.status(1, {"live": 0, "connected": 0})
	w.req(4, "p")
	_check(w.count("retire") == 2, "and can be retired again")
	w.close()

	w = _world()
	w.place(1, "x")
	w.req(2, "p")
	w.msg(1, "released", "p")
	w.d.tick()
	w.msg(1, "seated", "p")
	_check(w.answer(2) == "assigned", "a released before the seat ack is ignored")
	w.close()

	w = _world()
	w.place(1, "p")
	w.msg(1, "finished")
	w.state.clear()
	w.d.link_closed(1)
	w.advance(69.0)
	_check(w.fake.kills.is_empty(), "a finished child has 70 s to exit")
	w.advance(1.0)
	_check(w.fake.kills == [101], "then the hung child is killed")
	w.advance(5.0)
	_check(w.fake.kills.size() == 1, "once")
	w.close()


# L4: after a breach, a reconnect goes to the instance that reported the hold.
func test_breach_reconnect() -> void:
	var w := _breached(true)
	w.msg(2, "held", "p", {"window_left": 60.0})
	w.req(10, "p")
	_check(w.answer(10) == "assigned" and w.port(10) == w.port_of(2), "reconnect goes to the holder")
	w.close()

	w = _world()
	w.place(1, "x")
	w.msg(1, "finished")
	w.state.clear()
	w.d.link_closed(1)
	var old_port: int = w.fake.launches[0]["port"]
	w.fake.first_port = old_port
	w.fake.last_port = old_port + 1
	w.fake._next_port = 0
	w.req(2, "q")
	_check(w.fake.launches[-1]["port"] != old_port, "a finished child that still runs keeps its port")
	w.close()


# L4: what the kicked instance reports says nothing about the run in the other.
func _kicked() -> World:
	var w := _world()
	w.play_out(1, "x")
	w.msg(1, "joined", "p")
	w.status(1, {"live": 8, "connected": 8})
	w.place(2, "y")
	w.msg(2, "joined", "p")
	w.status(2, {"live": 8, "connected": 8})
	return w


func test_breach_kicked_reports() -> void:
	var w := _kicked()
	w.msg(2, "settled", "p")
	w.msg(2, "released", "p")
	w.req(10, "p")
	_check(w.answer(10) == "in_raid", "the kicked one settling leaves the other run")
	w.msg(1, "held", "p", {"window_left": 60.0})
	w.req(11, "p")
	_check(w.answer(11) == "assigned" and w.port(11) == w.port_of(1), "and its hold still reconnects")
	w.msg(1, "settled", "p")
	w.req(12, "p")
	_check(w.answer(12) == "try_again", "then it settles: an open profile")
	w.close()

	w = _kicked()
	w.msg(1, "held", "p", {"window_left": 60.0})
	w.msg(2, "held", "p", {"window_left": 1.0})
	w.advance(2.0)
	w.req(10, "p")
	_check(w.answer(10) == "assigned" and w.port(10) == w.port_of(1), "the kicked one's hold replaces nothing")
	w.msg(2, "held", "p", {"window_left": 60.0})
	w.msg(2, "reattached", "p")
	w.req(11, "p")
	_check(w.answer(11) == "assigned", "nor does its reattach")
	w.close()

	w = _kicked()
	w.msg(1, "settled", "p")
	w.req(10, "p")
	_check(w.answer(10) == "in_raid", "one settled of two is still a run")
	w.msg(2, "released", "p")
	w.req(11, "p")
	_check(w.answer(11) == "try_again", "the live one gone, the settled one is an open profile")
	w.close()

	for second: Dictionary in [{"open": ["p"]}, {"live": ["p"]}]:
		w = _adopted({"live": ["p"]}, second)
		w.req(1, "p")
		_check(w.answer(1) == "in_raid", "restart: a second hello listing %s leaves the run" % second.keys()[0])
		w.msg(1, "held", "p", {"window_left": 60.0})
		w.req(2, "p")
		_check(w.answer(2) == "assigned" and w.port(2) == w.d._instances[1].port, "restart: and its hold reconnects")
		w.close()

	w = _adopted({"open": ["p"]}, {"held": [{"player_id": "p", "window_left": 60.0}]})
	w.req(1, "p")
	_check(w.answer(1) == "assigned" and w.port(1) == w.d._instances[2].port, "restart: open then held is the held run")
	w.msg(2, "settled", "p")
	w.req(2, "p")
	_check(w.answer(2) == "try_again", "restart: both settled")
	w.close()

	w = _world()
	w.place(1, "x")
	w.req(2, "q")
	w.msg(1, "seated", "q")
	w.status(1, {"live": 1, "connected": 1, "waiting": 6})
	w.msg(1, "joined", "q")
	w.req(3, "p")
	_check(w.fake.launches.size() == 1 and w.count("seat", "p", 1) == 1, "a joined peer is no longer waiting")
	w.close()


# C1.4, running director
func test_link_loss() -> void:
	var w := _world()
	var id := w.place(1, "p")
	w.msg(id, "joined", "p")
	w.advance(3.0, [id])
	_check(w.count("close") == 0, "not lost at 3 s")
	w.advance(1.0, [id])
	_check(w.count("close", "", id) == 1, "lost after 3 s")
	w.req(2, "p")
	_check(w.answer(2) == "in_raid", "locks hold after a loss")
	w.advance(51.0, [id])
	_check(w.hello(id, {"ready": true, "live": ["p"]}), "re-links")
	w.advance(69.0, [id])
	w.req(3, "p")
	_check(w.answer(3) == "in_raid" and w.fake.kills.is_empty(), "70 s count from the hello")
	w.advance(1.0, [id])
	_check(w.fake.kills.size() == 1, "a hung own child is killed once")
	w.advance(5.0, [id])
	w.req(4, "p")
	_check(w.answer(4) == "in_raid" and w.fake.kills.size() == 1, "locks free only on reap")
	_check(not w.hello(id), "no re-link after the kill")
	w.fake.running.clear()
	w.state.clear()
	w.d.tick()
	w.req(5, "p")
	_check(w.answer(5) == "" , "freed on reap")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.advance(4.0, [id])
	var closes := w.count("close")
	w.advance(51.0, [id])
	w.hello(id, {"ready": true})
	w.d.tick()
	_check(closes == 1 and w.count("close") == closes, "an accepted hello renews the link")
	w.close()

	w = _world()
	id = w.place(1, "p")
	w.msg(id, "joined", "p")
	w.d.link_closed(id)
	w.hello(id, {"ready": true})
	w.req(2, "p")
	_check(w.answer(2) != "in_raid", "a re-link hello without an id frees its lock")
	w.close()

	w = _world()
	w.place(1, "p")
	w.status(1, {"accepting": false})
	w.req(2, "q")
	_check(w.fake.launches.size() == 2, "an instance that is not accepting takes no new request")
	w.close()

	# Adopted instances are not the director's own children: a lost one is dropped, not killed.
	w = _adopted({}, {})
	w.msg(1, "joined", "p")
	w.msg(2, "joined", "p")
	w.msg(1, "released", "p")
	w.status(1, {"live": 8, "connected": 8})
	w.status(2, {"live": 8, "connected": 8})
	w.fake.first_port = 24601
	w.fake.last_port = 24602
	w.req(1, "q")
	_check(w.answer(1) == "busy" and w.fake.launches.is_empty(), "no port while both are registered")
	w.advance(69.0, [2])
	w.req(2, "p")
	_check(w.answer(2) == "in_raid", "locked until the lost instance is dropped")
	w.advance(1.0, [2])
	var ids: Array = w.d.registry.read()["instances"].map(func(e: Dictionary) -> int: return e["id"])
	_check(ids == [1] and w.fake.kills.is_empty(), "a lost non-own instance leaves the registry through tick")
	w.req(3, "p")
	_check(w.answer(3) != "in_raid", "ungranted join: freed by the drop")
	_check(w.fake.launches.size() == 1 and w.fake.launches[0]["port"] == 24602, "and its port is free again")
	w.close()


# C1.4, restart
func test_restart() -> void:
	var dir := _dir()
	var old := World.new(dir)
	old.place(1, "a")
	old.status(1, {"live": 8, "connected": 8})
	old.place(2, "b")
	_check(old.fake.registered_before_launch, "registry entry written before launch")
	var ports := [old.port_of(1), old.port_of(2)]
	old.close()

	var w := World.new(dir)
	w.req(1, "z")
	_check(w.answer(1) == "busy", "adoption window")
	var h := {"id": 1, "port": ports[0], "pool": A, "ready": true, "time_left": 900.0, "live": ["r"],
			"held": [{"player_id": "h", "window_left": 60.0}], "open": ["o"],
			"seats": [{"player_id": "s", "ttl_left": 10.0}], "played": ["gone"]}
	_check(w.d.link_hello(h), "adopted hello")
	w.state[1] = {"time_left": 900.0, "live": 3}
	_check(not w.d.link_hello({"id": 9, "port": ports[0], "pool": A}), "unregistered id refused")
	w.req(2, "h")
	_check(w.answer(2) == "assigned" and w.port(2) == ports[0], "reconnect during the window")
	w.req(3, "z")
	_check(w.answer(3) == "busy", "still busy with one missing")
	_check(w.d.link_hello({"id": 2, "port": ports[1], "pool": A, "ready": true, "time_left": 900.0}), "second")
	w.state[2] = {"time_left": 900.0, "live": 8, "connected": 8}
	w.d.tick()
	for c: Array in [[4, "s", "try_again"], [5, "o", "try_again"], [6, "r", "in_raid"]]:
		w.req(c[0], c[1])
		_check(w.answer(c[0]) == c[2], "restored %s is %s" % [c[1], c[2]])
	w.advance(16.0)
	w.req(7, "s")
	_check(w.answer(7) == "try_again", "seat held past ttl_left, inside the margin")
	w.msg(1, "joined", "s")
	_check(w.count("kick") == 0, "and a joined there is granted")
	w.advance(43.0)
	w.req(9, "h")
	_check(w.answer(9) == "assigned", "a restored held run at 59 of 60 s")
	w.advance(1.0)
	w.req(10, "h")
	_check(w.answer(10) == "in_raid", "not after its window_left")
	_check(w.fake.asked.is_empty() and w.fake.kills.is_empty(), "never touches a registry pid")
	w.req(8, "gone")
	w.up(3)
	_check(w.count("seat", "gone", 1) == 0 and w.count("seat", "gone", 3) == 1, "played set restored; ids continue")
	_check(w.fake.launches[-1]["id"] == 3, "instance ids continue after a restart")
	w.close()

	var w2 := World.new(dir)
	w2.advance(70.0)
	_check(w2.fake.kills.is_empty() and w2.fake.asked.is_empty(), "no kill or is_process_running for registry entries")
	_check(w2.d._slots() == 0 and not w2.d.link_hello(h), "not re-linked in time: dropped, hello refused")
	w2.req(1, "z")
	_check(w2.answer(1) == "", "serves after the window")
	w2.close()


# C1.4b
func test_registry_safety() -> void:
	var fresh := _dir()
	var w := World.new(fresh)
	w.req(1, "p")
	_check(w.answer(1) == "", "a first start serves at once")
	w.close()
	var empty := _dir()
	World.new(empty).close()
	w = World.new(empty)
	w.req(1, "p")
	_check(w.answer(1) == "", "a restart before any launch serves at once")
	w.close()

	for truncated: bool in [true, false]:
		var dir := _dir()
		var first := World.new(dir)
		first.close()
		var file := dir.path_join("instances.json")
		if truncated:
			FileAccess.open(file, FileAccess.WRITE).store_string("{\"next_id\": 3, \"inst")
		else:
			DirAccess.remove_absolute(file)
		FileAccess.open(dir.path_join("logs/instance_7.log"), FileAccess.WRITE).store_string("x")
		w = World.new(dir)
		w.req(1, "p")
		w.advance(69.0)
		w.req(2, "p")
		_check(w.answer(1) == "busy" and w.answer(2) == "busy", "unreadable registry holds the full window")
		w.advance(1.0)
		w.req(3, "p")
		_check(w.answer(3) == "" and w.fake.launches[-1]["id"] == 8, "then serves, past every logged id")
		w.close()

	var tmp_dir := _dir()
	var first := World.new(tmp_dir)
	first.place(1, "a")
	first.close()
	DirAccess.rename_absolute(tmp_dir.path_join("instances.json"), tmp_dir.path_join("instances.json.tmp"))
	var read := DirectorRegistry.new(tmp_dir).read()
	_check(read["state"] == DirectorRegistry.READABLE and read["instances"].size() == 1, "a leftover .tmp is read")
	var secret := FileAccess.get_file_as_string(tmp_dir.path_join("link_secret"))
	_check(secret.length() == 64 and DirectorRegistry.new(tmp_dir).ensure_secret() == secret, "secret created once")


func test_link_secret() -> void:
	var hex := RegEx.create_from_string("^[0-9a-f]{64}$")
	for damaged: String in ["", "abc", "z".repeat(64)]:
		var dir := _dir()
		var registry := DirectorRegistry.new(dir)
		FileAccess.open(registry.secret_path(), FileAccess.WRITE).store_string(damaged)
		var secret := registry.ensure_secret()
		_check(hex.search(secret) != null, "a damaged secret '%s' is replaced" % damaged.left(3))
		_check(FileAccess.get_file_as_string(registry.secret_path()) == secret, "and written")
		_check(not FileAccess.file_exists(registry.secret_path() + ".tmp"), "with no .tmp left")
		if OS.get_name() != "Windows":
			var mode := FileAccess.get_unix_permissions(registry.secret_path())
			_check(mode == FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER, "readable by its owner only")

	var dir := _dir()
	DirAccess.make_dir_recursive_absolute(dir.path_join("link_secret.tmp")) # the write cannot happen
	var w := World.new(dir)
	_check(w.error != "", "no secret: the director does not start")
	w.close()


func test_reused_pid() -> void:
	var launcher := ReusingLauncher.new()
	var pid := launcher.launch({})
	var deadline := Time.get_ticks_msec() + 60000
	while launcher.is_running(pid) and Time.get_ticks_msec() < deadline:
		OS.delay_msec(100)
	_check(launcher.exit_code(pid) == 0, "the first child with this pid exited")
	launcher.reuse = pid
	_check(launcher.launch({}) == pid and launcher.exit_code(pid) == -1, "a reused pid has not exited")


# C1.5
func test_open_instances() -> void:
	var w := _world()
	w.play_out(1, "a")
	w.status(1, {"time_left": 600.0})
	_check(w.place(2, "b") == 1, "an emptied instance takes the next request")
	w.msg(1, "finished")
	w.msg(1, "released", "b")
	w.req(3, "c")
	_check(w.fake.launches.size() == 2, "a finished instance is never seated again")
	w.close()


# C1.7
func test_full_server() -> void:
	var w := _world(1)
	w.place(1, "a")
	w.msg(1, "joined", "a")
	w.status(1, {"live": 8, "connected": 8})
	w.req(2, "b")
	_check(w.answer(2) == "busy" and w.d.full_refusals == 1, "busy comes from _refuse_full")
	w.close()


class QuitLauncher:
	extends LocalProcessLauncher
	var frames := 600

	func args_for(_spec: Dictionary) -> PackedStringArray:
		return PackedStringArray(["--headless", "--path", ProjectSettings.globalize_path("res://"), "--fixed-fps",
				"60", "--quit-after", str(frames)])


## The OS hands `reuse` out again.
class ReusingLauncher:
	extends QuitLauncher
	var reuse := -1

	func _spawn(args: PackedStringArray) -> int:
		return reuse if reuse > 0 else super(args)


# C1 scope: ports and the instance command line
func test_launcher_ports_and_args() -> void:
	var launcher := LocalProcessLauncher.new()
	launcher.first_port = 24601
	launcher.last_port = 24602
	_check(launcher.free_port([24601, 24602]) == -1, "no free port")
	var secret := DirectorRegistry.new(_dir()).ensure_secret()
	OS.set_environment("DERELICT_LINK_SECRET", secret)
	var args := " ".join(launcher.args_for({"id": 1, "port": 24601, "pool": A}))
	_check(secret.length() == 64 and not args.contains(secret), "no secret on the command line")
	OS.unset_environment("DERELICT_LINK_SECRET")


# C1.6
func test_real_processes() -> void:
	var launcher := QuitLauncher.new()
	var quitting := launcher.launch({})
	_check(quitting > 0 and launcher.is_running(quitting), "a real child runs")
	launcher.frames = 10000000
	var lasting := launcher.launch({})
	_check(lasting > 0 and launcher.is_running(lasting), "a second real child runs")
	launcher.kill(lasting)
	var deadline := Time.get_ticks_msec() + 60000
	while (launcher.is_running(quitting) or launcher.is_running(lasting)) and Time.get_ticks_msec() < deadline:
		OS.delay_msec(100)
	_check(not launcher.is_running(lasting), "the second child was killed")
	_check(not launcher.is_running(quitting), "the first child exited")
	_check(launcher.exit_code(quitting) == 0, "with its exit code")
	print("real child exit code %d" % launcher.exit_code(quitting))
	_check(not launcher.is_running(OS.get_process_id()), "a pid it did not start is never reported")
