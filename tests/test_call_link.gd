extends SceneTree
## Headless tests for the call telemetry client (#778): the code alphabet, batching and size limits, the hub's answers,
## the back-off and leaving, on an injected clock. The transport is tests/fake_call_link.gd: nothing reaches the hub.
## Run: godot --headless --path . -s tests/test_call_link.gd

const FakeLink := preload("res://tests/fake_call_link.gd")
const T0 := 1_000_000_000

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_codes_and_names()
	test_bad_code_sends_nothing()
	test_join_sends_one_batch()
	test_nothing_is_queued_before_joining()
	test_confirm_and_next_batch()
	test_terminal_answers()
	test_wait_and_backoff()
	test_batch_limits()
	test_old_and_excess_events_are_dropped()
	test_liveness()
	test_leave()
	print("call link tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make() -> FakeLink:
	var link := FakeLink.new()
	link.now_ms_override = T0
	root.add_child(link)
	return link


func body(link: FakeLink, i := -1) -> Dictionary:
	return JSON.parse_string(link.sent[i].body)


func answer(link: FakeLink, code: int, accepted := 1, headers := PackedStringArray(), result := HTTPRequest.RESULT_SUCCESS) -> void:
	link._deliver(result, code, headers, JSON.stringify({"ok": true, "accepted": accepted}).to_utf8_buffer())


func joined() -> FakeLink:
	var link := make()
	link.join("ABC234", "Tess", "dev", {"scene": "main"})
	return link


func test_codes_and_names() -> void:
	check(CallLink.normalize_code(" abc234 ") == "ABC234", "a code is trimmed and upper-cased")
	for bad in ["ABC10O", "ABCIL2", "ABC23", "ABC2345", ""]:
		check(CallLink.normalize_code(bad) == "", "'%s' is not a code" % bad)
	check(CallLink.clean_name("  ") == "player", "an empty name is 'player'")
	check(CallLink.clean_name("x".repeat(60)) == "x".repeat(40), "a name is cut to 40 characters")


func test_bad_code_sends_nothing() -> void:
	var link := make()
	link.join("nope", "Tess", "dev", {})
	check(not link.is_joined() and link.sent.is_empty(), "a bad code joins nothing and sends nothing")
	check(link.status_line() == "call code not found, check it", "and says why")
	link.free()


func test_join_sends_one_batch() -> void:
	var link := joined()
	check(link.is_joined() and not link.is_confirmed() and link.sent.size() == 1, "join sends at once, not yet confirmed")
	check(link.status_line() == "Joining...", "status: joining")
	check(link.sent[0].url == "https://hive-hub.fly.dev/calls/game/ABC234" and not link.sent[0].oneshot, "to the hub's route for the code")
	var b := body(link)
	check(b.game == "derelict" and b.version == "dev" and b.player == "Tess" and int(b.sentAt) == T0, "the batch names the game, build, player and time")
	check(b.events.size() == 1 and b.events[0].kind == "join" and b.events[0].state == {"scene": "main"} and int(b.events[0].at) == T0, "it holds the join event")
	check(link.sent[0].body.contains("\"sentAt\":%d," % T0), "times are integers on the wire")
	link.free()


func test_nothing_is_queued_before_joining() -> void:
	var link := make()
	link.queue_event("scene", {"scene": "main"}, true)
	link.tick()
	check(link.queued_count() == 0 and link.sent.is_empty(), "not joined: nothing queued, nothing sent")
	link.free()


func test_confirm_and_next_batch() -> void:
	var link := joined()
	link.queue_event("scene", {"scene": "main"}, true)
	check(link.sent.size() == 1, "one request in flight at a time")
	answer(link, 200)
	check(link.is_confirmed() and link.status_line() == "In the call", "a 2xx confirms the call")
	link.tick()
	check(link.sent.size() == 2 and body(link).events.size() == 1 and body(link).events[0].kind == "scene", "the next tick sends what queued, once")
	answer(link, 200, 0)
	check(link.is_joined() and link.queued_count() == 0, "accepted 0 later (a dedupe) is not a stop")
	link.free()


func test_terminal_answers() -> void:
	var cases := [[404, 1, false, "call code not found, check it"], [404, 1, true, "call ended"], [410, 1, false, "call ended"],
		[200, 0, false, "this call is full"], [400, 1, false, "couldn't join the call (check your device clock)"]]
	for c in cases:
		var link := joined()
		if c[2]:
			answer(link, 200)
			link.queue_event("scene", {}, true)
		answer(link, c[0], c[1])
		check(not link.is_joined() and link.status_line() == c[3], "HTTP %d ends the session: %s" % [c[0], c[3]])
		var n := link.sent.size()
		link.tick()
		check(link.sent.size() == n, "and nothing more is sent")
		link.free()
	var link := joined()
	answer(link, 200)
	link.queue_event("scene", {}, true)
	answer(link, 400)
	check(link.is_joined() and link.queued_count() == 0, "a later 400 drops only that batch")
	link.free()


func test_wait_and_backoff() -> void:
	var link := joined()
	answer(link, 429, 0, PackedStringArray(["retry-after: 7"]))
	link.now_ms_override = T0 + 6999
	link.tick()
	check(link.sent.size() == 1, "429: nothing before Retry-After")
	link.now_ms_override = T0 + 7000
	link.tick()
	check(link.sent.size() == 2 and body(link).events[0].kind == "join", "then the same events again")
	answer(link, 500)
	link.now_ms_override += 4999
	link.tick()
	check(link.sent.size() == 2, "500: backs off 5 s")
	link.now_ms_override += 1
	link.tick()
	check(link.sent.size() == 3, "and retries")
	answer(link, 0, 0, PackedStringArray(), HTTPRequest.RESULT_CANT_CONNECT)
	link.now_ms_override += 9999
	link.tick()
	check(link.sent.size() == 3, "the next failure backs off 10 s")
	link.now_ms_override += 1
	link.tick()
	check(link.sent.size() == 4 and link.is_joined(), "still joined, still trying")
	check(CallLink.backoff_seconds(99) == 60, "back-off stops at 60 s")
	link.free()


func test_batch_limits() -> void:
	var link := joined()
	for i in 120:
		link.queue_event("snapshot", {"hp": i}, false)
	answer(link, 200)
	link.tick()
	check(body(link).events.size() == 50, "at most 50 events in a batch")
	answer(link, 200)
	link.free()
	link = joined()
	answer(link, 200)
	for i in 60:
		var state := {}
		for k in 14:
			state["key_%d" % k] = "x".repeat(80)
		link.queue_event("snapshot", state, false)
	link.tick()
	var size: int = link.sent[-1].body.to_utf8_buffer().size()
	check(size <= 15000 and body(link).events.size() >= 1, "a batch stays under the hub's 16 KB (%d bytes)" % size)
	link.free()


func test_old_and_excess_events_are_dropped() -> void:
	var link := joined()
	for i in 250:
		link.queue_event("snapshot", {"hp": i}, false)
	check(link.queued_count() == 200, "the queue keeps the newest 200")
	link.now_ms_override = T0 + 9 * 60 * 1000 + 1
	answer(link, 500)
	link.now_ms_override += 5000
	var n := link.sent.size()
	link.tick()
	check(link.queued_count() == 0 and link.sent.size() == n, "events older than 9 minutes are dropped, not sent")
	link.free()


func test_liveness() -> void:
	var link := joined()
	answer(link, 200)
	link.now_ms_override = T0 + 29999
	link.tick()
	check(link.sent.size() == 1, "idle: nothing before 30 s")
	link.now_ms_override = T0 + 30000
	link.tick()
	check(link.sent.size() == 2 and body(link).events.is_empty(), "then an empty batch, so a closed code is noticed")
	answer(link, 410, 0)
	check(not link.is_joined(), "a 410 ends an idle session")
	link.free()


func test_leave() -> void:
	var link := joined()
	answer(link, 200)
	link.queue_event("round_end", {"result": "kia"}, false)
	link.leave({"scene": "main"})
	check(not link.is_joined() and link.status_line() == "Not in a call", "leave ends the session")
	var kinds: Array = body(link).events.map(func(e: Dictionary) -> String: return e.kind)
	check(link.sent[-1].oneshot and kinds == ["round_end", "leave"], "what was queued goes out with leave")
	var n := link.sent.size()
	link.queue_event("scene", {}, true)
	link.tick()
	check(link.sent.size() == n, "and nothing after it")
	link.free()
	link = joined()
	link.leave({})
	check(link.sent.size() == 1, "leaving an unconfirmed call sends nothing")
	link.free()
