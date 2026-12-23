class_name MarketBoard
extends RefCounted
## Pure market board rules (#539, docs/design.md "Market board"). No clock, no save, no networking: callers pass `now`
## in seconds and move credits and items themselves. Server code only; a client must never call these to move credits
## or items.
##
## A listing is a Dictionary: id (int), seller (String), item_id (String), count (int), price (int credits),
## listed_at (int sec).
##
## Bad rows refuse instead of crashing (#580, same class as #569): `fee` and `expired` tolerate the `{}` that a refused
## `list` returns and any row missing a key (`fee({})` is 0, `expired({}, now)` is false); `take_expired`, `count_for`
## and `remove` skip rows that are not Dictionaries or lack the key they read.

## The seller pays this percent of the price as a fee (grill R12; credit sink).
const FEE_PERCENT := 10
## Seller's fee percent by Free Trader tier, indexed by Factions.Tier (Q77 first pass: Unknown 10, Known 9, Trusted 8,
## Respected 7, Honored 5).
const FEE_PERCENT_BY_TIER: Array[int] = [10, 9, 8, 7, 5]
## Most listings one seller may have up at once.
const MAX_LISTINGS := 10
## A listing expires this long after it was listed and goes back to the stash (grill Q77).
const EXPIRY_SEC := 48 * 3600


## Appends a listing to `board` and returns it. Refuses (returns {} and changes nothing) for count <= 0, price <= 0, an
## empty `seller` or `item_id`, or when `seller` already has MAX_LISTINGS up.
static func list(board: Array, seller: String, item_id: String, count: int, price: int, now: int) -> Dictionary:
	if count <= 0 or price <= 0 or seller.is_empty() or item_id.is_empty() or count_for(board, seller) >= MAX_LISTINGS:
		return {}
	var next_id := 1
	for l in board:
		if l is Dictionary and l.has("id"):
			next_id = maxi(next_id, int(l["id"]) + 1)
	var listing := {
		"id": next_id, "seller": seller, "item_id": item_id, "count": count, "price": price, "listed_at": now
	}
	board.append(listing)
	return listing


## Seller's fee: ceil(price * 10%), in integers; never negative.
static func fee(listing: Dictionary) -> int:
	return maxi(0, (int(listing.get("price", 0)) * FEE_PERCENT + 99) / 100)


## Seller's fee at the seller's Free Trader tier (a Factions.Tier value): ceil(price * percent / 100) in integers, at
## least 1 cr for any positive price, 0 for price <= 0. An out-of-range tier counts as Unknown. The seller pays; the
## buyer pays no fee. The fee is charged when the listing sells, not on listing or expiry (settlement is later server
## work; this is the pure rule only).
static func fee_for_tier(listing: Dictionary, free_trader_tier: int) -> int:
	var price := int(listing.get("price", 0))
	if price <= 0:
		return 0
	var percent := FEE_PERCENT_BY_TIER[0]
	if free_trader_tier >= 0 and free_trader_tier < FEE_PERCENT_BY_TIER.size():
		percent = FEE_PERCENT_BY_TIER[free_trader_tier]
	return maxi(1, (price * percent + 99) / 100)


## Pure sale result for a listing that sold (#740): `{buyer_pays, fee, seller_receives, seller_standing}`. The buyer
## pays only the listed price; the seller pays `fee_for_tier` (never more than the price) and gains
## `Standing.market_sale_standing(buyer_pays)`. An out-of-range tier counts as Unknown; a bad row settles to all zeros.
## No state, no clock; server code only.
static func settle(listing: Dictionary, seller_free_trader_tier: int) -> Dictionary:
	var buyer_pays := maxi(0, int(listing.get("price", 0)))
	var sale_fee := mini(buyer_pays, fee_for_tier({"price": buyer_pays}, seller_free_trader_tier))
	return {
		"buyer_pays": buyer_pays,
		"fee": sale_fee,
		"seller_receives": buyer_pays - sale_fee,
		"seller_standing": Standing.market_sale_standing(buyer_pays),
	}


## True once the listing has been up EXPIRY_SEC.
static func expired(listing: Dictionary, now: int) -> bool:
	if not listing.has("listed_at"):
		return false
	return now - int(listing["listed_at"]) >= EXPIRY_SEC


## Removes and returns the expired listings; the caller returns them to the stash.
static func take_expired(board: Array, now: int) -> Array:
	var taken: Array = []
	var i := 0
	while i < board.size():
		if board[i] is Dictionary and expired(board[i], now):
			taken.append(board[i])
			board.remove_at(i)
		else:
			i += 1
	return taken


## Number of listings `seller` has up.
static func count_for(board: Array, seller: String) -> int:
	var n := 0
	for l in board:
		if l is Dictionary and l.get("seller") == seller:
			n += 1
	return n


## Removes the listing with `id` (sold or cancelled). False when no such id.
static func remove(board: Array, id: int) -> bool:
	for i in board.size():
		if board[i] is Dictionary and board[i].has("id") and int(board[i]["id"]) == id:
			board.remove_at(i)
			return true
	return false
