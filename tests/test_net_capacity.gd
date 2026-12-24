extends SceneTree
## Raid capacity (#264 D3, #36 S2 criterion S2.6; design.md "Networking": the server caps a raid at 8 players).
## Run: godot --headless --path . -s tests/test_net_capacity.gd
## In process on tests/net_harness.gd: one server and 8 real ENet clients over 127.0.0.1, each through the real hello and
## dev login, each receiving snapshots. Then a 9th player is refused "full" at its hello (#836: ENet itself has more
## slots, so connections that never log in take no player's place), its profile file untouched, and the 8 are
## unaffected. A player that leaves, or is dropped, frees its relay place in about a second (#836). Its owner is
## refused "full" too once others have taken the player's places, and a connection that never logs in keeps its relay
## place when it goes.

const NetHarness := preload("res://tests/net_harness.gd")
const CLIENTS := 8
var H: NetHarness


func _initialize() -> void:
	H = NetHarness.new(self)
	H.arm_watchdog(NetHarness.WATCHDOG_SEC + 30.0)
	await process_frame
	await _run()
	H.check(H.profile_untouched(), "the sentinel Profile.current is unchanged after the server ran")
	H.cleanup()
	print("net capacity tests: %d checks, %d failed" % [H.checks, H.failures])
	quit(1 if H.failures > 0 else 0)


func _run() -> void:
	if not await H.start(NetHarness.SEED): # server + A + B
		return
	var silent: Array[ENetMultiplayerPeer] = []
	for i in CLIENTS:
		silent.append(SmallPackets.join("127.0.0.1", H.port)[0])
	var all_up := func() -> bool:
		var up := true
		for p in silent:
			p.poll()
			up = up and p.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
		return up
	if not await H.wait(all_up, "A7 8 connections that say no hello"):
		return
	var clients: Array[NetRaid] = [H.A, H.B]
	for i in range(2, CLIENTS):
		var c := H.branch("C%d" % i)
		H.check(c.start_client("127.0.0.1", H.port) == OK, "client %d starts" % (i + 1))
		clients.append(c)
	if not await H.wait(func() -> bool: return clients.all(func(c: NetRaid) -> bool: return c.client != null),
			"all 8 clients to join"):
		return
	H.check(true, "A7 8 clients joined through the real hello and dev login, past 8 silent connections")
	for p in silent:
		p.close()
	var ids: Array[int] = []
	for c in clients:
		ids.append(c.my_id)
	var seen_before := _seen(clients)
	if not await H.wait(func() -> bool: return _all_advanced(clients, seen_before), "a snapshot at every client"):
		return
	H.check(true, "each of the 8 clients receives snapshots")
	H.check(H.S.server.peers.size() == CLIENTS, "the server lists 8 peers")
	H.check(H.S.avatars_node.get_child_count() == CLIENTS, "the server has 8 avatars")

	var file := "%s/dev_t_ninth.json" % NetHarness.PROFILE_DIR
	var saved := Profile.new()
	saved.path = file
	saved.raid_in_progress = true # admitting it would resolve this as a death
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(NetHarness.PROFILE_DIR))
	H.check(saved.save(), "fixture: the 9th player's profile file")
	var filed := FileAccess.get_file_as_string(file)

	var ninth := H.branch("Ninth")
	H.check(ninth.start_client("127.0.0.1", H.port) == OK, "the 9th client starts connecting")
	await H.wait(func() -> bool: return ninth.client != null or not ninth.login_error.is_empty(), "the 9th's answer")
	H.check(ninth.client == null and ninth.login_error == "full",
			"A7 the 9th player is refused full (%s)" % ninth.login_error)
	H.check(FileAccess.get_file_as_string(file) == filed and not H.S.profiles.holds("dev_t_ninth"),
			"A7 and its profile file is untouched")
	H.check(H.S.server.peers.size() == CLIENTS and H.S.avatars_node.get_child_count() == CLIENTS,
			"the server still lists 8 peers and 8 avatars")
	var seen_after := _seen(clients)
	if await H.wait(func() -> bool: return _all_advanced(clients, seen_after), "new snapshots at all 8 after the 9th"):
		H.check(true, "the 8 are still receiving new snapshots")
	var still := true
	for c in clients:
		still = still and c.multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED \
				and c.client != null and H.S.server.peers.has(c.my_id)
	H.check(still, "the 8 are still connected")
	H.check(H.S.server.peers.size() == CLIENTS and H.S.avatars_node.get_child_count() == CLIENTS,
			"the server still lists 8 avatars")

	var enet := H.S.multiplayer.multiplayer_peer as ENetMultiplayerPeer
	var relay_port := func(c: NetRaid) -> int: return enet.get_peer(c.my_id).get_remote_port()
	var left: int = relay_port.call(clients[7])
	var dropped: int = relay_port.call(clients[6])
	H.check(SmallPackets.remote_ip(enet, left) == "127.0.0.1", "A8 fixture: the relay holds the player's place")
	clients[7].leave_to_menu()
	H.check(await H.wait(func() -> bool: return SmallPackets.remote_ip(enet, left) == "", "the leaver's place", 2.5),
			"A8 a player that leaves frees its relay place in about a second")
	H.S.drop_peer(H.S.server.peers[clients[6].my_id])
	var freed := func() -> bool: return SmallPackets.remote_ip(enet, dropped) == ""
	H.check(await H.wait(freed, "the dropped one's place", 2.5), "A8 and so does one the server drops")
	await _held_owner_when_full(ids[7])
	await _never_logged_in(enet)


## #836: a held avatar holds no player's place, so its owner is refused "full" while 8 others are connected.
func _held_owner_when_full(held: int) -> void:
	var others: Array[NetRaid] = [H.branch("E"), H.branch("F")]
	for c in others:
		c.start_client("127.0.0.1", H.port)
	if not await H.wait(func() -> bool: return others.all(func(c: NetRaid) -> bool: return c.client != null),
			"two newcomers in the free places"):
		return
	H.check(H.S.server.links.size() == CLIENTS and H.S.server.peers[held].disconnected,
			"A7 fixture: 8 players connected and the leaver's avatar still held")
	var back := H.branch("Back")
	back.config["dev_login"] = "t_c7" # the leaver
	back.start_client("127.0.0.1", H.port)
	await H.wait(func() -> bool: return back.client != null or not back.login_error.is_empty(), "the owner's answer")
	H.check(back.client == null and back.login_error == "full" and H.S.server.peers[held].disconnected,
			"A7 a held avatar's owner is refused full while 8 others are connected (%s)" % back.login_error)


## #836: a connection that never logs in keeps its relay place after it goes, whether it leaves or the server's hello
## timeout ends it, so connecting and leaving passes no cap.
func _never_logged_in(enet: ENetMultiplayerPeer) -> void:
	var leaver: ENetMultiplayerPeer = SmallPackets.join("127.0.0.1", H.port)[0]
	var timed: ENetMultiplayerPeer = SmallPackets.join("127.0.0.1", H.port)[0]
	var ids: Array[int] = [leaver.get_unique_id(), timed.get_unique_id()]
	var there := func() -> bool:
		leaver.poll()
		timed.poll()
		return ids.all(func(id: int) -> bool: return id in H.S.multiplayer.get_peers())
	if not await H.wait(there, "two connections that say no hello"):
		return
	var ports := ids.map(func(id: int) -> int: return enet.get_peer(id).get_remote_port())
	var refused := H.S.refused
	leaver.close()
	var left := func() -> bool:
		timed.poll()
		return not ids[0] in H.S.multiplayer.get_peers()
	if not await H.wait(left, "the server to hear one leave", 3.0):
		return
	var timed_out := func() -> bool:
		if timed.get_connection_status() != MultiplayerPeer.CONNECTION_DISCONNECTED:
			timed.poll()
		return not ids[1] in H.S.multiplayer.get_peers()
	if not await H.wait(timed_out, "the server to time the other out", NetRaid.HELLO_TIMEOUT_SEC + 3.0):
		return
	H.check(H.S.refused == refused + 1, "A8 fixture: one left by itself, the server refused the other")
	await H.ticks(180) # 3 s, well past RELEASE_MSEC
	H.check(SmallPackets.remote_ip(enet, ports[0]) == "127.0.0.1",
			"A8 a connection that never logged in keeps its relay place when it leaves")
	H.check(SmallPackets.remote_ip(enet, ports[1]) == "127.0.0.1", "A8 and when the server times it out")
	timed.close()


func _seen(clients: Array[NetRaid]) -> Array[int]:
	var out: Array[int] = []
	for c in clients:
		out.append(c.client.newest_tick)
	return out


func _all_advanced(clients: Array[NetRaid], before: Array[int]) -> bool:
	for i in clients.size():
		if clients[i].client == null or clients[i].client.newest_tick <= before[i]:
			return false
	return true
