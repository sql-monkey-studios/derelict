class_name ShipCrafting
extends RefCounted
## Ship crafting module, pure rules (#722, epic #77). Makes only the five consumable recipes of the hub Workbench (ammo, bandage,
## medkit, frag, alien-alloy medkits), same inputs and counts, but works on the ship's hold (profile.hold) instead of the stash.
## No attachments or ship modules (blueprint recipes stay at the hub workbench). No UI or scene wiring; meta/profile layer only,
## so what is consumed and yielded is decided on the server side. Grid helpers are shared with Workbench (unchanged).

const OK := Workbench.OK
const LOCKED := Workbench.LOCKED
const MISSING := Workbench.MISSING
const FULL := Workbench.FULL
const READ_ONLY := Workbench.READ_ONLY
## Returned for a recipe this module does not make (a blueprint recipe such as an attachment). Changes nothing.
const UNAVAILABLE := &"unavailable"

## Test seam: when >= 0, placing the output stack with this index fails (forces a mid-output failure).
static var fail_output_at := -1


## The five consumable recipes (the workbench's built-in ones); never a blueprint-granted recipe.
static func recipes() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	out.assign(Workbench.RECIPES)
	return out


## True when the recipe is one of the five consumables.
static func makes(recipe: Dictionary) -> bool:
	for r in Workbench.RECIPES:
		if r.hash() == recipe.hash():
			return true
	return false


## Units of an item in the hold (all stacks).
static func have(profile: Profile, id: StringName) -> int:
	var n := 0
	for s in profile.hold.items():
		if s.def.id == id:
			n += s.count
	return n


## OK, or why the recipe can't be crafted now: UNAVAILABLE (not a consumable recipe), LOCKED (trader level, as the workbench),
## MISSING (inputs not in the hold) or FULL (the result won't fit even after the inputs are taken out). Changes nothing.
static func status(profile: Profile, recipe: Dictionary) -> StringName:
	if not makes(recipe):
		return UNAVAILABLE
	if not profile.has_reward_level(Workbench.unlock_level(recipe)):
		return LOCKED
	for pair in recipe.inputs:
		if have(profile, pair[0]) < pair[1]:
			return MISSING
	var scratch := Workbench._copy(profile.hold) # dry run on a copy: the real hold stays untouched
	for pair in recipe.inputs:
		Workbench._take(scratch, pair[0], pair[1])
	for s in Workbench._output_stacks(recipe):
		if not scratch.auto_place(s):
			return FULL
	return OK


## Crafts a recipe: removes exactly its inputs from the hold, adds the output there and saves the profile once. Atomic:
## OK on success, otherwise the reason (see status) with the hold exactly as it was.
static func craft(profile: Profile, recipe: Dictionary) -> StringName:
	if profile.read_only: # a client mirror never decides what is consumed or yielded
		return READ_ONLY
	var st := status(profile, recipe)
	if st != OK:
		return st
	var snap := Workbench._snapshot(profile.hold)
	for pair in recipe.inputs:
		Workbench._take(profile.hold, pair[0], pair[1])
	var outs := Workbench._output_stacks(recipe)
	for i in outs.size():
		if i == fail_output_at or not profile.hold.auto_place(outs[i]):
			Workbench._restore(profile.hold, snap) # not expected after the dry run; undo inputs, outputs and merges
			return FULL
	profile.save()
	return OK
