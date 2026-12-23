class_name Workbench
extends RefCounted
## Hub workbench, slice 1 (#126): turns salvage in the stash into ammo and meds. Pure data and rules, no UI. It runs in the
## meta/profile layer only (never inside a raid, never on a raid client), so what crafting consumes and yields is decided here.
## Inputs come from the stash only (not the loadout or pouch). Balance rule for every recipe, asserted in tests/test_workbench.gd:
## SELL_PERCENT/100 x input value (0.4 today, #237) < output value <= input value (never creates credits, still beats "sell the inputs, buy the output").

## inputs: [item id, count] pairs; output: item id; count: units made. A recipe unlocks at its output's trader level.
const RECIPES: Array[Dictionary] = [
	{"inputs": [[&"scrap", 2]], "output": &"ammo", "count": 60},
	{"inputs": [[&"scrap", 2]], "output": &"bandage", "count": 1},
	{"inputs": [[&"bandage", 3], [&"scrap", 1]], "output": &"medkit", "count": 1},
	{"inputs": [[&"scrap", 3]], "output": &"frag", "count": 1},
	{"inputs": [[&"alien_alloy", 1]], "output": &"medkit", "count": 3},
]

const OK := &"ok"
const LOCKED := &"locked"
const MISSING := &"missing"
const FULL := &"full"
const READ_ONLY := &"read_only"


## The recipes the profile can craft: the five built-in ones, then each learned blueprint's (#378), in blueprint table order.
static func recipes(profile: Profile) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.assign(RECIPES)
	for id in Blueprints.ids():
		if profile.has_learned(id):
			out.append(Blueprints.recipe(id))
	return out


## Blueprint ids in the stash that can be learned now (not yet learned), in table order, one entry per id.
static func learnable(profile: Profile) -> Array[StringName]:
	var out: Array[StringName] = []
	for id in Blueprints.ids():
		if not profile.has_learned(id) and have(profile, id) > 0:
			out.append(id)
	return out


## Learns one blueprint of this id from the stash (see Profile.learn_blueprint). False, with no change, when there is none.
static func learn(profile: Profile, id: StringName) -> bool:
	for s in profile.stash.items():
		if s.def.id == id:
			return profile.learn_blueprint(s)
	return false


## Level a recipe unlocks at: its output's trader unlock level.
static func unlock_level(recipe: Dictionary) -> int:
	return Profile.unlock_level(recipe.output)


## Units of an item in the stash (all stacks).
static func have(profile: Profile, id: StringName) -> int:
	var n := 0
	for s in profile.stash.items():
		if s.def.id == id:
			n += s.count
	return n


## OK, or why the recipe can't be crafted right now: LOCKED (level), MISSING (inputs) or FULL (the result won't fit
## even after the inputs are taken out). Changes nothing.
static func status(profile: Profile, recipe: Dictionary) -> StringName:
	if not profile.has_reward_level(unlock_level(recipe)):
		return LOCKED
	for pair in recipe.inputs:
		if have(profile, pair[0]) < pair[1]:
			return MISSING
	var scratch := _copy(profile.stash) # dry run on a copy: the real stash and its signals stay untouched
	for pair in recipe.inputs:
		_take(scratch, pair[0], pair[1])
	for s in _output_stacks(recipe):
		if not scratch.auto_place(s):
			return FULL
	return OK


## Test seam: when >= 0, placing the output stack with this index fails (forces a mid-output failure).
static var fail_output_at := -1


## Crafts a recipe: removes exactly its inputs from the stash, adds the output and saves the profile. Atomic: returns
## OK on success, otherwise the reason (see status) with the stash exactly as it was.
static func craft(profile: Profile, recipe: Dictionary) -> StringName:
	if profile.read_only: # a client mirror never decides what is consumed or yielded
		return READ_ONLY
	var st := status(profile, recipe)
	if st != OK:
		return st
	var snap := _snapshot(profile.stash)
	for pair in recipe.inputs:
		_take(profile.stash, pair[0], pair[1])
	var outs := _output_stacks(recipe)
	for i in outs.size():
		if i == fail_output_at or not profile.stash.auto_place(outs[i]):
			_restore(profile.stash, snap) # not expected after the dry run; undo inputs, placed outputs and merges
			return FULL
	profile.save()
	return OK


# --- Salvage (#379, grill Q56) -------------------------------------------------------------------------------------------
## Salvage turns an unwanted stash item into crafting materials: SALVAGE_PERCENT of what crafting it takes. Rules (design.md,
## Workbench > Salvage): an item a recipe makes returns, per input, SALVAGE_PERCENT of (input x units / recipe count), rounded
## down but at least 1, once the stack holds one whole recipe batch; so salvage never returns more than the item's inputs
## and crafting then salvaging can never create materials. Anything else (no recipe, or less than a batch) is valued by
## credits: SALVAGE_PERCENT of its value in scrap (alien items in alien alloy), rounded down, no minimum. A broken gun still
## salvages at full yield. Materials, blueprints and key items never salvage.

const SALVAGE_PERCENT := 50
## Salvaging asks to confirm first when the stack is worth more than this many credits (value x count, worn or not).
const SALVAGE_CONFIRM_VALUE := 150
## Never salvaged: the materials themselves (no loop), and key or quest items. Blueprints are excluded by Blueprints.
const NOT_SALVAGEABLE: Array[StringName] = [&"scrap", &"alien_alloy", &"captain_id", &"fuel_cells", &"ore", &"medical_supplies", &"alien_artifacts"]
## Items with no recipe that are alien: their value table yields alien alloy, not scrap. None exist yet beyond the alloy.
const ALIEN_ITEMS: Array[StringName] = []
## Reasons a salvage is refused (plus FULL when the materials do not fit).
const NOT_SALVAGEABLE_REASON := &"not_salvageable"
const NOT_IN_STASH := &"not_in_stash"


## The first recipe that makes an item, built-in ones before blueprint ones; {} when none does. Every recipe counts, learned
## or not: an item's materials do not depend on what this player knows.
static func recipe_for(id: StringName) -> Dictionary:
	for r in RECIPES:
		if r.output == id:
			return r
	for b in Blueprints.ids():
		var r := Blueprints.recipe(b)
		if r.output == id:
			return r
	return {}


## What salvaging a stack yields: [material id, count] pairs (empty = nothing; the item can't be salvaged). A fitted gun
## (#687) yields its own salvage plus each mounted attachment's own, so salvage never gives more than the parts are worth.
static func salvage_yield(stack: ItemStack) -> Array:
	var out := _bare_yield(stack)
	if out.is_empty():
		return out
	for d: ItemDef in stack.attachments.values():
		for pair in _bare_yield(ItemStack.new(d, 1)):
			var merged := false
			for o in out:
				if o[0] == pair[0]:
					o[1] += pair[1]
					merged = true
			if not merged:
				out.append(pair)
	return out


## The yield of the stack itself, ignoring anything mounted on it.
static func _bare_yield(stack: ItemStack) -> Array:
	var id := stack.def.id
	if stack.scav or id in NOT_SALVAGEABLE or Blueprints.is_blueprint(id): # scav issue is not salvageable (#420)
		return []
	var out := []
	var r := recipe_for(id)
	if not r.is_empty() and stack.count >= r.count: # at least one whole batch: per-input yield
		for pair in r.inputs:
			var n := maxi(1, int(pair[1]) * stack.count * SALVAGE_PERCENT / (100 * int(r.count)))
			out.append([pair[0], n])
		return out
	var mat := &"alien_alloy" if id in ALIEN_ITEMS else &"scrap"
	var n := stack.def.value * stack.count * SALVAGE_PERCENT / (100 * ItemRegistry.get_def(mat).value)
	if n > 0:
		out.append([mat, n])
	return out


static func can_salvage(stack: ItemStack) -> bool:
	return not salvage_yield(stack).is_empty()


## True when the panel must ask before salvaging this stack: worth more than SALVAGE_CONFIRM_VALUE, or a rolled armor
## perk (a cheap perked piece is still good gear). A gun's loaded rounds are lost, as when it is sold.
static func needs_confirm(stack: ItemStack) -> bool:
	return stack.def.value * stack.count + stack.attachment_value() > SALVAGE_CONFIRM_VALUE or stack.perk != &""


## Stash stacks that can be salvaged, in stash order.
static func salvageable(profile: Profile) -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	for s in profile.stash.items():
		if can_salvage(s):
			out.append(s)
	return out


## OK, or why this stack can't be salvaged now: NOT_IN_STASH, NOT_SALVAGEABLE_REASON, or FULL
## (the materials won't fit even with the item's cells freed). Changes nothing.
static func salvage_status(profile: Profile, stack: ItemStack) -> StringName:
	if stack == null or stack.owner_inventory != profile.stash:
		return NOT_IN_STASH
	var y := salvage_yield(stack)
	if y.is_empty():
		return NOT_SALVAGEABLE_REASON
	var scratch := Inventory.new(profile.stash.width, profile.stash.height) # dry run: the stash minus this stack
	for s in profile.stash.items():
		if s != stack:
			var d := ItemStack.new(s.def, s.count)
			d.scav = s.scav
			scratch.place(d, s.pos, s.rotated)
	for o in _yield_stacks(y):
		if not scratch.auto_place(o):
			return FULL
	return OK


## Salvages a stash stack in one step: removes it, adds its materials and saves. Atomic: OK on success, otherwise the
## reason (see salvage_status) with the stash exactly as it was. A client mirror (read_only) never salvages.
static func salvage(profile: Profile, stack: ItemStack) -> StringName:
	if profile.read_only:
		return NOT_SALVAGEABLE_REASON
	var st := salvage_status(profile, stack)
	if st != OK:
		return st
	var outs := _yield_stacks(salvage_yield(stack))
	var snap := _snapshot(profile.stash)
	profile.stash.remove(stack)
	for i in outs.size():
		if i == fail_output_at or not profile.stash.auto_place(outs[i]):
			_restore(profile.stash, snap) # not expected after the dry run; puts the item back, drops placed materials
			return FULL
	profile.save()
	return OK


## Salvage yield pairs as stacks no bigger than each material's max_stack.
static func _yield_stacks(pairs: Array) -> Array[ItemStack]:
	var out: Array[ItemStack] = []
	for pair in pairs:
		out.append_array(_output_stacks({"output": pair[0], "count": pair[1]}))
	return out


## The output as stacks no bigger than the item's max_stack.
static func _output_stacks(recipe: Dictionary) -> Array[ItemStack]:
	var def := ItemRegistry.get_def(recipe.output)
	var out: Array[ItemStack] = []
	var left: int = recipe.count
	while left > 0:
		var n := mini(left, def.max_stack)
		out.append(ItemStack.new(def, n))
		left -= n
	return out


## Takes `n` units of an item out of `inv`.
static func _take(inv: Inventory, id: StringName, n: int) -> void:
	for s in inv.items():
		if n <= 0:
			break
		if s.def.id != id:
			continue
		var k := mini(s.count, n)
		n -= k
		if k == s.count:
			inv.remove(s)
		else:
			s.count -= k


## Every stack in `inv` with its count and place, for _restore.
static func _snapshot(inv: Inventory) -> Array:
	var snap: Array = []
	for s in inv.items():
		snap.append({"stack": s, "count": s.count, "pos": s.pos, "rotated": s.rotated})
	return snap


## Puts `inv` back exactly as _snapshot saw it: anything added since (output stacks) goes, merged counts reset.
static func _restore(inv: Inventory, snap: Array) -> void:
	for s in inv.items():
		inv.remove(s)
	for u in snap:
		u.stack.count = u.count
		inv.place(u.stack, u.pos, u.rotated)


## A signal-free copy of a grid (same stacks, with their state, at the same cells), for dry runs.
static func _copy(inv: Inventory) -> Inventory:
	var c := Inventory.new(inv.width, inv.height)
	for s in inv.items():
		var d := ItemStack.new(s.def, s.count)
		d.mag = s.mag
		d.perk = s.perk
		d.scav = s.scav
		d.durability = s.durability
		d.max_durability = s.max_durability
		d.attachments = s.attachments.duplicate() # #380: the copy weighs and values like the real stack
		c.place(d, s.pos, s.rotated)
	return c
