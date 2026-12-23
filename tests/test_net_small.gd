extends SceneTree
## Small net classes with no other coverage (#365): LogResultSink, SteamTicket, NetRaidHud, CosmeticGrenade.
## Run: godot --headless --path . -s tests/test_net_small.gd

var _checks := 0
var _failures := 0


## Stands in for GodotSteam's `Steam` singleton: getAuthSessionTicket returns whatever `reply` holds.
class StubSteam:
	extends Object
	var reply: Variant = null

	func getAuthSessionTicket() -> Variant:
		return reply


func _initialize() -> void:
	test_log_result_sink()
	test_steam_ticket()
	test_net_raid_hud()
	test_cosmetic_grenade()
	print("net small tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(ok: bool, what: String) -> void:
	_checks += 1
	if ok:
		print("PASS: %s" % what)
	else:
		_failures += 1
		print("FAIL: %s" % what)


func test_log_result_sink() -> void:
	var s := RaidStats.new()
	s.finish(Raid.Outcome.EXTRACTED, 120, 0, 3)
	s.exit_name = "Hangar"
	s.item_lines = ["Scrap x2", "Cell x1"]
	s.item_value = 75
	s.kills_by_type = {"drone": 2}
	var line := LogResultSink.line(s)
	check(line == "NET: raid result EXTRACTED, extract Hangar, 2 item lines (75 cr), 120 XP, 2 kills",
		"LogResultSink.line format (got: %s)" % line)
	var d := RaidStats.new()
	d.finish(Raid.Outcome.KIA, 0, 0, 1)
	check(LogResultSink.line(d).contains("extract -,"), "LogResultSink.line shows '-' for no exit")
	var pid := "steam_76561198000000001"
	var sink := LogResultSink.new()
	check(not LogResultSink.line(s).contains(pid) and not LogResultSink.line(s).contains("steam_"),
		"LogResultSink.line contains no player id")
	sink.receive(pid, s) # must not error


func test_steam_ticket() -> void:
	if Engine.has_singleton("Steam"):
		print("SKIP: Steam singleton present, absent-case not testable")
		return
	var t := SteamTicket.fetch()
	check(t is PackedByteArray and t.is_empty(), "SteamTicket.fetch is empty without the Steam singleton")
	var stub := StubSteam.new()
	Engine.register_singleton("Steam", stub)
	# size 4 of a 6-byte buffer: trimmed to the first 4 bytes
	stub.reply = {"id": 1, "buffer": PackedByteArray([1, 2, 3, 4, 9, 9]), "size": 4}
	check(SteamTicket.fetch() == PackedByteArray([1, 2, 3, 4]), "SteamTicket.fetch trims the buffer to size")
	stub.reply = {"id": 1, "buffer": PackedByteArray([5, 6, 7]), "size": 3}
	check(SteamTicket.fetch() == PackedByteArray([5, 6, 7]), "SteamTicket.fetch returns an exact-size ticket as is")
	stub.reply = {"id": 1, "buffer": PackedByteArray()}
	check(SteamTicket.fetch().is_empty(), "SteamTicket.fetch is empty for an empty buffer")
	var big := PackedByteArray()
	big.resize(NetAuth.MAX_TICKET_BYTES + 1)
	big.fill(1)
	stub.reply = {"id": 1, "buffer": big, "size": big.size()}
	check(SteamTicket.fetch().is_empty(), "SteamTicket.fetch is empty for a ticket over MAX_TICKET_BYTES")
	stub.reply = "garbage"
	check(SteamTicket.fetch().is_empty(), "SteamTicket.fetch is empty for a non-dictionary reply")
	Engine.unregister_singleton("Steam")
	stub.free()
	check(SteamTicket.fetch().is_empty(), "SteamTicket.fetch is empty again after the stub is unregistered")


func test_net_raid_hud() -> void:
	var hud := NetRaidHud.new()
	check(not hud.clock_shown() and not hud.extract_shown(), "NetRaidHud hidden with no client")
	var c := NetClient.new(null, null)
	hud.client = c
	check(not hud.clock_shown(), "NetRaidHud clock hidden before the server has said the time")
	c.set_raid_state(100.0, 0.0, 5.0, "Hangar", "open")
	check(hud.clock_shown(), "NetRaidHud clock shown once the time is known")
	check(hud.extract_shown(), "NetRaidHud extract bar shown in a normal open zone")
	c.set_raid_state(100.0, 0.0, 5.0, "", "")
	check(hud.clock_shown() and not hud.extract_shown(), "NetRaidHud no extract bar outside a zone")
	c.set_raid_state(100.0, 0.0, 0.0, "Smuggler", "smuggler")
	check(hud.clock_shown() and not hud.extract_shown(),
		"NetRaidHud instant smuggler (0 extract seconds) has no bar (#310, #319)")
	c.set_raid_state(100.0, 0.0, 5.0, "Hangar", "open")
	c.result = RaidStats.new()
	check(not hud.clock_shown() and not hud.extract_shown(), "NetRaidHud hidden once the result has arrived")
	hud.free()


func test_cosmetic_grenade() -> void:
	var g := CosmeticGrenade.new()
	g.velocity = Vector2(10, 0)
	g.gravity = 100.0
	g.advance(0.25)
	g.advance(0.25)
	check(is_equal_approx(g.age, 0.5), "CosmeticGrenade.advance ages outside the tree (age %.2f)" % g.age)
	check(g.global_position == Vector2.ZERO and g.velocity == Vector2(10, 0),
		"CosmeticGrenade stays inert outside the tree")
	var as_var: Variant = g
	check(not (as_var is Grenade), "CosmeticGrenade is not a Grenade")
	g.free()
