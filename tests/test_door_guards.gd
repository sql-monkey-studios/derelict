extends SceneTree
## Headless direct coverage of the server-side Door / VaultDoor guards (#575): accepts_intent, apply_net_state,
## carries_key and break_open, offline, on real door nodes. Run: godot --headless --path . -s tests/test_door_guards.gd
## Exits 1 on any failed check.

const BRUTE_SCENE := preload("res://scenes/brute.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_door_accepts_intent()
	test_door_apply_net_state()
	test_vault_accepts_intent()
	test_vault_apply_net_state()
	test_carries_key()
	test_vault_break_open()
	test_door_break_open()
	test_vault_net_state_never_broken()
	print("door guard tests: %d checks, %d failed" % [_checks, _failures])
	Sfx.sink = null
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func make_door(vault := false) -> Door:
	var d: Door = VaultDoor.new() if vault else Door.new()
	root.add_child(d)
	return d


func card_inv(id := &"captain_id") -> Inventory:
	var inv := Inventory.new()
	var ok := inv.place(ItemStack.new(ItemRegistry.get_def(id), 1), Vector2i(0, 0))
	check(ok, "fixture: %s placed in the inventory" % id)
	return inv


func test_door_accepts_intent() -> void:
	var d := make_door()
	check(not d.broken and not d.target_open, "fixture: a fresh door is intact and closed")
	check(d.accepts_intent(true), "closed: asking to open is accepted")
	check(not d.accepts_intent(false), "closed: asking to close is a repeat, refused")
	d.target_open = true
	check(d.accepts_intent(false), "sliding open: asking to close is accepted")
	check(not d.accepts_intent(true), "sliding open: asking to open is a repeat, refused")
	d.broken = true
	check(not d.accepts_intent(true) and not d.accepts_intent(false), "broken (target open): refuses both intents")
	d.target_open = false
	check(not d.accepts_intent(true), "broken (even with target closed): refuses open")
	check(not d.accepts_intent(false), "broken (even with target closed): refuses close")
	d.free()


func test_door_apply_net_state() -> void:
	var d := make_door()
	check(not d.net_driven, "fixture: not net driven before a state arrives")
	d.apply_net_state(true, true, false)
	check(d.net_driven and d.is_open and d.target_open, "open state: net_driven, is_open and target_open set")
	check(d.collision_layer == 0, "open: collision layer is 0")
	check(not d.broken, "open without smashed: not broken")
	d.apply_net_state(false, false, false)
	check(not d.is_open and not d.target_open, "closed state clears is_open and target_open")
	check(d.collision_layer == Layers.WORLD, "closed: collision layer is Layers.WORLD")
	d.apply_net_state(false, true, false)
	check(not d.is_open and d.target_open and d.collision_layer == Layers.WORLD, "sliding open: still collides until open=true")
	d.apply_net_state(true, true, true)
	check(d.broken, "smashed marks the door broken")
	check(d.collision_layer == 0 and d.is_open, "smashed + open: no collision")
	d.apply_net_state(true, true, true)
	check(d.broken and d.is_open and d.collision_layer == 0, "smashed applied again is idempotent")
	check(not d.accepts_intent(false), "a smashed door then refuses intents")
	d.free()


func test_vault_accepts_intent() -> void:
	var v := make_door(true) as VaultDoor
	check(v.is_locked(), "fixture: locked")
	check(v.accepts_intent(true), "locked: open is accepted")
	check(not v.accepts_intent(false), "locked: close is refused")
	v.unlocked = true
	check(not v.accepts_intent(true), "unlocked: open is refused")
	check(not v.accepts_intent(false), "unlocked: close is refused")
	v.free()


func test_vault_apply_net_state() -> void:
	var v := make_door(true) as VaultDoor
	v.show_locked()
	check(v.message_visible(), "fixture: the locked label is shown")
	v.apply_net_state(false, false, false)
	check(v.is_locked() and v.message_visible(), "closed state leaves it locked and the label shown")
	check(v.collision_layer == Layers.WORLD and v.net_driven, "closed state still applies the base Door state")
	v.apply_net_state(false, true, false)
	check(not v.is_locked(), "target-open state unlocks it")
	check(not v.message_visible(), "target-open hides the locked label")
	v.free()
	var w := make_door(true) as VaultDoor
	w.show_locked()
	w.apply_net_state(true, false, false)
	check(not w.is_locked() and not w.message_visible(), "an open state alone unlocks it and hides the label")
	check(w.is_open and w.collision_layer == 0, "and applies the open collision")
	w.apply_net_state(false, false, false)
	check(not w.is_locked(), "a later closed state does not re-lock it")
	w.free()


func test_carries_key() -> void:
	var with_key := card_inv()
	var other := card_inv(&"battery")
	check(VaultDoor.carries_key([with_key]), "an inventory holding the card carries the key")
	check(VaultDoor.carries_key([other, with_key]), "the card in a later inventory (pouch) counts")
	check(VaultDoor.carries_key([null, with_key]), "null entries are skipped")
	check(not VaultDoor.carries_key([]), "an empty array carries no key")
	check(not VaultDoor.carries_key([null]), "only a null entry carries no key")
	check(not VaultDoor.carries_key([Inventory.new()]), "an empty inventory carries no key")
	check(not VaultDoor.carries_key([other]), "another item is not the key")
	check(not VaultDoor.carries_key([null, other, Inventory.new()]), "nulls, other items and empty inventories together: no key")


func test_vault_break_open() -> void:
	var v := make_door(true) as VaultDoor
	check(v.break_open() == false, "break_open returns false")
	check(not v.broken and not v.is_open and not v.target_open and v.is_locked(), "and leaves it unbroken, closed and locked")
	check(v.collision_layer == Layers.WORLD, "and still solid")
	var b: Brute = BRUTE_SCENE.instantiate()
	root.add_child(b)
	check(v.break_open(b) == false, "break_open by a brute returns false")
	check(not v.broken and not v.is_open and v.is_locked() and v.collision_layer == Layers.WORLD, "and the vault door is untouched")
	b.free()
	v.free()


func spawn_mob(at: Vector2) -> Mob:
	var m: Mob = MOB_SCENE.instantiate()
	root.add_child(m)
	m.global_position = at
	return m


func test_door_break_open() -> void:
	var d := make_door()
	d.global_position = Vector2(0, 0)
	var at := d.centre_global()
	var by := spawn_mob(at + Vector2(10, 0))
	var near := spawn_mob(at + Vector2(Door.HEAR_RADIUS - 10.0, 0))
	var far := spawn_mob(at + Vector2(Door.HEAR_RADIUS + 40.0, 0))
	var sink: Array = []
	Sfx.sink = sink
	check(d.break_open(by), "break_open returns true")
	check(d.broken and d.target_open and d.is_open, "sets broken, target_open and is_open")
	check(d.collision_layer == 0, "collision layer is 0")
	check(not d._occluder.visible, "the occluder is hidden")
	check(sink.size() == 2, "plays two sounds (impact_wall, door_open)")
	check(near.state == Mob.State.ALERT, "a mob within HEAR_RADIUS hears it")
	check(by.state == Mob.State.PATROL, "the breaker does not hear its own smash")
	check(far.state == Mob.State.PATROL, "a mob beyond HEAR_RADIUS does not hear it")
	near.state = Mob.State.PATROL # re-arm to catch a second alert
	sink.clear()
	check(d.break_open(by), "a second break_open returns true")
	check(sink.is_empty() and near.state == Mob.State.PATROL, "and plays no second sound or alert")
	d.toggle()
	check(d.target_open and d.is_open and sink.is_empty(), "toggle does nothing afterwards")
	d.target_open = false
	d.open()
	check(not d.target_open, "open does nothing afterwards")
	check(sink.is_empty(), "toggle and open play nothing")
	check(not d.accepts_intent(true) and not d.accepts_intent(false), "accepts_intent is false for both")
	Sfx.sink = null
	by.free()
	near.free()
	far.free()
	d.free()


func test_vault_net_state_never_broken() -> void:
	var v := make_door(true) as VaultDoor
	v.apply_net_state(true, true, true)
	check(not v.broken, "a smashed net state never breaks the vault door")
	check(v.unlocked, "and it is still unlocked")
	check(v.is_open and v.collision_layer == 0, "and still applies the open state")
	v.free()
	var c := make_door(true) as VaultDoor
	c.apply_net_state(false, false, true)
	check(not c.broken and not c.is_open and c.is_locked(), "a smashed flag on a closed vault door leaves it intact and locked")
	c.free()
