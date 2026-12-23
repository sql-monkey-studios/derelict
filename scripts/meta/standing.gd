class_name Standing
extends RefCounted
## Pure faction-standing rules (#706, docs/design.md "Factions and standing", first pass). No clock, no save, no UI,
## no networking: standing never decays, so there is no time-based function. Server code applies the results; no
## function here takes a client-supplied standing. Tier and faction enums live in factions.gd (data only).

## Standing points needed for each Factions.Tier, in tier order.
const THRESHOLDS: Array[int] = [0, 100, 500, 1500, 4000]
## Price discount percent per tier, in tier order.
const DISCOUNTS: Array[int] = [0, 3, 6, 10, 15]
## Rival loses this percent of the points gained (rounded down).
const RIVAL_LOSS_PERCENT := 10
## Market sale standing: +1 per this many credits, at most MARKET_SALE_MAX per sale.
const MARKET_SALE_CR_PER_POINT := 100
const MARKET_SALE_MAX := 10
## NPC pirate kill: the Authority gains this much standing (#728).
const PIRATE_KILL_AUTHORITY := 5


## The tier for a points total. Negative points count as 0.
static func tier_for_points(points: int) -> int:
	var tier := 0
	for i in THRESHOLDS.size():
		if points >= THRESHOLDS[i]:
			tier = i
	return tier


## Discount percent for a tier; an out-of-range tier is clamped.
static func discount_pct(tier: int) -> int:
	return DISCOUNTS[clampi(tier, 0, DISCOUNTS.size() - 1)]


## Price after the tier discount, rounded up, at least 1 when price > 0. Price <= 0 returns 0.
static func discounted_price(price: int, tier: int) -> int:
	if price <= 0:
		return 0
	var pct := discount_pct(tier)
	@warning_ignore("integer_division")
	var out := (price * (100 - pct) + 99) / 100
	return maxi(1, out)


## Points the rival faction loses for `points_gained`: 10%, rounded down, never negative. The caller applies it only
## to a faction with a rival (Factions.rival_of(f) != -1).
static func rival_loss(points_gained: int) -> int:
	if points_gained <= 0:
		return 0
	@warning_ignore("integer_division")
	return points_gained * RIVAL_LOSS_PERCENT / 100


## Current points plus a gain; a negative gain counts as 0, the result is never below 0.
static func apply_gain(current_points: int, gained: int) -> int:
	return maxi(0, current_points) + maxi(0, gained)


## Current points minus a loss; a negative loss counts as 0, the result is never below 0.
static func apply_loss(current_points: int, loss: int) -> int:
	return maxi(0, maxi(0, current_points) - maxi(0, loss))


## Standing from one market-board sale: +1 per 100 cr, at most +10, never negative.
static func market_sale_standing(sale_price: int) -> int:
	if sale_price <= 0:
		return 0
	@warning_ignore("integer_division")
	return mini(MARKET_SALE_MAX, sale_price / MARKET_SALE_CR_PER_POINT)


## Standing from an NPC pirate kill (raid or space): the Authority gains PIRATE_KILL_AUTHORITY, no other faction gets
## anything. The rival loss is not applied here; callers use rival_loss (10% of 5 rounds down to 0).
static func pirate_kill_standing(faction: int) -> int:
	if faction == Factions.Faction.AUTHORITY:
		return PIRATE_KILL_AUTHORITY
	return 0
