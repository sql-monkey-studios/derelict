extends SceneTree
## #818: a networked raid over a path that drops UDP packets over 512 bytes, as the hosted server's did.
## Run: godot --headless --path . -s tests/test_net_small_packets.gd
## Part 1: SmallPackets' split and join on their own (lost, doubled, late, out of order and forged pieces), and the
## server's table of remotes. Part 2: real clients over real ENet through a relay that drops every packet over 512 bytes
## both ways: they join, get their profile, keep receiving snapshots and are told goodbye. Part 3: a flood of first
## packets from many ports does not cut off the players or hold up the server's exit. Part 4: a client with no way to
## the server says so, as before. Part 5 (#836): one address cannot take every place, nor fill ENet with connections
## that never finish.

const NetHarness := preload("res://tests/net_harness.gd")
const LIMIT := 512
const CLIENTS := 4
## The start of ENet's first packet of a connection, and any later one, as the relay tells them apart.
const HELLO := [0x8F, 0xFF, 0, 0]
const PLAY := [0x80, 0x01, 0, 0]

var H: NetHarness
## The ENet clients _connect_datagram dialled with, kept alive: ENet seeds a connect id from the host's memory address
## and the second, so a freed host's successor could repeat one.
var _dialers: Array[ENetMultiplayerPeer] = []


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


## A relay with a plain socket in ENet's place, served by hand, so what reaches ENet can be counted.
class Bench:
	var pump := SmallPackets.Pump.new()
	var enet := PacketPeerUDP.new()

	func _init() -> void:
		enet.bind(0, "127.0.0.1")
		pump.enet_port = enet.get_local_port()
		pump.outer.bind(0, "127.0.0.1")

	func remote() -> PacketPeerUDP:
		var u := PacketPeerUDP.new()
		u.connect_to_host("127.0.0.1", pump.outer.get_local_port())
		return u

	## `from` sends `packets`; what of them reaches ENet.
	func send(from: PacketPeerUDP, packets: Array) -> Array[PackedByteArray]:
		var got: Array[PackedByteArray] = []
		for p: PackedByteArray in packets:
			from.put_packet(p)
			_serve(1, got)
		_serve(20, got)
		return got

	func _serve(msec: int, got: Array[PackedByteArray]) -> void:
		for _i in msec:
			OS.delay_msec(1)
			pump._server_in(Time.get_ticks_msec())
			while enet.get_available_packet_count() > 0:
				got.append(enet.get_packet())


class LostClient extends NetRaid:
	var told := 0

	func _connection_failed() -> void:
		told += 1


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(NetHarness.WATCHDOG_SEC + 90.0)
	await process_frame
	_split_and_join()
	_links()
	_one_address()
	_join_online_household()
	_dead_link()
	_one_connection()
	_budget()
	_accepted()
	await _budget_over_enet()
	await _no_way_to_the_server()
	_bind_by_name()
	await _raid()
	H.cleanup()
	await _half_open_floods()
	for d in _dialers:
		d.close()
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
	var hello := PackedByteArray(HELLO)
	var play := PackedByteArray(PLAY)
	var pump := SmallPackets.Pump.new()
	pump.enet_port = 9 # nothing is sent to it here
	H.check(pump._link_for("10.0.0.1", 1, play, 0) == null and pump._link_for("10.0.0.1", 1, SmallPackets.split(_bytes(900), 1)[0], 0) == null
		and pump.links.is_empty(), "a stranger's packets that are not a connection's first make no link")
	var player := pump._link_for("10.0.0.1", 1, hello, 0)
	H.check(player != null and pump._link_for("10.0.0.1", 1, play, 1) == player, "a connection keeps its link")
	var made := 0
	for i in 1000: # 10 a millisecond, from as many addresses
		if pump._link_for("10.9.%d.%d" % [i / 250, i % 250], 1000, hello, 100 + i / 10) != null:
			made += 1
	H.check(pump.links.size() == SmallPackets.MAX_LINKS and pump._link_for("10.0.0.1", 1, play, 200) == player,
		"a flood of first packets is capped and does not push a player out")
	H.check(made <= SmallPackets.MAX_LINKS + 100 / SmallPackets.EVICT_MSEC, "a flood makes few sockets (%d of 1000)" % made)
	var now := 1000
	for i in SmallPackets.MAX_LINKS * 2:
		now += SmallPackets.EVICT_MSEC
		pump._link_for("10.8.%d.1" % i, 1000, hello, now)
		pump._link_for("10.8.%d.1" % i, 1000, play, now)
	H.check(pump.links.size() == SmallPackets.MAX_LINKS and pump._link_for("10.7.7.7", 1, hello, now + 30000) == null,
		"a player silent for the 30 s ENet waits keeps the place")
	H.check(pump._link_for("10.7.7.7", 1, hello, now + SmallPackets.LINK_IDLE_MSEC) != null,
		"a remote silent for longer gives its place to a newcomer")


## #836: one address takes at most 24 places (an IPv6 one with its whole /64).
func _one_address() -> void:
	var hello := PackedByteArray(HELLO)
	var play := PackedByteArray(PLAY)
	var pump := SmallPackets.Pump.new()
	pump.enet_port = 9
	var player := pump._link_for("10.0.0.1", 1, hello, 0)
	pump._link_for("10.0.0.1", 1, play, 0)
	for i in SmallPackets.MAX_LINKS:
		pump._link_for("10.9.9.9", 1000 + i, hello, 1)
		pump._link_for("10.9.9.9", 1000 + i, play, 1)
	var newcomer := pump._link_for("10.7.7.7", 1, hello, 2)
	H.check(newcomer != null and pump._link_for("10.0.0.1", 1, play, 2) == player,
		"A1 64 links from one address, each past its first packet, leave room for a newcomer; a player keeps its place")

	var home: Array = []
	for port in range(1, 25):
		home.append(pump._link_for("10.6.6.6", port, hello, 3))
	H.check(home.slice(0, 8).all(func(l: Variant) -> bool: return l != null),
		"A4 a household's 8 connections get through")
	H.check(not home.has(null) and pump._link_for("10.6.6.6", 25, hello, 4) == null
		and pump._link_for("10.6.6.6", 1, play, 4) == home[0], "A4 its 25th link is refused, and it keeps the others")

	pump = SmallPackets.Pump.new() # the /64 needs a table with room for 24
	pump.enet_port = 9
	var six := 0
	for i in 24:
		six += int(pump._link_for("2001:db8:0:1:0:0:0:%x" % i, 1, hello, 5) != null)
	H.check(six == 24 and pump._link_for("2001:db8:0:1:ffff:0:0:1", 1, hello, 5) == null
		and pump._link_for("2001:db8:0:2:0:0:0:1", 1, hello, 5) != null, "A5 the addresses of one IPv6 /64 share a cap")


## #836: a "Join online" join takes two places (the screen's probe, then the join), so 8 players behind one address
## hold 16: 8 probes and 8 logged-in connections. 8 more are left for rejoins and retries.
func _join_online_household() -> void:
	var hello := PackedByteArray(HELLO)
	var play := PackedByteArray(PLAY)
	var past_budget := _bytes(SmallPackets.MAX_BYTES_BEFORE_LOGIN + 1)
	var pump := SmallPackets.Pump.new()
	pump.enet_port = 9
	var held: Array = []
	for port in range(1, 17):
		var link := pump._link_for("10.5.5.5", port, hello, 0)
		pump._link_for("10.5.5.5", port, play, 0)
		if port > 8:
			pump.accepted[link.inner.get_local_port()] = true # as accept() writes it
			pump._link_for("10.5.5.5", port, past_budget, 0)
		held.append(link)
	var more: Array = range(17, 25).map(
		func(port: int) -> Variant: return pump._link_for("10.5.5.5", port, hello, 1))
	H.check(not held.has(null) and not more.has(null) and pump._link_for("10.5.5.5", 25, hello, 1) == null,
		"A4 an address with 8 probes and 8 logged-in connections still gets 8 more places, and no 25th")


## #836: a link that went past the budget without logging in is the first to give up its place when all are taken, and
## goes LINK_MSEC after its last forwarded packet, however much it sends after.
func _dead_link() -> void:
	var hello := PackedByteArray(HELLO)
	var play := PackedByteArray(PLAY)
	var past_budget := _bytes(SmallPackets.MAX_BYTES_BEFORE_LOGIN + 1)
	var pump := SmallPackets.Pump.new()
	pump.enet_port = 9
	for i in SmallPackets.MAX_LINKS - 1: # players, by now silent long enough to lose their places
		pump._link_for("10.1.0.%d" % i, 1, hello, 0)
		pump._link_for("10.1.0.%d" % i, 1, play, 0)
	var now := SmallPackets.LINK_IDLE_MSEC + 1000
	for p: PackedByteArray in [hello, play, past_budget]:
		pump._link_for("10.2.0.1", 1, p, now)
	var newcomer := pump._link_for("10.3.0.1", 1, hello, now + SmallPackets.EVICT_MSEC)
	H.check(newcomer != null and not pump.links.has("10.2.0.1:1") and pump.links.size() == SmallPackets.MAX_LINKS,
		"an over-budget link is the first to give up its place when the table is full")

	pump = SmallPackets.Pump.new()
	pump.enet_port = 9
	pump._link_for("10.2.0.1", 1, hello, 10)
	pump._link_for("10.2.0.1", 1, play, 10)
	pump._link_for("10.2.0.1", 1, past_budget, 20000)
	pump._link_for("10.2.0.1", 1, play, 40000)
	pump._server_out(10 + SmallPackets.LINK_MSEC)
	var kept := pump.links.size()
	pump._server_out(10 + SmallPackets.LINK_MSEC + 1)
	H.check(kept == 1 and pump.links.is_empty(), "and it goes LINK_MSEC after its last forwarded packet")


func _size(packets: Array[PackedByteArray]) -> int:
	return packets.reduce(func(n: int, p: PackedByteArray) -> int: return n + p.size(), 0)


## #836: a link carries one ENet connection, each of which takes a slot of ENet's.
func _one_connection() -> void:
	var b := Bench.new()
	var u := b.remote()
	var first := _connect_datagram()
	var second := _connect_datagram()
	var third := _connect_datagram()
	H.check(b.send(u, [first]) == [first] and b.send(u, [first]) == [first],
		"a connection's first packet and its resend go through")
	H.check(b.send(u, [second]).is_empty(), "A5 a second connection on one link does not reach ENet")
	var padded := second.duplicate()
	padded.resize(600)
	H.check(b.send(u, SmallPackets.split(padded, 7)).is_empty(), "A5 nor one wrapped in pieces")
	H.check(b.send(u, [PackedByteArray(HELLO)]).is_empty(), "nor one too short to hold a connect id")
	b.pump.released[b.pump.remotes.keys()[0]] = Time.get_ticks_msec() + SmallPackets.RELEASE_MSEC
	H.check(b.send(u, [second]) == [second], "A5 a released link takes the next connection")
	H.check(b.send(u, [third]).is_empty() and b.pump.released.is_empty(), "A5 one, which takes the release back")


## #836: before its login is accepted, ENet gets no more than 32768 bytes of a remote.
func _budget() -> void:
	var b := Bench.new()
	var u := b.remote()
	var chunks: Array[PackedByteArray] = []
	for i in 100:
		chunks.append(_bytes(500))
	var got := _size(b.send(u, [_connect_datagram()])) + _size(b.send(u, chunks))
	H.check(got <= 32768 and got > 32768 - 500, "A6 before login ENet receives at most 32768 bytes (%d)" % got)
	H.check(b.send(u, [_connect_datagram()]).is_empty() and b.send(u, chunks).is_empty(),
		"A6 and a new connection on the same link does not start it again")
	b.pump.released[b.pump.remotes.keys()[0]] = Time.get_ticks_msec() + SmallPackets.RELEASE_MSEC
	var next := _connect_datagram()
	H.check(b.send(u, [next]) == [next] and b.send(u, [chunks[0]]) == [chunks[0]],
		"A6 but the connection a released link takes starts afresh")


## A6: an accepted login lifts the budget, for that link alone.
func _accepted() -> void:
	var chunks: Array[PackedByteArray] = []
	for i in 100:
		chunks.append(_bytes(500))
	var b := Bench.new()
	var u := b.remote()
	b.send(u, [_connect_datagram()])
	b.pump.accepted[b.pump.remotes.keys()[0]] = true # as accept() writes it
	H.check(_size(b.send(u, chunks)) == 50000, "A6 once accepted, a remote sends far more than the budget")
	for port in range(1, 65536):
		b.pump.accepted[port] = true # as left by accepts for links that had not used their budget up
	var v := b.remote()
	var got := _size(b.send(v, [_connect_datagram()])) + _size(b.send(v, chunks))
	H.check(got <= 32768, "A6 an accept for an old link does not exempt a new one on its port (%d)" % got)
	var r := Bench.new()
	var w := r.remote()
	r.send(w, [_connect_datagram()])
	var port: int = r.pump.remotes.keys()[0]
	r.pump.accepted[port] = true # logged in, never past the budget, then finished with
	r.pump.released[port] = Time.get_ticks_msec() + SmallPackets.RELEASE_MSEC
	got = _size(r.send(w, [_connect_datagram()])) + _size(r.send(w, chunks))
	H.check(got > 32000 and got <= 32768,
		"A6 nor does its login exempt the next connection on a released link (%d)" % got)


## A6 over real ENet: it never puts a multi-megabyte message together for a connection that has not logged in.
func _budget_over_enet() -> void:
	var hosted := _bare_server("127.0.0.1", 8)
	var server: ENetMultiplayerPeer = hosted[0]
	var client: ENetMultiplayerPeer = SmallPackets.join("127.0.0.1", hosted[1])[0]
	var up := func() -> bool: return client.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	H.check(await _service([server, client], 3.0, up), "A6 fixture: a client connects")
	client.set_target_peer(MultiplayerPeer.TARGET_PEER_SERVER)
	client.transfer_mode = MultiplayerPeer.TRANSFER_MODE_RELIABLE
	client.put_packet(_bytes(2_000_000)) # over loopback, about 2 s when nothing holds it back
	H.check(not await _service([server, client], 8.0, func() -> bool: return server.get_available_packet_count() > 0),
		"A6 a 2 MB message before login is never delivered")
	client.close()
	server.close()


## The first datagram of a real ENet connection, each call's with its own connect id.
func _connect_datagram() -> PackedByteArray:
	var u := PacketPeerUDP.new()
	u.bind(0, "127.0.0.1")
	var c := ENetMultiplayerPeer.new()
	c.create_client("127.0.0.1", u.get_local_port())
	var until := Time.get_ticks_msec() + 2000
	while u.get_available_packet_count() == 0 and Time.get_ticks_msec() < until:
		c.poll()
		OS.delay_msec(1)
	_dialers.append(c)
	return u.get_packet()


## `n` connections from 127.0.0.1 that never finish their handshake, each then sending one more packet (the ticket).
func _open_half(port: int, n: int) -> Array[PacketPeerUDP]:
	var first := _connect_datagram()
	var socks: Array[PacketPeerUDP] = []
	for i in n:
		var u := PacketPeerUDP.new()
		u.connect_to_host("127.0.0.1", port)
		u.put_packet(first)
		u.put_packet(PackedByteArray([0, 0]))
		socks.append(u)
		OS.delay_msec(1)
	return socks


## How many places the relay holds for `ip`.
func _held(server: ENetMultiplayerPeer, ip: String) -> int:
	var n := 0
	for port in range(1, 65536):
		n += int(SmallPackets.remote_ip(server, port) == ip)
	return n


## Service `peers` until `done` holds (true), or `sec` pass (false).
func _service(peers: Array, sec: float, done := Callable()) -> bool:
	var until := Time.get_ticks_msec() + int(sec * 1000.0)
	while Time.get_ticks_msec() < until:
		for p: ENetMultiplayerPeer in peers:
			if p.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
				p.poll()
		if done.is_valid() and done.call():
			return true
		await process_frame
	return false


## A bare server behind SmallPackets on a random port of `bind`: [server, port].
func _bare_server(bind: String, slots: int) -> Array:
	for attempt in 3:
		var port := randi_range(20000, 45000)
		var hosted := SmallPackets.host(bind, port, slots)
		if hosted[1] == OK:
			return [hosted[0], port]
	return [null, 0]


## A2: 127.0.0.1 opens 64 half-open connections; a client from ::1 still gets in. The director's size of ENet host
## first, then the raid server with a player from 127.0.0.1 already in (A3).
func _half_open_floods() -> void:
	var hosted := _bare_server("*", DirectorServer.MAX_CONNECTIONS)
	var server: ENetMultiplayerPeer = hosted[0]
	var control: ENetMultiplayerPeer = SmallPackets.join("::1", hosted[1])[0]
	var up := func(p: ENetMultiplayerPeer) -> bool:
		return p.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	if control == null or not await _service([server, control], 3.0, up.bind(control)):
		print("NOTE: this machine cannot reach itself on ::1: the half-open floods are skipped")
		server.close()
		return
	control.close()
	var socks := _open_half(hosted[1], DirectorServer.MAX_CONNECTIONS)
	await _service([server], 0.5)
	var late: ENetMultiplayerPeer = SmallPackets.join("::1", hosted[1])[0]
	H.check(await _service([server, late], 3.0, up.bind(late)),
		"A2 a director-sized server takes a newcomer during 64 half-open connections from one address")
	var held := _held(server, "127.0.0.1")
	H.check(held == 24, "A2 the relay holds 24 places for that address (%d)" % held)
	late.close()
	server.close()

	var raid := H.branch("Flooded")
	raid.profiles.dir = NetHarness.PROFILE_DIR
	raid.spawn_mobs = false
	var port := 0
	for attempt in 3:
		port = randi_range(20000, 45000)
		if raid.start_server("*", port, NetHarness.SEED) == OK:
			break
	var near := H.branch("Near")
	near.start_client("127.0.0.1", port)
	if not await H.wait(func() -> bool: return near.client != null, "a player to join before the flood"):
		return
	socks = _open_half(port, 64)
	await H.ticks(30)
	var far := H.branch("Late")
	far.start_client("::1", port)
	var tick := near.client.newest_tick
	H.check(await H.wait(func() -> bool: return far.client != null, "a newcomer during the flood", 4.0),
		"A2 the raid server takes a newcomer during 64 half-open connections from one address")
	await H.ticks(60)
	H.check(raid.server.links.has(near.my_id) and near.client.newest_tick > tick + 40,
		"A3 a connected player keeps its place and its snapshots during the flood")
	held = _held(raid.multiplayer.multiplayer_peer, "127.0.0.1")
	H.check(held == 24,
		"A2 the raid server's relay holds 24 places for that address, the player's among them (%d)" % held)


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
		var much := await _takes_much(clients[0])
		H.check(much, "A6 a logged-in client sends far more than 32768 bytes and stays connected")
	print("INFO: relay passed %d, dropped %d, largest packet %d bytes" % [relay.passed, relay.dropped, relay.largest])
	H.check(relay.dropped == 0 and relay.largest <= LIMIT, "no packet was over %d bytes (largest %d)" % [LIMIT, relay.largest])
	if joined:
		var id := clients[0].my_id
		clients[0].leave_to_menu()
		H.check(await H.wait(func() -> bool: return not H.S.multiplayer.get_peers().has(id), "the server to hear a goodbye", 2.0),
			"a client that leaves tells the server at once")
		var again := H.branch("Again")
		again.config["dev_login"] = "t_far0" # the same player: its held avatar is given back
		again.start_client("127.0.0.1", port)
		var back: bool = await H.wait(func() -> bool: return again.client != null, "the player to come back")
		H.check(back and again.my_id == id and await _takes_much(again), "A6 so does one that has reattached")
	process_frame.disconnect(relay.poll)
	await _flood()


## Whether the server receives 100 KB from `c`, which stays connected.
func _takes_much(c: NetRaid) -> bool:
	var much := _bytes(100_000)
	var got := [false]
	var on := func(_id: int, b: PackedByteArray) -> void:
		if b == much:
			got[0] = true
	var server := H.S.multiplayer as SceneMultiplayer
	server.peer_packet.connect(on)
	(c.multiplayer as SceneMultiplayer).send_bytes(much, 1, MultiplayerPeer.TRANSFER_MODE_RELIABLE)
	var came: bool = await H.wait(func() -> bool: return got[0], "100 KB from a client", 5.0)
	server.peer_packet.disconnect(on)
	return came and c.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


func _flood() -> void:
	# #836: the flood is from this one machine; with its address let through, the whole table fills and links go
	SmallPackets.set_per_address(H.S.multiplayer.multiplayer_peer, SmallPackets.MAX_LINKS)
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
