extends SceneTree
## The low-health cue (#776). Run: godot --headless --path . -s tests/test_low_health.gd
## LowHealth is stepped by hand (the clock never decides a check); the offline HUD is the real main scene and the
## networked client's is a real server and client on tests/net_harness.gd. Sounds are read from Sfx.sink.
## Exits 1 on any failed check.

const MAIN_SCENE := preload("res://scenes/main.tscn")
const NetHarness := preload("res://tests/net_harness.gd")
const TEST_SETTINGS := "user://test_low_health_settings.cfg"

var _checks := 0
var _failures := 0


func _initialize() -> void:
	await process_frame
	Sfx.settings_path = TEST_SETTINGS # never touch the player's real settings
	var profile := Profile.new()
	profile.read_only = true # raid ends below bank nothing
	Profile.current = profile
	test_the_sound_exists()
	test_enters_at_a_quarter_health_and_not_above()
	test_repeats_on_its_interval_without_spam()
	test_stops_on_heal_death_and_raid_over()
	await test_offline_hud()
	await test_net_hud()
	Sfx.sink = null
	Sfx.stop_all()
	print("low health tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func record() -> Array:
	Sfx.sink = []
	return Sfx.sink


func plays(sink: Array) -> int:
	return sink.filter(func(c: Dictionary) -> bool: return c.name == &"low_health").size()


## A cue on a bare player, outside the tree so only the test steps it.
func make_cue(hp: float, max_hp := 100.0) -> Array:
	var p := Player.new()
	p.max_hp = max_hp
	p.hp = hp
	var cue := LowHealth.new()
	cue.player = p
	return [cue, p]


func free_pair(pair: Array) -> void:
	(pair[0] as Node).free()
	(pair[1] as Node).free()


func test_the_sound_exists() -> void:
	check(Sfx.stream(&"low_health") != null, "the low_health sound loads")
	check(Sfx.voice_db(&"low_health", 0.0) == 0.0, "the low-health sound is not trimmed with the combat sounds")


func test_enters_at_a_quarter_health_and_not_above() -> void:
	var sink := record()
	var pair := make_cue(25.5)
	var cue: LowHealth = pair[0]
	var p: Player = pair[1]
	cue.step(0.1)
	check(not cue.active and not cue.visible and plays(sink) == 0, "above 25% nothing shows or plays")
	p.hp = 25.0
	cue.step(0.1)
	check(cue.active and cue.visible and plays(sink) == 1, "at exactly 25%% the cue shows and plays once (%d)" % plays(sink))
	check(p.hp == 25.0 and p.max_hp == 100.0, "the cue changes no state")
	free_pair(pair)
	sink.clear()
	var big := make_cue(51.0, 200.0)
	(big[0] as LowHealth).step(0.1)
	check(plays(sink) == 0, "with 200 max HP, 51 is not low")
	(big[1] as Player).hp = 50.0
	(big[0] as LowHealth).step(0.1)
	check((big[0] as LowHealth).active and plays(sink) == 1, "with 200 max HP, 50 is low")
	free_pair(big)
	var none := LowHealth.new()
	none.step(0.1)
	check(not none.active, "without a player the cue stays off")
	none.free()


func test_repeats_on_its_interval_without_spam() -> void:
	var sink := record()
	var pair := make_cue(20.0)
	var cue: LowHealth = pair[0]
	var p: Player = pair[1]
	cue.step(0.1)
	for i in 15:
		cue.step(0.1)
	check(plays(sink) == 1, "one sound on entering, none for 1.5 s however many frames pass (%d)" % plays(sink))
	p.hp = 10.0
	cue.step(0.0)
	check(plays(sink) == 1, "more damage while already low does not replay it")
	cue.step(0.15)
	check(plays(sink) == 2, "it repeats about 1.6 s after the first (%d)" % plays(sink))
	cue.step(1.5)
	check(plays(sink) == 2, "not before the next interval")
	cue.step(0.15)
	check(plays(sink) == 3, "and again on the next one (%d)" % plays(sink))
	cue.step(10.0)
	check(plays(sink) == 4, "a long hitch plays it once, not a burst (%d)" % plays(sink))
	var entry: Dictionary = sink[0]
	check(not entry.positional and entry.bus == Sfx.BUS, "a player sound on the SFX bus")
	free_pair(pair)


func test_stops_on_heal_death_and_raid_over() -> void:
	var sink := record()
	var pair := make_cue(20.0)
	var cue: LowHealth = pair[0]
	var p: Player = pair[1]
	cue.step(0.1)
	p.hp = 26.0
	cue.step(0.1)
	cue.step(5.0)
	check(not cue.active and not cue.visible and plays(sink) == 1, "healing above 25% stops it")
	p.hp = 20.0
	cue.step(0.1)
	check(cue.active and plays(sink) == 2, "dropping low again plays it at once")
	p.hp = 0.0
	cue.step(0.1)
	cue.step(5.0)
	check(not cue.active and not cue.visible and plays(sink) == 2, "death stops it")
	p.hp = 20.0
	var over := [false]
	cue.is_over = func() -> bool: return over[0]
	cue.step(0.1)
	check(cue.active and plays(sink) == 3, "fixture: low again, the raid running")
	over[0] = true
	cue.step(0.1)
	cue.step(5.0)
	check(not cue.active and not cue.visible and plays(sink) == 3, "the raid ending stops it")
	free_pair(pair)


# --- the two HUDs -----------------------------------------------------------------------------------------------------

func cue_under(node: Node) -> LowHealth:
	for c in node.get_children():
		if c is LowHealth:
			return c
	return null


func frames(n: int) -> void:
	for i in n:
		await process_frame


## Each way the offline raid ends for a low player: the clock running out, extraction, death.
func test_offline_hud() -> void:
	for ending in ["MIA", "extraction", "death"]:
		var main: Node = MAIN_SCENE.instantiate()
		root.add_child(main)
		await frames(3)
		var p: Player = main.get_node("Player")
		var raid: Raid = main.get_node("Raid")
		var cue := cue_under(main.get_node("HUD"))
		check(cue != null, "%s: the offline HUD has the cue" % ending)
		if cue != null:
			var sink := record()
			check(not cue.visible, "%s: nothing at full health" % ending)
			p.hp = 20.0
			await frames(3)
			check(cue.active and cue.visible and plays(sink) == 1, "%s: low health shows the cue and plays it once (%d)" % [ending, plays(sink)])
			match ending:
				"MIA":
					raid.time_left = 0.0
					await physics_frame
					await physics_frame
				"extraction":
					raid.run.end(Raid.Outcome.EXTRACTED)
				"death":
					p.take_damage(1000.0)
			await frames(3)
			check(raid.is_over(), "%s: fixture: the raid is over" % ending)
			check(not cue.active and not cue.visible and plays(sink) == 1, "%s: the cue is gone, also with the game paused" % ending)
		paused = false
		root.remove_child(main)
		main.free()


## The networked client's HUD works from the HP the server sends it.
func test_net_hud() -> void:
	var H := NetHarness.new(self)
	H.arm_watchdog(120.0)
	if await H.start(NetHarness.SEED, false, false):
		var A: NetRaid = H.A
		A.build_hud()
		var cue := cue_under(A.raid_hud)
		H.check(cue != null, "the net HUD has the cue")
		if cue != null:
			var sink := record()
			var server_avatar := H.avatar(H.a_id)
			server_avatar.hp = 20.0
			await H.wait(func() -> bool: return cue.active, "the client's cue to start from the mirrored HP")
			H.check(cue.visible and A.client.local.hp == 20.0 and server_avatar.hp == 20.0 and plays(sink) >= 1,
					"the net HUD shows and plays it, changing no HP")
			server_avatar.hp = 80.0
			await H.wait(func() -> bool: return not cue.active, "the client's cue to stop on healing")
			H.check(not cue.visible, "healing hides it")
			server_avatar.hp = 20.0
			await H.wait(func() -> bool: return cue.active, "the client's cue to start again")
			server_avatar.take_damage(1000.0)
			await H.wait(func() -> bool: return A.client.result != null and not cue.active, "death to end the client's cue")
			H.check(not cue.visible, "nothing left once this avatar's raid is over")
	H.cleanup()
	_checks += H.checks
	_failures += H.failures
