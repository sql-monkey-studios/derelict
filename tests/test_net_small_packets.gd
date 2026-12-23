extends SceneTree
## #818: a networked raid over a path that drops UDP packets over 512 bytes, as the hosted server's did.
## Run: godot --headless --path . -s tests/test_net_small_packets.gd
## Part 1: SmallPackets' split and join on their own (lost, doubled, late, out of order and forged pieces), and the
## server's table of remotes. Part 2: real clients over real ENet through a relay that drops every packet over 512 bytes
## both ways: they join, get their profile, keep receiving snapshots and are told goodbye. Part 3: a flood of first
## packets from many ports does not cut off the players or hold up the server's exit. Part 4: a client with no way to
## the server says so, as before.

const NetHarness := preload("res://tests/net_harness.gd")
const LIMIT := 512
const CLIENTS := 4

var H: NetHarness


## Forwards UDP between clients and the server, but never a packet over `limit`.
class Relay:
	var front := PacketPeerUDP.new()
	var backs := {} # client port -> PacketPeerUDP to the server
	var server_port := 0
	var limit := LIMIT
	var dropped := 0
	var largest := 0
	var passed := 0

	func open(to: int) -> int:
		server_port = to
		return front.get_local_port() if front.bind(0, "127.0.0.1") == OK else 0

	func poll() -> void:
		while front.get_available_packet_count() > 0:
			var p := front.get_packet()
			var from := front.get_packet_port()
			if not backs.has(from):
				backs[from] = PacketPeerUDP.new()
				backs[from].connect_to_host("127.0.0.1", server_port)
			if _fits(p):
				backs[from].put_packet(p)
		for from: int in backs:
			var back: PacketPeerUDP = backs[from]
			while back.get_available_packet_count() > 0:
				var p := back.get_packet()
				if _fits(p):
					front.set_dest_address("127.0.0.1", from)
					front.put_packet(p)

	func _fits(p: PackedByteArray) -> bool:
		largest = maxi(largest, p.size())
		if p.size() > limit:
			dropped += 1
			return false
		passed += 1
		return true


## Sends the start of an ENet connection again and again from more ports than the server keeps remotes.
class Flood:
	const PORTS := 130
	const PER_MSEC := 10
	var port := 0
	var stop := false
	var sent := 0

	func run() -> void:
		var socks: Array[PacketPeerUDP] = []
		for _i in PORTS:
			var u := PacketPeerUDP.new()
			u.connect_to_host("127.0.0.1", port)
			socks.append(u)
		var t0 := Time.get_ticks_msec()
		while not stop:
			while sent < (Time.get_ticks_msec() - t0) * PER_MSEC:
				socks[sent % PORTS].put_packet(PackedByteArray([0x8F, 0xFF]))
				sent += 1
			OS.delay_usec(1000)


class LostClient extends NetRaid:
	var told := 0

	func _connection_failed() -> void:
		told += 1


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(NetHarness.WATCHDOG_SEC + 30.0)
	await process_frame
	_split_and_join()
	_links()
	await _no_way_to_the_server()
	_bind_by_name()
	await _raid()
	H.check(H.profile_untouched(), "the sentinel Profile.current is unchanged after the server ran")
	H.cleanup()
	print("net small packets tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func _bytes(n: int, salt := 0) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(n)
	for i in n:
		b[i] = (i * 7 + i / 256 + salt) & 0xFF
	return b


func _split_and_join() -> void:
	var fits := _bytes(SmallPackets.MAX_PACKET)
	var alone := SmallPackets.split(fits, 1)
	H.check(alone.size() == 1 and alone[0] == fits, "a packet that fits goes out unchanged")
	var good := true
	for n: int in [501, 988, 989, 1200, 1392, 1400, SmallPackets.SHARE * SmallPackets.MAX_PIECES]:
		var whole := _bytes(n)
		var j := SmallPackets.Joiner.new()
		var got := PackedByteArray()
		for piece in SmallPackets.split(whole, 65535):
			good = good and piece.size() <= SmallPackets.MAX_PACKET and SmallPackets.is_piece(piece) and got.is_empty()
			got = j.add(piece, 0)
		good = good and got == whole and j.waiting() == 0
	H.check(good, "larger packets go out in small pieces and come back whole")
	H.check(SmallPackets.MAX_PACKET <= LIMIT, "a piece is at most %d bytes" % LIMIT)
	H.check(SmallPackets.split(_bytes(SmallPackets.SHARE * SmallPackets.MAX_PIECES + 1), 1).is_empty(),
		"a packet needing too many pieces is not sent")

	var one := _bytes(1300, 1)
	var two := _bytes(1300, 2)
	var p1 := SmallPackets.split(one, 1)
	var p2 := SmallPackets.split(two, 2)
	var j := SmallPackets.Joiner.new()
	var nothing := j.add(p1[2], 0).is_empty() and j.add(p2[1], 0).is_empty() and j.add(p1[0], 0).is_empty() \
		and j.add(p1[0], 0).is_empty() and j.add(p2[0], 0).is_empty()
	H.check(nothing and j.add(p1[1], 0) == one and j.add(p2[2], 0) == two,
		"mixed, out of order and doubled pieces still give both packets")

	j = SmallPackets.Joiner.new()
	j.add(p1[0], 0)
	j.add(p1[1], 0)
	H.check(j.add(SmallPackets.split(two, 1)[2], SmallPackets.WAIT_MSEC + 1).is_empty(),
		"a late piece with a used number is not joined to an old packet")

	j = SmallPackets.Joiner.new()
	for n in 200:
		j.add(SmallPackets.split(one, n)[0], 0)
	H.check(j.waiting() == SmallPackets.MAX_WAITING, "unfinished packets are capped (%d)" % j.waiting())

	j = SmallPackets.Joiner.new()
	var m := PackedByteArray([SmallPackets.MAGIC_0, SmallPackets.MAGIC_1])
	var refused := true
	for bad: PackedByteArray in [m, m + PackedByteArray([1, 0, 0, 2]), m + PackedByteArray([1, 0, 2, 2, 9]),
			m + PackedByteArray([1, 0, 0, 0, 9]), m + PackedByteArray([1, 0, 0, 1, 9]), m + PackedByteArray([1, 0, 0, 255, 9]),
			m + PackedByteArray([1, 0, 0, 2, 9]), m + PackedByteArray([1, 0, 1, 2]) + _bytes(600)]:
		refused = refused and j.add(bad, 0).is_empty()
	H.check(refused and j.waiting() == 0, "malformed pieces are dropped and hold nothing")


func _links() -> void:
	var hello := PackedByteArray([0x8F, 0xFF, 0, 0])
	var play := PackedByteArray([0x80, 0x01, 0, 0])
	var pump := SmallPackets.Pump.new()
	pump.enet_port = 9 # nothing is sent to it here
	H.check(pump._link_for("10.0.0.1", 1, play, 0) == null and pump._link_for("10.0.0.1", 1, SmallPackets.split(_bytes(900), 1)[0], 0) == null
		and pump.links.is_empty(), "a stranger's packets that are not a connection's first make no link")
	var player := pump._link_for("10.0.0.1", 1, hello, 0)
	H.check(player != null and pump._link_for("10.0.0.1", 1, play, 1) == player, "a connection keeps its link")
	var made := 0
	for i in 1000: # 10 a millisecond
		if pump._link_for("10.9.9.9", 1000 + i, hello, 100 + i / 10) != null:
			made += 1
	H.check(pump.links.size() == SmallPackets.MAX_LINKS and pump._link_for("10.0.0.1", 1, play, 200) == player,
		"a flood of first packets is capped and does not push a player out")
	H.check(made <= SmallPackets.MAX_LINKS + 100 / SmallPackets.EVICT_MSEC, "a flood makes few sockets (%d of 1000)" % made)
	var now := 1000
	for i in SmallPackets.MAX_LINKS * 2:
		now += SmallPackets.EVICT_MSEC
		pump._link_for("10.8.8.8", 1000 + i, hello, now)
		pump._link_for("10.8.8.8", 1000 + i, play, now)
	H.check(pump.links.size() == SmallPackets.MAX_LINKS and pump._link_for("10.7.7.7", 1, hello, now + 30000) == null,
		"a player silent for the 30 s ENet waits keeps the place")
	H.check(pump._link_for("10.7.7.7", 1, hello, now + SmallPackets.LINK_IDLE_MSEC) != null,
		"a remote silent for longer gives its place to a newcomer")


## A server told to listen on a name (a host's `fly-global-services`) binds the address it names.
func _bind_by_name() -> void:
	var made := SmallPackets.host("localhost", 0, 4)
	H.check(made[1] == OK and made[0] != null, "a server can be told to listen on a name")
	if made[0] != null:
		made[0].close()
	H.check(SmallPackets.host("no..such..host", 0, 4)[1] != OK, "and fails when the name has no address")


## A branch's worth of client whose host has no address.
func _no_way_to_the_server() -> void:
	var c := LostClient.new()
	c.standalone = false
	c.config = NetLaunch.parse(PackedStringArray(), false)
	c.config.mode = NetLaunch.Mode.CLIENT
	c.config.host = "no..such..host"
	c.config["dev_login"] = "t_lost"
	root.add_child(c)
	await process_frame
	await process_frame
	H.check(c.told == 1, "a client that cannot even start connecting reports a failed connection")
	c.free()


func _raid() -> void:
	if not await H.start(NetHarness.SEED):
		return
	var relay := Relay.new()
	var port := relay.open(H.port)
	H.check(port > 0, "the relay listens")
	process_frame.connect(relay.poll)
	var clients: Array[NetRaid] = []
	for i in CLIENTS:
		var c := H.branch("Far%d" % i)
		H.check(c.start_client("127.0.0.1", port) == OK, "client %d starts through the relay" % i)
		clients.append(c)
	var joined: bool = await H.wait(func() -> bool:
		return clients.all(func(c: NetRaid) -> bool: return c.client != null and c.profiles_received > 0),
		"every client to join and get its profile through a path that drops packets over %d bytes" % LIMIT)
	H.check(joined, "every client joined and got its profile")
	if joined:
		var before := clients.map(func(c: NetRaid) -> int: return c.client.newest_tick)
		# everyone in one place, so each snapshot lists every other avatar
		var at := H.avatar(H.a_id).global_position
		for c in clients:
			H.avatar(c.my_id).global_position = at
		await H.ticks(240)
		var advanced := true
		for i in clients.size():
			advanced = advanced and clients[i].client.newest_tick > int(before[i]) + 180
		H.check(advanced, "every client keeps receiving snapshots for 4 s")
		var big: PackedByteArray = _bytes(3000)
		var got := [PackedByteArray()]
		(clients[0].multiplayer as SceneMultiplayer).peer_packet.connect(
			func(_id: int, b: PackedByteArray) -> void:
				if b == big:
					got[0] = b)
		(H.S.multiplayer as SceneMultiplayer).send_bytes(big, clients[0].my_id, MultiplayerPeer.TRANSFER_MODE_RELIABLE)
		H.check(await H.wait(func() -> bool: return got[0] == big, "a reliable 3000 byte message"),
			"a large reliable message arrives whole")
	print("INFO: relay passed %d, dropped %d, largest packet %d bytes" % [relay.passed, relay.dropped, relay.largest])
	H.check(relay.dropped == 0 and relay.largest <= LIMIT, "no packet was over %d bytes (largest %d)" % [LIMIT, relay.largest])
	if joined:
		var id := clients[0].my_id
		clients[0].leave_to_menu()
		H.check(await H.wait(func() -> bool: return not H.S.multiplayer.get_peers().has(id), "the server to hear a goodbye", 2.0),
			"a client that leaves tells the server at once")
	process_frame.disconnect(relay.poll)
	await _flood()


func _flood() -> void:
	var flood := Flood.new()
	flood.port = H.port
	var thread := Thread.new()
	thread.start(flood.run)
	await H.ticks(60)
	var tick := H.A.client.newest_tick
	var seq: int = H.S.server.peers[H.a_id].current_seq
	var t0 := Time.get_ticks_msec()
	await H.ticks(180)
	var got := H.A.client.newest_tick - tick
	H.check(got > 150, "a player keeps its snapshots through a flood (%d ticks of 180)" % got)
	var inputs: int = H.S.server.peers[H.a_id].current_seq - seq if H.S.server.peers.has(H.a_id) else 0
	H.check(inputs > 150, "and the server keeps getting its controls (%d of 180)" % inputs)
	H.check(H.S.multiplayer.get_peers().has(H.a_id) and H.S.multiplayer.get_peers().has(H.b_id), "and stays connected")
	print("INFO: flood of %d packets over %d ms" % [flood.sent, Time.get_ticks_msec() - t0])
	t0 = Time.get_ticks_msec()
	H.S.set_physics_process(false)
	H.S.set_process(false)
	H.S.multiplayer.multiplayer_peer.close()
	H.S.multiplayer.multiplayer_peer = null
	var took := Time.get_ticks_msec() - t0
	H.check(took < 1000, "the server closes at once in the flood (%d ms)" % took)
	flood.stop = true
	thread.wait_to_finish()
