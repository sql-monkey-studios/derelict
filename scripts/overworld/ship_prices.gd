class_name ShipPrices
extends RefCounted
## Pure ship price rules (#707, epic #74; docs/design.md Ships, "Ship prices and buying, first pass", Q67 and Q27).
## Stateless: no save, no UI, no hangar wiring. The server validates standing and credits and charges the purchase
## later; a client must never supply a price or decide a purchase, and must not call these to move credits.

## Base prices in credits by ShipData id. The starter shuttle is free.
const PRICE_STARTER := 0
const PRICE_INTERCEPTOR := 3500
const PRICE_HAULER := 5000
const PRICE_GUNSHIP := 7500

## Lowest standing tier (in the ship's faction) at which the ship is sold.
const MIN_TIER := Factions.Tier.RESPECTED
## Standing discount percent indexed by Factions.Tier (Unknown 0, Known 3, Trusted 6, Respected 10, Honored 15).
const DISCOUNT_PERCENT_BY_TIER: Array[int] = [0, 3, 6, 10, 15]
## Trading a ship in pays this percent of its base price, rounded down (Q27).
const TRADE_IN_PERCENT := 40


## Base price in credits. 0 for the starter and for any unknown id.
static func base_price(ship_id: StringName) -> int:
	match ship_id:
		ShipData.INTERCEPTOR:
			return PRICE_INTERCEPTOR
		ShipData.HAULER:
			return PRICE_HAULER
		ShipData.GUNSHIP:
			return PRICE_GUNSHIP
		_:
			return PRICE_STARTER


## The Factions.Faction whose standing gates the ship; -1 for the starter and unknown ids (no gate).
static func required_faction(ship_id: StringName) -> int:
	match ship_id:
		ShipData.INTERCEPTOR:
			return Factions.Faction.PIRATES
		ShipData.HAULER:
			return Factions.Faction.FREE_TRADERS
		ShipData.GUNSHIP:
			return Factions.Faction.AUTHORITY
		_:
			return -1


## True when the caller may buy the ship. `tier` is the caller's Factions.Tier in the ship's required faction. The
## starter is always buyable, unknown ids never, the rest need Respected or higher.
static func can_buy(ship_id: StringName, tier: int) -> bool:
	if ship_id == ShipData.STARTER:
		return true
	if required_faction(ship_id) < 0:
		return false
	return tier >= MIN_TIER


## Buy price in credits: base reduced by the tier's discount, rounded up to a whole credit (integer math). An
## out-of-range tier counts as Unknown (no discount).
static func buy_price(ship_id: StringName, tier: int) -> int:
	var percent := 0
	if tier >= 0 and tier < DISCOUNT_PERCENT_BY_TIER.size():
		percent = DISCOUNT_PERCENT_BY_TIER[tier]
	return (base_price(ship_id) * (100 - percent) + 99) / 100


## Trade-in value: 40% of the base price, rounded down.
static func trade_in(ship_id: StringName) -> int:
	return base_price(ship_id) * TRADE_IN_PERCENT / 100


## Server-side purchase check in one call: unknown id, then standing, then credits. Returns
## {ok: bool, price: int, reason: StringName, credits_after: int}. reason is &"" on success, else &"unknown_ship",
## &"standing" or &"credits". Pure: charges nothing; the caller supplies the server-known tier and credits, never a
## client price. On failure credits_after equals the input credits.
static func purchase(ship_id: StringName, tier: int, credits: int) -> Dictionary:
	var price := buy_price(ship_id, tier)
	var reason := &""
	if ship_id != ShipData.STARTER and required_faction(ship_id) < 0:
		reason = &"unknown_ship"
	elif not can_buy(ship_id, tier):
		reason = &"standing"
	elif credits < price:
		reason = &"credits"
	if reason != &"":
		return {"ok": false, "price": price, "reason": reason, "credits_after": credits}
	return {"ok": true, "price": price, "reason": &"", "credits_after": credits - price}
