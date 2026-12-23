class_name ItemStack
extends RefCounted
## One item instance (or a stack of a stackable item) and where it sits in an Inventory.

var def: ItemDef
var count := 1
## Top-left cell while placed in an Inventory; (-1, -1) when loose.
var pos := Vector2i(-1, -1)
## Rotated 90 degrees: the footprint's width and height are swapped.
var rotated := false
## Rounds left in the magazine of a gun item; -1 = full (never fired). Lets a stashed gun keep its count (#11).
var mag := -1
## Armor (#14) and guns (#99): current / maximum durability (0 for items that do not wear), and the armor perk
## rolled for the piece (&"" = none). Saved with the profile.
var perk: StringName = &""
var durability := 0.0
## Scav issue (#420, Q85b): the stack came from a scav kit. It sells for 0, cannot be salvaged, and never merges with an
## unmarked stack. Set only by ScavKits.stacks (server side); saved only when true.
var scav := false
var max_durability := 0.0
## Inventory currently holding this stack (null when loose). Held weakly to avoid a reference cycle.
var owner_inventory: Inventory:
	get:
		return _owner_ref.get_ref() if _owner_ref != null else null
	set(value):
		_owner_ref = weakref(value) if value != null else null
var _owner_ref: WeakRef
## Instance id (#259, docs/design.md "Networking" N3a): raid intents name a stack by it, never by reference. Unique
## among every stack made in this process (so within a raid), never saved: the Profile format does not change and a
## loaded stack gets a fresh id. A split makes a new id; a stack merged away keeps its id and is simply gone.
var uid := 0
static var _next_uid := 0
## A gun item (#380): what is mounted on it, slot (Attachments.MUZZLE / OPTIC / MAG) -> attachment ItemDef. A mounted
## attachment is in no grid; it moves with this stack (drops, death, looting) and is saved in the gun's row ("att").
## Only Attachments.attach / detach change it.
var attachments := {}


func _init(p_def: ItemDef = null, p_count := 1) -> void:
	_next_uid += 1
	uid = _next_uid
	def = p_def
	count = p_count
	if p_def != null and p_def.has_durability():
		max_durability = p_def.max_durability
		durability = max_durability


## Spread grows once durability is under 30% of max: x1 at 30%, rising linearly to x1.5 at 0.
const WORN_FRACTION := 0.3
const WORN_SPREAD_MAX := 1.5


func spread_mult() -> float:
	if max_durability <= 0.0 or durability >= max_durability * WORN_FRACTION:
		return 1.0
	return 1.0 + (WORN_SPREAD_MAX - 1.0) * (1.0 - durability / (max_durability * WORN_FRACTION))


## A gun at 0 durability will not fire until repaired.
func jammed() -> bool:
	return max_durability > 0.0 and durability <= 0.0


func footprint(p_rotated: bool = rotated) -> Vector2i:
	var s := def.size
	return Vector2i(s.y, s.x) if p_rotated else s


## Kg of the stack, plus anything mounted on it (#380).
func total_weight() -> float:
	var w := def.weight * count
	for d: ItemDef in attachments.values():
		w += d.weight
	return w


## Trader value (credits) of everything mounted on this gun (#380); 0 for a bare stack.
func attachment_value() -> int:
	return Attachments.value_of(self)


## False for a null or degenerate def or a count outside 1..max_stack.
func is_valid() -> bool:
	return def != null and def.is_valid() and count >= 1 and count <= def.stack_limit()


func space_left() -> int:
	return def.stack_limit() - count


## Splits `n` units off into a new loose stack and lowers `count` by n (#179). Copies the per-instance fields. Does not
## notify any grid: for a placed stack go through Inventory.split_stack. Returns null unless 1 <= n <= count.
func split(n: int) -> ItemStack:
	if n < 1 or n > count:
		return null
	var out := ItemStack.new(def, n)
	out.mag = mag
	out.perk = perk
	out.scav = scav
	out.durability = durability
	out.max_durability = max_durability
	out.attachments = attachments.duplicate() # guns never stack, so this only keeps a copy honest
	count -= n
	return out


## Moves up to `limit` units (all of them when limit < 0) from `source` into this stack, never past the stack limit and
## only when both are the same stackable item. Returns the number moved. Does not notify (Inventory.merge_stacks does).
func merge_from(source: ItemStack, limit := -1) -> int:
	if source == null or source == self or def == null or source.def != def or not def.stackable or source.scav != scav:
		return 0
	var n := mini(space_left(), source.count)
	if limit >= 0:
		n = mini(n, limit)
	if n <= 0:
		return 0
	count += n
	source.count -= n
	return n
