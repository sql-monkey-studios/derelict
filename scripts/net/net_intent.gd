class_name NetIntent
extends RefCounted
## What a client may ask of its profile (#155, design.md "Server-owned profile"). An intent is a reliable custom packet
## (SceneMultiplayer.send_bytes, never an RPC): INTENT_MAGIC then a JSON object. The server validates every field and
## applies it through the Profile's own methods; nothing else changes a profile, and an unknown type, a stray field or
## a bad value rejects the whole packet. There is deliberately no "set credits" or "add item" intent.
## Raid intents (#267, design.md "Networking" N3a as built) ride the same reliable `send_bytes` channel as their own
## packet type: RAID_MAGIC then one RaidIntents intent as a JSON object, like the profile intents beside them (#267 R1:
## no `bytes_to_var`, whose decoder logs an engine error for every malformed packet a client sends). On the wire an
## action and a grid name are strings, ids and the cell's x and y whole numbers, a cell an [x, y] pair and a PAINT
## target a [grid, cell] pair. decode_raid accepts only printable ASCII (no Unicode error lines), parses it with
## JSON.parse (silent on bad input), and rebuilds the Dictionary to RaidIntents.FIELDS: exactly the action's fields,
## each converted to its RaidIntents type (StringName, int, bool, float, Vector2i), or nothing at all. At most
## MAX_RAID_BYTES (a PAINT naming RaidIntents.MAX_PAINT cells fits). The server queues the rebuilt Dictionary;
## RaidIntents.validate checks its meaning.

const INTENT_MAGIC := 0x49
const MAX_BYTES := 256
const INVENTORIES := ["stash", "loadout", "pouch"]
const SELL_FROM := ["stash", "pouch"]
const RECONCILE := ["keep", "discard", "leave_overflow"]
const RAID_MAGIC := 0x4C
const MAX_RAID_BYTES := 8192
## The largest magnitude a JSON number may have to stand for an int id or cell: past 2^53 a double is no longer exact.
const MAX_WHOLE := 9007199254740992.0
## The printable ASCII range a raid intent's JSON body is limited to (JSON.stringify escapes everything else we send).
const ASCII_MIN := 0x20
const ASCII_MAX := 0x7e


static func sell(inv: String, cell: Vector2i) -> PackedByteArray:
	return _encode({"t": "sell", "inv": inv, "x": cell.x, "y": cell.y})


static func move(inv: String, cell: Vector2i, to_pouch := false) -> PackedByteArray:
	return _encode({"t": "move", "inv": inv, "x": cell.x, "y": cell.y, "pouch": to_pouch})


static func buy(item_id: String) -> PackedByteArray:
	return _encode({"t": "buy", "id": item_id})


## Ask for the next stash upgrade (#688). No tier or price on the wire: the server's own tier says which one, and it charges.
static func upgrade_stash() -> PackedByteArray:
	return _encode({"t": "upgrade_stash"})


## Reconcile an extract that overflowed the stash (#689): keep one overflow stack (inv "loadout" or "pouch"), drop one stack
## from any inventory, or leave all the remaining overflow behind. The server decides whether anything is pending and fits.
static func keep(inv: String, cell: Vector2i) -> PackedByteArray:
	return _encode({"t": "keep", "inv": inv, "x": cell.x, "y": cell.y})


static func discard(inv: String, cell: Vector2i) -> PackedByteArray:
	return _encode({"t": "discard", "inv": inv, "x": cell.x, "y": cell.y})


static func leave_overflow() -> PackedByteArray:
	return _encode({"t": "leave_overflow"})


## Test and tooling seam: any dictionary, framed as an intent packet.
static func raw(d: Dictionary) -> PackedByteArray:
	return _encode(d)


static func _encode(d: Dictionary) -> PackedByteArray:
	var b := PackedByteArray([INTENT_MAGIC])
	b.append_array(JSON.stringify(d).to_utf8_buffer())
	return b


## A raid intent packet: RAID_MAGIC, then `intent` as JSON (cells as [x, y], names as strings).
static func encode_raid(intent: Dictionary) -> PackedByteArray:
	var b := PackedByteArray([RAID_MAGIC])
	b.append_array(JSON.stringify(_to_json(intent)).to_utf8_buffer())
	return b


## `v` with every Vector2i as an [x, y] pair and every StringName as a String, so JSON carries it unchanged.
static func _to_json(v: Variant) -> Variant:
	match typeof(v):
		TYPE_DICTIONARY:
			var d := {}
			for k: Variant in v:
				d[str(k)] = _to_json(v[k])
			return d
		TYPE_ARRAY:
			var a := []
			for x: Variant in v:
				a.append(_to_json(x))
			return a
		TYPE_VECTOR2I:
			return [(v as Vector2i).x, (v as Vector2i).y]
		TYPE_STRING_NAME:
			return str(v)
	return v


## The intent a raid intent packet carries, rebuilt to RaidIntents.FIELDS, or null when the packet is malformed: wrong
## magic, too short or over MAX_RAID_BYTES, a byte outside printable ASCII, not a JSON object, an unknown action, a
## missing or extra field, or a field that does not convert to its type. Never logs anything.
static func decode_raid(b: PackedByteArray) -> Variant:
	if b.size() < 3 or b.size() > MAX_RAID_BYTES or b[0] != RAID_MAGIC:
		return null
	for i in range(1, b.size()):
		if b[i] < ASCII_MIN or b[i] > ASCII_MAX:
			return null
	var json := JSON.new()
	if json.parse(b.slice(1).get_string_from_ascii()) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return null
	var d: Dictionary = json.data
	var a: Variant = d.get("action")
	if typeof(a) != TYPE_STRING or not RaidIntents.FIELDS.has(StringName(a)):
		return null
	var fields: Dictionary = RaidIntents.FIELDS[StringName(a)]
	if d.size() != fields.size() + 1:
		return null
	var out := {"action": StringName(a)}
	for k: String in fields:
		if not d.has(k):
			return null
		var v: Variant = _field(d[k], fields[k])
		if v == null:
			return null
		out[k] = v
	return out


## JSON value `v` as RaidIntents field type `type`, or null when it is not one.
static func _field(v: Variant, type: int) -> Variant:
	match type:
		TYPE_INT:
			return _whole(v)
		TYPE_FLOAT:
			return float(v) if typeof(v) == TYPE_FLOAT and is_finite(float(v)) else null
		TYPE_BOOL:
			return v if typeof(v) == TYPE_BOOL else null
		TYPE_STRING_NAME:
			return StringName(v) if typeof(v) == TYPE_STRING else null
		TYPE_VECTOR2I:
			return _cell(v)
		TYPE_ARRAY: # PAINT's targets: [grid, cell] pairs
			if typeof(v) != TYPE_ARRAY or (v as Array).size() > RaidIntents.MAX_PAINT:
				return null
			var out := []
			for t: Variant in v:
				if typeof(t) != TYPE_ARRAY or (t as Array).size() != 2 or typeof(t[0]) != TYPE_STRING:
					return null
				var c: Variant = _cell(t[1])
				if c == null:
					return null
				out.append([StringName(t[0]), c])
			return out
	return null


## A JSON number that is a whole number JSON can hold exactly, as an int; else null.
static func _whole(v: Variant) -> Variant:
	if typeof(v) != TYPE_FLOAT and typeof(v) != TYPE_INT:
		return null
	var f := float(v)
	if not is_finite(f) or f != floorf(f) or absf(f) > MAX_WHOLE:
		return null
	return int(f)


## A JSON [x, y] pair of whole numbers as a Vector2i; else null.
static func _cell(v: Variant) -> Variant:
	if typeof(v) != TYPE_ARRAY or (v as Array).size() != 2:
		return null
	var x: Variant = _whole(v[0])
	var y: Variant = _whole(v[1])
	if x == null or y == null or absi(int(x)) > 0x7fffffff or absi(int(y)) > 0x7fffffff:
		return null
	return Vector2i(int(x), int(y))


## The validated intent as a Dictionary with exactly its type's fields (cells as Vector2i), or {} when malformed.
## `stash_size` is the sending player's own server-side stash size (Profile.stash_size(), #688), never anything the client
## said; the default is the smallest (tier 0) grid, so a caller that forgets it is stricter, not looser.
static func decode(b: PackedByteArray, stash_size := Profile.STASH_BASE_SIZE) -> Dictionary:
	if b.size() < 3 or b.size() > MAX_BYTES or b[0] != INTENT_MAGIC:
		return {}
	var json := JSON.new() # not JSON.parse_string: that logs an engine error for every malformed packet a client sends
	if json.parse(b.slice(1).get_string_from_utf8()) != OK or typeof(json.data) != TYPE_DICTIONARY:
		return {}
	var d: Dictionary = json.data
	match d.get("t"):
		"sell":
			if d.size() == 4 and d.get("inv") in SELL_FROM and _cell_ok(d, d.get("inv"), stash_size):
				return {"t": "sell", "inv": d["inv"], "cell": Vector2i(int(d["x"]), int(d["y"]))}
		"move":
			if d.size() == 5 and d.get("inv") in INVENTORIES and _cell_ok(d, d.get("inv"), stash_size) \
					and typeof(d.get("pouch")) == TYPE_BOOL:
				return {"t": "move", "inv": d["inv"], "cell": Vector2i(int(d["x"]), int(d["y"])), "pouch": d["pouch"]}
		"buy":
			var id: Variant = d.get("id")
			if d.size() == 2 and typeof(id) == TYPE_STRING and Profile.TRADER_STOCK.has(StringName(id)):
				return {"t": "buy", "id": StringName(id)}
		"upgrade_stash":
			if d.size() == 1:
				return {"t": "upgrade_stash"}
		"keep":
			if d.size() == 4 and d.get("inv") in ["loadout", "pouch"] and _cell_ok(d, d.get("inv"), stash_size):
				return {"t": "keep", "inv": d["inv"], "cell": Vector2i(int(d["x"]), int(d["y"]))}
		"discard":
			if d.size() == 4 and d.get("inv") in INVENTORIES and _cell_ok(d, d.get("inv"), stash_size):
				return {"t": "discard", "inv": d["inv"], "cell": Vector2i(int(d["x"]), int(d["y"]))}
		"leave_overflow":
			if d.size() == 1:
				return {"t": "leave_overflow"}
	return {}


## x and y are whole numbers inside the named inventory's grid.
static func _cell_ok(d: Dictionary, inv: String, stash_size: Vector2i) -> bool:
	var size: Vector2i = {"stash": stash_size, "loadout": Profile.LOADOUT_SIZE, "pouch": Profile.POUCH_SIZE}[inv]
	for k in ["x", "y"]:
		var v: Variant = d.get(k)
		if typeof(v) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(v)) or float(v) != floorf(float(v)):
			return false
	return int(d["x"]) >= 0 and int(d["x"]) < size.x and int(d["y"]) >= 0 and int(d["y"]) < size.y


## Apply a decoded intent to `profile`. True when it changed something (the Profile method succeeded).
## The loadout may have grown rows (pockets armor), so a cell is looked up in the live inventory.
static func apply(profile: Profile, intent: Dictionary) -> bool:
	var t: Variant = intent.get("t")
	if profile.overflow_pending != (t in RECONCILE):
		return false # while an extract's overflow is unresolved only the reconcile intents apply, and they apply only then (#689)
	match t:
		"keep":
			return profile.keep_overflow(_stack(profile, intent["inv"], intent["cell"]))
		"discard":
			return profile.discard_item(_stack(profile, intent["inv"], intent["cell"]))
		"leave_overflow":
			return profile.settle_overflow() > 0
		"sell":
			var s := _stack(profile, intent["inv"], intent["cell"])
			if s == null:
				return false
			profile.sell(s) # a worthless stack sells for 0 and stays; a fitted gun sells with its attachments (#687)
			return s.owner_inventory == null
		"move":
			var s := _stack(profile, intent["inv"], intent["cell"])
			return s != null and profile.quick_move(s, intent["pouch"])
		"buy":
			return profile.buy(intent["id"])
		"upgrade_stash":
			return profile.upgrade_stash() # the server's own tier, credits and alloy decide (#688)
	return false


static func _stack(profile: Profile, inv: String, cell: Vector2i) -> ItemStack:
	var grid: Inventory = {"stash": profile.stash, "loadout": profile.loadout, "pouch": profile.pouch}[inv]
	return grid.item_at(cell)
