extends SceneTree
## Headless market board rules tests (#539). Run: godot --headless --path . -s tests/test_market_board.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_list_appends_and_returns()
	test_list_cap_per_seller()
	test_list_refusals()
	test_ids_unique()
	test_fee()
	test_fee_for_tier()
	test_settle()
	test_expiry_boundary()
	test_take_expired()
	test_count_for()
	test_remove()
	test_empty_and_malformed()
	print("market board tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func _listing(price := 100, listed_at := 1000) -> Dictionary:
	return {"id": 1, "seller": "s", "item_id": "scrap", "count": 1, "price": price, "listed_at": listed_at}


func test_list_appends_and_returns() -> void:
	var board: Array = []
	var l := MarketBoard.list(board, "s", "scrap", 3, 200, 50)
	_check(board.size() == 1, "list appends")
	_check(l.get("seller") == "s" and l.get("item_id") == "scrap", "list stores seller and item_id")
	_check(l.get("count") == 3 and l.get("price") == 200 and l.get("listed_at") == 50, "list stores count, price, listed_at")
	_check(board[0] == l, "list returns the appended listing")


func test_list_cap_per_seller() -> void:
	var board: Array = []
	for i in 9:
		MarketBoard.list(board, "s", "scrap", 1, 10, 0)
	_check(not MarketBoard.list(board, "s", "scrap", 1, 10, 0).is_empty(), "10th listing accepted")
	_check(MarketBoard.list(board, "s", "scrap", 1, 10, 0).is_empty(), "11th listing refused")
	_check(board.size() == 10, "refused listing changes nothing")
	_check(not MarketBoard.list(board, "other", "scrap", 1, 10, 0).is_empty(), "another seller can still list")


func test_list_refusals() -> void:
	var board: Array = []
	_check(MarketBoard.list(board, "s", "scrap", 0, 10, 0).is_empty(), "zero count refused")
	_check(MarketBoard.list(board, "s", "scrap", -1, 10, 0).is_empty(), "negative count refused")
	_check(MarketBoard.list(board, "s", "scrap", 1, 0, 0).is_empty(), "zero price refused")
	_check(MarketBoard.list(board, "s", "scrap", 1, -5, 0).is_empty(), "negative price refused")
	_check(board.is_empty(), "refusals leave the board unchanged")


func test_ids_unique() -> void:
	var board: Array = []
	var a := MarketBoard.list(board, "s", "scrap", 1, 10, 0)
	var b := MarketBoard.list(board, "s", "scrap", 1, 10, 0)
	MarketBoard.remove(board, a["id"])
	var c := MarketBoard.list(board, "s", "scrap", 1, 10, 0)
	_check(a["id"] != b["id"] and b["id"] != c["id"] and a["id"] != c["id"], "ids are unique")


func test_fee() -> void:
	_check(MarketBoard.fee(_listing(1)) == 1, "1 -> 1 (ceil)")
	_check(MarketBoard.fee(_listing(10)) == 1, "10 -> 1 (exact)")
	_check(MarketBoard.fee(_listing(15)) == 2, "15 -> 2 (ceil)")
	_check(MarketBoard.fee(_listing(100)) == 10, "100 -> 10")
	_check(MarketBoard.fee(_listing(0)) == 0, "0 -> 0")
	_check(MarketBoard.fee(_listing(-50)) == 0, "negative price never gives a negative fee")


func test_fee_for_tier() -> void:
	# Expected fees are worked by hand: ceil(price * percent / 100).
	# Tiers: Unknown 10%, Known 9%, Trusted 8%, Respected 7%, Honored 5%.
	var expected := {
		1: [1, 1, 1, 1, 1],
		9: [1, 1, 1, 1, 1],
		100: [10, 9, 8, 7, 5],
		1234: [124, 112, 99, 87, 62],
	}
	for price in expected:
		for tier in 5:
			var got := MarketBoard.fee_for_tier(_listing(price), tier)
			_check(got == expected[price][tier], "tier %d price %d -> %d (got %d)" % [tier, price, expected[price][tier], got])
	_check(MarketBoard.fee_for_tier(_listing(1), Factions.Tier.HONORED) == 1, "min 1 cr at Honored")
	_check(MarketBoard.fee_for_tier(_listing(0), Factions.Tier.UNKNOWN) == 0, "price 0 -> 0")
	_check(MarketBoard.fee_for_tier(_listing(-50), Factions.Tier.HONORED) == 0, "negative price -> 0")
	_check(MarketBoard.fee_for_tier({}, Factions.Tier.KNOWN) == 0, "empty listing -> 0")
	_check(MarketBoard.fee_for_tier(_listing(1234), -1) == 124, "tier -1 behaves as Unknown")
	_check(MarketBoard.fee_for_tier(_listing(1234), 5) == 124, "tier 5 behaves as Unknown")
	_check(MarketBoard.fee_for_tier(_listing(1234), 99) == 124, "tier 99 behaves as Unknown")
	_check(MarketBoard.fee(_listing(1234)) == 124 and MarketBoard.fee(_listing(15)) == 2, "one-argument fee unchanged")


func test_settle() -> void:
	var r := MarketBoard.settle(_listing(1000, 0), 0)
	_check(r["buyer_pays"] == 1000 and r["fee"] == 100 and r["seller_receives"] == 900, "1000 cr at Unknown: 100 fee, 900 net")
	_check(r["seller_standing"] == 10, "1000 cr sale gives +10 standing")
	_check(MarketBoard.settle(_listing(1000, 0), 4)["fee"] == 50, "1000 cr at Honored: fee 50")
	r = MarketBoard.settle(_listing(10, 0), 0)
	_check(r["fee"] == 1 and r["seller_receives"] == 9 and r["seller_standing"] == 0, "10 cr at Unknown: min fee 1, 9 net, 0 standing")
	_check(MarketBoard.settle(_listing(1000, 0), 99)["fee"] == 100, "high tier counts as Unknown")
	_check(MarketBoard.settle(_listing(1000, 0), -1)["fee"] == 100, "negative tier counts as Unknown")
	r = MarketBoard.settle(_listing(1, 0), 0)
	_check(r["fee"] <= r["buyer_pays"] and r["seller_receives"] >= 0, "fee never exceeds buyer_pays")
	r = MarketBoard.settle({}, 0)
	_check(r["buyer_pays"] == 0 and r["fee"] == 0 and r["seller_receives"] == 0 and r["seller_standing"] == 0, "{} settles to zeros")


func test_expiry_boundary() -> void:
	var l := _listing(100, 1000)
	_check(not MarketBoard.expired(l, 1000), "not expired at 0 s")
	_check(not MarketBoard.expired(l, 1000 + 172799), "not expired just before 48 h")
	_check(MarketBoard.expired(l, 1000 + 172800), "expired at 48 h")
	_check(MarketBoard.expired(l, 1000 + 172800 * 3), "still expired later")


func test_take_expired() -> void:
	var board: Array = []
	var old := MarketBoard.list(board, "s", "scrap", 1, 10, 0)
	var fresh := MarketBoard.list(board, "s", "scrap", 1, 10, 100000)
	var taken := MarketBoard.take_expired(board, 172800)
	_check(taken.size() == 1 and taken[0] == old, "returns only the expired listing")
	_check(board.size() == 1 and board[0] == fresh, "removes only the expired listing")
	_check(MarketBoard.take_expired(board, 172800).is_empty(), "nothing more to take")


func test_count_for() -> void:
	var board: Array = []
	MarketBoard.list(board, "a", "scrap", 1, 10, 0)
	MarketBoard.list(board, "a", "scrap", 1, 10, 0)
	MarketBoard.list(board, "b", "scrap", 1, 10, 0)
	_check(MarketBoard.count_for(board, "a") == 2, "counts seller a")
	_check(MarketBoard.count_for(board, "b") == 1, "counts seller b")
	_check(MarketBoard.count_for(board, "zzz") == 0, "unknown seller is 0")


func test_remove() -> void:
	var board: Array = []
	var a := MarketBoard.list(board, "a", "scrap", 1, 10, 0)
	_check(not MarketBoard.remove(board, 9999), "unknown id returns false")
	_check(board.size() == 1, "unknown id removes nothing")
	_check(MarketBoard.remove(board, a["id"]), "known id returns true")
	_check(board.is_empty(), "known id removed")


func test_empty_and_malformed() -> void:
	var bad := {}
	_check(MarketBoard.fee(bad) == 0, "fee({}) is 0")
	_check(MarketBoard.fee({"id": 1}) == 0, "fee without price is 0")
	_check(not MarketBoard.expired(bad, 99999999), "expired({}) is false")
	_check(not MarketBoard.expired({"id": 1}, 99999999), "expired without listed_at is false")
	var board: Array = [bad, 7, null, {"id": 4}, {"seller": "a"}, _listing(10, 0)]
	_check(MarketBoard.count_for(board, "a") == 1, "count_for skips malformed rows")
	_check(not MarketBoard.remove(board, 99), "remove skips malformed rows")
	var taken := MarketBoard.take_expired(board, 99999999)
	_check(taken.size() == 1, "take_expired takes only the valid expired row")
	_check(board.size() == 5, "take_expired leaves malformed rows alone")
	_check(MarketBoard.remove(board, 4), "remove finds a valid id past malformed rows")
	var l := MarketBoard.list(board, "z", "scrap", 1, 10, 0)
	_check(not l.is_empty() and int(l["id"]) >= 1, "list assigns an id past malformed rows")
	var n := board.size()
	_check(MarketBoard.list(board, "", "scrap", 1, 10, 0).is_empty(), "empty seller refused")
	_check(MarketBoard.list(board, "s", "", 1, 10, 0).is_empty(), "empty item_id refused")
	_check(board.size() == n, "empty-id refusals change nothing")
	var refused := MarketBoard.list([], "s", "scrap", 0, 10, 0)
	_check(MarketBoard.fee(refused) == 0 and not MarketBoard.expired(refused, 99999999), "refused {} is safe")
