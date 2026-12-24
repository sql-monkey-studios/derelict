class_name SmallPackets
extends RefCounted
## Keeps every UDP packet of a networked raid at MAX_PACKET bytes or less (#818, design.md "Networking" N1). Some hosts
## and paths drop UDP packets over 512 bytes, and ENet joins its messages into packets of up to about 1400 bytes with no
## Godot setting for it, so a smaller snapshot alone would not help. This sits between ENet and the network on both ends:
##   client: ENet -> a loopback socket here -> (split) -> the server's public port
##   server: the public port here -> (join) -> one loopback socket per remote -> ENet, itself bound to 127.0.0.1 only
## A packet that fits passes unchanged, so an older game, or DevServer's probe, still gets an answer. A larger one goes
## out as pieces, joined at the other end; a lost piece loses that one packet, and ENet handles it like any other loss.
## host() and join() return the ENet peer to use. It owns this object: freeing the peer sends what ENet still had queued
## (its goodbye), stops the thread and frees the ports. A server also limits what one machine can take (#836):
## MAX_LINKS_PER_ADDRESS places per address, one ENet connection per place, and MAX_BYTES_BEFORE_LOGIN until the login
## is accepted.

## 512 bytes got through where 520 did not; the 12 to spare are for whatever a tunnel on the way adds.
const MAX_PACKET := 500
## A piece: MAGIC (2 bytes), the packet's number (2), the piece's index (1), how many pieces (1), then its share. The
## magic reads as ENet peer 0xDE1, far over MAX_LINKS, so an end without this file drops a piece as a stranger's.
const MAGIC_0 := 0x0D
const MAGIC_1 := 0xE1
const HEADER := 6
const SHARE := MAX_PACKET - HEADER
## ENet's packets need 3 pieces; anything claiming more than this is not ours.
const MAX_PIECES := 8
## Unfinished packets kept per remote, and how long: what a flood of forged pieces can hold is MAX_WAITING * 8 pieces.
const MAX_WAITING := 16
const WAIT_MSEC := 1000
## Server: remotes kept at once, how long a silent one is kept, how long one must have been silent to lose its place to
## a newcomer when all are taken (longer than the 30 s ENet itself waits for a player in an outage), and how often a
## newcomer may take a place that way (each one costs a new socket, so a flood of them would starve the players).
const MAX_LINKS := 64
const LINK_MSEC := 60000
const LINK_IDLE_MSEC := 35000
const EVICT_MSEC := 10
## Server (#836): places one address may hold, so one machine cannot take them all. A "Join online" join takes two
## (PlaytestScreen's DevServer.answers probe holds one for LINK_MSEC, then the join), so 8 players behind one address
## hold 16, and 8 are left for rejoins and retries. At the cap a new remote of that address is refused: ending one of
## its own links would leave that one's ENet slot taken.
const MAX_LINKS_PER_ADDRESS := 24
## Server (#836): what ENet is given of a remote before its owner accepts its login: every datagram it sends, pieces
## counted as they came. Past it nothing more goes through, so ENet cannot be made to put a huge message together for a
## stranger. A hello, and the director's one request, are a few KB at most.
const MAX_BYTES_BEFORE_LOGIN := 32768
## A link its owner is done with (release) stays this long, so ENet's last packets still go through.
const RELEASE_MSEC := 1000
## Packets read from one socket before the others get a turn.
const BURST := 256
const LOOPBACK := "127.0.0.1"
const META := &"small_packets"

var _pump: Pump
var _thread := Thread.new()


## Server: the real address of the remote ENet sees as 127.0.0.1:`loopback_port` (#821), "" when unknown. `peer` is a
## host()'s.
static func remote_ip(peer: ENetMultiplayerPeer, loopback_port: int) -> String:
	var me: SmallPackets = peer.get_meta(META, null)
	if me == null:
		return ""
	me._pump.mutex.lock()
	var ip: String = me._pump.remotes.get(loopback_port, "")
	me._pump.mutex.unlock()
	return ip


## Server (#801): the remote ENet sees on `loopback_port` is finished with, so its place is freed after RELEASE_MSEC
## instead of LINK_MSEC. A new connection from the same address and port takes the release back. `peer` is a host()'s.
static func release(peer: ENetMultiplayerPeer, loopback_port: int) -> void:
	var me: SmallPackets = peer.get_meta(META, null)
	if me == null:
		return
	me._pump.mutex.lock()
	me._pump.released[loopback_port] = Time.get_ticks_msec() + RELEASE_MSEC
	me._pump.mutex.unlock()


## Server (#836): the remote on `loopback_port` has logged in, so MAX_BYTES_BEFORE_LOGIN no longer holds it. `peer` is
## a host()'s.
static func accept(peer: ENetMultiplayerPeer, loopback_port: int) -> void:
	var me: SmallPackets = peer.get_meta(META, null)
	if me == null:
		return
	me._pump.mutex.lock()
	me._pump.accepted[loopback_port] = true
	me._pump.mutex.unlock()


## Server, tests only (#836): MAX_LINKS_PER_ADDRESS for this server, for a test that needs more from one machine.
static func set_per_address(peer: ENetMultiplayerPeer, n: int) -> void:
	var me: SmallPackets = peer.get_meta(META, null)
	if me != null:
		me._pump.per_address = n


## A server's ENet peer whose public port is `port` on `bind`. Returns [peer (null on failure), Error].
static func host(bind: String, port: int, max_peers: int) -> Array:
	# PacketPeerUDP takes no names (a host may be told to listen on one, e.g. Fly's `fly-global-services`)
	var ip := bind if bind == "*" or bind.is_valid_ip_address() else IP.resolve_hostname(bind)
	if ip.is_empty():
		return [null, ERR_CANT_RESOLVE]
	var pump := Pump.new()
	var err := pump.outer.bind(port, ip)
	if err != OK:
		return [null, err]
	var peer := ENetMultiplayerPeer.new()
	peer.set_bind_ip(LOOPBACK)
	err = peer.create_server(0, max_peers)
	if err != OK:
		return [null, err]
	pump.enet_port = peer.host.get_local_port()
	return [peer, _own(peer, pump)]


## A client's ENet peer that connects to `address`:`port`. Returns [peer (null on failure), Error].
static func join(address: String, port: int) -> Array:
	var ip := address if address.is_valid_ip_address() else IP.resolve_hostname(address)
	if ip.is_empty():
		return [null, ERR_CANT_RESOLVE]
	var pump := Pump.new()
	var err := pump.outer.connect_to_host(ip, port)
	if err != OK:
		return [null, err]
	pump.client = Link.new()
	err = pump.client.inner.bind(0, LOOPBACK)
	if err != OK:
		return [null, err]
	var peer := ENetMultiplayerPeer.new()
	err = peer.create_client(LOOPBACK, pump.client.inner.get_local_port())
	if err != OK:
		return [null, err]
	return [peer, _own(peer, pump)]


static func _own(peer: ENetMultiplayerPeer, pump: Pump) -> Error:
	var me := SmallPackets.new()
	me._pump = pump
	var err := me._thread.start(pump.run)
	peer.set_meta(META, me)
	return err


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE and _thread != null and _thread.is_started():
		_pump.stopping = true
		_thread.wait_to_finish()


## `packet` as what goes on the wire: itself when it fits, else its pieces, numbered `number`. Empty when it is too large
## for MAX_PIECES (ENet never makes one).
static func split(packet: PackedByteArray, number: int) -> Array[PackedByteArray]:
	if packet.size() <= MAX_PACKET:
		return [packet]
	var out: Array[PackedByteArray] = []
	var count := ceili(packet.size() / float(SHARE))
	if count > MAX_PIECES:
		return out
	for i in count:
		var piece := PackedByteArray([MAGIC_0, MAGIC_1, number & 0xFF, (number >> 8) & 0xFF, i, count])
		piece.append_array(packet.slice(i * SHARE, (i + 1) * SHARE))
		out.append(piece)
	return out


static func is_piece(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 2 and bytes[0] == MAGIC_0 and bytes[1] == MAGIC_1


## What MAX_LINKS_PER_ADDRESS counts (#836): an IPv4 address, or an IPv6 one's /64 (Godot writes all eight groups).
static func _address_key(ip: String) -> String:
	return ":".join(ip.split(":").slice(0, 4))


## ENet's first packet of a connection: it has no peer number yet (0xFFF; the top 4 bits are flags).
static func is_connect(bytes: PackedByteArray) -> bool:
	return bytes.size() >= 2 and (bytes[0] & 0x0F) == 0x0F and bytes[1] == 0xFF


## Puts one remote's pieces back together.
class Joiner:
	var _waiting := {} # packet number -> [first heard (msec), piece count, {index: share}], oldest first

	## The whole packet once `piece` completes it, else empty. `now` is in msec.
	func add(piece: PackedByteArray, now: int) -> PackedByteArray:
		var none := PackedByteArray()
		if piece.size() <= HEADER or piece.size() > MAX_PACKET:
			return none
		var index := piece[4]
		var count := piece[5]
		if count < 2 or count > MAX_PIECES or index >= count:
			return none
		if index < count - 1 and piece.size() != MAX_PACKET:
			return none # only the last piece is short
		var number := piece.decode_u16(2)
		var entry: Array = _waiting.get(number, [])
		if entry.is_empty() or entry[1] != count or now - int(entry[0]) > WAIT_MSEC:
			_waiting.erase(number) # so a new entry goes to the end
			entry = [now, count, {}]
			_waiting[number] = entry
			if _waiting.size() > MAX_WAITING:
				_waiting.erase(_waiting.keys()[0])
		var shares: Dictionary = entry[2]
		if not shares.has(index):
			shares[index] = piece.slice(HEADER)
		if shares.size() < count:
			return none
		_waiting.erase(number)
		var whole := PackedByteArray()
		for i in count:
			whole.append_array(shares[i])
		return whole

	func waiting() -> int:
		return _waiting.size()


## One remote: its loopback socket to ENet, and its pieces.
class Link:
	var inner := PacketPeerUDP.new()
	var joiner := Joiner.new()
	var ip := ""
	var port := 0
	var address := "" # what MAX_LINKS_PER_ADDRESS counts (#836)
	var heard := 0 # msec
	var known := false # it has sent more than a first packet
	# #836: the connect id of the one ENet connection this link carries; what it has sent while not logged in; and
	# whether that went past MAX_BYTES_BEFORE_LOGIN, after which nothing of it reaches ENet.
	var connect_id := PackedByteArray()
	var bytes := 0
	var logged_in := false
	var dead := false
	var _number := 0

	func pieces(packet: PackedByteArray) -> Array[PackedByteArray]:
		if packet.size() > MAX_PACKET:
			_number = (_number + 1) & 0xFFFF
		return SmallPackets.split(packet, _number)


## What the thread runs. Once started, only the thread touches it, but for `stopping`, `per_address` (set_per_address,
## tests only) and what `mutex` guards.
class Pump:
	var outer := PacketPeerUDP.new()
	var client: Link # a client's one link; null on a server
	var links := {} # server: "ip:port" -> Link
	var remotes := {} # server: the loopback port a link reaches ENet from -> its remote's ip; read under `mutex`
	var released := {} # server: loopback port -> when (msec) its link goes; under `mutex`
	var accepted := {} # server (#836): loopback port -> true: its remote logged in; under `mutex`
	var mutex := Mutex.new()
	var enet_port := 0 # ENet's own loopback port
	var per_address := MAX_LINKS_PER_ADDRESS
	var stopping := false
	var _evict_at := 0 # msec; see EVICT_MSEC

	## Until `stopping`, then once more outward only: ENet has closed, and its goodbye is already in the sockets. (On
	## Linux a packet sent on to the closed ENet would make that socket report an error instead of the goodbye.)
	func run() -> void:
		while not stopping:
			var moved := _client_in() if client != null else _server_in(Time.get_ticks_msec())
			if not (_client_out() if client != null else _server_out(Time.get_ticks_msec())) and not moved:
				OS.delay_usec(1000)
		if client != null:
			_client_out()
		else:
			_server_out(Time.get_ticks_msec())

	func _client_out() -> bool:
		var moved := false
		for _i in BURST:
			if client.inner.get_available_packet_count() <= 0:
				break
			var packet := client.inner.get_packet()
			if enet_port == 0 and SmallPackets.is_connect(packet):
				enet_port = client.inner.get_packet_port() # ENet's client socket has no port until it first sends
			if client.inner.get_packet_port() != enet_port:
				continue
			moved = true
			for piece in client.pieces(packet):
				outer.put_packet(piece)
		return moved

	func _client_in() -> bool:
		var moved := false
		for _i in BURST:
			if outer.get_available_packet_count() <= 0:
				break
			moved = true
			var packet := outer.get_packet()
			if SmallPackets.is_piece(packet):
				packet = client.joiner.add(packet, Time.get_ticks_msec())
			if not packet.is_empty() and enet_port != 0:
				client.inner.set_dest_address(LOOPBACK, enet_port)
				client.inner.put_packet(packet)
		return moved

	func _server_in(now: int) -> bool:
		var moved := false
		for _i in BURST:
			if outer.get_available_packet_count() <= 0:
				break
			moved = true
			var packet := outer.get_packet()
			var link := _link_for(outer.get_packet_ip(), outer.get_packet_port(), packet, now)
			if link == null:
				continue
			if SmallPackets.is_piece(packet):
				packet = link.joiner.add(packet, now)
			if SmallPackets.is_connect(packet) and not _takes_connect(link, packet, now):
				continue
			if not packet.is_empty() and not link.dead:
				link.inner.put_packet(packet)
		return moved

	## #836: each ENet connection takes one of ENet's slots, so a link carries one: a first packet goes through only
	## with the link's first connect id, or with the one new id a released link takes, which starts the link afresh.
	## True = forward it. (The id is the 37th to 40th byte of the command, after a header of 2 bytes, or 4 with the sent
	## time.)
	func _takes_connect(link: Link, packet: PackedByteArray, now: int) -> bool:
		var at := (4 if packet[0] & 0x80 else 2) + 40
		if packet.size() < at + 4:
			return false
		var id := packet.slice(at, at + 4)
		if link.connect_id.is_empty():
			link.connect_id = id
		if link.connect_id == id:
			return true
		var port := link.inner.get_local_port()
		mutex.lock()
		var freed: bool = released.erase(port)
		if freed:
			accepted.erase(port)
		mutex.unlock()
		if not freed:
			return false
		link.connect_id = id
		link.bytes = 0
		link.logged_in = false
		link.dead = false
		link.heard = now
		return true

	func _server_out(now: int) -> bool:
		var moved := false
		for key: String in links.keys():
			var link: Link = links[key]
			for _i in BURST:
				if link.inner.get_available_packet_count() <= 0:
					break
				moved = true
				outer.set_dest_address(link.ip, link.port)
				for piece in link.pieces(link.inner.get_packet()):
					outer.put_packet(piece)
			if now - link.heard > LINK_MSEC or _released(link, now):
				links.erase(key)
		return moved

	func _released(link: Link, now: int) -> bool:
		if released.is_empty(): # read without the lock: a release added right now is seen next turn
			return false
		mutex.lock()
		var port := link.inner.get_local_port()
		var due: bool = released.has(port) and now >= int(released[port])
		if due:
			released.erase(port)
			remotes.erase(port)
		mutex.unlock()
		return due

	## The link of the remote that sent `packet`: only ENet's first packet of a connection makes a new one, so stray and
	## forged packets cost nothing. null = drop it.
	func _link_for(ip: String, port: int, packet: PackedByteArray, now: int) -> Link:
		var key := "%s:%d" % [ip, port]
		var link: Link = links.get(key)
		var first := SmallPackets.is_connect(packet)
		if link == null:
			var address := SmallPackets._address_key(ip)
			if not first or _held_by(address) >= per_address or not _make_room(now):
				return null
			link = Link.new()
			if link.inner.connect_to_host(LOOPBACK, enet_port) != OK:
				return null
			link.ip = ip
			link.port = port
			link.address = address
			links[key] = link
			mutex.lock()
			remotes[link.inner.get_local_port()] = ip
			released.erase(link.inner.get_local_port()) # left by an earlier link that went before its release was due
			accepted.erase(link.inner.get_local_port()) # and nobody's login is this one's (#836)
			mutex.unlock()
			link.heard = now
		_count(link, packet.size())
		if not link.dead: # a dead one goes LINK_MSEC after its last forwarded packet, and gives up its place first
			link.heard = now
			link.known = link.known or not first
		return link

	## #836: before its login is accepted, a remote has MAX_BYTES_BEFORE_LOGIN.
	func _count(link: Link, size: int) -> void:
		if link.logged_in or link.dead:
			return
		link.bytes += size
		if link.bytes <= MAX_BYTES_BEFORE_LOGIN:
			return
		mutex.lock()
		link.logged_in = accepted.erase(link.inner.get_local_port())
		mutex.unlock()
		if not link.logged_in:
			link.dead = true
			link.known = false

	func _held_by(address: String) -> int:
		var n := 0
		for link: Link in links.values():
			n += int(link.address == address)
		return n

	## True when there is a place for a new remote. With all taken, the longest silent one goes: first one that never got
	## past its first packet, else one silent for LINK_IDLE_MSEC. A flood can keep newcomers out, but not push a player out.
	func _make_room(now: int) -> bool:
		if links.size() < MAX_LINKS:
			return true
		if now < _evict_at:
			return false
		_evict_at = now + EVICT_MSEC
		var worst := ""
		for key: String in links:
			var link: Link = links[key]
			if link.known and now - link.heard < LINK_IDLE_MSEC:
				continue
			if worst.is_empty() or [link.known, link.heard] < [links[worst].known, links[worst].heard]:
				worst = key
		if worst.is_empty():
			return false
		links.erase(worst)
		return true
