extends SceneTree
## Headless dock scan rules tests (#558). Run: godot --headless --path . -s tests/test_dock_scan.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_scans_hold()
	test_friendly_contraband_no_modules()
	test_shielded_hold_hides()
	test_other_modules_do_not_hide()
	test_no_contraband()
	test_non_friendly_never_finds()
	print("dock scan tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_scans_hold() -> void:
	_check(DockScan.scans_hold(true), "friendly dock scans the hold")
	_check(not DockScan.scans_hold(false), "non-friendly dock does not scan")


func test_friendly_contraband_no_modules() -> void:
	_check(DockScan.finds_contraband(true, true, []), "friendly dock finds contraband with an empty module list")


func test_shielded_hold_hides() -> void:
	_check(not DockScan.finds_contraband(true, true, [&"shielded_hold"]), "shielded hold hides contraband")
	_check(not DockScan.finds_contraband(true, true, [&"fuel_tank", &"shielded_hold"]), "shielded hold hides among others")
	_check(not DockScan.finds_contraband(true, true, [ShipModules.SHIELDED_HOLD]), "SHIELDED_HOLD constant hides contraband")
	_check(DockScan.finds_contraband(true, true, [&"hold_expander"]), "contraband found without SHIELDED_HOLD")


func test_other_modules_do_not_hide() -> void:
	_check(DockScan.finds_contraband(true, true, [&"hold_expander", &"fuel_tank"]), "other modules do not hide contraband")


func test_no_contraband() -> void:
	_check(not DockScan.finds_contraband(true, false, []), "clean hold finds nothing")
	_check(not DockScan.finds_contraband(true, false, [&"shielded_hold"]), "clean shielded hold finds nothing")


func test_non_friendly_never_finds() -> void:
	_check(not DockScan.finds_contraband(false, true, []), "non-friendly dock never finds, no modules")
	_check(not DockScan.finds_contraband(false, true, [&"fuel_tank"]), "non-friendly dock never finds, other modules")
	_check(not DockScan.finds_contraband(false, false, []), "non-friendly clean hold finds nothing")
