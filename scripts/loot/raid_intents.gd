class_name RaidIntents
extends RefCounted
## Raid intents (#259, docs/design.md "Networking" N3a): the one way a player changes an inventory, a container or a
## door in a raid. An intent is a Dictionary that names an action and ids only (item instance ids, a container or door
## id, a grid of the actor's own, a cell): never a position, a count result or an outcome. apply() validates it for the
## actor (well-formed, reach from the actor's position, ownership of every named stack, current state) and then applies
## it, or rejects it with nothing changed and counts the rejection on the actor. Offline the Looting session sends its
## own intents straight here; a networked server (#267) runs the same apply() on each intent a client sends, on that
## avatar's own server session, and adds a line-of-sight check for OPEN and DOOR first (NetServer, BLOCKED).
##
## The actor is a Looting session: one player's body, bag, secure pouch, the container it has open and the stack on its
## cursor (`hold`). Grids are named relative to the actor (BAG, POUCH, CONTAINER), so an intent can never name another
## player's bag or a container the actor has not opened.
##
## Not intents: simulation-side changes (crate fills, a death's body, mobs and brutes moving doors, the Looting tick
## closing a container out of CLOSE_RANGE). Quick-use (#267 D3): MED and THROW are intents on a networked server; offline
## the quick keys still call Player.start_med / throw_grenade directly, which re-check the same things.

# Actions and their fields (besides "action"). Every listed field is required, with exactly that type; no extra keys.
const OPEN := &"open" ## container: int. Open that container (in OPEN_RANGE, nothing else open).
const CLOSE := &"close" ## Close the open container.
const BAG := &"bag" ## open: bool. Open or close the actor's own bag (Tab).
const TRANSFER := &"transfer" ## item: int, from: grid. Quick-move between the open container and the bag.
const BAG_MOVE := &"bag_move" ## item: int, from: grid. Quick-move between the bag and the pouch (bag open).
const DROP := &"drop" ## item: int, from: grid. Drop a bag or pouch stack at the actor's feet as a pile (bag open).
## item: int, from: grid. Start wearing an armor piece from the bag or pouch (bag open). A started swap closes the bag
## (#434).
const WEAR := &"wear"
## held: int, slot: StringName. Drag the held armor piece onto its armor slot (bag open, #309): the hand puts it back
## in its grid (bag or pouch), then the timed swap starts from there (WEAR, #409). Refused unless the hand holds
## armor made for that slot. A started swap closes the bag (#434).
const WEAR_HELD := &"wear_held"
const CELL := &"cell" ## grid, cell: Vector2i, right: bool, item: int, held: int. A click with the cursor (#179).
const PAINT := &"paint" ## targets: Array of [grid, Vector2i], one_each: bool, held: int. A drag with a held stack.
const RELEASE := &"release" ## The held stack goes back (origin, bag, pouch), else to the floor. Always allowed.
const DOOR := &"door" ## door: int, open: bool. Open or close a door in reach (the vault door: open only).
const MED := &"med" ## item: int. Start using that med from the bag (0: the best one, Player.best_med: Heal on Auto).
## item: int, speed: float. Throw one of that throwable from the bag along the avatar's aim; the speed (the offline
## cursor distance, a control like the aim) is clamped to Grenade.MIN_SPEED..MAX_SPEED.
const THROW := &"throw"
## gun: int, item: int, slot: StringName (#380). Start the timed attachment swap (Player.start_attach) on that gun in
## the bag (bag open): mount attachment `item` (a stack in the bag or the pouch) in `slot`, or with item 0 remove what is
## in `slot` into the bag. NOT_ATTACHABLE when the gun has no such slot or the attachment is made for another one.
const ATTACH := &"attach"
## A networked server only (#268, #36 S6): raid-rule intents, applied by NetServer with the shared raid's rules (reach and
## sight checked there), never by a Looting session. POWER: flip the level's one power switch. PAY: zone: int, pay the
## smuggler at that zone (its 1-based index in the raid's extract zones, the level's extract order).
const POWER := &"power"
const PAY := &"pay"

# Grids, named relative to the actor.
const GRID_BAG := &"bag"
const GRID_POUCH := &"pouch"
const GRID_CONTAINER := &"container"

## Most cells one paint intent may name (a drag over every cell of two 10x7 grids fits).
const MAX_PAINT := 160

const FIELDS := {
	OPEN: {"container": TYPE_INT},
	CLOSE: {},
	BAG: {"open": TYPE_BOOL},
	TRANSFER: {"item": TYPE_INT, "from": TYPE_STRING_NAME},
	BAG_MOVE: {"item": TYPE_INT, "from": TYPE_STRING_NAME},
	DROP: {"item": TYPE_INT, "from": TYPE_STRING_NAME},
	WEAR: {"item": TYPE_INT, "from": TYPE_STRING_NAME},
	WEAR_HELD: {"held": TYPE_INT, "slot": TYPE_STRING_NAME},
	CELL: {"grid": TYPE_STRING_NAME, "cell": TYPE_VECTOR2I, "right": TYPE_BOOL, "item": TYPE_INT, "held": TYPE_INT},
	PAINT: {"targets": TYPE_ARRAY, "one_each": TYPE_BOOL, "held": TYPE_INT},
	RELEASE: {},
	DOOR: {"door": TYPE_INT, "open": TYPE_BOOL},
	MED: {"item": TYPE_INT},
	THROW: {"item": TYPE_INT, "speed": TYPE_FLOAT},
	ATTACH: {"gun": TYPE_INT, "item": TYPE_INT, "slot": TYPE_STRING_NAME},
	POWER: {},
	PAY: {"zone": TYPE_INT},
}

# Rejection reasons (Looting.last_rejection).
const OK := &""
const MALFORMED := &"malformed" ## not a Dictionary, unknown action, a missing, extra or mistyped field
const NO_ACTOR := &"no_actor" ## no live player or bag behind the session
const DEAD := &"dead"
const STATE := &"state" ## the action does not fit the session or entity state (nothing open, already open, a repeat)
const UNKNOWN := &"unknown" ## no container or door with that id in the actor's world
const REACH := &"reach" ## the container, door or grid is out of the actor's reach
const NOT_OWNED := &"not_owned" ## the stack or grid is not one the actor may touch, or the id is not where it says
const NOT_WEARABLE := &"not_wearable" ## a WEAR naming a stack that is not armor (ammo, a med): Player.start_equip would refuse it
const DUPLICATE := &"duplicate" ## more than one stack carries that instance id: refuse rather than move a copy
## A networked server only (#267 R1, never offline): an OPEN or DOOR whose target is in reach but behind a wall or a
## closed door (no clear line from the actor's shoulder eye). NetServer checks it before apply(); this never returns it.
const BLOCKED := &"blocked"
const NOT_USABLE := &"not_usable" ## a MED naming no med, a THROW naming no throwable: Player would refuse it
## A networked server only (#268): a smuggler payment the payer's server profile cannot cover.
const FUNDS := &"funds"
## An ATTACH (#380) naming a slot the gun does not have (a pistol has no optic) or an attachment made for another slot.
const NOT_ATTACHABLE := &"not_attachable"


## Validates `intent` for `actor` and applies it. False (and counted on the actor) when it is rejected; then nothing
## changed. An accepted intent returns what the action returns (a quick-move that only partly fits is false).
## A started WEAR, WEAR_HELD or ATTACH also closes the bag (#434, #444).
static func apply(actor: Looting, intent: Variant) -> bool:
	if actor == null:
		return false
	var why := validate(actor, intent)
	if why != OK:
		actor.intents_rejected += 1
		actor.last_rejection = why
		return false
	actor.intents_applied += 1
	var done := _apply(actor, intent)
	# #434: this closes the bag only when the swap really started, so a refused one leaves it open (apply also runs
	# offline, and the server runs it for a networked client).
	if done and actor.bag_open and (intent.action == WEAR or intent.action == WEAR_HELD or intent.action == ATTACH):
		actor._leave_bag()
	return done


## The rejection reason for `intent` (OK when it would be applied). Changes nothing.
static func validate(actor: Looting, intent: Variant) -> StringName:
	if not _well_formed(intent):
		return MALFORMED
	var a: StringName = intent.action
	# Giving up access never needs a live body: these close what is open and put a held stack down.
	if a == CLOSE:
		return OK if actor._has_current() else STATE
	if a == RELEASE:
		return OK # never refused: a held stack must always land somewhere (raid end, death, the panel gone)
	if a == BAG and not intent.open:
		return OK if actor.bag_open else STATE
	if not is_instance_valid(actor.player) or actor.player.inventory == null:
		return NO_ACTOR
	var p := actor.player
	var alive := p.hp > 0.0
	match a:
		OPEN:
			if not alive:
				return DEAD
			if actor._has_current() or actor.bag_open:
				return STATE
			var c := find_container(actor, intent.container)
			if c == null:
				return UNKNOWN
			if not c.in_reach(p.global_position, p.get_world_2d(), Looting.OPEN_RANGE):
				return REACH
		BAG: # open: true (closing returned above)
			if not alive:
				return DEAD
			if actor.bag_open or actor._has_current():
				return STATE
		TRANSFER, BAG_MOVE, DROP, WEAR:
			if not alive:
				return DEAD
			var from: StringName = intent.from
			var allowed := [GRID_BAG, GRID_CONTAINER] if a == TRANSFER else [GRID_BAG, GRID_POUCH]
			if not allowed.has(from):
				return NOT_OWNED
			if a == TRANSFER:
				if not is_instance_valid(actor.current) or actor.bag_open:
					return STATE
				if not actor.grid_reachable(actor.current.inventory):
					return REACH
			else:
				if not actor.bag_open:
					return STATE
				if a == BAG_MOVE and actor.pouch == null:
					return STATE
				if a == DROP and p.get_parent() == null:
					return STATE
			var src := grid(actor, from)
			if src == null:
				return NOT_OWNED
			if not actor.grid_reachable(src):
				return REACH
			var why := _owns(actor, src, intent.item)
			if why != OK:
				return why
			if a == WEAR and not ArmorSet.fits(_stack(actor, from, intent.item)):
				return NOT_WEARABLE # the same armor test Player.can_equip starts with
		WEAR_HELD:
			if not alive:
				return DEAD
			if not actor.bag_open or actor.hold == null or intent.held == 0:
				return STATE
			var why := _holds(actor, intent.held)
			if why != OK:
				return why
			if not ArmorSet.fits(actor.hold.held, intent.slot):
				return NOT_WEARABLE
		CELL:
			if not alive:
				return DEAD
			if actor.hold == null:
				return STATE
			var inv := grid(actor, intent.grid)
			if inv == null:
				return NOT_OWNED
			if not actor.grid_reachable(inv):
				return REACH
			var cell: Vector2i = intent.cell
			if cell.x < 0 or cell.y < 0 or cell.x >= inv.width or cell.y >= inv.height:
				return MALFORMED
			var at := inv.item_at(cell)
			if (at.uid if at != null else 0) != intent.item:
				return STATE # what the actor clicked is no longer there (or never was): a stale or repeated click
			if at != null and _count_uid(actor, at.uid) != 1:
				return DUPLICATE
			var why := _holds(actor, intent.held)
			if why != OK:
				return why
		PAINT:
			if not alive:
				return DEAD
			if actor.hold == null or not actor.hold.is_holding() or intent.held == 0:
				return STATE
			var why := _holds(actor, intent.held)
			if why != OK:
				return why
			var targets: Array = intent.targets
			if targets.is_empty() or targets.size() > MAX_PAINT:
				return MALFORMED
			for t in targets:
				if typeof(t) != TYPE_ARRAY or t.size() != 2 or typeof(t[0]) != TYPE_STRING_NAME or typeof(t[1]) != TYPE_VECTOR2I:
					return MALFORMED
				var inv := grid(actor, t[0])
				if inv == null:
					return NOT_OWNED
				if not actor.grid_reachable(inv):
					return REACH
				var c: Vector2i = t[1]
				if c.x < 0 or c.y < 0 or c.x >= inv.width or c.y >= inv.height:
					return MALFORMED
		DOOR:
			if not alive:
				return DEAD
			if actor._has_current() or actor.bag_open:
				return STATE
			var d := find_door(actor, intent.door)
			if d == null:
				return UNKNOWN
			if not d.in_reach(p.global_position, p.get_world_2d()):
				return REACH
			if not d.accepts_intent(intent.open):
				return STATE
		MED: # what Player.start_med re-checks
			if not alive:
				return DEAD
			if p.med_using or p.equipping or p.attaching or p.reloading or p.hp >= p.max_hp:
				return STATE
			if intent.item == 0:
				return OK if p.best_med() != null else STATE
			var why := _owns(actor, p.inventory, intent.item)
			if why != OK:
				return why
			var m := _stack(actor, GRID_BAG, intent.item)
			if m.def.heal <= 0.0 or m.def.use_time <= 0.0:
				return NOT_USABLE
		THROW: # what Player.throw_grenade re-checks
			if not alive:
				return DEAD
			if p.looting or p.med_using or p.equipping or p.attaching or p.reloading:
				return STATE
			if not is_finite(intent.speed):
				return MALFORMED
			var why := _owns(actor, p.inventory, intent.item)
			if why != OK:
				return why
			if _stack(actor, GRID_BAG, intent.item).def.quick_category != ItemDef.QUICK_THROW:
				return NOT_USABLE
		ATTACH: # what Player.start_attach re-checks (#380)
			if not alive:
				return DEAD
			if not actor.bag_open:
				return STATE
			var why := _owns(actor, actor.bag(), intent.gun)
			if why != OK:
				return why
			var gun := _stack(actor, GRID_BAG, intent.gun)
			var slot: StringName = intent.slot
			if not Attachments.slots_for(gun.def).has(slot):
				return NOT_ATTACHABLE
			if intent.item == 0:
				if Attachments.mounted(gun, slot) == null:
					return STATE # nothing to remove
			else:
				var from := GRID_BAG if not actor.bag().with_uid(intent.item).is_empty() else GRID_POUCH
				var src := grid(actor, from)
				if src == null:
					return NOT_OWNED
				why = _owns(actor, src, intent.item)
				if why != OK:
					return why
				if not Attachments.fits(gun, _stack(actor, from, intent.item).def, slot):
					return NOT_ATTACHABLE
			if p.attaching or p.equipping or p.med_using or p.reloading:
				return STATE
		POWER, PAY: # the server's raid rules decide these (NetServer, #268); a Looting session never applies one
			return STATE
	return OK


## The actor's grid called `name`, or null (an unknown name, no pouch, nothing open).
static func grid(actor: Looting, name: StringName) -> Inventory:
	match name:
		GRID_BAG:
			return actor.bag()
		GRID_POUCH:
			return actor.pouch
		GRID_CONTAINER:
			return actor.current.inventory if is_instance_valid(actor.current) else null
	return null


## The name the actor uses for `inv` (&"" when it is none of the actor's grids).
static func grid_name(actor: Looting, inv: Inventory) -> StringName:
	if inv == null:
		return &""
	for n in [GRID_BAG, GRID_POUCH, GRID_CONTAINER]:
		if grid(actor, n) == inv:
			return n
	return &""


## The live container with id `id` in the actor's tree, or null.
static func find_container(actor: Looting, id: int) -> LootContainer:
	if not actor.is_inside_tree():
		return null
	for n in actor.get_tree().get_nodes_in_group(LootContainer.GROUP):
		var c := n as LootContainer
		if c != null and c.uid == id:
			return c
	return null


## The door with id `id` in the actor's tree, or null.
static func find_door(actor: Looting, id: int) -> Door:
	if not actor.is_inside_tree():
		return null
	for n in actor.get_tree().get_nodes_in_group(Door.GROUP):
		var d := n as Door
		if d != null and d.uid == id:
			return d
	return null


# --- validation helpers -----------------------------------------------------

static func _well_formed(intent: Variant) -> bool:
	if typeof(intent) != TYPE_DICTIONARY:
		return false
	var a: Variant = intent.get("action")
	if typeof(a) != TYPE_STRING_NAME or not FIELDS.has(a):
		return false
	var fields: Dictionary = FIELDS[a]
	if intent.size() != fields.size() + 1:
		return false
	for k in fields:
		if not intent.has(k) or typeof(intent[k]) != fields[k]:
			return false
	return true


## OK when stack `id` is in `src` exactly once and nowhere else the actor can touch.
static func _owns(actor: Looting, src: Inventory, id: int) -> StringName:
	if id <= 0 or src.with_uid(id).is_empty():
		return NOT_OWNED
	if _count_uid(actor, id) != 1:
		return DUPLICATE
	return OK


## OK when the actor's hand holds exactly stack `id` (0 = an empty hand) and that id is unique.
static func _holds(actor: Looting, id: int) -> StringName:
	var held := actor.hold.held if actor.hold != null else null
	if (held.uid if held != null else 0) != id:
		return STATE
	if held != null and _count_uid(actor, id) != 1:
		return DUPLICATE
	return OK


## Stacks with instance id `id` across every grid the actor has (bag, pouch, open container) and its hand.
static func _count_uid(actor: Looting, id: int) -> int:
	var n := 0
	var seen: Array[Inventory] = []
	for name in [GRID_BAG, GRID_POUCH, GRID_CONTAINER]:
		var inv := grid(actor, name)
		if inv != null and not seen.has(inv):
			seen.append(inv)
			n += inv.with_uid(id).size()
	if actor.hold != null and actor.hold.held != null and actor.hold.held.uid == id:
		n += 1
	return n


static func _stack(actor: Looting, from: StringName, id: int) -> ItemStack:
	return grid(actor, from).with_uid(id)[0]


# --- application (only after validate() said OK) ----------------------------

static func _apply(actor: Looting, intent: Dictionary) -> bool:
	match intent.action:
		OPEN:
			actor._enter_container(find_container(actor, intent.container))
			return true
		CLOSE:
			actor._leave_container()
			return true
		BAG:
			if intent.open:
				actor._enter_bag()
			else:
				actor._leave_bag()
			return true
		TRANSFER:
			var s := _stack(actor, intent.from, intent.item)
			var dest := actor.current.inventory if intent.from == GRID_BAG else actor.player.inventory
			return dest.auto_place(s)
		BAG_MOVE:
			var s := _stack(actor, intent.from, intent.item)
			var dest := actor.pouch if intent.from == GRID_BAG else actor.player.inventory
			return dest.auto_place(s)
		DROP:
			actor.last_drop = _drop(actor, grid(actor, intent.from), _stack(actor, intent.from, intent.item))
			return actor.last_drop != null
		WEAR:
			return actor.player.start_equip(_stack(actor, intent.from, intent.item))
		WEAR_HELD:
			var uid: int = intent.held
			actor._release_hold() # the piece goes back into a grid first; the swap starts from it (#409)
			var found := actor.player.inventory.with_uid(uid)
			if found.is_empty() and actor.pouch != null:
				found = actor.pouch.with_uid(uid)
			return not found.is_empty() and actor.player.start_equip(found[0])
		CELL:
			var inv := grid(actor, intent.grid)
			return actor.hold.right(inv, intent.cell) if intent.right else actor.hold.left(inv, intent.cell)
		PAINT:
			var targets: Array = []
			for t in intent.targets:
				targets.append({"inv": grid(actor, t[0]), "cell": t[1]})
			return actor.hold.paint(targets, intent.one_each)
		RELEASE:
			return actor._release_hold()
		DOOR:
			var d := find_door(actor, intent.door)
			var v := d as VaultDoor
			if v != null:
				v.interact(actor.player, [actor.player.inventory, actor.pouch]) # the card is checked here, in the simulation, never by a client
			else:
				d.toggle(actor.player)
			return true
		MED:
			return actor.player.start_med(_stack(actor, GRID_BAG, intent.item) if intent.item != 0 else null)
		THROW:
			var speed := clampf(intent.speed, Grenade.MIN_SPEED, Grenade.MAX_SPEED)
			return actor.player.throw_grenade(speed, _stack(actor, GRID_BAG, intent.item)) != null
		ATTACH:
			var gun := _stack(actor, GRID_BAG, intent.gun)
			var item: ItemStack = null
			if intent.item != 0:
				var from := GRID_BAG if not actor.bag().with_uid(intent.item).is_empty() else GRID_POUCH
				item = _stack(actor, from, intent.item)
			return actor.player.start_attach(gun, item, intent.slot)
	return false


## `stack` leaves `src` and lies at the player's feet as a PILE container; back in place if the pile cannot hold it.
static func _drop(actor: Looting, src: Inventory, stack: ItemStack) -> LootContainer:
	var p := actor.player
	var pos := stack.pos
	var rot := stack.rotated
	src.remove(stack)
	var pile := LootContainer.pile()
	if not pile.inventory.auto_place(stack):
		src.place(stack, pos, rot)
		pile.free()
		return null
	p.get_parent().add_child(pile)
	pile.global_position = p.global_position
	return pile
