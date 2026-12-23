class_name ItemDef
extends Resource
## Static description of an item type. Shared by every stack of that item; never mutated in a raid.

@export var id: StringName
@export var name := ""
## Footprint in grid cells, unrotated (x = columns, y = rows). A rifle is Vector2i(1, 4).
@export var size := Vector2i.ONE
## Weight in kg of a single unit.
@export var weight := 0.0
## Units per stack. Stackable means max_stack > 1.
@export var max_stack := 1
## Meds: HP restored on a completed use (0 = not a med) and seconds the use takes.
@export var heal := 0.0
@export var use_time := 0.0
## Trader value in credits for one unit (> 0 for every item).
@export var value := 0
## Shared label for any text that remains next to an icon (HUD weapon bar, armor slots): 3 letters, e.g. "PST". Set in ItemRegistry.META (#115).
@export var short := ""
## One-line description shown in the hover tooltip (#115).
@export_multiline var description := ""
## Derived from max_stack; not stored.
var stackable: bool:
	get:
		return max_stack > 1


static func make(p_id: StringName, p_name: String, p_size: Vector2i, p_weight: float, p_max_stack := 1, p_value := 0) -> ItemDef:
	var d := ItemDef.new()
	d.id = p_id
	d.name = p_name
	d.size = p_size
	d.weight = p_weight
	d.max_stack = maxi(p_max_stack, 1)
	d.value = p_value
	return d


func stack_limit() -> int:
	return maxi(max_stack, 1)


## False for a footprint smaller than 1x1.
func is_valid() -> bool:
	return size.x >= 1 and size.y >= 1


## A med: using it for use_time seconds restores heal HP.
static func make_med(p_id: StringName, p_name: String, p_size: Vector2i, p_weight: float, p_heal: float, p_use_time: float, p_value := 0) -> ItemDef:
	var d := make(p_id, p_name, p_size, p_weight, 1, p_value)
	d.heal = p_heal
	d.use_time = p_use_time
	d.quick_category = QUICK_HEAL
	return d


# --- quick-use keys (#182) ------------------------------------------------
## Which quick key (Heal / Throw / Use) lists this item on its hold wheel; empty = none. The wheel reads this, never ids.
const QUICK_HEAL := &"heal"
const QUICK_THROW := &"throw"
const QUICK_USE := &"use"
@export var quick_category: StringName = &""


# --- armor (#14) ----------------------------------------------------------
## Worn slot (&"head", &"chest", &"legs", &"boots"); empty = not armor.
@export var armor_slot: StringName = &""
## Armor points: worn pieces soak min(0.6, sum / 100) of incoming damage (ArmorSet).
@export var armor := 0.0
## Durability of a new piece; a piece at 0 soaks nothing.
@export var max_durability := 0.0


func is_armor() -> bool:
	return armor_slot != &""


## Armor and guns wear out (#14, #99): any def with a max durability.
func has_durability() -> bool:
	return max_durability > 0.0


## A gun item (#99) with its durability; shots wear it, the trader repairs it.
static func make_gun(p_id: StringName, p_name: String, p_size: Vector2i, p_weight: float, p_value: int,
		p_durability: float) -> ItemDef:
	var d := make(p_id, p_name, p_size, p_weight, 1, p_value)
	d.max_durability = p_durability
	return d


## A wearable piece for `slot` with its armor points, durability and trader value.
static func make_armor(p_id: StringName, p_name: String, p_size: Vector2i, p_weight: float, p_slot: StringName,
		p_armor: float, p_durability: float, p_value: int) -> ItemDef:
	var d := make(p_id, p_name, p_size, p_weight)
	d.armor_slot = p_slot
	d.armor = p_armor
	d.max_durability = p_durability
	d.value = p_value
	return d


# --- weapon attachments (#380) --------------------------------------------
## An attachment item: the gun slot it fits (Attachments.MUZZLE / OPTIC / MAG); empty = not an attachment.
@export var attach_slot: StringName = &""
## A gun item: the attachment slots it has (Attachments.GUN_SLOTS: pistol muzzle and mag; SMG and rifle all three).
## Empty = takes none.
@export var attach_slots: Array[StringName] = []


## True for an attachment item (one with a slot it fits).
func is_attachment() -> bool:
	return attach_slot != &""


## An attachment for `slot` (1x1, single, no durability: attachments never wear, Q74).
static func make_attachment(p_id: StringName, p_name: String, p_weight: float, p_value: int, p_slot: StringName) -> ItemDef:
	var d := make(p_id, p_name, Vector2i.ONE, p_weight, 1, p_value)
	d.attach_slot = p_slot
	return d
