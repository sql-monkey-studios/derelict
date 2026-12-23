class_name LootContainer
extends Node2D
## Something lootable (#5): a crate on the floor, or a body. Origin is at the floor (feet).
## Holds its own Inventory grid; contents are rolled in the simulation (LootTable), never by the UI.

enum Kind { CRATE, MOB_BODY, PLAYER_BODY, CREATURE_BODY, PILE }

const GROUP := "loot_containers"
const CRATE_GRID := Vector2i(4, 3)
const CRATE_SIZE := Vector2(16, 16)
const PILE_SIZE := Vector2(8, 8)
## A player body lying on the floor: its drawn torso (28 x 6) with the head a px higher, origin at the bottom centre.
const BODY_SIZE := Vector2(28, 7)

var kind := Kind.CRATE
var inventory := Inventory.new(CRATE_GRID.x, CRATE_GRID.y)
## Entity id (#259): an "open" raid intent names the container by it. Unique in this process, never saved.
var uid := 0
static var _next_uid := 0


func _init() -> void:
	_next_uid += 1
	uid = _next_uid
	add_to_group(GROUP)


## True when a body at `at` (feet) in `world` is within `max_dist` of this container (raid intent reach, #259).
func in_reach(at: Vector2, world: World2D, max_dist: float) -> bool:
	return is_inside_tree() and get_world_2d() == world and global_position.distance_to(at) <= max_dist


## A crate filled from LootTable.CRATE with `seed`.
static func crate(seed: int) -> LootContainer:
	var c := LootContainer.new()
	LootTable.fill_crate(c.inventory, seed)
	return c


## A vault crate (#93): filled from LootTable.VAULT.
static func vault_crate(seed: int, blueprints := true) -> LootContainer:
	var c := LootContainer.new()
	LootTable.fill_vault(c.inventory, seed, blueprints)
	return c


## A small pile of dropped items (#57), empty: Looting fills it.
static func pile() -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.PILE
	return c


## A dead mob's body: one gun from LootTable.MOB_GUN plus ammo. Attach it to the mob (the mob draws the body).
static func mob_body(seed: int) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.MOB_BODY
	LootTable.fill_mob(c.inventory, seed)
	return c


## The infested captain's body (#34): its ID card, a high-tier roll and ammo (LootTable.fill_captain).
static func captain_body(seed: int) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.MOB_BODY
	LootTable.fill_captain(c.inventory, seed)
	return c


## A dead scavenger's body (#106): the gun it used, ammo and one roll (LootTable.fill_scav).
static func scav_body(seed: int, gun_id: StringName) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.MOB_BODY
	LootTable.fill_scav(c.inventory, seed, gun_id)
	return c


## A dead crawler's body (#43): creature loot from LootTable.CRAWLER, no gun. The crawler draws the body.
static func crawler_body(seed: int) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.CREATURE_BODY
	LootTable.fill_crawler(c.inventory, seed)
	return c


## A dead spitter's body (#187): creature loot from LootTable.SPITTER, no gun.
static func spitter_body(seed: int) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.CREATURE_BODY
	LootTable.fill_spitter(c.inventory, seed)
	return c


## A dead brute's body (#189): creature loot from LootTable.BRUTE, no gun.
static func brute_body(seed: int) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.CREATURE_BODY
	LootTable.fill_brute(c.inventory, seed)
	return c


## A dead player's body: takes every stack out of the raid inventory `source` (same grid size, same
## places). The secure pouch is a separate Inventory and never passes through here.
static func player_body(source: Inventory) -> LootContainer:
	var c := LootContainer.new()
	c.kind = Kind.PLAYER_BODY
	if source == null:
		return c
	c.inventory = Inventory.new(source.width, source.height)
	for s in source.items():
		var pos := s.pos
		var rot := s.rotated
		source.remove(s)
		if not c.inventory.place(s, pos, rot):
			c.inventory.auto_place(s)
	return c


func _ready() -> void:
	if kind == Kind.PLAYER_BODY or kind == Kind.PILE:
		FogOfWar.register(self) # a body or pile is an entity: hidden when unseen. A mob body hides with its mob.


## Fog sample points for a player body lying on the floor.
func fog_sample_points() -> PackedVector2Array:
	var p := global_position
	if kind == Kind.PILE:
		return PackedVector2Array([p + Vector2(0, -4)])
	return PackedVector2Array([p + Vector2(0, -3), p + Vector2(-10, -3), p + Vector2(10, -3)])


func _draw() -> void:
	if kind == Kind.PLAYER_BODY:
		draw_rect(Rect2(-14, -6, 28, 6), Color(0.2, 0.42, 0.5))
		draw_rect(Rect2(8, -7, 6, 5), Color(0.6, 0.55, 0.45))
		return
	if kind == Kind.PILE:
		var pr := Rect2(Vector2(-PILE_SIZE.x / 2.0, -PILE_SIZE.y), PILE_SIZE)
		draw_rect(pr, Color(0.3, 0.27, 0.2))
		draw_rect(pr, Color(0.6, 0.52, 0.34), false, 1.0)
		return
	if kind != Kind.CRATE:
		return
	var r := Rect2(Vector2(-CRATE_SIZE.x / 2.0, -CRATE_SIZE.y), CRATE_SIZE)
	draw_rect(r, Color(0.38, 0.33, 0.24))
	draw_rect(r, Color(0.6, 0.52, 0.34), false, 1.0)
	draw_line(r.position + Vector2(1, 5), r.position + Vector2(15, 5), Color(0.25, 0.22, 0.16), 1.0)
	draw_rect(Rect2(-2, -10, 4, 2), Color(0.75, 0.68, 0.3))
