class_name RegionalGoods
extends RefCounted
## Regional goods: pure price, buy/sell and dip-recovery rules (#705, part of #74; design.md "Regional goods").
## Rules only: no UI, no save, no items. The server owns each place's dip state later; clients never supply prices.
## A dip is a fraction of base price, clamped 0..MAX_DIP. Prices are integer credits, at least 1.

const PRODUCER_PCT := 70
const ELSEWHERE_PCT := 130
const SELL_PCT := 90  # the NPC buys at this share of the local price
const DIP_PER_UNIT := 0.02  # of base, per unit sold
const MAX_DIP := 0.5  # a full dip heals in 5 h at RECOVER_PER_HOUR
const PRICE_FLOOR_PERMILLE := 500  # local price floor: 50% of base
const RECOVER_PER_HOUR := 0.1  # of base
const HOUR_SEC := 3600.0

## good -> {base credits, producing place}
const GOODS := {
	&"fuel_cells": {"base": 25, "place": Places.Place.HUB},
	&"ore": {"base": 40, "place": Places.Place.LAWLESS_TOWN},
	&"medical_supplies": {"base": 60, "place": Places.Place.FRIENDLY_TOWN},
	&"alien_artifacts": {"base": 400, "place": Places.Place.LAWLESS_TOWN},
}


static func is_valid(good: StringName, place: int) -> bool:
	return GOODS.has(good) and place in Places.Place.values()


## Local price in thousandths of a credit (base x (pct - dip)); 0 for an unknown good or place.
static func _milli(good: StringName, place: int, dip: float) -> int:
	if not is_valid(good, place):
		return 0
	var g: Dictionary = GOODS[good]
	var pct := PRODUCER_PCT if g["place"] == place else ELSEWHERE_PCT
	var permille := roundi(pct * 10.0 - clampf(dip, 0.0, MAX_DIP) * 1000.0)
	permille = maxi(permille, PRICE_FLOOR_PERMILLE)  # design.md Q81: a dip never takes the price below 50% of base
	return int(g["base"]) * permille


## Local price, rounded to the nearest credit (min 1); 0 for an unknown good or place.
static func local_price(good: StringName, place: int, dip: float = 0.0) -> int:
	var m := _milli(good, place, dip)
	return 0 if m == 0 else maxi(1, roundi(m / 1000.0))


## What the NPC charges: the local price, rounded up (min 1).
static func buy_price(good: StringName, place: int, dip: float = 0.0) -> int:
	var m := _milli(good, place, dip)
	return 0 if m == 0 else maxi(1, (m + 999) / 1000)


## What the NPC pays: 90% of the local price, rounded down (min 1).
static func sell_price(good: StringName, place: int, dip: float = 0.0) -> int:
	var m := _milli(good, place, dip)
	return 0 if m == 0 else maxi(1, m * SELL_PCT / 100000)


## Dip after the player sells units: +2% of base each, capped at 50%.
static func dip_after_sale(dip: float, units: int) -> float:
	return clampf(clampf(dip, 0.0, MAX_DIP) + DIP_PER_UNIT * maxi(units, 0), 0.0, MAX_DIP)


## Dip after elapsed_sec of recovery: 10% of base per hour, floor 0.
static func dip_recovered(dip: float, elapsed_sec: float) -> float:
	return clampf(clampf(dip, 0.0, MAX_DIP) - RECOVER_PER_HOUR * maxf(elapsed_sec, 0.0) / HOUR_SEC, 0.0, MAX_DIP)
