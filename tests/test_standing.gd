extends SceneTree
## Headless standing rules tests (#706). Run: godot --headless --path . -s tests/test_standing.gd
## Pure rules only; no clock, no save. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_thresholds()
	test_discounts()
	test_discounted_price()
	test_rival_loss()
	test_apply()
	test_market_sale()
	test_pirate_kill()
	test_clamping()
	print("standing tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_thresholds() -> void:
	var T := Factions.Tier
	var cases := [[0, T.UNKNOWN], [99, T.UNKNOWN], [100, T.KNOWN], [499, T.KNOWN], [500, T.TRUSTED],
		[1499, T.TRUSTED], [1500, T.RESPECTED], [3999, T.RESPECTED], [4000, T.HONORED], [999999, T.HONORED]]
	for c in cases:
		_check(Standing.tier_for_points(c[0]) == c[1], "tier_for_points(%d) == %d" % [c[0], c[1]])


func test_discounts() -> void:
	var want := [0, 3, 6, 10, 15]
	for t in want.size():
		_check(Standing.discount_pct(t) == want[t], "discount_pct(%d) == %d" % [t, want[t]])


func test_discounted_price() -> void:
	_check(Standing.discounted_price(100, Factions.Tier.UNKNOWN) == 100, "Unknown pays full")
	_check(Standing.discounted_price(100, Factions.Tier.HONORED) == 85, "Honored 100 -> 85")
	_check(Standing.discounted_price(100, Factions.Tier.KNOWN) == 97, "Known 100 -> 97")
	_check(Standing.discounted_price(99, Factions.Tier.KNOWN) == 97, "99 at 3% = 96.03 rounds up to 97")
	_check(Standing.discounted_price(10, Factions.Tier.HONORED) == 9, "10 at 15% = 8.5 rounds up to 9")
	_check(Standing.discounted_price(1, Factions.Tier.HONORED) == 1, "min 1 when price > 0")
	_check(Standing.discounted_price(0, Factions.Tier.HONORED) == 0, "price 0 stays 0")
	_check(Standing.discounted_price(-5, Factions.Tier.HONORED) == 0, "negative price gives 0")


func test_rival_loss() -> void:
	_check(Standing.rival_loss(9) == 0, "rival_loss(9) == 0")
	_check(Standing.rival_loss(10) == 1, "rival_loss(10) == 1")
	_check(Standing.rival_loss(19) == 1, "rival_loss(19) == 1")
	_check(Standing.rival_loss(100) == 10, "rival_loss(100) == 10")
	_check(Standing.rival_loss(0) == 0 and Standing.rival_loss(-50) == 0, "rival_loss never negative")
	_check(Factions.rival_of(Factions.Faction.FREE_TRADERS) == -1, "Free Traders have no rival")


func test_apply() -> void:
	_check(Standing.apply_gain(50, 25) == 75, "apply_gain adds")
	_check(Standing.apply_gain(50, -25) == 50, "negative gain ignored")
	_check(Standing.apply_loss(50, 20) == 30, "apply_loss subtracts")
	_check(Standing.apply_loss(5, 20) == 0, "apply_loss floors at 0")
	_check(Standing.apply_loss(50, -20) == 50, "negative loss ignored")
	_check(Standing.apply_loss(-10, 5) == 0 and Standing.apply_gain(-10, 0) == 0, "negative current treated as 0")


func test_market_sale() -> void:
	_check(Standing.market_sale_standing(99) == 0, "99 cr -> 0")
	_check(Standing.market_sale_standing(100) == 1, "100 cr -> 1")
	_check(Standing.market_sale_standing(250) == 2, "250 cr -> 2")
	_check(Standing.market_sale_standing(1000) == 10, "1000 cr -> 10")
	_check(Standing.market_sale_standing(5000) == 10, "5000 cr capped at 10")
	_check(Standing.market_sale_standing(0) == 0 and Standing.market_sale_standing(-100) == 0, "never negative")


func test_pirate_kill() -> void:
	var F := Factions.Faction
	_check(Standing.PIRATE_KILL_AUTHORITY == 5, "pirate kill constant is 5")
	_check(Standing.pirate_kill_standing(F.AUTHORITY) == 5, "pirate kill: Authority +5")
	_check(Standing.pirate_kill_standing(F.FREE_TRADERS) == 0, "pirate kill: Free Traders 0")
	_check(Standing.pirate_kill_standing(F.PIRATES) == 0, "pirate kill: Pirates 0")
	_check(Standing.pirate_kill_standing(99) == 0 and Standing.pirate_kill_standing(-1) == 0, "pirate kill: unknown faction 0")
	_check(Standing.rival_loss(Standing.pirate_kill_standing(F.AUTHORITY)) == 0, "composed rival loss for Pirates is 0")


func test_clamping() -> void:
	_check(Standing.tier_for_points(-500) == Factions.Tier.UNKNOWN, "negative points are Unknown")
	_check(Standing.discount_pct(-1) == 0, "tier -1 clamps to 0%")
	_check(Standing.discount_pct(99) == 15, "tier 99 clamps to 15%")
	_check(Standing.discounted_price(100, 99) == 85, "out-of-range tier clamps in price")
