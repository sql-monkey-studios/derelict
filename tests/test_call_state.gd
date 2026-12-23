extends SceneTree
## Headless tests for the call telemetry sampler (#778): CallState reads the running game and queues events on the link.
## Seams: the events a recording link (tests/fake_call_link.gd, never the hub) receives, against the real main.tscn,
## stash screen, space map and a real client/server raid (tests/net_harness.gd).
## Run: godot --headless --path . -s tests/test_call_state.gd

const FakeRecorder := preload("res://tests/fake_call_recorder.gd")
const FakeLink := preload("res://tests/fake_call_link.gd")
const NetHarness := preload("res://tests/net_harness.gd")
const TMP := "user://test_call_state_profile.json"
const T0 := 1_000_000_000
const VERSION_KEY := "application/config/version"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	Profile.save_path = TMP
	test_autoload()
	test_build_version()
	await test_offline_raid()
	await test_scene_changes_are_sent_at_once()
	await test_tutorial_and_boarding()
	await test_space_map_speed()
	await test_sampler_runs_by_itself()
	await test_networked_raid()
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))
	print("call state tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func fresh_profile(tutorial_done := true) -> void:
	Profile.current = Profile.new()
	Profile.current.tutorial_done = tutorial_done


func make_link() -> FakeLink:
	var link := FakeLink.new()
	link.now_ms_override = T0
	root.add_child(link)
	return link


func make_sampler(link: FakeLink) -> CallState:
	var s := CallState.new()
	s.link = link
	root.add_child(s)
	return s


func open_scene(path: String) -> Node:
	var scene: Node = (load(path) as PackedScene).instantiate()
	root.add_child(scene)
	current_scene = scene
	return scene


func close_scene(scene: Node) -> void:
	paused = false
	scene.queue_free()
	await process_frame
	await process_frame


## The recorded states must pass the hub's limits, or the hub silently drops keys.
func within_hub_limits(events: Array) -> bool:
	var kind_re := RegEx.create_from_string("^[a-z_]{1,24}$")
	var key_re := RegEx.create_from_string("^[a-z][a-z0-9_]{0,23}$")
	for e in events:
		if kind_re.search(e.kind) == null or e.state.size() > 16:
			return false
		for k: String in e.state:
			var v: Variant = e.state[k]
			if key_re.search(k) == null or not (v is int or v is float or v is bool or v is String):
				return false
			if v is String and (v.length() > 80 or v.contains("://")):
				return false
	return true


func test_autoload() -> void:
	var feed := root.get_node_or_null("CallFeed")
	check(feed is CallLink, "the CallFeed autoload is a CallLink")
	check(feed != null and feed.process_mode == Node.PROCESS_MODE_ALWAYS and not feed.is_joined(),
		"it runs while paused and is not joined at launch")


func test_build_version() -> void:
	var was: Variant = ProjectSettings.get_setting(VERSION_KEY, "")
	ProjectSettings.set_setting(VERSION_KEY, "")
	check(CallState.build() == "dev", "no version set: the build is 'dev'")
	ProjectSettings.set_setting(VERSION_KEY, "1.2.3")
	check(CallState.build() == "1.2.3", "else the project's version")
	ProjectSettings.set_setting(VERSION_KEY, "v".repeat(60))
	check(CallState.build().length() == 40, "cut to the hub's 40 characters")
	ProjectSettings.set_setting(VERSION_KEY, "https://example.invalid/b1")
	check(CallState.build() == "dev", "never an address")
	ProjectSettings.set_setting(VERSION_KEY, was)


func test_offline_raid() -> void:
	fresh_profile()
	var link := make_link()
	var sampler := make_sampler(link)
	var main := open_scene("res://scenes/main.tscn") as Main
	sampler.poll()
	check(link.recorded.is_empty(), "not joined: the sampler queues nothing")

	link.pretend_joined()
	sampler.poll()
	check(link.kinds() == ["round_start"], "joining in a raid: the round starts (%s)" % str(link.kinds()))
	var s: Dictionary = link.recorded[-1].state if not link.recorded.is_empty() else {}
	check(s.get("scene") == "main" and s.get("mode") == "offline" and s.get("build") == CallState.build(), "state: scene, mode, build")
	check(s.get("hp") == 100 and s.get("weapon") == String(main.player.gun.id) and s.get("ammo") == main.player.ammo, "state: hp, weapon, ammo")
	check(s.get("weight") == snappedf(main.player.weight, 0.01) and s.get("kills") == 0, "state: weight and kills")
	check(s.get("time_left") == ceili((main.get_node("Raid") as Raid).time_left), "state: time left in seconds")
	check(not s.has("result") and not s.has("exit") and not s.has("killer") and not s.has("value"), "no result while the raid runs")

	sampler.poll()
	link.now_ms_override += 30000
	sampler.poll()
	check(link.recorded.size() == 1, "nothing changed: no snapshot")
	(main.get_node("Raid") as Raid).time_left -= 30.0
	link.now_ms_override += 30000
	sampler.poll()
	check(link.recorded.size() == 1, "only the raid clock ran: no snapshot")
	main.player.take_damage(10.0)
	link.now_ms_override += 29000
	sampler.poll()
	check(link.recorded.size() == 1, "no snapshot before 30 s")
	link.now_ms_override += 1000
	sampler.poll()
	check(link.kinds() == ["round_start", "snapshot"] and link.recorded[-1].state.hp == 90, "changed after 30 s: a snapshot")
	check(link.recorded[-1].state.get("time_left") == ceili((main.get_node("Raid") as Raid).time_left), "which still carries the time left")

	main.player.take_damage(10000.0)
	var end: Dictionary = link.recorded[-1]
	check(end.kind == "round_end" and end.flush, "death queues round_end at once, from the raid's signal")
	check(end.state.get("result") == "kia" and end.state.get("killer") == "Unknown" and end.state.get("value") is int
		and end.state.get("kills") == 0 and end.state.get("hp") == 0, "with the result, killer, value and kills (%s)" % str(end.state))
	sampler.poll()
	check(link.kinds().count("round_end") == 1, "once")
	await close_scene(main)

	link.recorded.clear()
	main = open_scene("res://scenes/main.tscn") as Main
	sampler.poll()
	check(link.kinds() == ["scene", "round_start"], "a new raid is a scene change and a new round (%s)" % str(link.kinds()))
	var raid := main.get_node("Raid") as Raid
	raid.events = null # a seeded hull breach (#107) can shut the exit this test stands in
	var zone: ExtractZone
	for z in raid.zones:
		if z.is_open:
			zone = z
	zone.body_entered.emit(main.player)
	for i in 40:
		raid.step(0.5)
	end = link.recorded[-1]
	check(end.kind == "round_end" and end.state.get("result") == "extracted" and end.state.get("exit") == zone.zone_name
		and not end.state.has("killer"), "an extract names the exit (%s)" % str(end.state))
	await close_scene(main)

	main = open_scene("res://scenes/main.tscn") as Main
	sampler.poll()
	check(link.recorded.size() == 5 and within_hub_limits(link.recorded), "extract and new-raid events are within the hub's limits")
	link.recorded.clear()
	link.pretend_joined()
	sampler.poll()
	check(link.kinds() == ["round_start"], "a rejoin mid-raid starts the round again, with no scene change")
	raid = main.get_node("Raid") as Raid
	raid.time_left = 0.0
	raid.step(0.1)
	check(link.recorded[-1].kind == "round_end" and link.recorded[-1].state.get("result") == "mia"
		and link.kinds().count("round_end") == 1, "the clock running out is one round_end, mia")
	check(within_hub_limits(link.recorded), "rejoin and mia events are within the hub's limits")
	link.pretend_joined()
	link.recorded.clear()
	sampler.poll()
	check(link.recorded.is_empty(), "joining after the raid ended: no round")
	await close_scene(main)

	var stash := open_scene("res://scenes/stash_screen.tscn")
	sampler.poll()
	check(link.kinds() == ["scene"], "leaving for the stash is a scene change")
	var st: Dictionary = link.recorded[-1].state if not link.recorded.is_empty() else {}
	check(st.get("scene") == "stash_screen" and not st.has("mode") and not st.has("hp"), "with no raid state (%s)" % str(st))
	await close_scene(stash)

	link.recorded.clear()
	main = open_scene("res://scenes/main.tscn") as Main
	sampler.poll()
	check(within_hub_limits(link.recorded) and link.recorded.size() == 2, "a raid's events are within the hub's limits")
	link.leave({})
	link.recorded.clear()
	main.player.take_damage(10000.0)
	sampler.poll()
	check(link.recorded.is_empty(), "after leaving, nothing more is queued")
	await close_scene(main)
	sampler.free()
	link.free()


## The wire contract (TD3): a scene change does not wait for the 5 s tick, and the new raid's round goes with it.
func test_scene_changes_are_sent_at_once() -> void:
	fresh_profile()
	var link := make_link()
	var sampler := make_sampler(link)
	var stash := open_scene("res://scenes/stash_screen.tscn")
	link.pretend_joined()
	sampler.poll()
	check(link.sent.is_empty(), "the scene joined from is in the join event: nothing to send")
	await close_scene(stash)
	var main := open_scene("res://scenes/main.tscn")
	sampler.poll()
	check(sent_kinds(link) == [["scene", "round_start"]], "a raid appears: scene and round_start in one batch (%s)" % str(sent_kinds(link)))
	link._deliver(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), '{"ok":true,"accepted":2}'.to_utf8_buffer())
	await close_scene(main)
	stash = open_scene("res://scenes/stash_screen.tscn")
	sampler.poll()
	check(sent_kinds(link) == [["scene", "round_start"], ["scene"]], "back to the stash: sent at once too (%s)" % str(sent_kinds(link)))
	await close_scene(stash)
	sampler.free()
	link.free()


## The event kinds of each batch the link sent.
func sent_kinds(link: FakeLink) -> Array:
	return link.sent.map(func(r: Dictionary) -> Array:
		return (JSON.parse_string(r.body) as Dictionary).events.map(func(e: Dictionary) -> String: return e.kind))


func test_tutorial_and_boarding() -> void:
	for c in ["tutorial", "boarding"]:
		fresh_profile(c != "tutorial")
		if c == "boarding":
			Boarding.begin(2, 7)
		var link := make_link()
		var sampler := make_sampler(link)
		var main := open_scene("res://scenes/main.tscn")
		link.pretend_joined()
		sampler.poll()
		check(link.kinds() == ["round_start"] and link.recorded[-1].state.get("mode") == c, "%s raid: mode %s" % [c, c])
		await close_scene(main)
		Boarding.finish()
		sampler.free()
		link.free()


func test_space_map_speed() -> void:
	fresh_profile()
	var link := make_link()
	var sampler := make_sampler(link)
	var map := open_scene("res://scenes/space_map.tscn") as SpaceMap
	link.pretend_joined()
	sampler.poll()
	map.ship.velocity = Vector2(30, 40)
	link.now_ms_override += 30000
	sampler.poll()
	var s: Dictionary = link.recorded[-1].state if not link.recorded.is_empty() else {}
	check(link.kinds() == ["snapshot"] and s.get("scene") == "space_map" and s.get("speed") == 50 and not s.has("mode"),
		"the space map reports the ship's speed (%s)" % str(s))
	await close_scene(map)
	sampler.free()
	link.free()


func test_sampler_runs_by_itself() -> void:
	fresh_profile()
	var main := open_scene("res://scenes/main.tscn")
	var link := FakeLink.new()
	link.real_ready = true # the autoload's own _ready: the sampler comes with the link
	root.add_child(link)
	paused = true
	link.pretend_joined()
	await create_timer(0.8, true, false, true).timeout
	check(link.kinds() == ["round_start"], "a joined link samples on its own, paused tree included (%s)" % str(link.kinds()))
	link.free()
	await close_scene(main)


func test_networked_raid() -> void:
	var H := NetHarness.new(self)
	H.arm_watchdog()
	var link := make_link()
	var sampler := make_sampler(link)
	var lone := NetRaid.new() # a net raid before the server has answered: no client yet
	lone.standalone = false
	lone.config = NetLaunch.parse(PackedStringArray(), false)
	root.add_child(lone)
	var target: Array[Node] = [lone]
	sampler.scene_provider = func() -> Node: return target[0]
	link.pretend_joined()
	sampler.poll()
	check(link.recorded.is_empty(), "online, no round until the client exists")
	var recorder := FakeRecorder.new() # #790: uploads wait while this client is in the online raid
	link.adopt_recorder(recorder)
	link.update_upload_hold(lone)
	check(not recorder.hold, "no upload hold before the server has let us in")
	if await H.start(NetHarness.SEED, false, false):
		target[0] = H.A
		sampler.poll()
		check(link.kinds() == ["scene", "round_start"], "joined to the server: the round starts (%s)" % str(link.kinds()))
		var s: Dictionary = link.recorded[-1].state if not link.recorded.is_empty() else {}
		check(s.get("mode") == "net" and s.get("hp") == 100 and s.get("time_left", 0) > 0 and not s.has("result"), "net state (%s)" % str(s))
		check(s.get("weapon") == String(H.A.client.local.gun.id) if H.A.client.local.gun != null else not s.has("weapon"), "net weapon")
		link.update_upload_hold(H.A)
		check(recorder.hold, "in the online raid: uploads held")
		H.avatar(H.a_id).take_damage(10000.0)
		await H.wait(func() -> bool: return H.A.client.result != null, "A's result")
		var end: Dictionary = link.recorded[-1]
		check(end.kind == "round_end" and end.state.get("result") == "kia" and end.state.has("killer") and end.state.has("value")
			and end.state.get("hp") == 0,
			"the server's result queues round_end (%s)" % str(end))
		sampler.poll()
		check(link.kinds().count("round_end") == 1, "once")
		link.update_upload_hold(H.A)
		check(not recorder.hold, "my raid is over: uploads released")
		recorder.hold = true
		link.update_upload_hold(null)
		check(not recorder.hold, "no scene, no hold")
		check(within_hub_limits(link.recorded), "net events are within the hub's limits")
		var text := JSON.stringify(link.recorded)
		check(not text.contains("127.0.0.1") and not text.contains("t_a") and not text.contains(str(H.port)),
			"no address, port or player id in any event")
	_failures += H.failures
	H.cleanup()
	sampler.free()
	link.free()
	lone.free()
