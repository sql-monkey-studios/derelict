extends SceneTree
## Headless crime rules tests (#546). Run: godot --headless --path . -s tests/test_crimes.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_is_crime_raid()
	test_is_crime_town_and_safe_space()
	test_is_crime_lawless_space()
	test_is_crime_npc_victim()
	test_counts_empty()
	test_counts_single_witness()
	test_counts_mixed_witnesses()
	test_authority_refuses_docking()
	print("crimes tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _w(saw: bool, silenced: bool) -> Dictionary:
	return {"saw": saw, "silenced": silenced}


func test_is_crime_raid() -> void:
	_check(not Crimes.is_crime(Crimes.Zone.RAID, true), "raid kill of a player is not a crime")


func test_is_crime_town_and_safe_space() -> void:
	_check(Crimes.is_crime(Crimes.Zone.TOWN, true), "attack on a player in town is a crime")
	_check(Crimes.is_crime(Crimes.Zone.SAFE_SPACE, true), "attack on a player in a safe space is a crime")


func test_is_crime_lawless_space() -> void:
	_check(not Crimes.is_crime(Crimes.Zone.LAWLESS_SPACE, true), "attack in lawless space is not a crime")


func test_is_crime_npc_victim() -> void:
	_check(not Crimes.is_crime(Crimes.Zone.TOWN, false), "attack on a non-player in town is not a crime here")
	_check(not Crimes.is_crime(Crimes.Zone.SAFE_SPACE, false), "attack on a non-player in safe space is not a crime here")


func test_counts_empty() -> void:
	_check(not Crimes.counts([]), "no witnesses never counts")


func test_counts_single_witness() -> void:
	_check(Crimes.counts([_w(true, false)]), "one free witness who saw counts")
	_check(not Crimes.counts([_w(true, true)]), "silenced witness means it never counts")
	_check(not Crimes.counts([_w(false, false)]), "witness who did not see does not count")


func test_counts_mixed_witnesses() -> void:
	_check(not Crimes.counts([_w(true, true), _w(true, false)]), "one silenced plus one free seeing witness: silenced seer blocks it")
	_check(Crimes.counts([_w(false, true), _w(true, false)]), "silenced non-seer does not block a free seer")
	_check(Crimes.counts([_w(true, false), _w(true, false)]), "two free seers count")


func test_authority_refuses_docking() -> void:
	_check(Crimes.authority_refuses_docking(true), "wanted is refused docking")
	_check(not Crimes.authority_refuses_docking(false), "not wanted may dock")
