class_name NetInstance
extends RefCounted
## A raid server the director runs (#800, plan 81 L4-L7, L12; design.md "Director-mode admission"): NetRaid's side of
## the instance link. It holds the seats, admits only a seated first join, reports who joined, settled and left, drops
## settled peers, ends the open instance, and gates every profile save on the link (the orphan end). NetRaid has one
## only with --director-link; an unlinked server has none and behaves as before.
##
## Saves after the gate has been shut (P1): nothing plain is written until the pouch pass has put every file's pouch
## right (losers first, a run whose result is waiting included); only then the deferred profiles are saved, and only
## then their RESULT, `settled`, close and `released` go out.

const STATUS_SEC := 1.0
## L4: the longest a settled peer with a full stash stays connected after its RESULT.
const RECONCILE_MAX_SEC := 180.0

var raid: NetRaid
var link: InstanceLink
var reconcile_max_sec := RECONCILE_MAX_SEC ## tests shorten it
var _id: int
var _port: int
var _pool: String
var _min_left: float
var _seats := {} # player id -> end, on the link's clock
var _kicked := {} # entity id -> true: never reattached here
var _unpublished := {} # entity id -> [RaidStats, loss record]: a result waiting for its save
var _settled := {} # entity id -> [RESULT sent at, nothing pending since (-1 while pending)]
var _behind := true # the gate has been shut: the files are not put right yet
var _filing := false # the pouch pass is running
var _status := {} # the last status sent, without its clock
var _status_at := 0.0
var _ended := false


func _init(p_raid: NetRaid, port: int, config: Dictionary) -> void:
	raid = p_raid
	_port = port
	_id = int(config.instance_id)
	_pool = str(config.instance_pool)
	_min_left = float(config.instance_min_left)
	var orphan := InstanceDirector.ORPHAN_SEC
	if OS.is_debug_build() and float(config.get("orphan_sec", 0.0)) > 0.0:
		orphan = float(config.orphan_sec)
	link = InstanceLink.new(int(config.director_link), OS.get_environment(DirectorLink.SECRET_ENV), orphan)
	link.hello = _hello
	link.on_latch = _latch
	link.message.connect(_on_message)


## Each server physics frame, before anything can save.
func tick() -> void:
	link.tick()
	if link.latched:
		_end_orphaned()
		return
	if not link.gate_open():
		_behind = true
	var now := link.now()
	for id: String in _seats.keys():
		if now >= _seats[id]:
			_seats.erase(id)
	_drop_settled(now)
	_send_status(now)


func close() -> void:
	link.close()


## The save gate of every profile this server opens (Profile.save_gate).
func may_save() -> bool:
	if not link.gate_open():
		_behind = true
		return false
	return _filing or not _behind


# --- admission ----------------------------------------------------------------

## The reject code for a first join by `player_id` ("" = admit). Asked before its profile is opened.
func refusal(player_id: String) -> String:
	if not may_save() or not link.up() or not _seats.has(player_id) or link.now() >= _seats[player_id]:
		return "no_seat"
	var live := 0
	for p: NetServer.Peer in raid.server.peers.values():
		if _live(p):
			live += 1
	return "full" if live >= RaidInstances.CAPACITY else ""


func joined(player_id: String) -> void:
	_seats.erase(player_id)
	print("NET: player %s joined" % player_id)
	_report("joined", player_id)


## A held avatar needs no seat and no link, but nothing once the save gate is latched.
func refuses_reattach() -> bool:
	link.gate_open()
	return link.latched


func was_kicked(entity: int) -> bool:
	return _kicked.has(entity)


func peer_held(p: NetServer.Peer) -> void:
	if not _kicked.has(p.id) and p.player_id != "":
		link.send({"type": "held", "player_id": p.player_id, "window_left": _window_left(p)})


func peer_reattached(p: NetServer.Peer) -> void:
	_report("reattached", p.player_id)


## The peer is gone and its profile closed.
func peer_closed(entity: int, player_id: String) -> void:
	_kicked.erase(entity)
	_settled.erase(entity)
	_unpublished.erase(entity)
	_report("released", player_id)


# --- results and saves --------------------------------------------------------

## Taken before `p`'s result is applied: [its profile as a death right now would leave the file, the pouch rows of it],
## for the pouch pass to write if the result cannot be saved.
func before_result(p: NetServer.Peer) -> Array:
	if p.profile == null or not p.in_raid:
		return []
	var copy := Profile.from_dict(p.profile.to_dict().duplicate(true))
	if copy == null:
		return []
	copy.path = p.profile.path
	copy.volatile = p.profile.volatile
	copy.save_gate = may_save
	return [copy, raid._death_pouch_rows(p)]


## [profile, pouch rows] of a run whose result is waiting, or [].
func loss_record(entity: int) -> Array:
	return _unpublished[entity][1] if _unpublished.has(entity) else []


## Run over and applied: publish it, or hold it until its profile is saved.
func settle(p: NetServer.Peer, stats: RaidStats, record: Array) -> void:
	if p.profile != null and (p.profile.dirty or not may_save()):
		_unpublished[p.id] = [stats, record]
	else:
		_publish(p, stats)


## Whether `p` must stay, profile open, for a save that has not happened.
func holds(p: NetServer.Peer) -> bool:
	return _unpublished.has(p.id) or (p.profile != null and p.profile.dirty)


## In the place of NetRaid's pouch pass: nothing while the gate is shut; else the pass, and once every file in it is
## written, the deferred profiles and what waited for them. A failed save leaves the rest for the next tick.
func save_deferred() -> void:
	if not link.gate_open():
		_behind = true
		return
	_filing = true
	var filed := raid._save_pouches()
	_filing = false
	_behind = not filed # behind: no plain save either, until the pass is through
	if not filed:
		return
	for p: NetServer.Peer in raid.server.peers.values():
		if p.in_raid or not holds(p):
			continue
		if p.profile.dirty and not p.profile.save():
			continue
		raid.push_profile(p.id)
		if _unpublished.has(p.id):
			_publish(p, _unpublished[p.id][0])
		elif p.disconnected:
			raid._close_peer(p)


func _publish(p: NetServer.Peer, stats: RaidStats) -> void:
	_unpublished.erase(p.id)
	raid._send(p.id, &"result", NetEvent.result(raid.server.tick, stats))
	_report("settled", p.player_id)
	_settled[p.id] = [link.now(), -1.0]
	if p.disconnected:
		raid._close_peer(p)


## L4: a settled peer still connected is dropped RESULT_GRACE_SEC after its RESULT, or after its last stash-full choice,
## and at the latest RECONCILE_MAX_SEC after its RESULT.
func _drop_settled(now: float) -> void:
	for entity: int in _settled.keys():
		var p: NetServer.Peer = raid.server.peers.get(entity)
		if p == null:
			_settled.erase(entity)
			continue
		if holds(p):
			continue
		var at: Array = _settled[entity]
		if p.profile != null and p.profile.overflow_pending:
			at[1] = -1.0
		elif at[1] < 0.0:
			at[1] = now
		if now >= at[0] + reconcile_max_sec or (at[1] >= 0.0 and now >= at[1] + NetRaid.RESULT_GRACE_SEC):
			_settled.erase(entity)
			raid.drop_peer(p)


# --- the end ------------------------------------------------------------------

## L12: no live run, no open profile, no unexpired seat.
func _idle() -> bool:
	for p: NetServer.Peer in raid.server.peers.values():
		if p.profile != null or (p.run != null and not p.run.is_over()):
			return false
	var now := link.now()
	return _seats.values().all(func(end: float) -> bool: return now >= end)


## Instead of the unlinked "every run is over": idle, and the clock too low to ever be seated again.
func check_end() -> void:
	var left := raid.rules.time_left
	if not raid.raid_over and _idle() and (left < _min_left or left <= 0.0):
		_finish()


func _finish() -> void:
	raid.raid_over = true
	print("NET: raid finished (%d runs)" % raid.rules.runs.size())
	link.send({"type": "finished"})
	raid.raid_finished.emit()
	if raid.standalone:
		raid.get_tree().create_timer(NetRaid.RESULT_GRACE_SEC, true, false, true).timeout.connect(raid._end_process)


## The orphan age latched the gate: no profile is written or opened again.
func _latch() -> void:
	raid.profiles.latch()
	for p: NetServer.Peer in raid.server.peers.values():
		if p.profile != null:
			p.profile.read_only = true


func _end_orphaned() -> void:
	if _ended:
		return
	_ended = true
	print("NET: director link lost for %d s; ending without saving" % int(link.orphan_sec))
	print("NET: exiting with code 3")
	raid.orphaned.emit()
	if raid.standalone:
		for p: NetServer.Peer in raid.server.peers.values():
			p.remote = false # disconnected below with no signal: nothing more is sent to anyone
		raid._disconnect_and_quit(3)
	else:
		raid._quit(3)


# --- the link -----------------------------------------------------------------

func _on_message(msg: Dictionary) -> void:
	var id: Variant = msg.get("player_id")
	match msg["type"]:
		"seat":
			var ttl: Variant = msg.get("ttl")
			if not (id is String and ttl is float):
				return
			if raid.raid_over or raid.rules.time_left < _min_left + ttl:
				_report("seat_refused", id)
			else:
				_seats[id] = link.now() + ttl
				_report("seated", id)
		"unseat":
			if id is String:
				_seats.erase(id)
				_report("unseated", id)
		"kick":
			if id is String:
				_kick(id)
		"retire":
			if raid.raid_over:
				return
			if _idle():
				_finish()
			else:
				link.send({"type": "retire_refused"})


## L4: disconnect that player for good on this instance. A live avatar stays until its result (Q23).
func _kick(player_id: String) -> void:
	_seats.erase(player_id)
	for p: NetServer.Peer in raid.server.peers.values():
		if p.player_id == player_id:
			_kicked[p.id] = true
			if not p.disconnected:
				raid.drop_peer(p)


func _report(type: String, player_id: String) -> void:
	if player_id != "":
		link.send({"type": type, "player_id": player_id})


## An unfinished run, or one whose result is not applied yet.
func _live(p: NetServer.Peer) -> bool:
	return p.in_raid and p.run != null


## Seconds a held avatar can still be taken back, 0 when it cannot.
func _window_left(p: NetServer.Peer) -> float:
	if not raid._reattachable(p):
		return 0.0
	var gone := float(raid.server.tick - p.disconnected_tick) / Engine.physics_ticks_per_second
	return maxf(raid._reconnect_window - gone, 0.0)


func _fields() -> Dictionary:
	var live := 0
	var held := 0
	for p: NetServer.Peer in raid.server.peers.values():
		if _live(p):
			live += 1
			if _window_left(p) > 0.0:
				held += 1
	return {"live": live, "held": held, "connected": raid.server.links.size(),
			"waiting": raid._validating.size(), "accepting": not raid.raid_over} # #836: not the silent ones


## Once a second, and at once when anything but the clock changed.
func _send_status(now: float) -> void:
	var fields := _fields()
	if fields == _status and now < _status_at + STATUS_SEC:
		return
	_status = fields.duplicate()
	_status_at = now
	fields["time_left"] = raid.rules.time_left
	link.send_status(fields)


## Everything the director needs to rebuild this instance's locks and played set.
func _hello() -> Dictionary:
	var live: Array[String] = []
	var held := []
	var open: Array[String] = []
	var seats := []
	for p: NetServer.Peer in raid.server.peers.values():
		if p.player_id == "":
			continue
		if _live(p):
			live.append(p.player_id)
			var left := _window_left(p)
			if left > 0.0:
				held.append({"player_id": p.player_id, "window_left": left})
		elif p.profile != null:
			open.append(p.player_id)
	for id: String in _seats:
		if _seats[id] > link.now():
			seats.append({"player_id": id, "ttl_left": _seats[id] - link.now()})
	var msg := _fields()
	msg.merge({"id": _id, "port": _port, "pool": _pool, "ready": true, "time_left": raid.rules.time_left,
			"live": live, "held": held, "open": open, "seats": seats, "played": raid._had_run.keys()}, true)
	return msg
