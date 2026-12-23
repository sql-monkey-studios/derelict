extends SceneTree
## Headless alliance rules tests (#559). Run: godot --headless --path . -s tests/test_alliances.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0
var _errors: ErrorCount


## Counts engine errors (SCRIPT ERROR included), so a crash inside a rule fails a check, not only run_all's grep.
class ErrorCount extends Logger:
	var count := 0
	var _lock := Mutex.new()

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, _error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		_lock.lock()
		count += 1
		_lock.unlock()

	func read() -> int:
		_lock.lock()
		var n := count
		_lock.unlock()
		return n


func _initialize() -> void:
	_errors = ErrorCount.new()
	OS.add_logger(_errors)
	test_offer()
	test_offer_refusal()
	test_only_b_accepts()
	test_accept_only_from_offered()
	test_leave_members_only()
	test_leave_only_from_allied()
	test_blocked_while_allied()
	test_breaking_timer()
	test_settle()
	test_offered_and_ended_never_block()
	test_empty_link_refused()
	print("alliances tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _allied() -> Dictionary:
	var link := Alliances.offer("a", "b")
	Alliances.accept(link, "b")
	return link


func test_offer() -> void:
	var link := Alliances.offer("a", "b")
	_check(link.get("a") == "a" and link.get("b") == "b", "offer stores members")
	_check(link.get("state") == Alliances.State.OFFERED, "offer is OFFERED")


func test_offer_refusal() -> void:
	_check(Alliances.offer("x", "x").is_empty(), "self-offer refused")


func test_only_b_accepts() -> void:
	var link := Alliances.offer("a", "b")
	_check(not Alliances.accept(link, "a"), "offerer cannot accept")
	_check(not Alliances.accept(link, "z"), "outsider cannot accept")
	_check(link["state"] == Alliances.State.OFFERED, "failed accepts leave OFFERED")
	_check(Alliances.accept(link, "b"), "b accepts")
	_check(link["state"] == Alliances.State.ALLIED, "accepted link is ALLIED")


func test_accept_only_from_offered() -> void:
	var link := _allied()
	_check(not Alliances.accept(link, "b"), "cannot accept an ALLIED link")
	Alliances.leave(link, "a", 0)
	_check(not Alliances.accept(link, "b"), "cannot accept a BREAKING link")


func test_leave_members_only() -> void:
	var link := _allied()
	_check(not Alliances.leave(link, "z", 10), "outsider cannot leave")
	_check(link["state"] == Alliances.State.ALLIED, "failed leave leaves ALLIED")
	_check(Alliances.leave(link, "a", 10), "a can leave")
	_check(link["state"] == Alliances.State.BREAKING and link["left_at"] == 10, "leave starts BREAKING at now")
	var link2 := _allied()
	_check(Alliances.leave(link2, "b", 20), "b can leave")


func test_leave_only_from_allied() -> void:
	var offered := Alliances.offer("a", "b")
	_check(not Alliances.leave(offered, "a", 0), "cannot leave an OFFERED link")
	var breaking := _allied()
	Alliances.leave(breaking, "a", 0)
	_check(not Alliances.leave(breaking, "b", 3), "cannot leave a BREAKING link")
	_check(breaking["left_at"] == 0, "second leave does not reset the timer")
	var ended := _allied()
	Alliances.leave(ended, "a", 0)
	Alliances.settle(ended, 5)
	_check(not Alliances.leave(ended, "a", 9), "cannot leave an ENDED link")


func test_blocked_while_allied() -> void:
	var link := _allied()
	_check(Alliances.friendly_fire_blocked(link, 0), "blocked while ALLIED")
	_check(Alliances.friendly_fire_blocked(link, 1_000_000), "ALLIED never times out")


func test_breaking_timer() -> void:
	var link := _allied()
	Alliances.leave(link, "a", 100)
	_check(Alliances.friendly_fire_blocked(link, 100), "blocked at 0 s of BREAKING")
	_check(Alliances.friendly_fire_blocked(link, 104), "blocked at 4 s of BREAKING")
	_check(not Alliances.friendly_fire_blocked(link, 105), "unblocked at exactly 5 s")
	_check(not Alliances.friendly_fire_blocked(link, 500), "unblocked well after 5 s")


func test_settle() -> void:
	var link := _allied()
	Alliances.leave(link, "a", 100)
	Alliances.settle(link, 104)
	_check(link["state"] == Alliances.State.BREAKING, "settle at 4 s keeps BREAKING")
	Alliances.settle(link, 105)
	_check(link["state"] == Alliances.State.ENDED, "settle at 5 s ends the link")
	var allied := _allied()
	Alliances.settle(allied, 1_000_000)
	_check(allied["state"] == Alliances.State.ALLIED, "settle leaves ALLIED alone")


func test_offered_and_ended_never_block() -> void:
	var offered := Alliances.offer("a", "b")
	_check(not Alliances.friendly_fire_blocked(offered, 0), "OFFERED never blocks")
	var ended := _allied()
	Alliances.leave(ended, "a", 0)
	Alliances.settle(ended, 5)
	_check(not Alliances.friendly_fire_blocked(ended, 5), "ENDED never blocks")
	_check(not Alliances.friendly_fire_blocked(ended, 0), "ENDED never blocks at any time")


func test_empty_link_refused() -> void:
	var link := Alliances.offer("x", "x")
	_check(link.is_empty(), "self-offer link is empty")
	# A rule that errors still returns false (typed -> bool), so the error count is what proves no crash.
	var before := _errors.read()
	_check(not Alliances.accept(link, "x"), "empty link cannot be accepted")
	_check(not Alliances.leave(link, "x", 0), "empty link cannot be left")
	_check(not Alliances.friendly_fire_blocked(link, 0), "empty link never blocks")
	Alliances.settle(link, 10)
	_check(link.is_empty(), "settle leaves an empty link empty")
	_check(_errors.read() == before, "empty link raises no engine error in any rule")
