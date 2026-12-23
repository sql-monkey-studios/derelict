extends SceneTree
## Headless tests for the pure RaidEvents helpers a client and the server both use to derive the same raid (#327) and
## for Raid.duration_for (#475). Run: godot --headless --path . -s tests/test_raid_events_helpers.gd

const K := RaidEvents.Kind

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_zone_flags()
	test_breach_zone_index_without_a_breach()
	test_breach_zone_index_for_a_breach_seed()
	test_restore_power_during_a_blackout()
	test_restore_power_without_a_blackout()
	test_duration_for()
	print("raid events helpers tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func zone(kind: String, concealed := false, conditional := false) -> ExtractZone:
	var z := ExtractZone.new()
	z.kind = kind
	z.concealed = concealed
	z.conditional = conditional
	return z


func free_zones(zones: Array[ExtractZone]) -> void:
	for z in zones:
		z.free()


## The first seed at or after `from` whose roll is (or, with want false, is not) a hull breach.
func find_seed(want_breach: bool, from := 0) -> int:
	var s := from
	while (RaidEvents.roll(s) == K.BREACH) != want_breach:
		s += 1
	return s


func test_zone_flags() -> void:
	var zones: Array[ExtractZone] = [
		zone("open"),
		zone(""),
		zone("conditional", false, true),
		zone("open", true),
		zone("oneshot"),
		zone("open", false, true),
	]
	check(RaidEvents.zone_flags(zones) == [false, false, true, true, true, true],
		"zone_flags: open and empty-kind plain zones are false; conditional, concealed and other kinds are true, in input order (got %s)" % [RaidEvents.zone_flags(zones)])
	var reversed: Array[ExtractZone] = zones.duplicate()
	reversed.reverse()
	check(RaidEvents.zone_flags(reversed) == [true, true, true, true, false, false], "zone_flags follows the order of the input array")
	check(RaidEvents.zone_flags([] as Array[ExtractZone]).is_empty(), "zone_flags of no zones is empty")
	free_zones(zones)


func test_breach_zone_index_without_a_breach() -> void:
	var zones: Array[ExtractZone] = [zone("open"), zone("open"), zone("open")]
	var ok := true
	var s := 0
	for i in 5:
		s = find_seed(false, s + 1)
		ok = ok and RaidEvents.breach_zone_index(s, zones) == -1
	check(ok, "breach_zone_index is -1 for seeds whose roll is not a breach")
	free_zones(zones)


func test_breach_zone_index_for_a_breach_seed() -> void:
	var zones: Array[ExtractZone] = [zone("open"), zone("conditional", false, true), zone("open"), zone("open", true)]
	var s := 0
	var ok := true
	var stable := true
	var in_range := true
	for i in 8:
		s = find_seed(true, s + 1)
		var idx := RaidEvents.breach_zone_index(s, zones)
		ok = ok and idx == RaidEvents.breach_index(s, RaidEvents.zone_flags(zones))
		in_range = in_range and idx >= 0 and idx < zones.size()
		for j in 3:
			stable = stable and RaidEvents.breach_zone_index(s, zones) == idx
	check(ok, "breach_zone_index equals breach_index(seed, zone_flags(zones)) for breach seeds")
	check(in_range, "breach_zone_index of a breach seed is a valid index into the zones")
	check(stable, "breach_zone_index gives the same answer on repeated calls")
	# One plain exit has to stay open, so a breach seed with a single plain zone has nothing to close.
	var lone: Array[ExtractZone] = [zone("open")]
	check(RaidEvents.breach_zone_index(find_seed(true), lone) == -1, "a breach seed with one plain zone closes nothing (-1)")
	free_zones(zones)
	free_zones(lone)


func test_restore_power_during_a_blackout() -> void:
	var ev := RaidEvents.new()
	var light := PointLight2D.new()
	light.visible = false
	ev.lights = [light]
	ev.blackout_left = 30.0
	var said: Array[String] = []
	var states: Array[bool] = []
	ev.announced.connect(func(t: String) -> void: said.append(t))
	ev.blackout_changed.connect(func(a: bool) -> void: states.append(a))
	ev.restore_power()
	check(ev.blackout_left == 0.0, "restore_power zeroes blackout_left")
	check(light.visible, "restore_power turns the lights back on")
	check(states == [false], "restore_power reports the blackout as over (got %s)" % [states])
	check(said == ["POWER RESTORED"], "restore_power announces POWER RESTORED once (got %s)" % [said])
	ev.restore_power()
	check(said.size() == 1, "a second restore_power announces nothing more")
	light.free()
	ev.free()


func test_restore_power_without_a_blackout() -> void:
	var ev := RaidEvents.new()
	var light := PointLight2D.new()
	light.visible = false
	ev.lights = [light]
	var said: Array[String] = []
	var changes := [0]
	ev.announced.connect(func(t: String) -> void: said.append(t))
	ev.blackout_changed.connect(func(_a: bool) -> void: changes[0] += 1)
	ev.restore_power()
	check(said.is_empty() and ev.announcement == "", "restore_power with no blackout announces nothing")
	check(ev.blackout_left == 0.0 and not light.visible and changes[0] == 0, "restore_power with no blackout changes nothing")
	light.free()
	ev.free()


func test_duration_for() -> void:
	var level := Level.fixed()
	level.lair_rect = Rect2(0, 0, 160, 160)
	check(level.has_lair() and Raid.duration_for(level) == Raid.BOSS_DURATION, "duration_for a level with a lair is BOSS_DURATION")
	level.lair_rect = Rect2()
	check(not level.has_lair() and Raid.duration_for(level) == Raid.NORMAL_DURATION, "duration_for a level without a lair is NORMAL_DURATION")
	check(Raid.duration_for(null) == Raid.NORMAL_DURATION, "duration_for null is NORMAL_DURATION")
	check(Raid.BOSS_DURATION > Raid.NORMAL_DURATION, "the boss cap is longer than the normal one")
	level.free()
