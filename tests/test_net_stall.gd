extends SceneTree
## #819: a peer that stops responding for 10 s (the affected Macs' render freeze) stays connected and carries on.
## Run: godot --headless --path . -s tests/test_net_stall.gd (about a minute and a half of real time).
## A server and two clients over real UDP through SmallPackets. A stall stops both a branch's processing and the
## servicing of its ENet host, while SmallPackets' relay threads keep running, as through a frozen main thread.
## Part 1: client A stalls; both ends keep the connection, a reliable message sent meanwhile arrives, its controls move
## its avatar again and snapshots arrive. Part 2: the server stalls instead, so the client's own timeout is what is
## tried. Part 3: client B is gone for good (no goodbye) and the server drops it within 30 s.

const NetHarness := preload("res://tests/net_harness.gd")
const STALL_MSEC := 11000
## The longest ENet may wait for a peer that is really gone (SmallPackets.LINK_IDLE_MSEC relies on it).
const DROP_WITHIN_MSEC := 30000
## ENet's wait before it resends (round trip + 4 x variance) on a connection that has been up a while. At or under this,
## ENet's default timeout gives a silent peer up before STALL_MSEC is over.
const SETTLED_MSEC := 150.0

var H: NetHarness
var stalled: Array[NetRaid] = []
var lost_by_server: Array[int] = []
var lost_server: Array[NetRaid] = []


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(150.0)
	await process_frame
	if await H.start(NetHarness.SEED):
		multiplayer_poll = false # polled by hand, so a stalled branch's ENet host is left alone
		process_frame.connect(_poll)
		H.S.multiplayer.peer_disconnected.connect(func(id: int) -> void: lost_by_server.append(id))
		for c: NetRaid in [H.A, H.B]:
			c.multiplayer.server_disconnected.connect(func() -> void: lost_server.append(c))
		await H.wait(_settled, "ENet's round trip estimates to settle", 30.0)
		await _client_stalls()
		await _server_stalls()
		await _client_gone()
		process_frame.disconnect(_poll)
	H.check(H.profile_untouched(), "the sentinel Profile.current is unchanged after the server ran")
	H.cleanup()
	print("net stall tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func _poll() -> void:
	for raid: NetRaid in [H.S, H.A, H.B]:
		if raid not in stalled and raid.multiplayer.multiplayer_peer != null:
			raid.multiplayer.poll()


## Right after a join ENet's estimate still holds the join's slow first answers, and it then waits longer before it gives a
## silent peer up than it would mid-raid: every stall here is tried on a connection as it is mid-raid.
func _settled() -> bool:
	for c: NetRaid in [H.A, H.B]:
		if not _connected(c, c.my_id):
			continue # a dropped one has its own checks
		var server_end := (H.S.multiplayer.multiplayer_peer as ENetMultiplayerPeer).get_peer(c.my_id)
		var client_end := (c.multiplayer.multiplayer_peer as ENetMultiplayerPeer).get_peer(1)
		for end: ENetPacketPeer in [server_end, client_end]:
			if end.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME) \
					+ 4.0 * end.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME_VARIANCE) > SETTLED_MSEC:
				return false
	return true


func _stall(raid: NetRaid) -> void:
	stalled.append(raid)
	raid.set_physics_process(false)
	raid.set_process(false)


func _resume(raid: NetRaid) -> void:
	stalled.erase(raid)
	raid.set_physics_process(true)
	raid.set_process(true)


func _wait_msec(msec: int) -> void:
	var until := Time.get_ticks_msec() + msec
	while Time.get_ticks_msec() < until:
		await physics_frame


func _connected(client: NetRaid, id: int) -> bool:
	var p: NetServer.Peer = H.S.server.peers.get(id)
	return client not in lost_server and id not in lost_by_server and H.S.multiplayer.get_peers().has(id) \
		and p != null and not p.disconnected and client.multiplayer.multiplayer_peer != null \
		and client.multiplayer.get_peers().has(1)


## A's controls move its avatar on the server (right, then left: a wall may be on one side) and snapshots reach it.
func _carries_on(when: String) -> void:
	var p: NetServer.Peer = H.S.server.peers.get(H.a_id)
	if p == null or H.A.client == null:
		H.check(false, "%s: the client is still in the raid" % when)
		return
	var seq: int = p.current_seq
	var tick := H.A.client.newest_tick
	var from := H.avatar(H.a_id).global_position.x
	var moved := 0.0
	for dir: float in [1.0, -1.0]:
		H.A.client.input_override.move_x = dir
		await H.ticks(45)
		moved = maxf(moved, absf(H.avatar(H.a_id).global_position.x - from))
	H.A.client.input_override.move_x = 0.0
	H.check(p.current_seq > seq + 60, "%s: the server applies its input again (%d frames)" % [when, p.current_seq - seq])
	H.check(moved > 16.0, "%s: its input moves its avatar (%.0f px)" % [when, moved])
	H.check(H.A.client.newest_tick > tick + 60, "%s: it receives snapshots (%d ticks)" % [when, H.A.client.newest_tick - tick])


func _client_stalls() -> void:
	await _carries_on("before any stall")
	var note := PackedByteArray([0x77, 8, 1, 9])
	var got := [false]
	(H.A.multiplayer as SceneMultiplayer).peer_packet.connect(func(_id: int, b: PackedByteArray) -> void:
		if b == note:
			got[0] = true)
	var p: NetServer.Peer = H.S.server.peers[H.a_id]
	_stall(H.A)
	await H.ticks(10) # what it had already sent gets there
	var heard := p.highest_received
	var tick := H.A.client.newest_tick
	await _wait_msec(STALL_MSEC / 2)
	if H.S.multiplayer.get_peers().has(H.a_id):
		(H.S.multiplayer as SceneMultiplayer).send_bytes(note, H.a_id, MultiplayerPeer.TRANSFER_MODE_RELIABLE)
	await _wait_msec(STALL_MSEC / 2)
	H.check(p.highest_received == heard and H.A.client.newest_tick == tick, "the stalled client neither sends nor reads")
	H.check(H.S.multiplayer.get_peers().has(H.a_id), "the server still has a client silent for %d ms" % STALL_MSEC)
	_resume(H.A)
	await H.ticks(60)
	H.check(_connected(H.A, H.a_id), "after the stall both ends still have the connection")
	H.check(got[0], "a reliable message sent during the stall arrives")
	await _carries_on("after the client's stall")


func _server_stalls() -> void:
	_stall(H.S)
	await _wait_msec(STALL_MSEC)
	H.check(H.B not in lost_server and H.B.multiplayer.get_peers().has(1),
		"a client still has a server silent for %d ms" % STALL_MSEC)
	_resume(H.S)
	var tick := H.B.client.newest_tick
	await H.ticks(90)
	H.check(_connected(H.B, H.b_id), "after the server's stall both ends still have the connection")
	H.check(H.B.client.newest_tick > tick + 60, "after the server's stall snapshots arrive (%d ticks)" % (H.B.client.newest_tick - tick))


func _client_gone() -> void:
	await H.wait(_settled, "ENet's round trip estimates to settle after the stalls", 30.0)
	H.check(H.S.multiplayer.get_peers().has(H.b_id), "the client about to vanish is connected")
	var t0 := Time.get_ticks_msec()
	_stall(H.B)
	var dropped: bool = await H.wait(func() -> bool: return not H.S.multiplayer.get_peers().has(H.b_id),
		"the server to drop a client that is gone", DROP_WITHIN_MSEC / 1000.0 + 1.0)
	var took := Time.get_ticks_msec() - t0
	H.check(dropped and took > STALL_MSEC and took <= DROP_WITHIN_MSEC + 1000,
		"a client that is gone is dropped, after %d ms and within %d" % [took, DROP_WITHIN_MSEC])
	var p: NetServer.Peer = H.S.server.peers.get(H.b_id)
	H.check(p != null and p.disconnected, "and its avatar is held as a disconnected one")
