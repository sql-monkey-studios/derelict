class_name Looting
extends Node
## The player's looting session (#5). Simulation side: E (interact) within OPEN_RANGE opens the nearest
## LootContainer (crate or body); transfer() quick-moves a stack between it and the player's inventory
## with the Inventory model; walking more than CLOSE_RANGE away closes it. The LootPanel only presents
## this and forwards clicks; it never decides what moves.
## Every change a player asks for (open, close, the bag, quick-moves, drops, cursor clicks and drags, doors) is sent as
## a raid intent (#259, RaidIntents): this session builds the intent from what the player pointed at, and
## RaidIntents.apply validates it (reach, ownership, state) before anything changes. The session is the intent's actor.
## Networked client (#267 D3): with `net_send` set the same session builds the same intents but sends them to the server
## instead of applying them; its state (bag open, the open container, the bag, pouch and hand) is only the server's, set by
## apply_net_view when the client's mirrors change, and its tick changes nothing. Offline and on the server it is unset.

signal opened(container: LootContainer)
signal closed(container: LootContainer)
signal bag_opened
signal bag_closed

const OPEN_RANGE := 24.0
const CLOSE_RANGE := 40.0

var player: Player
## The open container, or null.
var current: LootContainer
## The player's own bag is open (#57): Tab. Shows the raid grid and, with a profile, the secure pouch.
var bag_open := false
## The secure pouch (Profile.current.pouch), or null with no profile (direct main.tscn launch).
var pouch: Inventory
## Raid intents (#259) this session applied and rejected, and why the last one was rejected (RaidIntents reasons).
var intents_applied := 0
var intents_rejected := 0
var last_rejection: StringName = &""
## The pile the last accepted drop intent made (RaidIntents sets it; drop() returns it).
var last_drop: LootContainer
## #267 D3, a networked client only: where an intent goes (Callable(intent: Dictionary); NetRaid.send_raid_intent), the
## mirror of the server's bag, the client's container views in sight (server uid -> LootContainer, NetClient's own
## Dictionary) and its door nodes (Door -> server uid). Unset (offline, the server): intents are applied here.
var net_send := Callable()
var net_bag: Inventory
var net_views := {}
var net_doors := {}
## A networked client (#268 D2): what E does when no container or door takes it (the raid rules' POWER / PAY intent).
## Returns true when it sent one. Unset offline.
var net_rules := Callable()


func setup(p_player: Player) -> void:
	player = p_player


## True on a networked client (#267 D3): intents are sent, never applied here.
func is_networked() -> bool:
	return net_send.is_valid()


## The bag this session's grids name `bag`: the player's own, or on a networked client the mirror of the server's.
func bag() -> Inventory:
	if is_networked():
		return net_bag
	return player.inventory if is_instance_valid(player) else null


## Every intent this session builds goes here: offline (and on the server) RaidIntents applies it now; on a networked
## client it is sent and nothing changes until the server's mirrors say so (true: it was sent).
func _intent(intent: Dictionary) -> bool:
	if is_networked():
		net_send.call(intent)
		return true
	return RaidIntents.apply(self, intent)


## #267 D3, a networked client: take the server's view, as the client's mirrors last said it. The open container is this
## client's view node for it (null: none), with the mirrored contents. Each change plays and signals as an applied
## intent would offline (the panel shows and hides on them); nothing is sent from here.
func apply_net_view(p_bag_open: bool, open: LootContainer, p_bag: Inventory, p_pouch: Inventory, hand: ItemStack) -> void:
	net_bag = p_bag
	pouch = p_pouch
	if hold != null:
		hold.held = hand
		hold.origin = null
	if _has_current() and not is_same(current, open):
		_leave_container()
	if bag_open and not p_bag_open:
		_leave_bag()
	if p_bag_open and not bag_open and player != null:
		_enter_bag()
	if open != null and not is_same(current, open) and player != null:
		_enter_container(open)


## Places a crate at every level.crate_spawns spot, each filled from its own seed (level seed + index).
func spawn_crates(level: Level) -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for i in level.crate_spawns.size():
		var c := LootContainer.crate(LootTable.seed_for(level.loot_seed, i))
		level.add_child(c)
		c.global_position = level.crate_spawns[i]
		out.append(c)
	return out


## Places the vault's crates (#93) from LootTable.VAULT, seeded after the crates' and bodies' indices.
func spawn_vault_crates(level: Level) -> Array[LootContainer]:
	var out: Array[LootContainer] = []
	for i in level.vault_crate_spawns.size():
		var c := LootContainer.vault_crate(LootTable.seed_for(level.loot_seed, 200 + i))
		level.add_child(c)
		c.global_position = level.vault_crate_spawns[i]
		out.append(c)
	return out


func open_bag() -> bool:
	if bag_open or _has_current() or player == null or player.hp <= 0.0:
		return false
	return _intent({"action": RaidIntents.BAG, "open": true})


func close_bag() -> void:
	if not bag_open:
		return
	_intent({"action": RaidIntents.BAG, "open": false})


## Applied by RaidIntents only (a BAG intent).
func _enter_bag() -> void:
	bag_open = true
	player.looting = true
	_release_gui_focus()
	Sfx.play(&"loot_open")
	bag_opened.emit()


## Applied by RaidIntents (a BAG intent) and by the tick, which closes the bag of a dead player. A started swap leaves
## the bag open (#773), and closing it does not cancel the swap.
func _leave_bag() -> void:
	if not bag_open:
		return
	bag_open = false
	if player != null:
		player.looting = false
	_release_gui_focus()
	Sfx.play(&"loot_open", 0.0, 0.8)
	bag_closed.emit()


## Tab also moves GUI focus; the bag must never leave it on a button that Space / Enter would press unseen (#100).
func _release_gui_focus() -> void:
	if is_inside_tree():
		get_viewport().gui_release_focus()


## E: closes the bag first, then opens the nearest container in range. With no container in range it toggles the
## nearest door (#45) instead, so a door never steals E from a container. On a networked client with neither (#268
## D2), E falls back to `net_rules` (the raid rules' POWER / PAY intent). Returns true if a container opened, a door
## toggled or a rule intent was sent.
func interact() -> bool:
	var closing := bag_open and is_networked() # a client's close is only sent: its bag shows open until the server says
	close_bag()
	if nearest() != null:
		return try_open(closing)
	if toggle_door(closing):
		return true
	return is_networked() and net_rules.is_valid() and not _has_current() and not bag_open and net_rules.call()


## Nearest door within Door.INTERACT_RANGE of the player's feet, or null.
func nearest_door() -> Door:
	if player == null:
		return null
	var best: Door = null
	var best_d := Door.INTERACT_RANGE
	for n in (net_doors.keys() if is_networked() else get_tree().get_nodes_in_group(Door.GROUP)):
		if not is_instance_valid(n):
			continue
		var d := n as Door
		var dist := d.global_position.distance_to(player.global_position)
		if dist <= best_d:
			best = d
			best_d = dist
	return best


## Sends a door intent for the nearest door in range: the other way from where it is going (the vault door: open; the
## simulation checks the card). Returns true when there was a door to ask: E is taken even when the door refuses
## (the locked vault door answers with its message, a broken door stays open). `closing_bag` (a networked client): a BAG
## close was just sent ahead of this, so the bag still shows open here but the server applies the close first.
func toggle_door(closing_bag := false) -> bool:
	if _has_current() or (bag_open and not closing_bag) or player == null or player.hp <= 0.0:
		return false
	var d := nearest_door()
	if d == null:
		return false
	var id: int = int(net_doors.get(d, 0)) if is_networked() else d.uid # a client names the server's door
	_intent({"action": RaidIntents.DOOR, "door": id, "open": d is VaultDoor or not d.target_open})
	return true


## Click in the bag: a raid-grid stack goes to the pouch, a pouch stack back to the raid grid.
func bag_move(stack: ItemStack) -> bool:
	return stack != null and _intent(_item_intent(RaidIntents.BAG_MOVE, stack))


## Right-click in the bag: the stack leaves the bag or pouch and lies at the player's feet as a PILE container.
func drop(stack: ItemStack) -> LootContainer:
	last_drop = null
	if stack == null or not _intent(_item_intent(RaidIntents.DROP, stack)):
		return null
	return last_drop


## Shift-click on armor in the bag (#180, #309): start wearing an armor piece from the bag or pouch. False when refused.
## The bag stays open during the swap (#773); a networked client gets true when the intent is sent.
func wear(stack: ItemStack) -> bool:
	return stack != null and _intent(_item_intent(RaidIntents.WEAR, stack))


## Drop the cursor's armor piece onto its armor slot in the open bag (#309): it goes back to its grid (bag or pouch)
## and the timed swap starts from there (the same path as `wear`, #409). False when the hand holds no armor for
## `slot` or the swap is refused.
## The bag stays open during the swap (#773); a networked client gets true when the intent is sent.
func wear_held(cursor: StackCursor, slot: StringName) -> bool:
	if not _is_hand(cursor) or not cursor.is_holding():
		return false
	return _intent({"action": RaidIntents.WEAR_HELD, "held": _held_uid(), "slot": slot})


## Weapon attachments (#380), the bag's mount and remove gestures: start the timed swap on `gun` (a bag stack) that
## mounts `item` (an attachment in the bag or the pouch) in `slot`, or with `item` null removes what is in `slot` into
## the bag. Sent as RaidIntents.ATTACH ({gun, item, slot}, item 0 = remove); offline it is applied now through
## Player.start_attach, on a networked client it goes to the server. False when refused (offline) or not sent.
func attach(gun: ItemStack, item: ItemStack, slot: StringName) -> bool:
	if gun == null:
		return false
	return _intent({"action": RaidIntents.ATTACH, "gun": gun.uid, "item": item.uid if item != null else 0, "slot": slot})


## The intent for an item action on `stack`, named by its instance id and the grid of ours it is in (&"" when it is in
## none of them: RaidIntents refuses that).
func _item_intent(action: StringName, stack: ItemStack) -> Dictionary:
	return {"action": action, "item": stack.uid, "from": RaidIntents.grid_name(self, stack.owner_inventory)}


# --- the held stack (#179) ---------------------------------------------------
# The stack on the panel's cursor (set by LootPanel). Every gesture that touches a grid goes through here, so the
# simulation decides which grids a click may reach and where a stack that cannot go back ends up.

## The cursor whose held stack lives outside every grid; set by the panel.
var hold: StackCursor


## True when `inv` is a grid the player can reach right now: the raid bag, the pouch (bag open), or the open container.
func grid_reachable(inv: Inventory) -> bool:
	if inv == null or player == null:
		return false
	if inv == bag():
		return true
	if bag_open:
		return inv == pouch
	return current != null and is_instance_valid(current) and current.is_inside_tree() and inv == current.inventory \
			and current.in_reach(player.global_position, player.get_world_2d(), CLOSE_RANGE)


## Left (right = false) or right click on a cell with the cursor; refused on a grid out of reach. `cursor` must be this
## session's hand, the one its owner registered with `register_hand`; any other cursor is refused.
func hold_click(cursor: StackCursor, inv: Inventory, cell: Vector2i, right: bool) -> bool:
	if not _is_hand(cursor) or inv == null:
		return false
	var at := inv.item_at(cell)
	return _intent({"action": RaidIntents.CELL, "grid": RaidIntents.grid_name(self, inv), "cell": cell,
		"right": right, "item": at.uid if at != null else 0, "held": _held_uid()})


## Drag-paint the cursor's stack over `targets` ({inv, cell}); cells in grids out of reach are skipped.
func hold_paint(cursor: StackCursor, targets: Array, one_each: bool) -> bool:
	if not _is_hand(cursor):
		return false
	var cells: Array = []
	for t: Dictionary in targets:
		if grid_reachable(t.inv):
			cells.append([RaidIntents.grid_name(self, t.inv), t.cell])
	if cells.is_empty():
		return false
	return _intent({"action": RaidIntents.PAINT, "targets": cells, "one_each": one_each, "held": _held_uid()})


## The hand is registered once, by whatever owns the cursor (the loot panel's setup), never adopted from a caller.
func register_hand(cursor: StackCursor) -> void:
	hold = cursor


func _is_hand(cursor: StackCursor) -> bool:
	return cursor != null and cursor == hold


func _held_uid() -> int:
	return hold.held.uid if hold != null and hold.held != null else 0


## Ends the hold without losing the stack: its source grid if that is still live, then the raid bag and the pouch,
## else down at the player's feet as a pile (drop_loose). Safe to call at any time; true when the hand is empty.
func release_hold() -> bool:
	if hold == null or not hold.is_holding():
		return true
	return _intent({"action": RaidIntents.RELEASE})


## Applied by RaidIntents only (a RELEASE intent).
func _release_hold() -> bool:
	if hold == null or not hold.is_holding():
		return true
	if hold.origin != null and not _origin_live(hold.origin):
		hold.origin = null # container gone or out of the world: never put the stack back into it
	var fallbacks: Array = []
	if player != null:
		fallbacks.append(player.inventory)
	fallbacks.append(pouch)
	return hold.release_or_drop(fallbacks, drop_loose)


func _origin_live(inv: Inventory) -> bool:
	if player != null and inv == player.inventory or inv == pouch:
		return true
	if not is_inside_tree():
		return false
	for n in get_tree().get_nodes_in_group(LootContainer.GROUP):
		var c := n as LootContainer
		if c != null and is_instance_valid(c) and c.is_inside_tree() and c.inventory == inv:
			return true
	return false


## A loose stack (owned by no grid) lies at the player's feet as a PILE container. False when there is no world to
## put it in or the pile cannot hold it; the stack is untouched then. The pile joins the scene next frame.
func drop_loose(stack: ItemStack) -> bool:
	if stack == null or player == null or player.get_parent() == null:
		return false
	var pile := LootContainer.pile()
	if not pile.inventory.auto_place(stack):
		pile.free()
		return false
	var at := player.global_position
	var parent := player.get_parent()
	var attach := func() -> void: # deferred: the parent may be mid-teardown when a panel leaves the tree
		if is_instance_valid(parent) and parent.is_inside_tree():
			parent.add_child(pile)
			pile.global_position = at
		else:
			pile.free()
	attach.call_deferred()
	return true


## True while a container was opened and not yet closed, even if it has since been freed (a freed Node
## compares equal to null, so `current == null` would miss it, #231).
func _has_current() -> bool:
	return not is_same(current, null)


func is_open() -> bool:
	return _has_current()


## Nearest container within OPEN_RANGE of the player's feet, or null.
func nearest() -> LootContainer:
	if player == null:
		return null
	var best: LootContainer = null
	var best_d := OPEN_RANGE
	for n in (net_views.values() if is_networked() else get_tree().get_nodes_in_group(LootContainer.GROUP)):
		var c := n as LootContainer
		if c == null or not is_instance_valid(c) or not c.is_inside_tree():
			continue
		var d := c.global_position.distance_to(player.global_position)
		if d <= best_d:
			best = c
			best_d = d
	return best


## Opens the nearest container in range. Returns true if one opened.
## `closing_bag` (a networked client): a BAG close was just sent ahead of this, so the server applies it first.
func try_open(closing_bag := false) -> bool:
	if _has_current() or (bag_open and not closing_bag) or player == null or player.hp <= 0.0:
		return false
	var c := nearest()
	if c == null:
		return false
	return _intent({"action": RaidIntents.OPEN, "container": c.uid})


## Applied by RaidIntents only (an OPEN intent).
func _enter_container(c: LootContainer) -> void:
	current = c
	player.looting = true
	Sfx.play(&"loot_open")
	opened.emit(c)


func close() -> void:
	if not _has_current():
		return
	_intent({"action": RaidIntents.CLOSE})


## Applied by RaidIntents (a CLOSE intent) and by the tick, which closes a container that left reach or the world.
func _leave_container() -> void:
	if not _has_current():
		return
	var c: LootContainer = current if is_instance_valid(current) else null # a freed container still closes the panel (#179)
	current = null
	if player != null:
		player.looting = false
	Sfx.play(&"loot_open", 0.0, 0.8) # the same lid sound, lower, on close
	closed.emit(c)


## Quick-move: a stack in the open container goes to the player, a stack the player carries goes to the
## container. Returns true when the whole stack moved; on false it stays where it was (merges aside).
func transfer(stack: ItemStack) -> bool:
	return stack != null and _intent(_item_intent(RaidIntents.TRANSFER, stack))


## Seconds View must be held on a pad to toggle the minimap (#347); a shorter press is the bag tap.
const VIEW_HOLD_SEC := 0.4
var _view_down := false
var _view_sec := 0.0
var _view_fired := false


## A pad's View button is the bag on a tap (acted on at release) and the minimap on a hold (#347): the press only
## starts the clock. Keyboard Tab opens the bag on press, as before.
func _pad_view_input(event: InputEvent) -> bool:
	if not (event is InputEventJoypadButton) or not event.is_action("inventory"):
		return false
	if event.pressed:
		if _has_current() or bag_open:
			return false # the open panel's own close handling takes the press
		_view_down = true
		_view_sec = 0.0
		_view_fired = false
		return true
	if not _view_down:
		return false
	_view_down = false
	if not _view_fired and not _has_current() and not bag_open:
		open_bag()
	return true


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		_view_down = false # the release may never arrive


func _process(delta: float) -> void:
	if _view_down and not Input.is_action_pressed("inventory"):
		_view_down = false # the release was swallowed (pause, pad disconnect): no toggle, no bag
		return
	if _view_down and not _view_fired:
		_view_sec += delta
		if _view_sec >= VIEW_HOLD_SEC:
			_view_fired = true
			var a := InputEventAction.new()
			a.action = &"toggle_minimap"
			a.pressed = true
			Input.parse_input_event(a)
			var up := InputEventAction.new()
			up.action = &"toggle_minimap"
			up.pressed = false
			Input.parse_input_event(up) # a press with no release would leave the action held for good


func _unhandled_input(event: InputEvent) -> void:
	if _pad_view_input(event):
		get_viewport().set_input_as_handled()
	elif not _has_current() and event.is_action_pressed("interact") and interact():
		get_viewport().set_input_as_handled()
	elif not _has_current() and not bag_open and event.is_action_pressed("inventory") and open_bag():
		get_viewport().set_input_as_handled()


func _physics_process(_delta: float) -> void:
	if is_networked():
		return # a client's session only shows the server's: its tick closes what the server's closes
	if bag_open and player.hp <= 0.0:
		_leave_bag() # the simulation closes it, not an intent
	if not _has_current():
		return
	if not is_instance_valid(current) or not current.is_inside_tree() or player.hp <= 0.0 \
			or current.global_position.distance_to(player.global_position) > CLOSE_RANGE:
		_leave_container()
