extends SceneTree
## RegionalGoods pure rules (#705). Run: godot --headless --path . -s tests/test_regional_goods.gd
const P := Places.Place
var _failures := 0
var _checks := 0


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if not cond:
		_failures += 1
		print("FAIL: ", msg)


func _initialize() -> void:
	# [good, producer, base]
	for row in [[&"fuel_cells", P.HUB, 25], [&"ore", P.LAWLESS_TOWN, 40], [&"medical_supplies", P.FRIENDLY_TOWN, 60], [&"alien_artifacts", P.LAWLESS_TOWN, 400]]:
		var g: StringName = row[0]
		var base: int = row[2]
		for place in Places.Place.values():
			var want := roundi(base * (0.7 if place == row[1] else 1.3))
			check(RegionalGoods.local_price(g, place) == want, "%s at %d local price" % [g, place])
	check(RegionalGoods.local_price(&"ore", P.HUB) == 52, "ore at hub 52")
	check(RegionalGoods.buy_price(&"fuel_cells", P.LAWLESS_TOWN) == 33, "buy rounds up 32.5")
	check(RegionalGoods.sell_price(&"fuel_cells", P.LAWLESS_TOWN) == 29, "sell floors 29.25")
	# round trip: buy at producer (70%), sell elsewhere (130% x 90% = 117%)
	check(RegionalGoods.sell_price(&"alien_artifacts", P.HUB) == 468, "400 x 117% = 468")
	check(RegionalGoods.sell_price(&"ore", P.HUB) == 46, "ore sells 46.8 floored")
	# dip
	check(is_equal_approx(RegionalGoods.dip_after_sale(0.0, 3), 0.06), "3 units = 6%")
	check(RegionalGoods.dip_after_sale(0.0, 100) == 0.5, "dip floor 50%")
	check(RegionalGoods.dip_after_sale(0.3, 0) == 0.3, "0 units no change")
	check(RegionalGoods.local_price(&"ore", P.HUB, 0.5) == 32, "ore hub at max dip = 80% = 32")
	check(RegionalGoods.local_price(&"ore", P.HUB, 9.0) == 32, "dip clamps high")
	check(RegionalGoods.local_price(&"ore", P.HUB, -1.0) == 52, "dip clamps low")
	check(RegionalGoods.local_price(&"fuel_cells", P.HUB, 0.5) == 13, "producer at max dip floors at 50% of 25 (12.5 rounds to 13)")
	check(RegionalGoods.local_price(&"alien_artifacts", P.LAWLESS_TOWN, 0.5) == 200, "producer price never below 50% of base")
	check(RegionalGoods.local_price(&"alien_artifacts", P.LAWLESS_TOWN, 0.1) == 240, "producer dip above the floor: 60% of 400")
	check(RegionalGoods.sell_price(&"fuel_cells", P.HUB, 0.5) >= 1, "min 1 cr")
	check(RegionalGoods.dip_recovered(0.5, 5 * 3600.0) == 0.0, "full recovery in 5 h")
	check(RegionalGoods.dip_recovered(0.5, 99 * 3600.0) == 0.0, "no negative dip")
	check(is_equal_approx(RegionalGoods.dip_recovered(0.5, 3600.0), 0.4), "1 h recovers 10%")
	check(is_equal_approx(RegionalGoods.dip_recovered(0.5, 1800.0), 0.45), "30 min recovers 5%")
	check(RegionalGoods.dip_recovered(0.2, -10.0) == 0.2, "negative time ignored")
	# unknown ids
	check(RegionalGoods.local_price(&"nope", P.HUB) == 0, "unknown good")
	check(RegionalGoods.local_price(&"ore", 99) == 0, "unknown place")
	check(RegionalGoods.buy_price(&"nope", 99) == 0 and RegionalGoods.sell_price(&"nope", 99) == 0, "unknown buy/sell")
	print("regional goods tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
