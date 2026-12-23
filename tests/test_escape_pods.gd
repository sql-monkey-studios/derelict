extends SceneTree
## Headless escape pod rules tests (#541). Run: godot --headless --path . -s tests/test_escape_pods.gd
## Pure rules only. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_flight_sec()
	test_outcome_combinations()
	test_can_skip()
	test_owner_cannot_take_from_crew_tab()
	test_tab_access()
	test_crew_tab_size()
	test_crew_tab_extra_cells()
	test_shot_down_gear_drops_at_wreck()
	print("escape pods tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_flight_sec() -> void:
	_check(EscapePods.FLIGHT_SEC == 60, "flight home is 60 s")


func test_outcome_combinations() -> void:
	var lawless_hit := EscapePods.outcome(true, true)
	_check(lawless_hit["keeps_gear"] == false, "lawless + shot down loses gear")
	_check(lawless_hit["loses_ship"] == true and lawless_hit["loses_hold"] == true, "lawless + shot down loses ship and hold")
	var lawless_ok := EscapePods.outcome(true, false)
	_check(lawless_ok["keeps_gear"] == true, "lawless + survived keeps gear")
	_check(lawless_ok["loses_ship"] == true and lawless_ok["loses_hold"] == true, "lawless + survived loses ship and hold")
	var safe_ok := EscapePods.outcome(false, false)
	_check(safe_ok["keeps_gear"] == true, "safe + survived keeps gear")
	_check(safe_ok["loses_ship"] == true and safe_ok["loses_hold"] == true, "safe + survived loses ship and hold")
	var safe_hit := EscapePods.outcome(false, true)
	_check(safe_hit["keeps_gear"] == true, "safe + shot down treated as not shot down: keeps gear")
	_check(safe_hit["loses_ship"] == true and safe_hit["loses_hold"] == true, "safe + shot down loses ship and hold")


func test_can_skip() -> void:
	_check(EscapePods.can_skip(false), "flight skippable in safe sectors")
	_check(not EscapePods.can_skip(true), "flight not skippable in lawless sectors")


func test_owner_cannot_take_from_crew_tab() -> void:
	_check(EscapePods.owner_can_take_from_crew_tab() == false, "owner cannot take from crew tab (Q69)")


func test_tab_access() -> void:
	_check(EscapePods.can_access_tab("crew", "crew", "owner"), "tab owner can access own tab")
	_check(not EscapePods.can_access_tab("owner", "crew", "owner"), "ship owner cannot access a crew tab")
	_check(not EscapePods.can_access_tab("stranger", "crew", "owner"), "stranger cannot access a crew tab")


func test_crew_tab_size() -> void:
	_check(EscapePods.CREW_TAB_COLS == 4 and EscapePods.CREW_TAB_ROWS == 3, "crew tab is a 4x3 grid")
	_check(EscapePods.CREW_TAB_CELLS == 12, "crew tab has 12 cells")


func test_crew_tab_extra_cells() -> void:
	_check(EscapePods.crew_tab_extra_cells(0) == 0, "no crew adds no cells")
	_check(EscapePods.crew_tab_extra_cells(1) == 12, "one crew member adds one 12-cell tab")
	_check(EscapePods.crew_tab_extra_cells(3) == 36, "three crew members add three tabs")
	_check(EscapePods.crew_tab_extra_cells(-2) == 0, "negative crew count adds no cells")


func test_shot_down_gear_drops_at_wreck() -> void:
	_check(EscapePods.outcome(true, true)["gear_drops_at_wreck"] == true, "lawless + shot down drops gear at the wreck")
	_check(EscapePods.outcome(true, false)["gear_drops_at_wreck"] == false, "lawless + survived drops nothing")
	_check(EscapePods.outcome(false, false)["gear_drops_at_wreck"] == false, "safe + survived drops nothing")
	_check(EscapePods.outcome(false, true)["gear_drops_at_wreck"] == false, "safe + shot down drops nothing")
	for lawless in [true, false]:
		for hit in [true, false]:
			var o := EscapePods.outcome(lawless, hit)
			_check(o["gear_drops_at_wreck"] == not o["keeps_gear"], "gear drops exactly when it is not kept")
