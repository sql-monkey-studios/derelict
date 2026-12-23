class_name Boarding
extends RefCounted
## Boarding (#161): the rules that do not need a scene. A pirate docked with a stalled ship sends 2-4 boarders; a lost
## boarding costs half the hold (D7: a stack is one item).

const BOARDERS_MIN := 2
const BOARDERS_MAX := 4
const TIME := 300.0
const HOLD_LOSS_FRACTION := 0.5
## The boarding map: one big room outside `data/rooms/`, so RoomLibrary never puts it in a normal raid.
const SHUTTLE_PATH := "res://data/ship/shuttle_interior.txt"
## The extract zone of the boarding map; it opens when every boarder is dead.
const COCKPIT := "COCKPIT"
const COCKPIT_CLOSED_LABEL := "BOARDERS ABOARD"

## {"boarders": int, "seed": int}; empty = no boarding pending.
static var pending := {}


static func begin(boarders: int, seed_value: int) -> void:
	pending = {"boarders": boarders, "seed": seed_value}


static func active() -> bool:
	return not pending.is_empty()


static func finish() -> void:
	pending = {}


## Sets up a level before it enters the tree: the shuttle interior with this boarding's boarders, lit, no smuggler.
static func configure(level: Level) -> void:
	level.layout = Level.Layout.BOARDING
	level.layout_seed = int(pending.get("seed", 0))
	level.boarders = int(pending.get("boarders", BOARDERS_MIN))
	level.avoid_rooms = PackedStringArray()
	level.smuggler = false
	level.dark = false


## 2..4 boarders, decided by the seed.
static func boarders_for(seed_value: int) -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng.randi_range(BOARDERS_MIN, BOARDERS_MAX)


## D7: ceil(stacks * fraction) stacks are removed from `hold` at random and returned.
static func hold_loss(hold: Inventory, fraction: float, rng: RandomNumberGenerator) -> Array[ItemStack]:
	var lost: Array[ItemStack] = []
	var stacks := hold.items()
	var n := mini(stacks.size(), ceili(stacks.size() * fraction))
	for i in n:
		var pick := rng.randi_range(0, stacks.size() - 1)
		var s: ItemStack = stacks[pick]
		stacks.remove_at(pick)
		hold.remove(s)
		lost.append(s)
	return lost
