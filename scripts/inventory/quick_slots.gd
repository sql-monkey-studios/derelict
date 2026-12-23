class_name QuickSlots
extends RefCounted
## Quick-use keys (#182): Heal (F), Throw (Q) and Use (X). A tap uses the selected item of the key's category; a hold
## opens a radial wheel of that category's items from the bag, aim and release to select. Input and presentation only:
## consuming an item stays in Player.start_med / throw_grenade, which re-check the stack is in the bag.
## The selection is an item id (never a stack), kept in memory for the raid; AUTO (Heal only) keeps best_med().
## The design is a starting point (the ticket says so), so every tunable below is a named constant.

const AUTO := &""
## The action behind each quick key, in HUD order.
const ACTIONS := {
	ItemDef.QUICK_HEAL: &"use_med",
	ItemDef.QUICK_THROW: &"throw_grenade",
	ItemDef.QUICK_USE: &"use_item",
}
const CATEGORIES: Array[StringName] = [ItemDef.QUICK_HEAL, ItemDef.QUICK_THROW, ItemDef.QUICK_USE]
## Seconds a key must stay down to count as a hold. A shorter press is a tap and acts on release.
const HOLD_TIME := 0.25
## Global wheel switch: true = holding a quick key opens its wheel. Set false and a hold is just a slow tap (no wheel
## on any key). The Throw key's hold is separately claimed by the charge, see THROW_HOLD_CHARGES (#183).
static var HOLD_OPENS_WHEEL := true
## #183 (the H2 answer for the Throw key): holding Throw charges the throw instead of opening its wheel; Heal and Use
## keep the wheel. Set false to give the Throw key its wheel back (a hold is then a slow, minimum-power tap).
static var THROW_HOLD_CHARGES := true
## Mouse: relative motion since the wheel opened, clamped to WHEEL_RADIUS px; inside MOUSE_DEADZONE nothing is lit.
const WHEEL_RADIUS := 40.0
const MOUSE_DEADZONE := 10.0
## Pad: right-stick length that lights an entry (a stick back at centre keeps the last one lit).
const STICK_DEADZONE := 0.5

## category -> selected item id (AUTO = none chosen).
var selected := {}
## The category whose wheel is open (&"" = closed), its entries (item ids) and the lit entry (-1 = none).
var open_category: StringName = &""
var open_entries: Array[StringName] = []
var highlight := -1
## True once the mouse moved while the wheel was open (the player warps the cursor back on close).
var mouse_used := false
## The Throw key's charge (#183): seconds it has been held while it is charging (0 otherwise), and the hold time of the
## release that just tapped it (read by Player.use_quick; 0 for a quick tap).
var charge := 0.0
var released_charge := 0.0

var _pointer := Vector2.ZERO
var _down := {}
var _held := {}
var _suppress := {} # category -> its press was consumed (opened a wheel, or pressed while one was open)


# --- entries and sectors --------------------------------------------------

## The ids on a category's wheel, in stable order: ItemRegistry order, then unknown ids sorted. Heal starts with AUTO.
static func entries(cat: StringName, inv: Inventory) -> Array[StringName]:
	var out: Array[StringName] = []
	if cat == ItemDef.QUICK_HEAL:
		out.append(AUTO)
	if inv == null:
		return out
	var present := {}
	for s in inv.items():
		if s.def.quick_category == cat:
			present[s.def.id] = true
	for d in ItemRegistry.all():
		if present.has(d.id):
			out.append(d.id)
			present.erase(d.id)
	var rest: Array = present.keys()
	rest.sort()
	for id in rest:
		out.append(id)
	return out


## The first stack of an item id in the bag, or null.
static func stack_of(inv: Inventory, id: StringName) -> ItemStack:
	if inv == null or id == AUTO:
		return null
	for s in inv.items():
		if s.def.id == id:
			return s
	return null


## Units of an item id in the bag (the HUD count).
static func count_of(inv: Inventory, id: StringName) -> int:
	var n := 0
	if inv != null:
		for s in inv.items():
			if s.def.id == id:
				n += s.count
	return n


## Sector of `n` for a pointer direction: sector 0 at the top, clockwise (screen y points down).
static func index_for(dir: Vector2, n: int) -> int:
	if n <= 0:
		return -1
	return posmod(roundi((dir.angle() + PI / 2.0) / (TAU / n)), n)


## Centre of entry `i` of `n` on a wheel at `centre`, `radius` out; integer-snapped to the pixel grid.
static func entry_pos(i: int, n: int, centre: Vector2, radius: float) -> Vector2:
	if n <= 1:
		return centre
	return (centre + Vector2.from_angle(-PI / 2.0 + TAU * i / n) * radius).round()


# --- selection ------------------------------------------------------------

func selection(cat: StringName) -> StringName:
	return selected.get(cat, AUTO)


func select(cat: StringName, id: StringName) -> void:
	if id == AUTO:
		selected.erase(cat)
	else:
		selected[cat] = id


## The selection that actually applies: a selected id no longer in the bag falls back to AUTO (Heal) or, for the
## other categories, to the first entry. Read-only, so the HUD is right before the next prune.
func effective_id(cat: StringName, inv: Inventory) -> StringName:
	var id := selection(cat)
	if id != AUTO and stack_of(inv, id) != null:
		return id
	if cat == ItemDef.QUICK_HEAL:
		return AUTO
	var list := entries(cat, inv)
	return list[0] if not list.is_empty() else AUTO


## Drops selections whose item left the bag (they fall back; a med picked up later does not re-select itself).
func prune(inv: Inventory) -> void:
	for cat in selected.keys():
		if stack_of(inv, selected[cat]) == null:
			selected.erase(cat)
	if is_open():
		# An open wheel also drops items that left the bag (a med finishing mid-hold); the lit entry follows its item.
		var has_lit := highlight >= 0 and highlight < open_entries.size()
		var lit: StringName = open_entries[highlight] if has_lit else AUTO
		var kept: Array[StringName] = []
		for id in open_entries:
			if id == AUTO or stack_of(inv, id) != null:
				kept.append(id)
		if kept.size() != open_entries.size():
			open_entries = kept
			highlight = open_entries.find(lit) if has_lit else -1
			if open_entries.is_empty():
				close()


# --- wheel ----------------------------------------------------------------

func is_open() -> bool:
	return open_category != &""


func open(cat: StringName, inv: Inventory) -> bool:
	if is_open():
		return false
	var list := entries(cat, inv)
	if list.is_empty():
		return false
	open_category = cat
	open_entries = list
	highlight = -1
	mouse_used = false
	_pointer = Vector2.ZERO
	return true


func close() -> void:
	open_category = &""
	open_entries = []
	highlight = -1
	_pointer = Vector2.ZERO


## Mouse aim: accumulate relative motion (clamped); lights the sector once it leaves the deadzone, none inside it.
func point_mouse(relative: Vector2) -> void:
	if not is_open():
		return
	mouse_used = true
	_pointer = (_pointer + relative).limit_length(WHEEL_RADIUS)
	highlight = index_for(_pointer, open_entries.size()) if _pointer.length() >= MOUSE_DEADZONE else -1


## Pad aim: the right stick lights a sector past the deadzone; back at centre it keeps the last one.
func point_stick(v: Vector2) -> void:
	if is_open() and v.length() >= STICK_DEADZONE:
		highlight = index_for(v, open_entries.size())


## Release: selects the lit entry (a release with none lit keeps the old selection). Does not use the item.
func commit() -> bool:
	if not is_open() or highlight < 0 or highlight >= open_entries.size():
		return false
	select(open_category, open_entries[highlight])
	return true


# --- key state machine ----------------------------------------------------

## The quick keys' controls this tick, read from Input once (#262): {"down": {action: bool}, "pressed": {action: bool}
## (pressed this tick), "stick": right-stick Vector2}. Actions missing from the InputMap are left out.
static func sample_keys() -> Dictionary:
	var down := {}
	var pressed := {}
	for cat in CATEGORIES:
		var act: StringName = ACTIONS[cat]
		if InputMap.has_action(act):
			down[act] = Input.is_action_pressed(act)
			pressed[act] = Input.is_action_just_pressed(act)
	return {"down": down, "pressed": pressed,
		"stick": Input.get_vector(&"aim_left", &"aim_right", &"aim_up", &"aim_down")}


## Once per physics tick, on `keys` (sample_keys: the three quick-key actions and the right stick). Returns the
## categories TAPPED this tick (pressed and released inside HOLD_TIME); opens, commits and closes the
## wheel itself. `inv` (#267 D3): the bag the wheel lists, when it is not `p`'s own (a networked client's mirror of the
## server's bag); null = p.inventory.
func tick(delta: float, p: Player, keys: Dictionary, inv: Inventory = null) -> Array[StringName]:
	var bag := inv if inv != null else p.inventory
	var tapped: Array[StringName] = []
	charge = 0.0
	if not MouseCapture.captured or NetInput.keys_taken(p): # a pad press recaptures the mouse under the menu (#778)
		# The Esc menu owns the pointer: no wheel, no taps, and no stale key state for when the capture returns.
		close()
		_down.clear()
		_held.clear()
		_suppress.clear()
		return tapped
	prune(bag)
	if is_open() and (p.hp <= 0.0 or p.looting):
		close() # the loot panel and death own the pointer; nothing is committed
	for cat in CATEGORIES:
		var act: StringName = ACTIONS[cat]
		if not InputMap.has_action(act):
			continue
		var down: bool = keys.down.get(act, false)
		var was: bool = _down.get(cat, false)
		if is_open():
			if cat == open_category:
				point_stick(keys.stick)
				_suppress[cat] = down
				if not down:
					commit()
					close()
			elif down:
				_suppress[cat] = true # another key during a wheel: no tap, no second wheel
			elif was:
				_suppress[cat] = false
			_down[cat] = down
			continue
		if down and not was:
			_held[cat] = 0.0
		elif not down and not was and keys.pressed.get(act, false):
			released_charge = 0.0
			tapped.append(cat) # pressed and released inside one tick
		var charging := cat == ItemDef.QUICK_THROW and THROW_HOLD_CHARGES
		if charging and down and p.throw_blocked():
			_suppress[cat] = true # entering a refused state (reload, med, loot, death) cancels the charge and keeps the frag
		if down:
			_held[cat] = float(_held.get(cat, 0.0)) + delta
			if charging and not _suppress.get(cat, false):
				charge = _held[cat]
			elif HOLD_OPENS_WHEEL and not charging and _held[cat] >= HOLD_TIME and not _suppress.get(cat, false):
				if p.hp <= 0.0 or p.looting:
					_held[cat] = 0.0 # a key held through a loot panel is not a hold when the panel closes
				elif open(cat, bag):
					_suppress[cat] = true
				else:
					_suppress[cat] = true # nothing to list: the press is handled until release (no retry, no tap)
		elif was:
			if _suppress.get(cat, false):
				_suppress[cat] = false
			else:
				released_charge = float(_held.get(cat, 0.0)) if charging else 0.0
				tapped.append(cat)
		_down[cat] = down
	prune(bag) # a commit above can never leave a just-consumed id selected
	return tapped
