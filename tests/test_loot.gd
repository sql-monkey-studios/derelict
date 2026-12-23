extends SceneTree
## Headless loot tests (#5): crates, mob and player bodies, opening with E, the loot panel.
## Run: godot --headless --path . -s tests/test_loot.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const MOB_SCENE := preload("res://scenes/mob.tscn")
const TILE := 16
const GROUND := 66 # ground storey floor row (feet y = 1056)
const TMP_PROFILE := "user://test_loot_profile_tmp.json"

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_same_seed_gives_same_contents()
	await test_e_opens_the_nearest_container_in_range()
	await test_quick_move_respects_capacity()
	await test_walking_away_closes()
	await test_panel_blocks_firing()
	await test_esc_closes_the_panel_without_releasing_the_mouse()
	await test_open_and_close_play_the_lid_sound()
	await test_clicking_an_item_in_the_panel_quick_moves_it()
	await test_mob_death_leaves_a_lootable_body_with_a_gun()
	await test_player_death_drops_a_body_with_the_raid_inventory_not_the_pouch()
	await test_main_places_eight_crates_across_the_storeys()
	Sfx.sink = null
	print("loot tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


## "id x count @ pos" for every stack, in grid order: a comparable fingerprint of a grid.
func contents(inv: Inventory) -> Array:
	var out := []
	for s in inv.items():
		out.append("%s x%d @ %s%s" % [s.def.id, s.count, s.pos, " r" if s.rotated else ""])
	out.sort()
	return out


func frames(n: int) -> void:
	for i in n:
		await physics_frame


func feet_on(tile_x: int, floor_row: int) -> Vector2:
	return Vector2(tile_x * TILE + 8, floor_row * TILE)


## Real Level + Player + Looting (+ a HUD layer with a LootPanel, after the player like main.tscn's HUD).
func make_world(player_at: Vector2) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	player.inventory = Inventory.new(10, 6)
	root_node.add_child(player)
	var looting := Looting.new()
	looting.setup(player)
	root_node.add_child(looting)
	var hud := CanvasLayer.new()
	var panel := LootPanel.new()
	panel.setup(looting, player)
	hud.add_child(panel)
	root_node.add_child(hud)
	root.add_child(root_node)
	player.global_position = player_at
	MouseCapture.reset()
	return {"root": root_node, "level": level, "player": player, "looting": looting, "panel": panel}


func add_crate(w: Dictionary, at: Vector2, seed := 1) -> LootContainer:
	var c := LootContainer.crate(seed)
	w.root.add_child(c)
	c.global_position = at
	return c


func press(action: StringName) -> void:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = true
	Input.parse_input_event(e)
	Input.flush_buffered_events()
	var up := InputEventAction.new()
	up.action = action
	up.pressed = false
	Input.parse_input_event(up)
	Input.flush_buffered_events()


func teardown(w: Dictionary) -> void:
	Input.action_release("fire")
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	MouseCapture.reset()
	paused = false
	await frames(1)


# --- opening --------------------------------------------------------------------

func test_e_opens_the_nearest_container_in_range() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var far := add_crate(w, at + Vector2(30, 0))
	await frames(2)
	press(&"interact")
	await frames(1)
	check(lt.current == null, "E does nothing with the only container 30 px away")
	var mid := add_crate(w, at + Vector2(-20, 0))
	var near := add_crate(w, at + Vector2(10, 0))
	press(&"interact")
	await frames(1)
	check(lt.current == near, "E opens the nearest container within 24 px")
	check(lt.current != mid and lt.current != far, "only the nearest one opens")
	await teardown(w)


func test_quick_move_respects_capacity() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var p: Player = w.player
	var c := LootContainer.new()
	w.root.add_child(c)
	c.global_position = at
	var alloy := ItemStack.new(ItemRegistry.get_def(&"alien_alloy"))
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	c.inventory.auto_place(alloy)
	c.inventory.auto_place(rifle)
	c.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"alien_alloy"))) # 2x2 + 2x2 + 4x1: the 4x3 crate is full
	await frames(1)
	check(lt.try_open() and lt.current == c, "fixture: the crate is open")
	check(lt.transfer(alloy) and alloy.owner_inventory == p.inventory, "click moves an item from the container to the player")
	check(lt.transfer(alloy) and alloy.owner_inventory == c.inventory, "click moves it back into the container")
	# Fill the player's 10x6 grid with 1x2 scrap: no room for anything.
	for i in 30:
		p.inventory.auto_place(ItemStack.new(ItemRegistry.get_def(&"scrap")))
	check(p.inventory.find_fit(ItemStack.new(ItemRegistry.get_def(&"medkit"))).is_empty(), "fixture: the player's grid is full")
	check(not lt.transfer(rifle), "quick-move into a full grid fails")
	check(rifle.owner_inventory == c.inventory and c.inventory.items().size() == 3, "the item stays in the container")
	p.inventory.remove(p.inventory.items()[0])
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	check(p.inventory.auto_place(med), "fixture: the player holds a medkit")
	check(not lt.transfer(med) and med.owner_inventory == p.inventory, "quick-move into a full container fails and the item stays")
	await teardown(w)


func test_walking_away_closes() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var p: Player = w.player
	add_crate(w, at + Vector2(8, 0))
	await frames(1)
	check(lt.try_open(), "fixture: the crate is open")
	p.global_position = at + Vector2(-30, 0) # 38 px away
	await frames(2)
	check(lt.current != null, "still open within 40 px")
	p.global_position = at + Vector2(-40, 0) # 48 px away
	await frames(2)
	check(lt.current == null, "walking more than 40 px away closes it")
	await teardown(w)


# --- panel ----------------------------------------------------------------------

func test_panel_blocks_firing() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	add_crate(w, at + Vector2(8, 0))
	await frames(2)
	press(&"interact")
	await frames(1)
	check(lt.is_open() and panel.visible, "E opens the crate and shows the loot panel")
	var before := p.ammo
	Input.action_press("fire")
	await frames(10)
	check(p.ammo == before, "holding fire with the panel open fires nothing")
	Input.action_release("fire")
	await frames(1)
	press(&"interact")
	await frames(1)
	check(not lt.is_open() and not panel.visible, "E again closes the panel")
	Input.action_press("fire")
	await frames(10)
	check(p.ammo < before, "after closing, fire works again (control)")
	await teardown(w)


func test_esc_closes_the_panel_without_releasing_the_mouse() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	add_crate(w, at + Vector2(8, 0))
	await frames(2)
	check(lt.try_open() and MouseCapture.captured, "fixture: crate open, mouse captured")
	await frames(1)
	press(&"ui_cancel")
	await frames(1)
	check(not lt.is_open() and not panel.visible, "Esc closes the loot panel")
	check(MouseCapture.captured, "that Esc does not release the mouse")
	press(&"ui_cancel")
	await frames(1)
	check(not MouseCapture.captured, "the next Esc releases the mouse as usual (control)")
	await teardown(w)


func test_open_and_close_play_the_lid_sound() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	add_crate(w, at + Vector2(8, 0))
	await frames(1)
	var sink := []
	Sfx.sink = sink
	lt.try_open()
	lt.close()
	var lids := sink.filter(func(e: Dictionary) -> bool: return e.name == &"loot_open")
	check(lids.size() == 2, "opening and closing a container each play the lid sound (%d)" % lids.size())
	check(Sfx.stream(&"loot_open") != null, "the lid sound has a stream")
	Sfx.sink = null
	await teardown(w)


func click_at(pos: Vector2, shift := true) -> void: # #179: shift-click is the quick-move
	for pressed in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.shift_pressed = shift
		e.pressed = pressed
		e.position = pos
		e.global_position = pos
		root.push_input(e)


func test_clicking_an_item_in_the_panel_quick_moves_it() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var p: Player = w.player
	var panel: LootPanel = w.panel
	var c := LootContainer.new()
	w.root.add_child(c)
	c.global_position = at
	var med := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	c.inventory.place(med, Vector2i(2, 1))
	await frames(1)
	lt.try_open()
	await process_frame
	var before := p.ammo
	var cell := Vector2(2.5, 1.5) * LootPanel.CELL
	check(panel.stack_at(panel.grid_origin(0) + cell) == med, "fixture: the panel shows the medkit at its cell")
	click_at(panel.get_global_rect().position + panel.grid_origin(0) + cell)
	await frames(2)
	check(med.owner_inventory == p.inventory, "clicking the medkit in the container moves it to the player")
	check(p.ammo == before, "the click does not fire")
	click_at(panel.get_global_rect().position + panel.grid_origin(1) + (Vector2(med.pos) + Vector2(0.5, 0.5)) * LootPanel.CELL)
	await frames(2)
	check(med.owner_inventory == c.inventory, "clicking it in the player's grid moves it back")
	await teardown(w)


# --- bodies ---------------------------------------------------------------------

func test_mob_death_leaves_a_lootable_body_with_a_gun() -> void:
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var lt: Looting = w.looting
	var m: Mob = MOB_SCENE.instantiate()
	m.loot_seed = LootTable.seed_for(3, 100)
	w.root.add_child(m)
	m.global_position = at + Vector2(12, 0)
	m.patrol_speed = 0.0
	await frames(2)
	check(m.get_children().filter(func(n: Node) -> bool: return n is LootContainer).is_empty(), "a living mob is not lootable")
	m.take_damage(1000.0)
	var bodies := m.get_children().filter(func(n: Node) -> bool: return n is LootContainer)
	check(bodies.size() == 1, "a mob's death makes its body a loot container")
	if bodies.size() != 1:
		await teardown(w)
		return
	var body: LootContainer = bodies[0]
	var ids := body.inventory.items().map(func(s: ItemStack) -> StringName: return s.def.id)
	var guns := ids.filter(func(id: StringName) -> bool: return id in [&"pistol", &"smg", &"rifle"])
	check(body.kind == LootContainer.Kind.MOB_BODY, "it is a mob body")
	check(guns.size() == 1 and ids.has(&"ammo"), "the body holds one gun plus ammo (%s)" % [ids])
	await frames(2)
	check(lt.try_open() and lt.current == body, "E next to the body opens it")
	await teardown(w)


func test_player_death_drops_a_body_with_the_raid_inventory_not_the_pouch() -> void:
	Profile.save_path = TMP_PROFILE
	var profile := Profile.new()
	Profile.current = profile
	var at := feet_on(20, GROUND)
	var w := make_world(at)
	var p: Player = w.player
	var raid := Raid.new()
	raid.level_path = NodePath("../Level")
	raid.player_path = NodePath("../Player")
	w.root.add_child(raid)
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	var ammo := ItemStack.new(ItemRegistry.get_def(&"ammo"), 30)
	p.inventory.auto_place(rifle)
	p.inventory.auto_place(ammo)
	var kept := ItemStack.new(ItemRegistry.get_def(&"medkit"))
	profile.pouch.auto_place(kept)
	p.armor = ArmorSet.new()
	var plate := ItemStack.new(ItemRegistry.get_def(&"plate"))
	var boots := ItemStack.new(ItemRegistry.get_def(&"combat_boots"))
	p.armor.wear(plate)
	p.armor.wear(boots)
	await frames(2)
	p.take_damage(1000.0)
	var bodies := get_nodes_in_group(LootContainer.GROUP).filter(
		func(n: Node) -> bool: return (n as LootContainer).kind == LootContainer.Kind.PLAYER_BODY)
	check(bodies.size() == 1, "the player's death drops one player body")
	if bodies.size() == 1:
		var body: LootContainer = bodies[0]
		check(body.inventory.items().has(rifle) and body.inventory.items().has(ammo) and ammo.count == 30,
			"the body holds the raid inventory")
		check(not body.inventory.items().has(kept) and kept.owner_inventory == profile.pouch, "the secure pouch is not on the body")
		check(body.inventory.items().has(plate) and body.inventory.items().has(boots) and p.armor.pieces().is_empty(),
			"worn armor comes off into the body (#14)")
		check(body.global_position.distance_to(p.global_position) < 1.0, "the body lies where the player died")
		check(body.get_parent() == w.level, "the body stays in the level")
		check(body.is_in_group(FogOfWar.GROUP), "the body is a fog-hidden entity, like a mob")
	paused = false
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP_PROFILE))
	await teardown(w)


# --- level ----------------------------------------------------------------------

func test_main_places_eight_crates_across_the_storeys() -> void:
	var main: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	await frames(10)
	var level: Level = main.get_node("Level")
	check(level.crate_spawns.size() == 8, "the level has 8 crate spots (got %d)" % level.crate_spawns.size())
	var crates := get_nodes_in_group(LootContainer.GROUP).filter(
		func(n: Node) -> bool: return (n as LootContainer).kind == LootContainer.Kind.CRATE)
	check(crates.size() == 8 + level.vault_crate_spawns.size(), "main places 8 crates plus the vault's 2-3 (got %d)" % crates.size())
	var storeys := {}
	var on_floor := true
	var filled := true
	for n in crates:
		var c := n as LootContainer
		var below := c.global_position + Vector2(0, 4)
		var cell := level.local_to_map(level.to_local(below))
		on_floor = on_floor and level.get_cell_source_id(cell) != -1 \
			and level.get_cell_source_id(level.local_to_map(level.to_local(c.global_position + Vector2(0, -8)))) == -1
		storeys[int(c.global_position.y - 1) / (RoomChunk.H * TILE)] = true # main builds the assembled map (#35)
		filled = filled and not c.inventory.items().is_empty()
		check(not c.is_in_group(FogOfWar.GROUP), "a crate is a world feature, not a fog-hidden entity")
	check(on_floor, "every crate stands on a floor tile in open air")
	check(storeys.size() == Level.H / RoomChunk.H, "crates are spread over all %d floors (got %d)" % [Level.H / RoomChunk.H, storeys.size()])
	check(filled, "every crate is filled at raid start")
	var hud: Node = main.get_node("HUD")
	check(hud.get_children().any(func(n: Node) -> bool: return n is LootPanel), "the HUD has a loot panel")
	main.queue_free()
	await frames(2)


# --- loot table -----------------------------------------------------------------

func test_same_seed_gives_same_contents() -> void:
	var a := LootContainer.crate(LootTable.seed_for(7, 3))
	var b := LootContainer.crate(LootTable.seed_for(7, 3))
	check(a.inventory.width == 4 and a.inventory.height == 3, "a crate has a 4x3 grid")
	check(not a.inventory.items().is_empty(), "a crate is filled at creation (%s)" % [contents(a.inventory)])
	check(contents(a.inventory) == contents(b.inventory), "the same seed gives the same contents")
	var differs := false
	for i in range(4, 12):
		var other := LootContainer.crate(LootTable.seed_for(7, i))
		if contents(other.inventory) != contents(a.inventory):
			differs = true
		other.free()
	check(differs, "other container indices give other contents")
	var allowed := [&"ammo", &"medkit", &"bandage", &"scrap", &"alien_alloy", &"frag", &"pistol", &"smg", &"rifle",
		&"cap", &"helmet", &"vest", &"plate", &"pants", &"greaves", &"runners", &"combat_boots", # armor (#14)
		&"battery", &"bp_ammo_cache", &"bp_medkit_assembly", # flashlight battery (#143), common blueprints (#378)
		&"ext_mag", &"scope", &"suppressor"] # weapon attachments (#380)
	var ok := true
	for i in 40:
		var c := LootContainer.crate(LootTable.seed_for(1, i))
		for s in c.inventory.items():
			ok = ok and allowed.has(s.def.id) and s.is_valid()
		c.free()
	check(ok, "crates only hold ammo, medkits, bandages, scrap, alien alloy, frags, guns, armor and batteries")
	a.free()
	b.free()
