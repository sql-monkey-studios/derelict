extends SceneTree
## Headless bounty rules tests (#534). Run: godot --headless --path . -s tests/test_bounties.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_place_appends_and_returns()
	test_place_refusals()
	test_ids_unique()
	test_payout_delay()
	test_collector_exclusions()
	test_payoff_cost()
	test_total_on()
	test_remove()
	test_empty_and_malformed()
	print("bounties tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _bounty(amount := 100, placed_at := 1000) -> Dictionary:
	return {"id": 1, "target": "t", "placer": "p", "amount": amount, "placed_at": placed_at}


func test_place_appends_and_returns() -> void:
	var list: Array = []
	var b := Bounties.place(list, "t", "p", 100, 50)
	_check(list.size() == 1, "place appends")
	_check(b.get("target") == "t" and b.get("placer") == "p", "place stores target and placer")
	_check(b.get("amount") == 100 and b.get("placed_at") == 50, "place stores amount and placed_at")
	_check(list[0] == b, "place returns the appended bounty")


func test_place_refusals() -> void:
	var list: Array = []
	_check(Bounties.place(list, "t", "p", 0, 0).is_empty(), "zero amount refused")
	_check(Bounties.place(list, "t", "p", -5, 0).is_empty(), "negative amount refused")
	_check(Bounties.place(list, "x", "x", 10, 0).is_empty(), "self-target refused")
	_check(list.is_empty(), "refusals leave the list unchanged")


func test_ids_unique() -> void:
	var list: Array = []
	var a := Bounties.place(list, "t", "p", 10, 0)
	var b := Bounties.place(list, "t", "p", 10, 0)
	Bounties.remove(list, a["id"])
	var c := Bounties.place(list, "t", "p", 10, 0)
	_check(a["id"] != b["id"] and b["id"] != c["id"] and a["id"] != c["id"], "ids are unique")


func test_payout_delay() -> void:
	var b := _bounty(100, 1000)
	_check(not Bounties.collectable(b, "c", 1000), "not collectable at 0 s")
	_check(not Bounties.collectable(b, "c", 1599), "not collectable at 599 s")
	_check(Bounties.collectable(b, "c", 1600), "collectable at 600 s")
	_check(Bounties.collectable(b, "c", 1000 + 86400 * 30), "still collectable much later (no expiry)")


func test_collector_exclusions() -> void:
	var b := _bounty(100, 0)
	var party := PackedStringArray(["m1", "m2"])
	_check(not Bounties.collectable(b, "t", 600, party), "target cannot collect")
	_check(not Bounties.collectable(b, "t", 600), "target cannot collect without party")
	_check(not Bounties.collectable(b, "m2", 600, party), "party member cannot collect")
	_check(Bounties.collectable(b, "other", 600, party), "anyone else can collect")


func test_payoff_cost() -> void:
	_check(Bounties.payoff_cost(_bounty(100)) == 125, "100 -> 125")
	_check(Bounties.payoff_cost(_bounty(10)) == 13, "10 -> 13 (ceil)")
	_check(Bounties.payoff_cost(_bounty(1)) == 2, "1 -> 2 (ceil)")
	_check(Bounties.payoff_cost(_bounty(1_000_001)) == 1_250_002, "1_000_001 -> 1_250_002 exact")
	_check(Bounties.payoff_cost(_bounty(4)) == 5, "4 -> 5 (exact multiple)")


func test_total_on() -> void:
	var list: Array = []
	Bounties.place(list, "a", "p", 100, 0)
	Bounties.place(list, "a", "q", 50, 0)
	Bounties.place(list, "b", "p", 7, 0)
	_check(Bounties.total_on(list, "a") == 150, "sums only target a")
	_check(Bounties.total_on(list, "b") == 7, "sums only target b")
	_check(Bounties.total_on(list, "zzz") == 0, "unknown target is 0")


func test_remove() -> void:
	var list: Array = []
	var a := Bounties.place(list, "a", "p", 100, 0)
	_check(not Bounties.remove(list, 9999), "unknown id returns false")
	_check(list.size() == 1, "unknown id removes nothing")
	_check(Bounties.remove(list, a["id"]), "known id returns true")
	_check(list.is_empty(), "known id removed")


func test_empty_and_malformed() -> void:
	var bad := {}
	_check(not Bounties.collectable(bad, "c", 99999), "collectable({}) is false")
	_check(not Bounties.collectable({"target": "t"}, "c", 99999), "collectable without placed_at is false")
	_check(not Bounties.collectable({"placed_at": 0}, "c", 99999), "collectable without target is false")
	_check(Bounties.payoff_cost(bad) == 0, "payoff_cost({}) is 0")
	_check(Bounties.payoff_cost({"id": 1}) == 0, "payoff_cost without amount is 0")
	var list: Array = [bad, 5, null, {"id": 3}, {"target": "a"}, {"amount": 9}, _bounty(40)]
	_check(Bounties.total_on(list, "t") == 40, "total_on skips malformed rows")
	_check(Bounties.total_on(list, "a") == 0, "total_on skips a row without amount")
	_check(not Bounties.remove(list, 99), "remove skips malformed rows")
	_check(Bounties.remove(list, 3), "remove still finds a valid id past malformed rows")
	var p := Bounties.place(list, "x", "y", 5, 0)
	_check(not p.is_empty() and int(p["id"]) == 2, "place assigns an id past malformed rows")
	var n := list.size()
	_check(Bounties.place(list, "", "p", 10, 0).is_empty(), "empty target refused")
	_check(Bounties.place(list, "t", "", 10, 0).is_empty(), "empty placer refused")
	_check(list.size() == n, "empty-id refusals change nothing")
	var refused := Bounties.place([], "a", "a", 10, 0)
	_check(not Bounties.collectable(refused, "c", 99999) and Bounties.payoff_cost(refused) == 0, "refused {} is safe")
