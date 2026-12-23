extends SceneTree
## Headless ship price rules tests (#707). Run: godot --headless --path . -s tests/test_ship_prices.gd
## Pure rules only. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_base_prices()
	test_required_faction()
	test_gate()
	test_buy_price()
	test_trade_in()
	test_starter()
	test_unknown()
	print("ship prices tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func _check(ok: bool, what: String) -> void:
	_checks += 1
	if not ok:
		_failures += 1
		printerr("FAIL: " + what)


func test_base_prices() -> void:
	_check(ShipPrices.base_price(ShipData.STARTER) == 0, "starter is free")
	_check(ShipPrices.base_price(ShipData.INTERCEPTOR) == 3500, "interceptor 3500")
	_check(ShipPrices.base_price(ShipData.HAULER) == 5000, "hauler 5000")
	_check(ShipPrices.base_price(ShipData.GUNSHIP) == 7500, "gunship 7500")


func test_required_faction() -> void:
	_check(ShipPrices.required_faction(ShipData.INTERCEPTOR) == Factions.Faction.PIRATES, "interceptor needs Pirate clans")
	_check(ShipPrices.required_faction(ShipData.HAULER) == Factions.Faction.FREE_TRADERS, "hauler needs Free Traders")
	_check(ShipPrices.required_faction(ShipData.GUNSHIP) == Factions.Faction.AUTHORITY, "gunship needs Authority")
	_check(ShipPrices.required_faction(ShipData.STARTER) == -1, "starter needs no faction")
	_check(ShipPrices.required_faction(&"nope") == -1, "unknown needs no faction")


func test_gate() -> void:
	for id in [ShipData.INTERCEPTOR, ShipData.HAULER, ShipData.GUNSHIP]:
		_check(not ShipPrices.can_buy(id, Factions.Tier.UNKNOWN), "%s blocked at Unknown" % id)
		_check(not ShipPrices.can_buy(id, Factions.Tier.KNOWN), "%s blocked at Known" % id)
		_check(not ShipPrices.can_buy(id, Factions.Tier.TRUSTED), "%s blocked at Trusted (below Respected)" % id)
		_check(ShipPrices.can_buy(id, Factions.Tier.RESPECTED), "%s allowed at Respected" % id)
		_check(ShipPrices.can_buy(id, Factions.Tier.HONORED), "%s allowed at Honored" % id)


func test_buy_price() -> void:
	# Expected values worked by hand: ceil(base * (100 - pct) / 100), pct = 0/3/6/10/15 by tier.
	var expected := {
		ShipData.INTERCEPTOR: [3500, 3395, 3290, 3150, 2975],
		ShipData.HAULER: [5000, 4850, 4700, 4500, 4250],
		ShipData.GUNSHIP: [7500, 7275, 7050, 6750, 6375],
	}
	for id in expected:
		for tier in 5:
			var got := ShipPrices.buy_price(id, tier)
			_check(got == expected[id][tier], "%s tier %d -> %d (got %d)" % [id, tier, expected[id][tier], got])
	_check(ShipPrices.buy_price(ShipData.HAULER, Factions.Tier.RESPECTED) == 4500, "hauler at Respected 4500")
	_check(ShipPrices.buy_price(ShipData.GUNSHIP, Factions.Tier.HONORED) == 6375, "gunship at Honored 6375")
	_check(ShipPrices.buy_price(ShipData.HAULER, -1) == 5000, "tier -1 counts as Unknown")
	_check(ShipPrices.buy_price(ShipData.HAULER, 9) == 5000, "tier 9 counts as Unknown")


func test_trade_in() -> void:
	_check(ShipPrices.trade_in(ShipData.HAULER) == 2000, "hauler trade-in 2000")
	_check(ShipPrices.trade_in(ShipData.INTERCEPTOR) == 1400, "interceptor trade-in 1400")
	_check(ShipPrices.trade_in(ShipData.GUNSHIP) == 3000, "gunship trade-in 3000")
	_check(ShipPrices.trade_in(ShipData.STARTER) == 0, "starter trade-in 0")


func test_starter() -> void:
	for tier in 5:
		_check(ShipPrices.can_buy(ShipData.STARTER, tier), "starter buyable at tier %d" % tier)
		_check(ShipPrices.buy_price(ShipData.STARTER, tier) == 0, "starter free at tier %d" % tier)
	_check(ShipPrices.can_buy(ShipData.STARTER, -1), "starter buyable at any tier value")


func test_unknown() -> void:
	_check(ShipPrices.base_price(&"nope") == 0, "unknown base 0")
	_check(ShipPrices.base_price(&"") == 0, "empty id base 0")
	for tier in 5:
		_check(not ShipPrices.can_buy(&"nope", tier), "unknown not buyable at tier %d" % tier)
	_check(ShipPrices.buy_price(&"nope", Factions.Tier.HONORED) == 0, "unknown buy price 0")
	_check(ShipPrices.trade_in(&"nope") == 0, "unknown trade-in 0")


func test_purchase() -> void:
	var r := ShipPrices.purchase(ShipData.HAULER, Factions.Tier.RESPECTED, 5000)
	_check(r.ok and r.price == 4500 and r.credits_after == 500 and r.reason == &"", "hauler at Respected with 5000 ok")
	r = ShipPrices.purchase(ShipData.HAULER, Factions.Tier.TRUSTED, 99999)
	_check(not r.ok and r.reason == &"standing" and r.credits_after == 99999, "hauler at Trusted: standing")
	r = ShipPrices.purchase(ShipData.HAULER, Factions.Tier.HONORED, 4000)
	_check(not r.ok and r.reason == &"credits" and r.price == 4250 and r.credits_after == 4000, "hauler Honored 4000: credits")
	r = ShipPrices.purchase(ShipData.HAULER, Factions.Tier.HONORED, 4250)
	_check(r.ok and r.credits_after == 0, "exact credits ok")
	for tier in 5:
		r = ShipPrices.purchase(ShipData.STARTER, tier, 0)
		_check(r.ok and r.price == 0 and r.credits_after == 0, "starter free at tier %d" % tier)
	r = ShipPrices.purchase(&"nope", Factions.Tier.HONORED, 99999)
	_check(not r.ok and r.reason == &"unknown_ship", "unknown id: unknown_ship")
	r = ShipPrices.purchase(ShipData.GUNSHIP, Factions.Tier.KNOWN, 0)
	_check(r.reason == &"standing", "standing is checked before credits")
