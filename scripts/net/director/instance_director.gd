class_name InstanceDirector
extends RefCounted
## The raid director's logic (#799, plan 81 L1-L5 and L7; docs/design.md "Networking"): which raid instance a player
## goes to, its seat, the player's session lock, and the instances' lives. No network I/O: the front door and the
## instance link call in, and answers go out on the two signals. Time comes from `clock` (monotonic seconds).
##
## Each frame: every buffered link event first, then the timers, then front-door requests (see frame()), so a director
## that stalled reads a waiting `joined` or `status` before it releases a lock or declares a link lost.

## To a waiting front-door connection: {result: "assigned", host, port} or {result: "refused", code}.
signal reply(conn: int, msg: Dictionary)
## To a linked instance: {type: "seat"|"unseat"|"kick"|"retire", ...}; {type: "close"} means close its link.
signal send(instance_id: int, msg: Dictionary)

const LINK_TIMEOUT := 3.0
const STATUS_SLACK := 2.0
const READY_TIMEOUT := 20.0
const ACK_TIMEOUT := 2.0
const REQUEST_DEADLINE := 60.0
const RETIRE_TIMEOUT := 10.0
const END_MARGIN := 10.0
## How long an instance may go without the director before it ends without saving (L7); tests and debug hooks shorten it.
const ORPHAN_SEC := 60.0
const LAUNCH_TRIES := 2


class Instance:
	var id: int
	var pool: String
	var port := 0
	var pid := -1
	var own := false ## launched by this director run: the only kind it may check or kill
	var linked := false
	var lost := false ## was linked (or registered) and is not now: its locks are held
	var awaiting := false ## from the registry, not re-linked yet
	var ready := false
	var accepting := true
	var finished := false
	var retiring := false
	var dying := false
	var replaces := 0 ## a pending launch: the retiring instance whose slot it takes
	var retire_due := 0.0
	var refused: Array[int] = [] ## a pending launch: instances that would not retire for it
	var launched := 0.0
	var last_heard := 0.0
	var time_left := 0.0
	var live := 0
	var held := 0
	var connected := 0
	var waiting := 0
	var played := {}

	## Not `ready` yet: it takes reservations.
	func starting() -> bool:
		return replaces != 0 or (own and not ready and not lost and not dying)


var launcher: InstanceLauncher
var registry: DirectorRegistry
var clock := func() -> float: return Time.get_ticks_msec() / 1000.0
var host := "127.0.0.1"
var max_instances := 4
var pools := PackedStringArray()
var min_left := float(RaidInstances.MIN_JOIN_SECONDS)
var raid_duration := Raid.NORMAL_DURATION ## L1 ASSUMED_RAID_SEC: a starting instance's time left
var seat_ttl := 30.0
var orphan_sec := ORPHAN_SEC
var host_lock_port := 24589

var _instances := {} # id -> Instance, oldest first; a pending launch has a negative id
## player id -> {state, insts: Array, conn, expires, settled, held, seat_only}. `settled` (instance id -> true) and
## `held` (instance id -> window end) are what each named instance reported; the run is `open` once all have settled.
## `seat_only` (a breached lock only, L4):
## instance id -> [until, kick_on_join] for each named instance that holds nothing but an unused seat.
var _locks := {}
var _requests := {} # conn -> {player_id, pool, deadline, ack_due, tries, excluded}
var _next_id := 1
var _next_pending := -1
var _adopting := false
var _adopt_broken := false
var _adopt_until := 0.0
var _exiting: Array[Array] = [] # [instance id, pid, kill at, port] of finished own children still to be reaped
var _lock_server: TCPServer


func _init(p_launcher: InstanceLauncher, p_registry: DirectorRegistry) -> void:
	launcher = p_launcher
	registry = p_registry
	for d in Sector.docks():
		if d.kind == Sector.DERELICT:
			pools.append(String(d.id))


## Take the host lock and read the registry. Returns "" or why the director must not start (exit 1).
func start() -> String:
	var needed := min_left + seat_ttl + STATUS_SLACK + READY_TIMEOUT
	if raid_duration < needed:
		return "a raid of %d s is shorter than the %d s a fresh instance needs to be seated" % [raid_duration, needed]
	_lock_server = TCPServer.new()
	if _lock_server.listen(host_lock_port, "127.0.0.1") != OK:
		_lock_server = null
		return "another director holds the host lock on port %d" % host_lock_port
	var saved := registry.read()
	_next_id = saved["next_id"]
	var now: float = clock.call()
	_adopt_until = now + _adopt_sec()
	if saved["state"] == DirectorRegistry.FRESH:
		# The registry first: a restart before any launch then finds both files and serves at once.
		_save()
	elif saved["state"] == DirectorRegistry.BROKEN:
		_adopting = true
		_adopt_broken = true
		print("NET: registry unreadable; waiting %d s" % _adopt_sec())
	else:
		for e: Dictionary in saved["instances"]:
			var inst := Instance.new()
			inst.id = e["id"]
			inst.port = e["port"]
			inst.pool = e["pool"]
			inst.pid = e["pid"]
			inst.launched = e["launched"]
			inst.lost = true
			inst.awaiting = true
			_instances[inst.id] = inst
		_adopting = not _instances.is_empty()
	if registry.ensure_secret() == "":
		stop()
		return "cannot write the link secret in %s" % registry.dir
	return ""


func stop() -> void:
	if _lock_server != null:
		_lock_server.stop()
		_lock_server = null


## One director frame in the required order. `link_events` are [method name, args...] of the link_* methods;
## `requests` are [conn, player_id, pool].
func frame(link_events: Array = [], requests: Array = []) -> void:
	for e: Array in link_events:
		callv(e[0], e.slice(1))
	tick()
	for r: Array in requests:
		request(r[0], r[1], r[2])


# --- Front door ----------------------------------------------------------------------------------------------------

## A validated login asks for a raid of `pool`. One answer follows on `reply`, now or later. `arrived` is when the
## request reached the front door, on `clock` (before its login check); the 60 s deadline counts from it.
func request(conn: int, player_id: String, pool: String, arrived := -1.0) -> void:
	if _requests.has(conn):
		return
	var deadline: float = (arrived if arrived >= 0.0 else clock.call()) + REQUEST_DEADLINE
	if clock.call() >= deadline:
		_refuse(conn, player_id, "busy")
		return
	if not pools.has(pool):
		_refuse(conn, player_id, "unknown_derelict")
		return
	var lock: Dictionary = _locks.get(player_id, {})
	if not lock.is_empty() and lock["state"] == "run":
		var inst := _holder(lock, pool)
		if inst != null:
			print("NET: returned %s to instance %d" % [player_id, inst.id])
			reply.emit(conn, {"result": "assigned", "host": host, "port": inst.port})
		else:
			_refuse(conn, player_id, "busy" if _adopting else "in_raid")
		return
	if _adopting:
		_refuse(conn, player_id, "busy")
		return
	if not lock.is_empty():
		_refuse(conn, player_id, "try_again")
		return
	_locks[player_id] = _lock("requested", [], conn)
	_requests[conn] = {"player_id": player_id, "pool": pool, "deadline": deadline,
			"ack_due": 0.0, "tries": 0, "excluded": []}
	_place(conn)


## The waiting connection closed.
func cancel(conn: int) -> void:
	if _requests.has(conn):
		_end_request(conn)


# --- Instance link -------------------------------------------------------------------------------------------------

## The first message on a link (the link layer has already checked the secret and version). False: refuse and close.
func link_hello(hello: Dictionary) -> bool:
	var inst: Instance = _instances.get(int(hello.get("id", 0)))
	if inst == null or inst.replaces != 0 or inst.finished or inst.dying or inst.port != int(hello.get("port", 0)) \
			or inst.pool != str(hello.get("pool", "")):
		return false
	var rejoined := inst.lost
	inst.linked = true
	inst.lost = false
	inst.awaiting = false
	print("NET: instance %d %s" % [inst.id, "re-linked" if rejoined else "linked"])
	_read_status(inst, hello)
	for id: Variant in hello.get("played", []):
		inst.played[str(id)] = true
	_restore_locks(inst, hello)
	_save()
	if bool(hello.get("ready", false)):
		_on_ready(inst)
	return true


func link_message(instance_id: int, msg: Dictionary) -> void:
	var inst: Instance = _instances.get(instance_id)
	if inst == null or not inst.linked:
		return
	var id := str(msg.get("player_id", ""))
	var lock: Dictionary = _locks.get(id, {})
	var mine: bool = not lock.is_empty() and lock["insts"].has(instance_id)
	match str(msg.get("type", "")):
		"ready":
			_read_status(inst, msg)
			_on_ready(inst)
		"status":
			_read_status(inst, msg)
		"seated":
			if mine and lock["state"] == "seat" and lock["conn"] >= 0:
				_assign(lock["conn"], inst)
		"seat_refused":
			if mine and (lock["state"] == "seat" or lock["state"] == "unseating"):
				_seat_refused(id, lock, instance_id)
			elif mine and lock["seat_only"].has(instance_id):
				_drop_from_lock(id, instance_id)
		"unseated":
			if mine and lock["state"] == "unseating":
				_locks.erase(id)
			elif mine and lock["seat_only"].has(instance_id):
				_drop_from_lock(id, instance_id)
		"joined":
			_joined(inst, id)
		"held":
			if mine and lock["state"] == "run":
				lock["held"][instance_id] = clock.call() + float(msg.get("window_left", 0.0))
		"reattached":
			if mine:
				lock["held"].erase(instance_id)
		"settled":
			if mine and lock["state"] == "run":
				lock["settled"][instance_id] = true
				lock["held"].erase(instance_id)
				_settle(lock)
		"released":
			# A lock still waiting for its seat ack (conn >= 0) has no profile to release.
			if mine and lock["state"] != "requested" and lock["conn"] < 0:
				_drop_from_lock(id, instance_id)
		"retire_refused":
			if inst.retiring:
				_retire_failed(inst)
		"finished":
			inst.finished = true


func link_closed(instance_id: int) -> void:
	var inst: Instance = _instances.get(instance_id)
	if inst == null or not inst.linked:
		return
	inst.linked = false
	if inst.finished:
		# Counts as the instance's exit; an own child is still reaped by pid.
		if inst.own:
			_exiting.append([inst.id, inst.pid, clock.call() + _adopt_sec(), inst.port])
		_remove(inst)
	else:
		inst.lost = true


# --- Timers --------------------------------------------------------------------------------------------------------

func tick() -> void:
	var now: float = clock.call()
	for child: Array in _exiting.duplicate():
		if not launcher.is_running(child[1]):
			print("NET: instance %d exited code %d" % [child[0], launcher.exit_code(child[1])])
			_exiting.erase(child)
		elif now >= child[2]:
			child[2] = INF
			launcher.kill(child[1]) # finished and closed its link, but hangs
	for inst: Instance in _instances.values():
		if not _instances.has(inst.id) or inst.replaces != 0:
			continue
		if inst.own and not launcher.is_running(inst.pid):
			print("NET: instance %d exited code %d" % [inst.id, launcher.exit_code(inst.pid)])
			_remove(inst)
			continue
		if inst.linked and now - inst.last_heard > LINK_TIMEOUT:
			send.emit(inst.id, {"type": "close"})
			link_closed(inst.id) # after `finished` this is the instance's exit
			if not _instances.has(inst.id):
				continue
		if inst.lost and not inst.awaiting and not inst.dying and now >= inst.last_heard + _adopt_sec():
			if inst.own:
				# Hung: it missed its own orphan end. Only the reap frees its locks, slot and port.
				inst.dying = true
				launcher.kill(inst.pid)
			else:
				_drop(inst)
		elif inst.own and not inst.ready and not inst.dying and now - inst.launched >= READY_TIMEOUT:
			inst.dying = true
			for conn: int in _waiting_on(inst.id):
				_end_request(conn, "busy")
			launcher.kill(inst.pid)
		if inst.retiring and now >= inst.retire_due:
			_retire_failed(inst)
	for conn: int in _requests.keys():
		var req: Dictionary = _requests[conn]
		var lock: Dictionary = _locks[req["player_id"]]
		if now >= req["deadline"] or (lock["state"] == "seat" and now >= req["ack_due"]):
			_end_request(conn, "busy")
	for id: String in _locks.keys():
		var lock: Dictionary = _locks[id]
		if (lock["state"] == "seat" or lock["state"] == "unseating") and lock["conn"] < 0 and now >= lock["expires"]:
			var inst: Instance = _instances.get(lock["insts"][0])
			if inst == null or inst.linked: # a lost link keeps every lock (L7)
				_locks.erase(id)
	for id: String in _locks.keys():
		var seat_only: Dictionary = _locks[id]["seat_only"]
		for instance_id: int in seat_only.keys():
			var inst: Instance = _instances.get(instance_id)
			if now >= seat_only[instance_id][0] and inst != null and inst.linked:
				_drop_from_lock(id, instance_id)
	if _adopting:
		_check_adoption(now)


# --- Placing -------------------------------------------------------------------------------------------------------

func _lock(state: String, insts: Array, conn: int) -> Dictionary:
	return {"state": state, "insts": insts, "conn": conn, "expires": 0.0, "settled": {}, "held": {}, "seat_only": {}}


func _adopt_sec() -> float:
	return orphan_sec + END_MARGIN


func _seats(instance_id: int) -> int:
	var n := 0
	for lock: Dictionary in _locks.values():
		if lock["seat_only"].has(instance_id) \
				or (lock["insts"].has(instance_id) and lock["state"] in ["requested", "seat", "unseating"]):
			n += 1
	return n


func _waiting_on(instance_id: int) -> Array:
	var conns := []
	for conn: int in _requests:
		var lock: Dictionary = _locks[_requests[conn]["player_id"]]
		if lock["state"] == "requested" and lock["insts"].has(instance_id):
			conns.append(conn)
	return conns


func _eligible(req: Dictionary) -> Instance:
	var found: Array[Instance] = []
	var rows := []
	for inst: Instance in _instances.values():
		var starting := inst.starting()
		if inst.pool != req["pool"] or inst.finished or inst.retiring or inst.dying \
				or not (starting or (inst.linked and inst.ready and inst.accepting)) \
				or inst.played.has(req["player_id"]) or req["excluded"].has(inst.id):
			continue
		var seats := _seats(inst.id)
		found.append(inst)
		rows.append({"players": inst.live + seats, "seconds_left": raid_duration if starting else inst.time_left,
				"peers": inst.connected + inst.held + maxi(inst.waiting, seats)})
	var i := RaidInstances.pick(rows, min_left + seat_ttl + STATUS_SLACK)
	return null if i < 0 else found[i]


## Instances holding a slot (a pending launch does not until the retiring one is gone).
func _slots() -> int:
	return _instances.values().filter(func(i: Instance) -> bool: return i.replaces == 0).size()


func _place(conn: int) -> void:
	var req: Dictionary = _requests[conn]
	var lock: Dictionary = _locks[req["player_id"]]
	lock["state"] = "requested"
	lock["insts"] = []
	var inst := _eligible(req)
	if inst == null and _slots() < max_instances:
		inst = Instance.new()
		inst.pool = req["pool"]
		if not _launch(inst):
			inst = null
	elif inst == null:
		var idle := _idle_instance()
		if idle != null:
			inst = Instance.new()
			inst.id = _next_pending
			_next_pending -= 1
			inst.pool = req["pool"]
			inst.replaces = idle.id
			_instances[inst.id] = inst
			_retire(idle)
	if inst == null:
		_refuse_full(conn)
		return
	lock["insts"] = [inst.id]
	if inst.linked and inst.ready:
		_send_seat(conn, inst)


## Every instance is running and none can take the player (#768: the one place that answers a full server).
func _refuse_full(conn: int) -> void:
	_end_request(conn, "busy")


func _launch(inst: Instance) -> bool:
	var used := _instances.values().map(func(i: Instance) -> int: return i.port)
	# A finished child that has not exited may still hold its port.
	used.append_array(_exiting.map(func(child: Array) -> int: return child[3]))
	var port := launcher.free_port(used)
	if port < 0:
		return false
	inst.id = _next_id
	_next_id += 1
	inst.port = port
	inst.own = true
	inst.launched = clock.call()
	inst.last_heard = inst.launched
	_instances[inst.id] = inst
	# Before the process exists, so a director crash cannot leave an unregistered child.
	if not _save():
		_instances.erase(inst.id)
		return false
	inst.pid = launcher.launch({"id": inst.id, "port": port, "pool": inst.pool})
	_save()
	print("NET: instance %d launched pid %d port %d pool %s" % [inst.id, inst.pid, port, inst.pool])
	return true


func _send_seat(conn: int, inst: Instance) -> void:
	var req: Dictionary = _requests[conn]
	var lock: Dictionary = _locks[req["player_id"]]
	var now: float = clock.call()
	lock["state"] = "seat"
	lock["insts"] = [inst.id]
	lock["expires"] = now + seat_ttl + 2.0 * LINK_TIMEOUT + 1.0 # SEAT_HOLD, from sending
	req["ack_due"] = now + ACK_TIMEOUT
	send.emit(inst.id, {"type": "seat", "player_id": req["player_id"], "ttl": seat_ttl})


func _on_ready(inst: Instance) -> void:
	inst.ready = true
	for conn: int in _waiting_on(inst.id):
		_send_seat(conn, inst)


func _assign(conn: int, inst: Instance) -> void:
	var id: String = _requests[conn]["player_id"]
	_locks[id]["conn"] = -1
	_requests.erase(conn)
	print("NET: assigned %s to instance %d" % [id, inst.id])
	reply.emit(conn, {"result": "assigned", "host": host, "port": inst.port})


func _refuse(conn: int, player_id: String, code: String) -> void:
	print("NET: refused %s %s" % [player_id if player_id != "" else "-", code])
	reply.emit(conn, {"result": "refused", "code": code})


## A request that ends without a seat for its client: refused with `code`, or cancelled (""). A lock with no seat sent
## is freed at once; a sent seat is unseated and its slot and lock kept (L5).
func _end_request(conn: int, code: String = "") -> void:
	var id: String = _requests[conn]["player_id"]
	var lock: Dictionary = _locks[id]
	_requests.erase(conn)
	lock["conn"] = -1
	if lock["state"] == "requested":
		_locks.erase(id)
	elif lock["state"] == "seat":
		lock["state"] = "unseating"
		send.emit(lock["insts"][0], {"type": "unseat", "player_id": id})
	if code != "":
		_refuse(conn, id, code)


func _seat_refused(id: String, lock: Dictionary, instance_id: int) -> void:
	var conn: int = lock["conn"]
	if conn < 0:
		_locks.erase(id)
		return
	_requests[conn]["excluded"].append(instance_id)
	_place(conn)


# --- Locks ---------------------------------------------------------------------------------------------------------

func _joined(inst: Instance, id: String) -> void:
	var lock: Dictionary = _locks.get(id, {})
	var named: bool = not lock.is_empty() and lock["insts"].has(inst.id)
	var spare: Array = lock["seat_only"].get(inst.id, []) if named else []
	if named and spare.is_empty() and lock["state"] in ["run", "open"]:
		return
	var granted: bool = named and lock["state"] != "requested"
	inst.played[id] = true
	inst.waiting = maxi(inst.waiting - 1, 0)
	inst.live += 1
	inst.connected += 1
	if granted:
		lock["seat_only"].erase(inst.id)
		lock["settled"].erase(inst.id)
		if lock["conn"] >= 0:
			_assign(lock["conn"], inst)
		lock["state"] = "run"
		if not spare.is_empty() and spare[1]:
			send.emit(inst.id, {"type": "kick", "player_id": id}) # told before it had a peer to drop
		return
	if not lock.is_empty() and lock["state"] == "requested":
		_end_request(lock["conn"], "try_again")
		lock = {}
	if lock.is_empty():
		print("NET: ERROR ungranted join")
		_locks[id] = _lock("run", [inst.id], -1)
		return
	_breach(inst, id, lock)


## `inst` names an id that is locked to another instance. The design rules this out; contain it (L4): the id is a run
## naming both, freed once each has released it or been forgotten.
func _breach(inst: Instance, id: String, lock: Dictionary) -> void:
	print("NET: ERROR ungranted join")
	var unused: bool = lock["state"] in ["seat", "unseating"]
	if lock["conn"] >= 0:
		_end_request(lock["conn"], "try_again")
	if unused:
		for other: int in lock["insts"]:
			lock["seat_only"][other] = [lock["expires"], false]
	if lock["state"] == "open":
		for other: int in lock["insts"]:
			lock["settled"][other] = true
	lock["state"] = "run"
	lock["insts"].append(inst.id)
	send.emit(inst.id, {"type": "kick", "player_id": id})


func _drop_from_lock(id: String, instance_id: int) -> void:
	var lock: Dictionary = _locks[id]
	lock["insts"].erase(instance_id)
	lock["seat_only"].erase(instance_id)
	lock["settled"].erase(instance_id)
	lock["held"].erase(instance_id)
	if lock["insts"].is_empty():
		_locks.erase(id)
	else:
		_settle(lock)


## A run is an open profile once every instance that had it has settled it (L4). Seat-only instances have no run.
func _settle(lock: Dictionary) -> void:
	if lock["state"] != "run":
		return
	var runs: Array = lock["insts"].filter(func(i: int) -> bool: return not lock["seat_only"].has(i))
	if not runs.is_empty() and runs.all(func(i: int) -> bool: return lock["settled"].has(i)):
		lock["state"] = "open"


## The instance of `pool` that holds this run for a reconnect, or null. The first named wins: a kicked one comes later.
func _holder(lock: Dictionary, pool: String) -> Instance:
	for id: int in lock["insts"]:
		var inst: Instance = _instances.get(id)
		if inst != null and inst.pool == pool and inst.linked and lock["held"].get(id, 0.0) > clock.call():
			return inst
	return null


## Rebuild this instance's locks from its hello (L6, L7).
func _restore_locks(inst: Instance, hello: Dictionary) -> void:
	var now: float = clock.call()
	var wanted := {} # player id -> [state, expires, held_until]
	for s: Dictionary in hello.get("seats", []):
		wanted[str(s["player_id"])] = ["seat", now + float(s["ttl_left"]) + 2.0 * LINK_TIMEOUT + 1.0, 0.0]
	for id: Variant in hello.get("open", []):
		wanted[str(id)] = ["open", 0.0, 0.0]
	for id: Variant in hello.get("live", []):
		wanted[str(id)] = ["run", 0.0, 0.0]
	for h: Dictionary in hello.get("held", []):
		wanted[str(h["player_id"])] = ["run", 0.0, now + float(h["window_left"])]
	for id: String in _locks.keys():
		var lock: Dictionary = _locks[id]
		if lock["insts"].has(inst.id) and lock["state"] in ["run", "open"] and not wanted.has(id):
			_drop_from_lock(id, inst.id) # released while the link was down
	for id: String in wanted:
		var state: String = wanted[id][0]
		var lock: Dictionary = _locks.get(id, {})
		if state != "seat":
			inst.played[id] = true
		if not lock.is_empty() and not lock["insts"].has(inst.id):
			if lock["state"] == "requested":
				_end_request(lock["conn"], "try_again")
				lock = {}
			else:
				_breach(inst, id, lock)
				if state == "seat":
					lock["seat_only"][inst.id] = [wanted[id][1], true]
				else:
					_restore_report(lock, inst.id, state, wanted[id][2])
				continue
		if lock.is_empty():
			lock = _lock(state, [inst.id], -1)
			lock["expires"] = wanted[id][1]
			_locks[id] = lock
		elif state == "seat":
			# The instance still holds it: give it L7's margin again from this hello.
			if lock["state"] in ["seat", "unseating"]:
				lock["expires"] = maxf(lock["expires"], wanted[id][1])
			elif lock["seat_only"].has(inst.id):
				lock["seat_only"][inst.id][0] = maxf(lock["seat_only"][inst.id][0], wanted[id][1])
		else:
			lock["seat_only"].erase(inst.id)
			if lock["conn"] >= 0:
				_assign(lock["conn"], inst)
			lock["state"] = "run"
		if state != "seat":
			_restore_report(lock, inst.id, state, wanted[id][2])
	inst.live = wanted.values().filter(func(w: Array) -> bool: return w[0] == "run").size()


## What one instance's hello says of a run or open profile; other instances' reports stand.
func _restore_report(lock: Dictionary, instance_id: int, state: String, held_until: float) -> void:
	if state == "open":
		lock["settled"][instance_id] = true
	else:
		lock["settled"].erase(instance_id)
	if held_until > 0.0:
		lock["held"][instance_id] = held_until
	else:
		lock["held"].erase(instance_id)
	_settle(lock)


# --- Instances -----------------------------------------------------------------------------------------------------

func _read_status(inst: Instance, msg: Dictionary) -> void:
	inst.last_heard = clock.call()
	inst.time_left = float(msg.get("time_left", inst.time_left))
	inst.live = int(msg.get("live", inst.live) if not msg.get("live") is Array else msg["live"].size())
	inst.held = int(msg.get("held", inst.held) if not msg.get("held") is Array else msg["held"].size())
	inst.connected = int(msg.get("connected", inst.connected))
	inst.waiting = int(msg.get("waiting", inst.waiting))
	inst.accepting = bool(msg.get("accepting", inst.accepting))


## The idle instance with the least time left, or null. `skip` holds ids that already refused.
func _idle_instance(skip: Array[int] = []) -> Instance:
	var best: Instance = null
	for inst: Instance in _instances.values():
		if inst.replaces != 0 or not inst.linked or not inst.ready or inst.retiring or inst.finished or inst.dying \
				or inst.live > 0 or skip.has(inst.id) \
				or _locks.values().any(func(l: Dictionary) -> bool: return l["insts"].has(inst.id)):
			continue
		if best == null or inst.time_left < best.time_left:
			best = inst
	return best


func _retire(inst: Instance) -> void:
	inst.retiring = true
	inst.retire_due = clock.call() + RETIRE_TIMEOUT
	send.emit(inst.id, {"type": "retire"})


## Move the waiting launch to the next idle instance, or end its reservations in `busy`.
func _retire_failed(inst: Instance) -> void:
	inst.retiring = false # refused or lost: it takes requests and can be asked again
	for pending: Instance in _instances.values():
		if pending.replaces != inst.id:
			continue
		pending.refused.append(inst.id)
		var next := _idle_instance(pending.refused)
		if next != null:
			pending.replaces = next.id
			_retire(next)
		else:
			_instances.erase(pending.id)
			for conn: int in _waiting_on(pending.id):
				_refuse_full(conn)


func _drop(inst: Instance) -> void:
	print("NET: instance %d dropped" % inst.id)
	_remove(inst)


## Forget an instance: free its locks, slot and port, launch whatever waited for the slot, place its requests again.
func _remove(inst: Instance) -> void:
	_instances.erase(inst.id)
	var again := _waiting_on(inst.id)
	for id: String in _locks.keys():
		var lock: Dictionary = _locks[id]
		if not lock["insts"].has(inst.id) or lock["state"] == "requested":
			continue
		if lock["conn"] >= 0: # a seat still waiting for its ack
			lock["state"] = "requested"
			again.append(lock["conn"])
		else:
			_drop_from_lock(id, inst.id)
	_save()
	for pending: Instance in _instances.values():
		if pending.replaces == inst.id:
			_launch_pending(pending)
	for conn: int in again:
		if not _requests.has(conn):
			continue
		if inst.own and not inst.ready:
			_requests[conn]["tries"] += 1
		if _requests[conn]["tries"] >= LAUNCH_TRIES:
			_locks[_requests[conn]["player_id"]]["state"] = "requested"
			_end_request(conn, "busy")
		else:
			_place(conn)


func _launch_pending(pending: Instance) -> void:
	var conns := _waiting_on(pending.id)
	_instances.erase(pending.id)
	pending.replaces = 0
	if not _launch(pending):
		for conn: int in conns:
			_end_request(conn, "busy")
		return
	for conn: int in conns:
		_locks[_requests[conn]["player_id"]]["insts"] = [pending.id]


func _check_adoption(now: float) -> void:
	var missing := _instances.values().filter(func(i: Instance) -> bool: return i.awaiting)
	if now < _adopt_until and (_adopt_broken or not missing.is_empty()):
		return
	_adopting = false
	for inst: Instance in missing:
		_drop(inst)
	_save()


func _save() -> bool:
	if _adopting and _adopt_broken:
		return true # an unreadable registry stays unreadable until the window has passed
	var entries := []
	for inst: Instance in _instances.values():
		if inst.replaces == 0:
			entries.append({"id": inst.id, "port": inst.port, "pool": inst.pool, "launched": inst.launched,
					"pid": inst.pid})
	return registry.write(_next_id, entries)
