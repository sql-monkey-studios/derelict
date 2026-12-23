class_name Attachments
extends RefCounted
## Weapon attachments (#380, grill Q61/Q65/Q71/Q72/Q74; docs/design.md "Weapon attachments"). Pure data and rules, no
## UI. Every attachment number lives in DEFS, nowhere else. A gun item (ItemDef.attach_slots) has up to three slots:
## muzzle, optic and magazine; an attachment item (ItemDef.attach_slot) fits exactly one of them.
##
## Data model: a mounted attachment is recorded on the gun's ItemStack (`attachments`: slot -> attachment ItemDef) and is
## in no grid. Mounting takes the attachment stack out of its grid and records its def on the gun in the same step;
## removing makes a fresh ItemStack and places it in a grid. So one attachment always has exactly one owner: a grid cell
## or a gun, never both. Attachments have no per-instance state (no durability, Q74), so the def is all a gun keeps.
## Death, drops and looting move the gun's ItemStack itself, so its attachments go with it.
##
## can_attach / attach / detach are the one place an attachment moves. Player.start_attach (the timed raid swap,
## RaidIntents.ATTACH) and Profile.attach / Profile.detach (the instant stash-screen gestures) both call them.

const MUZZLE := &"muzzle"
const OPTIC := &"optic"
const MAG := &"mag"
## Every slot, in display and save order.
const SLOTS: Array[StringName] = [MUZZLE, OPTIC, MAG]
## How the tooltip and the boxes name each slot.
const SLOT_NAMES := {MUZZLE: "Muzzle", OPTIC: "Optic", MAG: "Magazine"}
## The 3-letter caption of each slot's box (the raid bag and the stash screen).
const SLOT_SHORT := {MUZZLE: "MUZ", OPTIC: "OPT", MAG: "MAG"}
## The slots each gun item has (ItemRegistry copies them onto ItemDef.attach_slots); a gun not listed takes none.
const GUN_SLOTS := {&"pistol": [MUZZLE, MAG], &"smg": SLOTS, &"rifle": SLOTS}

## The attachments. id: the item; slot; weight (kg); value (credits); short: 3-letter label; trader: the level the
## trader sells it at (Profile.unlock_level); effect: the tooltip line. Effects while mounted (absent = no change):
## mag_mult (magazine size, rounded up), reload_mult (reload time), damage_mult (bullet damage), noise_mult (how far mobs
## hear the shot), shot_db (the shooter's own shot sound), look_ahead / look_cap (the camera's cursor lead fraction and
## its cap in px), pad_aim (the right-stick aim point's distance in px).
const DEFS: Array[Dictionary] = [
	{"id": &"ext_mag", "name": "Extended Mag", "slot": MAG, "weight": 0.3, "value": 200, "short": "EXM", "trader": 5,
			"mag_mult": 1.5, "reload_mult": 1.15,
			"description": "Extended magazine. Holds half again as many rounds; reloads a little slower.",
			"effect": "Magazine x1.5, reload x1.15"},
	{"id": &"scope", "name": "Scope", "slot": OPTIC, "weight": 0.3, "value": 250, "short": "SCP", "trader": 6,
			"look_ahead": 0.40, "look_cap": 160.0, "pad_aim": 140.0,
			"description": "Magnifying optic. See and aim much further ahead. Not for pistols.",
			"effect": "Camera reach 160 px, stick aim 140 px"},
	{"id": &"suppressor", "name": "Suppressor", "slot": MUZZLE, "weight": 0.4, "value": 350, "short": "SUP", "trader": 7,
			"noise_mult": 0.5, "damage_mult": 0.9, "shot_db": -8.0,
			"description": "Suppressor. Mobs hear your shots at half the range; a little less damage.",
			"effect": "Heard at x0.5 range, damage x0.9"},
]

## Reasons can_attach / attach / detach refuse (OK = done, or would be done).
const OK := &""
## The gun has no such slot, or the attachment is made for another slot.
const NOT_ATTACHABLE := &"not_attachable"
## Not a gun, not an attachment, the attachment is not in a grid, or (detach) the slot is empty.
const STATE := &"state"
## No room for what comes off: the replaced or removed attachment, or an extended mag's spare rounds.
const FULL := &"full"


## The DEFS entry for an attachment id, or {}.
static func entry(id: StringName) -> Dictionary:
	for d in DEFS:
		if d.id == id:
			return d
	return {}


## Every attachment item id, in DEFS order.
static func ids() -> Array[StringName]:
	var out: Array[StringName] = []
	for d in DEFS:
		out.append(d.id)
	return out


## The slots a gun item has (empty for anything that is not a gun).
static func slots_for(gun_def: ItemDef) -> Array[StringName]:
	if gun_def == null:
		return []
	return gun_def.attach_slots


## True when `att_def` can sit in `slot` on `gun_stack`: the gun has the slot and the attachment is made for it.
## Says nothing about what is mounted there now (a mounted one is replaced).
static func fits(gun_stack: ItemStack, att_def: ItemDef, slot: StringName) -> bool:
	if gun_stack == null or gun_stack.def == null or att_def == null or not att_def.is_attachment():
		return false
	return slots_for(gun_stack.def).has(slot) and att_def.attach_slot == slot


## The attachment def mounted in `slot` on `gun_stack`, or null.
static func mounted(gun_stack: ItemStack, slot: StringName) -> ItemDef:
	return gun_stack.attachments.get(slot) if gun_stack != null else null


## A comparable key of what is mounted ("" = nothing): two stacks with equal keys have equal attachment stats.
static func key(gun_stack: ItemStack) -> String:
	if gun_stack == null:
		return ""
	var parts: PackedStringArray = []
	for slot in SLOTS:
		var d := mounted(gun_stack, slot)
		if d != null:
			parts.append(str(d.id))
	return ",".join(parts)


## The gun's stats with what `stack` has mounted: a modified duplicate of `base` (never `base` itself).
static func effective(base: GunDef, stack: ItemStack) -> GunDef:
	var g := base.duplicate() as GunDef
	for e in _mounted_entries(stack):
		if e.has("mag_mult"):
			g.magazine_size = ceili(g.magazine_size * float(e.mag_mult))
		if e.has("reload_mult"):
			g.reload_time *= float(e.reload_mult)
		if e.has("damage_mult"):
			g.damage *= float(e.damage_mult)
	return g


## Multiplier on how far mobs hear a shot from this gun (1 = unchanged).
static func noise_mult(stack: ItemStack) -> float:
	var m := 1.0
	for e in _mounted_entries(stack):
		m *= float(e.get("noise_mult", 1.0))
	return m


## The shooter's own shot sound offset in dB (0 = unchanged).
static func shot_db(stack: ItemStack) -> float:
	var db := 0.0
	for e in _mounted_entries(stack):
		db += float(e.get("shot_db", 0.0))
	return db


## The camera's look-ahead cap in px with this gun: `base` unless an optic raises it.
static func look_cap(stack: ItemStack, base: float) -> float:
	return _max_of(stack, "look_cap", base)


## The camera's look-ahead fraction with this gun: `base` unless an optic raises it.
static func look_factor(stack: ItemStack, base: float) -> float:
	return _max_of(stack, "look_ahead", base)


## The right-stick aim point's distance with this gun: `base` unless an optic raises it.
static func pad_aim_radius(stack: ItemStack, base: float) -> float:
	return _max_of(stack, "pad_aim", base)


## Value (credits) of everything mounted on `stack`.
static func value_of(stack: ItemStack) -> int:
	var v := 0
	for slot in SLOTS:
		var d := mounted(stack, slot)
		if d != null:
			v += d.value
	return v


# --- moving attachments (the one place they move) ------------------------------------------------------------------

## OK when `att` (an attachment stack in a grid) can be mounted on `gun` in `slot` now, a mounted one going to `dest`
## (else back into the grid `att` leaves). Changes nothing. See attach.
static func can_attach(gun: ItemStack, att: ItemStack, slot: StringName, dest: Inventory) -> StringName:
	if gun == null or att == null or gun == att or att.def == null or not att.def.is_attachment() or att.count != 1:
		return STATE
	if att.owner_inventory == null:
		return STATE # not in a grid (on a cursor, or already mounted)
	if not fits(gun, att.def, slot):
		return NOT_ATTACHABLE
	var plan := _plan_attach(gun, att, slot, dest)
	return OK if plan.ok else FULL


## Mounts `att` on `gun` in `slot`: `att` leaves its grid and its def is recorded on the gun in one step. An
## attachment already in the slot comes off as a fresh stack into `dest`, else into the grid `att` left (its cell is
## free now). Mounting an extended mag on a gun whose magazine reads "full" (-1) first fixes the count at the old size,
## so a bigger magazine never fills itself. Returns OK, or why not with nothing changed.
static func attach(gun: ItemStack, att: ItemStack, slot: StringName, dest: Inventory) -> StringName:
	var why := can_attach(gun, att, slot, dest)
	if why != OK:
		return why
	var plan := _plan_attach(gun, att, slot, dest)
	var src := att.owner_inventory
	var old := mounted(gun, slot)
	_fix_full_mag(gun)
	gun.attachments[slot] = att.def # recorded first: anything listening to the grid sees the gun as it now is
	src.remove(att)
	if old != null:
		var target: Inventory = plan.target
		target.auto_place(ItemStack.new(old)) # the dry run found it room
	if gun.mag > _capacity(gun):
		gun.mag = _capacity(gun)
	return OK


## OK when what is in `slot` on `gun` can come off into `dest` now (with an extended mag's spare rounds). Changes nothing.
static func can_detach(gun: ItemStack, slot: StringName, dest: Inventory) -> StringName:
	if gun == null or dest == null or mounted(gun, slot) == null:
		return STATE
	return OK if _fits_all(dest, _detach_outputs(gun, slot)) else FULL


## Takes what is in `slot` off `gun` into `dest` as a fresh stack. Removing an extended mag from a gun whose magazine
## count is known (mag >= 0) puts the rounds above the smaller magazine into `dest` as ammo; the room for them is
## checked first, so the removal is refused rather than lose a round. A magazine that reads "full" (-1: never fired
## since it was loaded, which is every gun after a save and reload, as `mag` is not saved) spills nothing and stays
## full, of the smaller magazine: its "spare" rounds may never have existed. Returns OK, or why not with nothing changed.
static func detach(gun: ItemStack, slot: StringName, dest: Inventory) -> StringName:
	var why := can_detach(gun, slot, dest)
	if why != OK:
		return why
	var outs := _detach_outputs(gun, slot)
	var loaded := _known_rounds(gun)
	gun.attachments.erase(slot)
	if loaded >= 0: # a "full" (-1) magazine stays -1: full of the smaller magazine
		gun.mag = mini(loaded, _capacity(gun))
	for s in outs:
		dest.auto_place(s) # the dry run found room for all of them
	return OK


# --- helpers ---------------------------------------------------------------------------------------------------------

static func _mounted_entries(stack: ItemStack) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if stack == null:
		return out
	for slot in SLOTS:
		var d := mounted(stack, slot)
		if d != null:
			var e := entry(d.id)
			if not e.is_empty():
				out.append(e)
	return out


static func _max_of(stack: ItemStack, field: String, base: float) -> float:
	var v := base
	for e in _mounted_entries(stack):
		if e.has(field):
			v = maxf(v, float(e[field]))
	return v


## Magazine size of the gun item with what it has mounted now; 0 for an item that is not a gun.
static func _capacity(gun: ItemStack) -> int:
	var base := GunRegistry.get_def(gun.def.id)
	return effective(base, gun).magazine_size if base != null else 0


## Rounds in the gun's magazine when its count is known (mag >= 0); -1 when it reads "full" (-1), or for a non-gun.
## A "full" magazine never counts as the current capacity here: that would spill spare rounds that never existed.
static func _known_rounds(gun: ItemStack) -> int:
	if GunRegistry.get_def(gun.def.id) == null:
		return -1
	return gun.mag


static func _fix_full_mag(gun: ItemStack) -> void:
	if gun.mag < 0 and GunRegistry.get_def(gun.def.id) != null:
		gun.mag = _capacity(gun)


## The fresh stacks a detach puts into the bag: the attachment, then any rounds of a known count above the smaller
## magazine (none from a magazine that reads "full").
static func _detach_outputs(gun: ItemStack, slot: StringName) -> Array[ItemStack]:
	var out: Array[ItemStack] = [ItemStack.new(mounted(gun, slot))]
	var loaded := _known_rounds(gun)
	if loaded < 0:
		return out
	var after := gun.attachments.duplicate()
	after.erase(slot)
	var probe := ItemStack.new(gun.def)
	probe.attachments = after
	var spare := loaded - _capacity(probe)
	var ammo := ItemRegistry.get_def(&"ammo")
	while spare > 0:
		var n := mini(spare, ammo.max_stack)
		out.append(ItemStack.new(ammo, n))
		spare -= n
	return out


## Where an attach puts the replaced attachment: {ok, target}. Room is checked on a copy with `att` already gone.
static func _plan_attach(gun: ItemStack, att: ItemStack, slot: StringName, dest: Inventory) -> Dictionary:
	var old := mounted(gun, slot)
	if old == null:
		return {"ok": true, "target": null}
	var src := att.owner_inventory
	for target in [dest, src]:
		if target == null:
			continue
		var scratch := _copy(target, att)
		if scratch.auto_place(ItemStack.new(old)):
			return {"ok": true, "target": target}
	return {"ok": false, "target": null}


## True when every stack in `outs` fits `inv` together (dry run on a copy).
static func _fits_all(inv: Inventory, outs: Array[ItemStack]) -> bool:
	var scratch := _copy(inv, null)
	for s in outs:
		if not scratch.auto_place(ItemStack.new(s.def, s.count)):
			return false
	return true


## A signal-free copy of a grid (same items, counts and cells), leaving out `skip`, for dry runs.
static func _copy(inv: Inventory, skip: ItemStack) -> Inventory:
	var c := Inventory.new(inv.width, inv.height, inv.secure)
	for s in inv.items():
		if s != skip:
			var d := ItemStack.new(s.def, s.count)
			d.scav = s.scav # #420: a scav stack never merges, so the dry run must not merge it either
			c.place(d, s.pos, s.rotated)
	return c
