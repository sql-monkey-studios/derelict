class_name DockingFees
extends RefCounted
## Pure docking-fee rules (#703, part of #74; docs/design.md "Economy" and "Factions and standing"). No clock, no save,
## no networking, no UI: callers pass the place and the Free Trader tier and charge credits themselves, server side.
## A client must never call this to move credits, and nothing here takes a client-supplied amount.

## Base fee in credits per Places.Place, indexed by place. Home docks are free (not modelled here).
const BASE_FEES: Array[int] = [0, 20, 30]
## Free Trader discount in percent per Factions.Tier, indexed by tier (Q67).
const TIER_DISCOUNT_PERCENT: Array[int] = [0, 10, 25, 50, 100]


## Credits a dock charges: base fee less the Free Trader tier discount, rounded up to a whole credit. An unknown place
## gives 0; a tier out of range is treated as Unknown (no discount).
static func fee(place: int, free_trader_tier: int) -> int:
	if place < 0 or place >= BASE_FEES.size():
		return 0
	var pct := 0
	if free_trader_tier >= 0 and free_trader_tier < TIER_DISCOUNT_PERCENT.size():
		pct = TIER_DISCOUNT_PERCENT[free_trader_tier]
	var scaled: int = BASE_FEES[place] * (100 - pct)
	return maxi(0, (scaled + 99) / 100)
