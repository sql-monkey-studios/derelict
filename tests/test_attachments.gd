extends SceneTree
## Headless tests for weapon attachments (#380). Run: godot --headless --path . -s tests/test_attachments.gd
## Slot rules, each attachment's stat effects, attachments staying on the gun through stash moves, drops, death and
## looting, the 3 s raid swap that blocks firing, no durability, and where attachments come from. The swap is stepped
## with Player.step_combat / _update_attach (a tick seam), never real-time waits. Saves go to a temp path, removed at
## the end. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const SCAV_SCENE := preload("res://scenes/scavenger.tscn")
const TMP := "user://test_attachments_tmp.json"
const T := Level.TILE
const GROUND := 66
const DT := 0.1

var _failures := 0
var _checks := 0
var _bullets: Array[Projectile] = []


func _initialize() -> void:
	Profile.save_path = TMP
	_cleanup()
	MouseCapture.captured = true
	await process_frame
	test_slot_rules()
	test_profile_attach_and_detach()
	test_full_mag_detach_mints_no_ammo()
	test_effective_stats()
	await test_player_stats_follow_the_mount()
	await test_suppressor_hearing()
	await test_suppressed_shot_damage_and_sound()
	await test_scope_reach()
	test_save_round_trip_and_old_saves()
	test_stash_moves_and_extract()
	await test_drop_and_pick_up()
	await test_death_and_looting()
	await test_swap_timing()
	await test_swap_blocks_firing()
	await test_swap_cancels()
	await test_swap_jump_grace()
	await test_swap_busy_rules()
	await test_replace_and_remove_in_a_raid()
	await test_swap_pins_the_attachment_source()
	await test_attach_intent()
	await test_no_durability()
	test_trader_and_blueprints()
	test_loot_rolls()
	test_sell_and_salvage_a_fitted_gun()
	await test_bag_boxes_follow_the_gun_in_focus()
	await test_bag_gestures_start_the_raid_swap()
	await test_stash_gestures_are_instant()
	await test_fitted_gun_sell_and_salvage_show_combined_value()
	await test_trader_rows_fit_the_screen()
	_cleanup()
	Profile.current = null
	Sfx.sink = null
	print("attachments tests: %d checks, %d failed" % [_checks, _failures])
	Input.flush_buffered_events()
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func _cleanup() -> void:
	if FileAccess.file_exists(TMP):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TMP))


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


func def(id: StringName) -> ItemDef:
	return ItemRegistry.get_def(id)


## How many of attachment `id` exist across these grids: loose stacks plus mounted on any gun in them.
func world_count(id: StringName, grids: Array) -> int:
	var n := 0
	for inv: Inventory in grids:
		if inv == null:
			continue
		for s in inv.items():
			if s.def.id == id:
				n += s.count
			for d: ItemDef in s.attachments.values():
				n += 1 if d.id == id else 0
	return n


func frames(n: int) -> void:
	for i in n:
		await physics_frame


# --- a raid player -------------------------------------------------------------------------------------------------

## A Player that never samples Input itself (physics off), a 10x6 bag and armor; bullets it fires land in _bullets.
func make_world(guns: Array = [&"smg"]) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var p: Player = PLAYER_SCENE.instantiate()
	p.level_path = NodePath("../Level")
	root_node.add_child(p)
	root.add_child(root_node)
	p.set_physics_process(false)
	p.global_position = Vector2(6 * T + 8, GROUND * T)
	p.inventory = Inventory.new(10, 6)
	p.armor = ArmorSet.new()
	var stacks := {}
	for id: StringName in guns:
		stacks[id] = stack(id)
		p.inventory.auto_place(stacks[id])
	p.inventory.auto_place(stack(&"ammo", 60))
	p.equip(guns.map(func(id: StringName) -> GunDef: return GunRegistry.get_def(id)))
	p.inventory.changed.connect(func() -> void: p.sync_guns(Main.carried_guns(p.inventory))) # as Main wires it
	var w := {"root": root_node, "player": p, "guns": stacks, "shots": [0]}
	p.shot_fired.connect(func(_d: Vector2) -> void: w.shots[0] += 1)
	_bullets.clear()
	root_node.child_entered_tree.connect(func(n: Node) -> void:
		if n is Projectile:
			_bullets.append(n))
	await physics_frame
	return w


func teardown(w: Dictionary) -> void:
	for a in ["fire", "jump", "move_up"]:
		Input.action_release(a)
	var r: Node = w.root
	if r.get_parent() != null:
		r.get_parent().remove_child(r)
	r.free()
	Sfx.sink = null
	await process_frame


func frame(buttons: int) -> NetInput:
	var f := NetInput.new()
	f.buttons = buttons
	return f


## Steps the player's combat `secs` seconds in DT ticks on `f` (default: no buttons).
func tick(p: Player, secs: float, f: NetInput = null) -> void:
	for i in roundi(secs / DT):
		p.step_combat(f if f != null else frame(0), DT)


# --- AC1: slot rules -------------------------------------------------------------------------------------------------

func test_slot_rules() -> void:
	var pistol := stack(&"pistol")
	var smg := stack(&"smg")
	var rifle := stack(&"rifle")
	check(Attachments.slots_for(def(&"pistol")) == [Attachments.MUZZLE, Attachments.MAG], "a pistol has muzzle and magazine slots only")
	for g in [smg, rifle]:
		check(Attachments.slots_for(g.def) == [Attachments.MUZZLE, Attachments.OPTIC, Attachments.MAG], "%s has all three slots" % g.def.id)
	check(not Attachments.fits(pistol, def(&"scope"), Attachments.OPTIC), "a pistol can't take an optic")
	check(Attachments.fits(pistol, def(&"suppressor"), Attachments.MUZZLE) and Attachments.fits(pistol, def(&"ext_mag"), Attachments.MAG),
			"a pistol takes a suppressor and an extended mag")
	for g in [smg, rifle]:
		check(Attachments.fits(g, def(&"scope"), Attachments.OPTIC) and Attachments.fits(g, def(&"suppressor"), Attachments.MUZZLE)
				and Attachments.fits(g, def(&"ext_mag"), Attachments.MAG), "%s takes all three attachments" % g.def.id)
	var own := {&"suppressor": Attachments.MUZZLE, &"scope": Attachments.OPTIC, &"ext_mag": Attachments.MAG}
	for id: StringName in own:
		check(def(id).attach_slot == own[id], "%s is made for the %s slot" % [id, own[id]])
		for slot in Attachments.SLOTS:
			if slot != own[id]:
				check(not Attachments.fits(rifle, def(id), slot), "the %s slot rejects a %s" % [slot, id])
	check(not Attachments.fits(stack(&"ammo"), def(&"scope"), Attachments.OPTIC), "ammo has no slots")
	check(not Attachments.fits(rifle, def(&"ammo"), Attachments.MAG), "ammo is no attachment")
	var bag := Inventory.new(4, 4)
	bag.auto_place(pistol)
	var scope := stack(&"scope")
	bag.auto_place(scope)
	check(Attachments.attach(pistol, scope, Attachments.OPTIC, bag) == Attachments.NOT_ATTACHABLE, "mounting a scope on a pistol is refused")
	check(pistol.attachments.is_empty() and scope.owner_inventory == bag, "and nothing changed")


func test_profile_attach_and_detach() -> void:
	var p := Profile.new()
	var pistol := stack(&"pistol")
	var rifle := stack(&"rifle")
	var scope := stack(&"scope")
	p.stash.auto_place(pistol)
	p.loadout.auto_place(rifle)
	p.stash.auto_place(scope)
	check(not p.attach(pistol, scope), "Profile.attach refuses a scope on a pistol")
	check(pistol.attachments.is_empty() and scope.owner_inventory == p.stash, "the refused mount changed nothing")
	check(p.attach(rifle, scope), "a scope mounts on a rifle in the loadout from the stash, instantly")
	check(Attachments.mounted(rifle, Attachments.OPTIC) == def(&"scope") and scope.owner_inventory == null,
			"the scope is on the rifle and in no grid")
	check(Profile.load_profile().loadout.items()[0].attachments.get(Attachments.OPTIC) == def(&"scope"), "and the mount is saved")
	var second := stack(&"scope")
	p.pouch.auto_place(second)
	check(p.attach(rifle, second), "a second scope replaces the first")
	check(p.pouch.count_of(&"scope") == 1 and world_count(&"scope", [p.stash, p.loadout, p.pouch]) == 2,
			"the replaced scope comes off into the grid the new one left (the pouch); two scopes, no copy")
	check(p.detach(rifle, Attachments.OPTIC), "Profile.detach takes it off")
	check(rifle.attachments.is_empty() and p.loadout.count_of(&"scope") == 1, "it goes to the gun's own grid")
	check(not p.detach(rifle, Attachments.OPTIC), "removing from an empty slot is refused")
	var mirror := Profile.new()
	mirror.read_only = true
	var g := stack(&"smg")
	var s := stack(&"suppressor")
	mirror.stash.auto_place(g)
	mirror.stash.auto_place(s)
	check(not mirror.attach(g, s) and g.attachments.is_empty(), "a client mirror never mounts")
	var loose := stack(&"smg")
	check(not p.attach(loose, stack(&"suppressor")), "a gun outside the profile's grids is refused")


## A gun's magazine count is not saved, so every gun loads reading "full" (-1). Removing an extended mag from such a gun
## spills no "spare" rounds: they might never have existed, and remount, save, reload, remove would mint 15 SMG rounds
## a cycle. The gun stays full, of the smaller magazine.
func test_full_mag_detach_mints_no_ammo() -> void:
	var p := Profile.new()
	var smg := stack(&"smg")
	p.loadout.auto_place(smg)
	p.loadout.auto_place(stack(&"ext_mag"))
	for cycle in 2:
		var ext: ItemStack = p.loadout.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"ext_mag")[0]
		check(p.attach(smg, ext), "[cycle %d] fixture: the extended mag mounts through Profile.attach" % cycle)
		p = Profile.from_dict(JSON.parse_string(JSON.stringify(p.to_dict()))) # a save and a reload
		smg = p.loadout.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"smg")[0]
		check(smg.mag == -1 and Attachments.key(smg) == "ext_mag", "[cycle %d] fixture: reloaded, the fitted SMG reads full (-1)" % cycle)
		check(p.detach(smg, Attachments.MAG), "[cycle %d] the extended mag comes off" % cycle)
		var ammo := p.stash.count_of(&"ammo") + p.loadout.count_of(&"ammo") + p.pouch.count_of(&"ammo")
		check(ammo == 0, "[cycle %d] no ammo appears from a magazine that only read full (%d rounds)" % [cycle, ammo])
		check(smg.mag == -1 and smg.attachments.is_empty() and p.loadout.count_of(&"ext_mag") == 1,
				"[cycle %d] the SMG still reads full (of its 30-round magazine) and the extended mag is loose" % cycle)


# --- AC2: stat effects -----------------------------------------------------------------------------------------------

func with(gun_id: StringName, ids: Array) -> ItemStack:
	var s := stack(gun_id)
	for id: StringName in ids:
		s.attachments[def(id).attach_slot] = def(id)
	return s


func test_effective_stats() -> void:
	var mags := {&"pistol": 18, &"smg": 45, &"rifle": 8}
	for id: StringName in mags:
		var base := GunRegistry.get_def(id)
		var bare := Attachments.effective(base, stack(id))
		check(bare != base and bare.magazine_size == base.magazine_size and bare.damage == base.damage, "%s bare: a copy, unchanged" % id)
		var ext := Attachments.effective(base, with(id, [&"ext_mag"]))
		check(ext.magazine_size == mags[id], "%s with an extended mag holds %d (x1.5 rounded up), got %d" % [id, mags[id], ext.magazine_size])
		check(is_equal_approx(ext.reload_time, base.reload_time * 1.15), "%s with an extended mag reloads x1.15 slower (%.3f s)" % [id, ext.reload_time])
		var sup := Attachments.effective(base, with(id, [&"suppressor"]))
		check(is_equal_approx(sup.damage, base.damage * 0.9), "%s suppressed deals x0.9 damage (%.2f)" % [id, sup.damage])
		check(sup.magazine_size == base.magazine_size, "%s: a suppressor leaves the magazine alone" % id)
	check(GunRegistry.get_def(&"smg").magazine_size == 30, "the registry's own def is never modified")
	var scoped := Attachments.effective(GunRegistry.get_def(&"rifle"), with(&"rifle", [&"scope"]))
	check(scoped.damage == 55.0 and scoped.magazine_size == 5, "a scope changes no gun number (it is reach)")
	check(Attachments.noise_mult(with(&"smg", [&"suppressor"])) == 0.5 and Attachments.noise_mult(stack(&"smg")) == 1.0,
			"mobs hear a suppressed shot at x0.5 range")
	check(Attachments.shot_db(with(&"smg", [&"suppressor"])) == -8.0 and Attachments.shot_db(stack(&"smg")) == 0.0,
			"the shooter's own suppressed shot plays 8 dB quieter")


func test_player_stats_follow_the_mount() -> void:
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	var ext := stack(&"ext_mag")
	p.inventory.auto_place(ext)
	check(p.gun.magazine_size == 30 and p.ammo == 30, "fixture: a bare SMG, 30 rounds")
	check(p.start_attach(smg, ext, Attachments.MAG), "the swap starts")
	tick(p, 3.0)
	check(p.gun.magazine_size == 45, "the SMG in hand now holds 45 (%d)" % p.gun.magazine_size)
	check(p.ammo == 30, "the magazine kept its 30 rounds: a bigger magazine never fills itself (%d)" % p.ammo)
	check(is_equal_approx(p.gun.reload_time, 1.2 * 1.15), "and reloads x1.15 slower")
	await teardown(w)
	var w2 := await make_world([])
	var p2: Player = w2.player
	var fitted := with(&"rifle", [&"ext_mag"])
	p2.inventory.auto_place(fitted)
	p2.equip([GunRegistry.get_def(&"rifle")])
	check(p2.gun.magazine_size == 8 and p2.ammo == 8, "a fitted rifle brought into the raid starts with 8 of 8")
	await teardown(w2)


## A scavenger hears gunfire at 480 px; a suppressor halves that to 240. Behind a wall (hearing only): bare, one 300 px
## away hears; suppressed, one 300 px away does not but one 200 px away (inside the halved range) does, so the
## suppressed shot is heard at x0.5 range, not never.
func test_suppressor_hearing() -> void:
	for c: Array in [[false, 300.0, true], [true, 300.0, false], [true, 200.0, true]]:
		var suppressed: bool = c[0]
		var dist: float = c[1]
		var hears: bool = c[2]
		var root_node := Node2D.new()
		var level := Level.fixed()
		level.name = "Level"
		root_node.add_child(level)
		var p: Player = PLAYER_SCENE.instantiate()
		p.level_path = NodePath("../Level")
		root_node.add_child(p)
		root.add_child(root_node)
		var feet := Vector2(60 * T + 8, GROUND * T)
		p.global_position = feet
		p.inventory = Inventory.new(10, 6)
		var smg := with(&"smg", [&"suppressor"] if suppressed else [])
		p.inventory.auto_place(smg)
		p.equip([GunRegistry.get_def(&"smg")])
		for y in range(46, 66): # a wall between them: hearing only, no sight (as test_scav's solid_tiles)
			level.set_cell(Vector2i(70, y), 0, Level.T_SOLID)
		await frames(3)
		var s: Scavenger = SCAV_SCENE.instantiate()
		s.gun_id = &"pistol"
		root_node.add_child(s)
		s.global_position = feet + Vector2(dist, 0) # past the wall at x 1120..1136 either way
		s.target = p
		s.patrol_speed = 0.0
		s.facing = 1.0
		await frames(3)
		var label := "%s, %d px" % ["suppressed" if suppressed else "bare", dist]
		check(s.state == Mob.State.PATROL, "[%s] fixture: the scavenger has not noticed" % label)
		p.shot_fired.emit(Vector2.RIGHT)
		if hears:
			check(s.state == Mob.State.ALERT, "[%s] the scavenger hears the shot (heard range %d)" % [label, 240 if suppressed else 480])
		else:
			check(s.state == Mob.State.PATROL, "[%s] the scavenger does not hear the shot (heard range 240)" % label)
		root_node.get_parent().remove_child(root_node)
		root_node.free()
		await process_frame


func test_suppressed_shot_damage_and_sound() -> void:
	for suppressed in [false, true]:
		var w := await make_world([])
		var p: Player = w.player
		var pistol := with(&"pistol", [&"suppressor"] if suppressed else [])
		p.inventory.auto_place(pistol)
		p.equip([GunRegistry.get_def(&"pistol")])
		Sfx.sink = []
		p.step_combat(frame(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED), DT)
		var shots: Array = (Sfx.sink as Array).filter(func(e: Dictionary) -> bool: return e.name == &"shot")
		var label := "suppressed" if suppressed else "bare"
		check(_bullets.size() == 1, "[%s] one bullet fired" % label)
		if _bullets.size() == 1:
			var want := 18.0 * (0.9 if suppressed else 1.0)
			check(is_equal_approx(_bullets[0].damage, want), "[%s] the bullet deals %.1f (%.1f)" % [label, want, _bullets[0].damage])
		check(shots.size() == 1 and is_equal_approx(shots[0].volume_db, -8.0 if suppressed else 0.0),
				"[%s] the shot sound plays at %s dB" % [label, "-8" if suppressed else "0"])
		await teardown(w)


func test_scope_reach() -> void:
	var w := await make_world([])
	var p: Player = w.player
	var rifle := stack(&"rifle")
	p.inventory.auto_place(rifle)
	p.equip([GunRegistry.get_def(&"rifle")])
	var cam := GameCamera.new()
	p.name = "Player"
	cam.target_path = NodePath("../Player")
	(w.root as Node).add_child(cam)
	var far := Vector2(2000, 0)
	check(p.look_ahead_cap() == 80.0 and cam.lead(far).length() == 80.0, "unscoped, the camera leads at most 80 px")
	check(p.pad_aim_radius() == Player.PAD_AIM_RADIUS, "unscoped, the stick aim point sits 80 px out")
	var scope := stack(&"scope")
	p.inventory.auto_place(scope)
	p.start_attach(rifle, scope, Attachments.OPTIC)
	tick(p, 3.0)
	check(Attachments.mounted(rifle, Attachments.OPTIC) != null, "the scope is mounted")
	check(p.look_ahead_cap() == 160.0 and is_equal_approx(cam.lead(far).length(), 160.0), "scoped, the camera leads up to 160 px (%.0f)" % cam.lead(far).length())
	check(is_equal_approx(cam.lead(Vector2(100, 0)).x, 40.0), "scoped, it leads 0.40 of the cursor offset (%.1f of 100)" % cam.lead(Vector2(100, 0)).x)
	check(p.pad_aim_radius() == 140.0, "scoped, the stick aim point sits 140 px out")
	check(GameCamera.VERTICAL_LIMIT_MARGIN >= 24 + 160, "the camera's vertical margin covers the scoped lead")
	var bare_cam := GameCamera.new()
	check(Player.LOOK_AHEAD_CAP == NetServer.LOOK_AHEAD and Player.LOOK_AHEAD_CAP == bare_cam.max_look_ahead
			and Player.LOOK_AHEAD_FACTOR == bare_cam.look_ahead,
			"the unscoped lead base agrees: Player.LOOK_AHEAD_CAP == NetServer.LOOK_AHEAD == GameCamera's default cap, and LOOK_AHEAD_FACTOR == its default fraction")
	bare_cam.free()
	var effect: String = Attachments.entry(&"scope").effect
	check(effect.contains("160 px") and effect.contains("140 px"), "the scope's tooltip names both reaches (%s)" % effect)
	await teardown(w)


# --- AC3: persistence ------------------------------------------------------------------------------------------------

func test_save_round_trip_and_old_saves() -> void:
	var p := Profile.new()
	var rifle := with(&"rifle", [&"scope", &"ext_mag"])
	p.stash.auto_place(rifle)
	p.stash.auto_place(stack(&"suppressor"))
	var d := p.to_dict()
	var rows: Array = d.stash
	var gun_row: Dictionary = rows.filter(func(r: Dictionary) -> bool: return r.id == "rifle")[0]
	check(gun_row.get("att") == ["scope", "ext_mag"], "the gun row saves its attachments in slot order (%s)" % [gun_row.get("att")])
	var att_row: Dictionary = rows.filter(func(r: Dictionary) -> bool: return r.id == "suppressor")[0]
	check(not att_row.has("att") and not att_row.has("dur"), "a loose attachment's row has no att and no dur")
	var q := Profile.from_dict(JSON.parse_string(JSON.stringify(d)))
	var back: ItemStack = q.stash.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"rifle")[0]
	check(Attachments.key(back) == "scope,ext_mag", "loaded: the rifle keeps its scope and extended mag (%s)" % Attachments.key(back))
	check(world_count(&"scope", [q.stash]) == 1 and world_count(&"suppressor", [q.stash]) == 1, "loaded: one of each, no copy")
	check(int(d.version) == Profile.VERSION and Profile.VERSION == 3, "no profile version bump")
	var old := {"version": 3, "stash": [{"id": "smg", "count": 1, "x": 0, "y": 0, "rot": false}], "loadout": [], "pouch": []}
	var o := Profile.from_dict(old)
	check(o != null and o.stash.items().size() == 1 and o.stash.items()[0].attachments.is_empty(), "an older save (no att) loads its gun bare")
	var junk := {"version": 3, "loadout": [], "pouch": [], "stash": [
			{"id": "pistol", "count": 1, "x": 0, "y": 0, "rot": false, "att": ["scope", "gone", "suppressor", "suppressor", 5, "ammo"]},
			{"id": "smg", "count": 1, "x": 2, "y": 0, "rot": false, "att": "scope"}]}
	var j := Profile.from_dict(junk)
	check(j != null, "a save with bad att still loads")
	var jp: ItemStack = j.stash.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"pistol")[0]
	var js: ItemStack = j.stash.items().filter(func(s: ItemStack) -> bool: return s.def.id == &"smg")[0]
	check(Attachments.key(jp) == "suppressor", "only the good id is kept: no optic on a pistol, no unknown id, no repeat (%s)" % Attachments.key(jp))
	check(js.attachments.is_empty(), "an att that is not a list is ignored")


func test_stash_moves_and_extract() -> void:
	var p := Profile.new()
	var smg := with(&"smg", [&"suppressor", &"scope"])
	p.stash.auto_place(smg)
	check(p.quick_move(smg) and smg.owner_inventory == p.loadout, "the fitted SMG quick-moves to the loadout")
	check(Attachments.key(smg) == "suppressor,scope", "with its attachments")
	check(p.quick_move(smg) and smg.owner_inventory == p.stash and Attachments.key(smg) == "suppressor,scope", "and back to the stash with them")
	p.loadout.auto_place(smg)
	var raid_bag := p.loadout
	p.apply_extract(raid_bag)
	check(smg.owner_inventory == p.stash and Attachments.key(smg) == "suppressor,scope", "an extract brings it home fitted")
	check(is_equal_approx(smg.total_weight(), 2.0 + 0.4 + 0.3), "a fitted gun weighs its attachments too (%.2f kg)" % smg.total_weight())
	var bag := Inventory.new(10, 6)
	bag.auto_place(smg)
	check(Profile.bag_value(bag) == 450 + 350 + 250, "extract XP counts the mounted value (bag value %d)" % Profile.bag_value(bag))


func test_drop_and_pick_up() -> void:
	var w := await make_world([])
	var p: Player = w.player
	var looting := Looting.new()
	looting.setup(p)
	looting.pouch = Inventory.secure_pouch(2, 2)
	looting.hold = StackCursor.new()
	(w.root as Node).add_child(looting)
	var rifle := with(&"rifle", [&"scope"])
	p.inventory.auto_place(rifle)
	looting.open_bag()
	var pile := looting.drop(rifle)
	check(pile != null and pile.inventory.items().has(rifle), "a fitted rifle drops to a pile")
	check(Attachments.key(rifle) == "scope" and world_count(&"scope", [p.inventory, pile.inventory]) == 1, "the scope stays on it on the floor")
	looting.close_bag()
	await frames(1)
	check(looting.try_open() and looting.current == pile, "the pile opens")
	check(looting.transfer(rifle) and rifle.owner_inventory == p.inventory, "picking it back up")
	check(Attachments.key(rifle) == "scope" and world_count(&"scope", [p.inventory, pile.inventory]) == 1, "still one scope, still on the rifle")
	await teardown(w)


func test_death_and_looting() -> void:
	var w := await make_world([])
	var p: Player = w.player
	var smg := with(&"smg", [&"suppressor", &"ext_mag"])
	p.inventory.auto_place(smg)
	var looter: Player = PLAYER_SCENE.instantiate()
	looter.level_path = NodePath("../Level")
	(w.root as Node).add_child(looter)
	looter.set_physics_process(false)
	looter.global_position = p.global_position + Vector2(8, 0)
	looter.inventory = Inventory.new(10, 6)
	var looting := Looting.new()
	looting.setup(looter)
	looting.hold = StackCursor.new()
	(w.root as Node).add_child(looting)
	var body := LootContainer.player_body(p.inventory) # what a death leaves (the armor is stripped separately)
	(w.root as Node).add_child(body)
	body.global_position = p.global_position
	check(body.inventory.items().has(smg) and Attachments.key(smg) == "suppressor,ext_mag", "the body holds the gun with its attachments")
	await frames(1)
	check(looting.try_open() and looting.current == body, "the looter opens the body")
	check(looting.transfer(smg) and smg.owner_inventory == looter.inventory, "and takes the gun")
	check(Attachments.key(smg) == "suppressor,ext_mag", "the looter gets the gun with its attachments")
	check(world_count(&"suppressor", [p.inventory, body.inventory, looter.inventory]) == 1
			and world_count(&"ext_mag", [p.inventory, body.inventory, looter.inventory]) == 1, "one of each in the world, never duplicated")
	await teardown(w)


# --- AC4: the swap ---------------------------------------------------------------------------------------------------

func test_swap_timing() -> void:
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	var sup := stack(&"suppressor")
	p.inventory.auto_place(sup)
	var speed := p.max_run_speed()
	check(p.start_attach(smg, sup, Attachments.MUZZLE), "a swap starts from the bag")
	check(p.attaching, "attaching")
	check(is_equal_approx(p.max_run_speed(), speed), "no movement penalty while attaching")
	tick(p, 2.9)
	check(p.attaching and smg.attachments.is_empty() and sup.owner_inventory == p.inventory, "at 2.9 s nothing has changed")
	check(p.attach_progress > 0.9 and p.attach_progress < 1.0, "the progress reads ~0.97 (%.2f)" % p.attach_progress)
	tick(p, 0.1)
	check(not p.attaching, "done at 3.0 s")
	check(Attachments.mounted(smg, Attachments.MUZZLE) == def(&"suppressor") and sup.owner_inventory == null, "the suppressor is mounted at 3.0 s")
	check(Player.ATTACH_TIME == 3.0, "a swap takes 3 s")
	await teardown(w)


func test_swap_blocks_firing() -> void:
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	var sup := stack(&"suppressor")
	p.inventory.auto_place(sup)
	var held := frame(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED)
	p.start_attach(smg, sup, Attachments.MUZZLE, held) # the click that started it still holds fire
	var fire := frame(NetInput.FIRE_HELD)
	for i in 29:
		p.step_combat(fire, DT)
	check(p.attaching, "fire held from before the start does not cancel the swap")
	check(w.shots[0] == 0 and _bullets.is_empty(), "fire held for the whole swap fires no projectile (%d shots)" % w.shots[0])
	check(p.ammo == 30, "and spends no round")
	p.step_combat(fire, DT)
	check(not p.attaching and Attachments.mounted(smg, Attachments.MUZZLE) != null, "the swap completes with fire held throughout")
	await teardown(w)


func test_swap_cancels() -> void:
	var cases := {"a fresh fire press": NetInput.FIRE_HELD | NetInput.FIRE_PRESSED, "a jump": NetInput.JUMP_PRESSED,
			"an up press": NetInput.UP_PRESSED}
	for label: String in cases:
		var w := await make_world([&"smg"])
		var p: Player = w.player
		var smg: ItemStack = w.guns[&"smg"]
		var sup := stack(&"suppressor")
		p.inventory.auto_place(sup)
		p.start_attach(smg, sup, Attachments.MUZZLE, frame(0))
		tick(p, 1.0)
		p.step_combat(frame(cases[label]), DT)
		check(not p.attaching and p.attach_progress == 0.0, "%s cancels the swap" % label)
		tick(p, 3.0)
		check(smg.attachments.is_empty() and sup.owner_inventory == p.inventory, "%s: nothing changed" % label)
		if label == "a fresh fire press":
			check(w.shots[0] >= 1, "the fresh press fires the gun normally (%d shots)" % w.shots[0])
		await teardown(w)
	for lethal in [false, true]:
		var w := await make_world([&"smg"])
		var p: Player = w.player
		var smg: ItemStack = w.guns[&"smg"]
		var sup := stack(&"suppressor")
		p.inventory.auto_place(sup)
		p.start_attach(smg, sup, Attachments.MUZZLE, frame(0))
		tick(p, 1.0)
		p.take_damage(500.0 if lethal else 5.0)
		var label := "death" if lethal else "damage"
		check(not p.attaching, "%s cancels the swap" % label)
		tick(p, 3.0)
		check(smg.attachments.is_empty() and sup.owner_inventory == p.inventory and world_count(&"suppressor", [p.inventory]) == 1,
				"%s: the suppressor stays in the bag, nothing duplicated" % label)
		if lethal:
			check(not p.start_attach(smg, sup, Attachments.MUZZLE), "a dead player can't start a swap")
		await teardown(w)


## Pad A starts a swap and is also jump; online its jump can reach the server a tick or two after the ATTACH. So a jump
## or up press in the first ATTACH_JUMP_GRACE (0.15 s) never cancels, one after it does, and a fresh fire press cancels
## at once.
func test_swap_jump_grace() -> void:
	check(Player.ATTACH_JUMP_GRACE == 0.15, "the jump grace is 0.15 s")
	var tick_60 := 1.0 / 60.0
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	var sup := stack(&"suppressor")
	p.inventory.auto_place(sup)
	p.start_attach(smg, sup, Attachments.MUZZLE, frame(0))
	p.step_combat(frame(NetInput.JUMP_PRESSED), tick_60)
	p.step_combat(frame(NetInput.JUMP_PRESSED), tick_60)
	p.step_combat(frame(NetInput.UP_PRESSED), tick_60)
	check(p.attaching, "a jump on the first two server ticks and an up press on the third do not cancel the swap")
	tick(p, 0.2)
	p.step_combat(frame(NetInput.JUMP_PRESSED), tick_60)
	check(not p.attaching and smg.attachments.is_empty(), "a jump after the grace cancels it")
	p.start_attach(smg, sup, Attachments.MUZZLE, frame(0))
	p.step_combat(frame(NetInput.FIRE_HELD | NetInput.FIRE_PRESSED), tick_60)
	check(not p.attaching, "a fresh fire press on the first tick still cancels at once")
	tick(p, 3.0)
	check(smg.attachments.is_empty() and sup.owner_inventory == p.inventory, "nothing changed")
	await teardown(w)


func test_swap_busy_rules() -> void:
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	var sup := stack(&"suppressor")
	var ext := stack(&"ext_mag")
	p.inventory.auto_place(sup)
	p.inventory.auto_place(ext)
	p.inventory.auto_place(stack(&"bandage"))
	p.inventory.auto_place(stack(&"frag"))
	var vest := stack(&"vest")
	p.inventory.auto_place(vest)
	p.hp = 50.0
	check(p.start_attach(smg, sup, Attachments.MUZZLE, frame(0)), "fixture: a swap runs")
	check(not p.start_attach(smg, ext, Attachments.MAG), "a second swap can't start during one")
	check(not p.start_med(), "no med during a swap")
	check(not p.start_equip(vest), "no armor equip during a swap")
	check(p.throw_grenade() == null and p.inventory.count_of(&"frag") == 1, "no throw during a swap")
	p.ammo = 10
	p.step_combat(frame(NetInput.RELOAD_PRESSED), DT)
	check(not p.reloading and p.ammo == 10, "no reload start during a swap")
	p.cancel_attach()
	p.ammo = 10
	p.step_combat(frame(NetInput.RELOAD_PRESSED), DT)
	check(p.reloading, "fixture: a reload runs")
	check(not p.start_attach(smg, sup, Attachments.MUZZLE), "no swap during a reload")
	tick(p, 2.0)
	check(not p.reloading, "fixture: the reload ended")
	check(p.start_med(), "fixture: a med runs")
	check(not p.start_attach(smg, sup, Attachments.MUZZLE), "no swap during a med")
	p.cancel_med()
	check(p.start_equip(vest, frame(0)), "fixture: an armor equip runs")
	check(not p.start_attach(smg, sup, Attachments.MUZZLE), "no swap during an armor equip")
	p.cancel_equip()
	var loose := stack(&"rifle")
	check(not p.start_attach(loose, stack(&"scope"), Attachments.OPTIC), "a gun not in the bag is refused")
	check(not p.start_attach(smg, ext, Attachments.MUZZLE), "an attachment for another slot is refused")
	check(not p.start_attach(smg, null, Attachments.MUZZLE), "removing from an empty slot is refused")
	await teardown(w)


func test_replace_and_remove_in_a_raid() -> void:
	var w := await make_world([&"smg"])
	var p: Player = w.player
	var smg: ItemStack = w.guns[&"smg"]
	smg.attachments[Attachments.MUZZLE] = def(&"suppressor")
	p.sync_guns(Main.carried_guns(p.inventory))
	var looting := Looting.new() # the player's own pouch is its Looting session's
	looting.setup(p)
	looting.pouch = Inventory.secure_pouch(2, 2)
	looting.hold = StackCursor.new()
	(w.root as Node).add_child(looting)
	var pouch := looting.pouch
	var second := stack(&"suppressor")
	pouch.auto_place(second)
	looting.open_bag()
	check(looting.attach(smg, second, Attachments.MUZZLE) and p.attaching, "a replacement starts from the player's own pouch")
	tick(p, 3.0)
	check(second.owner_inventory == null and p.inventory.count_of(&"suppressor") == 1 and pouch.items().is_empty(),
			"replacing puts the old one in the bag")
	check(world_count(&"suppressor", [p.inventory, pouch]) == 2, "two suppressors, no copy and none lost")
	looting.close_bag()
	# An extended mag full of rounds: removing it puts the rounds above 30 in the bag.
	var ext := stack(&"ext_mag")
	p.inventory.auto_place(ext)
	p.start_attach(smg, ext, Attachments.MAG)
	tick(p, 3.0)
	p.ammo = 45
	var ammo_before := p.inventory.count_of(&"ammo")
	check(p.start_attach(smg, null, Attachments.MAG), "removing the extended mag starts")
	tick(p, 3.0)
	check(smg.attachments.get(Attachments.MAG) == null and p.inventory.count_of(&"ext_mag") == 1, "the extended mag is back in the bag")
	check(p.gun.magazine_size == 30 and p.ammo == 30, "the magazine is 30 again, holding 30 (%d)" % p.ammo)
	check(p.inventory.count_of(&"ammo") == ammo_before + 15, "the 15 spare rounds went into the bag (%d -> %d)" % [ammo_before, p.inventory.count_of(&"ammo")])
	# No room for the spare rounds: refused rather than lose them.
	var w2 := await make_world([])
	var q: Player = w2.player
	q.inventory = Inventory.new(2, 2)
	var pistol := with(&"pistol", [&"ext_mag"])
	q.inventory.auto_place(pistol) # 1x2
	q.inventory.auto_place(stack(&"frag")) # fills the bag but one cell
	q.equip([GunRegistry.get_def(&"pistol")])
	q.ammo = 18 # a known count (only a known count has spare rounds; a "full" -1 spills none)
	check(q.ammo == 18 and pistol.mag == 18, "fixture: a full 18-round pistol magazine, its count known")
	check(not q.can_attach(pistol, null, Attachments.MAG), "removal refused: the mag fits the last cell but its 6 spare rounds don't")
	check(not q.start_attach(pistol, null, Attachments.MAG) and pistol.attachments.has(Attachments.MAG), "nothing starts, nothing changes")
	await teardown(w2)
	await teardown(w)


## The swap is pinned to the grid its attachment started in: one moved mid-swap into another secure grid (online,
## another player's pouch) is never pulled out of it, whether it started in the bag or in the player's own pouch.
func test_swap_pins_the_attachment_source() -> void:
	for from_pouch in [false, true]:
		var w := await make_world([&"smg"])
		var p: Player = w.player
		var smg: ItemStack = w.guns[&"smg"]
		var own_pouch := Inventory.secure_pouch(2, 2)
		var sup := stack(&"suppressor")
		(own_pouch if from_pouch else p.inventory).auto_place(sup)
		var label := "own pouch" if from_pouch else "bag"
		check(p.start_attach(smg, sup, Attachments.MUZZLE, frame(0)), "[%s] fixture: the mount starts" % label)
		tick(p, 1.0)
		var other := Inventory.secure_pouch(2, 2) # another player's pouch
		sup.owner_inventory.remove(sup)
		check(other.auto_place(sup), "[%s] fixture: mid-swap the suppressor moves into another secure grid" % label)
		tick(p, 2.0)
		check(not p.attaching and smg.attachments.is_empty(), "[%s] the swap ends with nothing mounted" % label)
		check(sup.owner_inventory == other and world_count(&"suppressor", [p.inventory, own_pouch, other]) == 1,
				"[%s] the suppressor is still in the other grid, never pulled out of it" % label)
		await teardown(w)


func test_attach_intent() -> void:
	var w := await make_world([&"pistol", &"smg"])
	var p: Player = w.player
	var looting := Looting.new()
	looting.setup(p)
	looting.pouch = Inventory.secure_pouch(2, 2)
	looting.hold = StackCursor.new()
	(w.root as Node).add_child(looting)
	var pistol: ItemStack = w.guns[&"pistol"]
	var smg: ItemStack = w.guns[&"smg"]
	var scope := stack(&"scope")
	p.inventory.auto_place(scope)
	var sup := stack(&"suppressor")
	looting.pouch.auto_place(sup)
	check(not looting.attach(smg, scope, Attachments.OPTIC) and looting.last_rejection == RaidIntents.STATE, "refused with the bag shut")
	looting.open_bag()
	check(not looting.attach(pistol, scope, Attachments.OPTIC) and looting.last_rejection == RaidIntents.NOT_ATTACHABLE,
			"a pistol + scope intent is NOT_ATTACHABLE")
	check(not looting.attach(smg, scope, Attachments.MUZZLE) and looting.last_rejection == RaidIntents.NOT_ATTACHABLE,
			"a scope for the muzzle slot is NOT_ATTACHABLE")
	check(not looting.attach(smg, null, Attachments.MUZZLE) and looting.last_rejection == RaidIntents.STATE, "removing from an empty slot is STATE")
	var stranger := stack(&"rifle")
	check(not looting.attach(stranger, scope, Attachments.OPTIC) and looting.last_rejection == RaidIntents.NOT_OWNED, "a gun not in the bag is NOT_OWNED")
	var bad := {"action": RaidIntents.ATTACH, "gun": smg.uid, "item": scope.uid, "slot": "optic"}
	check(not RaidIntents.apply(looting, bad) and looting.last_rejection == RaidIntents.MALFORMED, "a slot sent as a String is MALFORMED")
	check(looting.attach(smg, sup, Attachments.MUZZLE) and p.attaching, "a suppressor from the pouch: the swap starts")
	check(looting.bag_open and p.attaching, "the bag stays open while the swap runs (#773)")
	check(not looting.attach(smg, scope, Attachments.OPTIC) and looting.last_rejection == RaidIntents.STATE, "a busy actor is STATE")
	tick(p, 3.0)
	check(Attachments.mounted(smg, Attachments.MUZZLE) == def(&"suppressor") and looting.pouch.items().is_empty(), "applied by the swap")
	check(looting.attach(smg, null, Attachments.MUZZLE) and p.attaching, "a removal intent (item 0) starts a swap")
	tick(p, 3.0)
	check(smg.attachments.is_empty() and p.inventory.count_of(&"suppressor") == 1, "the suppressor is back in the bag")
	p.take_damage(500.0)
	check(not looting.attach(smg, scope, Attachments.OPTIC) and looting.last_rejection == RaidIntents.DEAD, "a dead actor is refused")
	await teardown(w)


# --- AC5: no durability ----------------------------------------------------------------------------------------------

func test_no_durability() -> void:
	for id in Attachments.ids():
		check(not def(id).has_durability() and stack(id).max_durability == 0.0, "%s has no durability" % id)
	var w := await make_world([])
	var p: Player = w.player
	var smg := with(&"smg", [&"suppressor", &"scope", &"ext_mag"])
	p.inventory.auto_place(smg)
	p.inventory.auto_place(stack(&"ammo", 60))
	p.equip([GunRegistry.get_def(&"smg")])
	var fire := frame(NetInput.FIRE_HELD)
	var guard := 0
	while w.shots[0] < 100 and guard < 2000:
		p.step_combat(fire, DT)
		guard += 1
	check(w.shots[0] >= 100, "fixture: 100 shots fired (%d)" % w.shots[0])
	check(smg.durability <= 800.0 - 100.0, "the gun wore (%.0f of 800)" % smg.durability)
	check(Attachments.key(smg) == "suppressor,scope,ext_mag", "the attachments are all still mounted, unworn")
	await teardown(w)


# --- AC9: sources ----------------------------------------------------------------------------------------------------

func test_trader_and_blueprints() -> void:
	var want := {&"ext_mag": 5, &"scope": 6, &"suppressor": 7}
	for id: StringName in want:
		check(Profile.TRADER_STOCK.has(id), "the trader stocks %s" % id)
		check(Profile.unlock_level(id) == want[id], "%s unlocks at level %d" % [id, want[id]])
		var p := Profile.new()
		p.credits = 5000
		p.xp = Profile.xp_for_level(want[id] - 1)
		check(not p.buy(id) and p.stash.items().is_empty(), "%s is refused at level %d" % [id, want[id] - 1])
		p.xp = Profile.xp_for_level(want[id])
		check(p.buy(id) and p.stash.count_of(id) == 1 and p.credits == 5000 - def(id).value, "%s is sold at level %d" % [id, want[id]])
	var bps := {&"bp_ext_mag": &"ext_mag", &"bp_scope": &"scope", &"bp_suppressor": &"suppressor"}
	for bp: StringName in bps:
		check(Blueprints.is_blueprint(bp) and Blueprints.is_rare(bp), "%s is a rare blueprint" % bp)
		var r := Blueprints.recipe(bp)
		check(r.output == bps[bp] and r.count == 1 and r.inputs.size() == 1 and r.inputs[0][0] == &"scrap", "%s makes one %s from scrap only" % [bp, bps[bp]])
		check(LootTable.RARE_BLUEPRINTS.any(func(e: Dictionary) -> bool: return e.id == bp), "%s is in the rare blueprint pool" % bp)
	var p := Profile.new()
	p.xp = Profile.xp_for_level(7)
	p.stash.auto_place(stack(&"bp_suppressor"))
	check(Workbench.learn(p, &"bp_suppressor"), "the suppressor blueprint is learned")
	for i in 12:
		p.stash.auto_place(stack(&"scrap"))
	var recipe := Blueprints.recipe(&"bp_suppressor")
	check(Workbench.craft(p, recipe) == Workbench.OK and p.stash.count_of(&"suppressor") == 1 and p.stash.count_of(&"scrap") == 0,
			"12 scrap craft one suppressor")


func test_loot_rolls() -> void:
	var found := {"crate": 0, "vault": 0, "captain": 0}
	var last_only := true
	var fills := {"crate": LootTable.fill_crate, "vault": LootTable.fill_vault, "captain": LootTable.fill_captain}
	for name: String in fills:
		for seed in 600:
			var inv := Inventory.new(10, 6)
			fills[name].call(inv, seed)
			var items := inv.items()
			for i in items.size():
				if items[i].def.is_attachment():
					found[name] += 1
					last_only = last_only and i == items.size() - 1
	for name: String in found:
		check(found[name] > 0, "attachments drop from %s loot (%d of 600 seeds)" % [name, found[name]])
	check(found.vault > found.crate, "vault crates drop them more often than crates (%d vs %d)" % [found.vault, found.crate])
	check(last_only, "an attachment is always a fill's last roll, so every earlier seeded roll is unchanged")
	var a := Inventory.new(4, 3)
	var b := Inventory.new(4, 3)
	LootTable.fill_crate(a, 4242)
	LootTable.fill_crate(b, 4242)
	check(a.items().map(func(s: ItemStack) -> StringName: return s.def.id) == b.items().map(func(s: ItemStack) -> StringName: return s.def.id),
			"the same seed gives the same crate")
	var bare := true
	for seed in 300:
		var m := Inventory.new(10, 6)
		LootTable.fill_mob(m, seed)
		var s := Inventory.new(10, 6)
		LootTable.fill_scav(s, seed, LootTable.scav_gun(seed))
		for st in m.items() + s.items():
			bare = bare and st.attachments.is_empty() and not st.def.is_attachment()
	check(bare, "mob and scavenger guns never spawn with attachments, nor do their bodies hold any")


func test_sell_and_salvage_a_fitted_gun() -> void:
	var p := Profile.new()
	var bare := stack(&"rifle")
	var rifle := with(&"rifle", [&"scope", &"ext_mag"])
	check(Profile.sell_price(rifle) == Profile.sell_price(bare) + 100 + Profile.sell_price(stack(&"ext_mag")),
			"a fitted gun's price is the gun plus each attachment at 40%")
	p.stash.auto_place(rifle)
	var credits := p.credits
	var price := Profile.sell_price(rifle)
	check(p.sell(rifle) == price and rifle.owner_inventory == null and p.credits == credits + price,
			"the trader buys a fitted gun with its attachments in one sale")
	# salvage: the gun's salvage plus each attachment's own
	var q := Profile.new()
	var gun := with(&"rifle", [&"scope", &"ext_mag"])
	var expect := {}
	for stk: ItemStack in [stack(&"rifle"), stack(&"scope"), stack(&"ext_mag")]:
		for pair in Workbench.salvage_yield(stk):
			expect[pair[0]] = int(expect.get(pair[0], 0)) + int(pair[1])
	var got := {}
	for pair in Workbench.salvage_yield(gun):
		got[pair[0]] = int(got.get(pair[0], 0)) + int(pair[1])
	check(got == expect and Workbench.salvage_yield(gun).size() == expect.size(), "salvage yield is gun + attachments, merged (%s vs %s)" % [got, expect])
	q.stash.auto_place(gun)
	check(Workbench.salvage_status(q, gun) == Workbench.OK, "a fitted gun can be salvaged")
	check(Workbench.salvage(q, gun) == Workbench.OK and gun.owner_inventory == null, "and it salvages, attachments included")
	for m in expect:
		check(q.stash.count_of(m) == expect[m], "stash holds the salvaged %s (%d)" % [m, expect[m]])
	var ext := stack(&"ext_mag")
	p.stash.auto_place(ext)
	check(Workbench.salvage_yield(ext) == [[&"scrap", 3]], "an extended mag salvages through its recipe: 3 of 7 scrap (%s)" % [Workbench.salvage_yield(ext)])
	check(Workbench.salvage(p, ext) == Workbench.OK and p.stash.count_of(&"scrap") == 3, "and it salvages")


# --- D2: the bag and stash-screen UI (#380) ----------------------------------------------------------------------------

## A raid world plus an offline Looting session and the bag panel (the real HUD wiring, in a 640x360 viewport).
func ui_world(guns: Array) -> Dictionary:
	var w := await make_world(guns)
	var p: Player = w.player
	var lt := Looting.new()
	lt.setup(p)
	lt.pouch = Inventory.secure_pouch(4, 3)
	(w.root as Node).add_child(lt)
	var hud := CanvasLayer.new()
	var panel := LootPanel.new()
	panel.setup(lt, p)
	hud.add_child(panel)
	(w.root as Node).add_child(hud)
	w.looting = lt
	w.panel = panel
	await process_frame
	return w


func cell_center(panel: LootPanel, s: ItemStack) -> Vector2:
	return panel.grid_origin(0) + (Vector2(s.pos) + Vector2(s.footprint()) / 2.0) * LootPanel.CELL


func box_center(panel: LootPanel, slot: StringName) -> Vector2:
	return panel.att_rect(Attachments.SLOTS.find(slot)).get_center()


func click_at(pos: Vector2, shift := false) -> void:
	for down in [true, false]:
		var e := InputEventMouseButton.new()
		e.button_index = MOUSE_BUTTON_LEFT
		e.shift_pressed = shift
		e.pressed = down
		e.position = pos
		e.global_position = pos
		root.push_input(e)


func hover_at(pos: Vector2) -> void:
	var e := InputEventMouseMotion.new()
	e.position = pos
	e.global_position = pos
	root.push_input(e)


func test_bag_boxes_follow_the_gun_in_focus() -> void:
	var w := await ui_world([&"rifle", &"pistol"])
	var p: Player = w.player
	var panel: LootPanel = w.panel
	var rifle: ItemStack = w.guns[&"rifle"]
	var pistol: ItemStack = w.guns[&"pistol"]
	rifle.attachments[Attachments.OPTIC] = def(&"scope")
	(w.looting as Looting).open_bag()
	await process_frame
	check(panel.focus_gun() == p.gun_stack(), "with nothing hovered the boxes show the gun in hand")
	hover_at(cell_center(panel, pistol))
	check(panel.focus_gun() == pistol, "hovering a gun in the bag puts it in focus")
	check(panel.slot_crossed_out(Attachments.OPTIC) and not panel.slot_crossed_out(Attachments.MUZZLE),
			"the pistol's OPT box is crossed out, MUZ and MAG are not")
	hover_at(cell_center(panel, rifle))
	check(panel.focus_gun() == rifle and not panel.slot_crossed_out(Attachments.OPTIC), "the rifle takes all three")
	hover_at(Vector2(2, 2))
	check(panel.focus_gun() == rifle, "hovering empty space keeps the last gun")
	check(ItemTooltip.tooltip_for(panel.stack_at(box_center(panel, Attachments.OPTIC))).contains("Scope"), "hovering a filled box shows that attachment's tooltip")
	var box: Rect2 = panel.att_rect(2)
	var armor: Rect2 = panel.slot_rect(3)
	check(box.position.y > armor.end.y and box.position.x == armor.position.x, "the boxes sit under the four armor boxes")
	check((panel.layout().box as Rect2).encloses(box) and Rect2(Vector2.ZERO, Vector2(640, 360)).encloses(panel.layout().box),
			"the boxes and the panel stay on the 640x360 screen")
	var hint := LootPanel.hint_text(true, false)
	check(hint.contains("drop on gun: attach"), "the bag hint names the gesture (%s)" % hint)
	await teardown(w)


func test_bag_gestures_start_the_raid_swap() -> void:
	var w := await ui_world([&"rifle", &"pistol"])
	var p: Player = w.player
	var lt: Looting = w.looting
	var panel: LootPanel = w.panel
	var rifle: ItemStack = w.guns[&"rifle"]
	var pistol: ItemStack = w.guns[&"pistol"]
	var scope := stack(&"scope")
	var ext := stack(&"ext_mag")
	p.inventory.auto_place(scope)
	p.inventory.auto_place(ext)
	lt.open_bag()
	await process_frame
	# Shift-click mounts on the gun in focus.
	hover_at(cell_center(panel, pistol))
	var decoy := stack(&"suppressor") # no pistol-suppressor conflict: use a scope that cannot mount on a pistol
	decoy = stack(&"scope")
	p.inventory.auto_place(decoy)
	click_at(cell_center(panel, decoy), true)
	check(not p.attaching and Attachments.mounted(pistol, Attachments.OPTIC) == null, "shift-click a scope with the pistol in focus: refused, nothing starts (it goes to the pouch)")
	hover_at(cell_center(panel, rifle))
	click_at(cell_center(panel, scope), true)
	check(p.attaching and lt.bag_open,
			"shift-click a scope with the rifle in focus starts the 3 s swap; the bag stays open")
	click_at(cell_center(panel, scope), true)
	check(p.attaching and scope.owner_inventory == p.inventory,
			"a repeat shift-click leaves the scope being mounted in the bag")
	hover_at(cell_center(panel, pistol))
	click_at(cell_center(panel, scope), true)
	check(p.attaching and scope.owner_inventory == p.inventory,
			"and still does with the focus moved to a gun with no optic slot")
	hover_at(cell_center(panel, rifle))
	tick(p, 3.0)
	check(Attachments.mounted(rifle, Attachments.OPTIC) == def(&"scope") and scope.owner_inventory == null, "the swap mounts it on the rifle")
	# Dropping a held attachment: wrong box refused, its own box mounts.
	click_at(cell_center(panel, ext))
	check(panel.cursor.held == ext, "a plain click holds the extended mag")
	click_at(box_center(panel, Attachments.MUZZLE))
	check(not p.attaching and panel.cursor.held == ext and lt.bag_open, "dropping it on the MUZ box is refused; the hand keeps it")
	click_at(cell_center(panel, rifle))
	check(p.attaching and lt.bag_open and panel.cursor.held == null and ext.owner_inventory == p.inventory,
			"dropping it on the rifle's cell starts the swap and puts the stack back in the open bag until it ends")
	tick(p, 3.0)
	check(Attachments.mounted(rifle, Attachments.MAG) == def(&"ext_mag"), "the swap mounts the mag")
	# A held scope dropped on the pistol is refused (no optic slot); its own box is the OPT box.
	var scope2 := stack(&"scope")
	p.inventory.auto_place(scope2)
	await process_frame
	click_at(cell_center(panel, scope2))
	click_at(cell_center(panel, pistol))
	check(not p.attaching and panel.cursor.held == scope2, "a held scope dropped on the pistol is refused; the hand keeps it")
	hover_at(cell_center(panel, rifle)) # the refused drop above put the pistol in focus
	click_at(box_center(panel, Attachments.OPTIC))
	check(p.attaching and Attachments.mounted(rifle, Attachments.OPTIC) == def(&"scope"),
			"with the rifle hovered again, the OPT box takes a scope: a replacement swap starts")
	tick(p, 3.0)
	check(p.inventory.count_of(&"scope") == 1 and world_count(&"scope", [p.inventory]) == 2, "the replaced scope went to the bag; none lost or copied")
	# Clicking a filled box with an empty hand removes it (timed, bag stays open).
	click_at(box_center(panel, Attachments.MAG))
	check(p.attaching and lt.bag_open,
			"click a filled MAG box with an empty hand: the removal swap starts, the bag stays open")
	tick(p, 3.0)
	check(Attachments.mounted(rifle, Attachments.MAG) == null and p.inventory.count_of(&"ext_mag") == 1, "the extended mag is back in the bag")
	click_at(box_center(panel, Attachments.MAG))
	check(not p.attaching and lt.bag_open, "clicking an empty box does nothing")
	await teardown(w)


# --- the stash screen: instant gestures --------------------------------------------------------------------------------

func stash_screen() -> StashScreen:
	Profile.current = Profile.new()
	var s: StashScreen = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(s)
	return s


func clear(inv: Inventory) -> void:
	for s in inv.items():
		inv.remove(s)


func test_stash_gestures_are_instant() -> void:
	var screen := stash_screen()
	await process_frame
	var p := screen.profile
	clear(p.stash)
	clear(p.loadout)
	var rifle := stack(&"rifle")
	var pistol := stack(&"pistol")
	var scope := stack(&"scope")
	var ext := stack(&"ext_mag")
	var sup := stack(&"suppressor")
	for s: ItemStack in [rifle, pistol, scope, ext, sup]:
		p.stash.auto_place(s)
	screen.note_focus(pistol)
	check(screen.focus_gun() == pistol and screen.slot_crossed_out(Attachments.OPTIC) and not screen.slot_crossed_out(Attachments.MAG),
			"the stash boxes show the last touched gun; the pistol's OPT box is crossed out")
	var decoy := stack(&"scope")
	p.stash.auto_place(decoy)
	screen.on_cell_pressed(p.stash, decoy.pos, MOUSE_BUTTON_LEFT, true)
	check(Attachments.mounted(pistol, Attachments.OPTIC) == null, "shift-click a scope with the pistol in focus is not mounted (it quick-moves instead)")
	screen.note_focus(rifle)
	screen.on_cell_pressed(p.stash, sup.pos, MOUSE_BUTTON_LEFT, true)
	check(Attachments.mounted(rifle, Attachments.MUZZLE) == def(&"suppressor") and sup.owner_inventory == null,
			"shift-click a suppressor mounts it on the rifle in focus, instantly")
	# Drop on the gun's cell.
	screen.on_cell_pressed(p.stash, ext.pos, MOUSE_BUTTON_LEFT)
	check(screen.cursor.held == ext, "a plain click holds the extended mag")
	screen.on_att_slot_clicked(Attachments.OPTIC)
	check(screen.cursor.held == ext and Attachments.mounted(rifle, Attachments.OPTIC) == null, "dropping it on the OPT box is refused; the hand keeps it")
	screen.on_cell_pressed(p.stash, rifle.pos, MOUSE_BUTTON_LEFT)
	check(screen.cursor.held == null and Attachments.mounted(rifle, Attachments.MAG) == def(&"ext_mag"), "dropping it on the rifle's cell mounts it at once")
	# Held scope on the pistol's cell: refused; on the OPT box: mounted.
	screen.on_cell_pressed(p.stash, scope.pos, MOUSE_BUTTON_LEFT)
	screen.on_cell_pressed(p.stash, pistol.pos, MOUSE_BUTTON_LEFT)
	check(screen.cursor.held == scope and Attachments.mounted(pistol, Attachments.OPTIC) == null, "a held scope on the pistol is refused")
	screen.on_att_slot_clicked(Attachments.OPTIC) # focus is the pistol now (the click above touched it)
	check(screen.cursor.held == scope, "the pistol has no optic box to drop on")
	screen.note_focus(rifle)
	screen.on_att_slot_clicked(Attachments.OPTIC)
	check(screen.cursor.held == null and Attachments.mounted(rifle, Attachments.OPTIC) == def(&"scope"), "a held scope on the rifle's OPT box mounts it")
	# Click a filled box with an empty hand: removed into the stash.
	screen.on_att_slot_clicked(Attachments.MUZZLE)
	check(Attachments.mounted(rifle, Attachments.MUZZLE) == null and p.stash.count_of(&"suppressor") == 1, "clicking a filled MUZ box removes it into the stash")
	# The change is saved.
	var font := ThemeDB.fallback_font
	for raid in [true, false]:
		var help := StashScreen.help_text(raid, false)
		check(help.contains("On gun: attach") and help.contains("Click: hold  Right-click: half  Shift: move  Ctrl: pouch  "),
				"the stash hint names the gesture, its items two spaces apart (%s)" % help)
		var w := font.get_string_size(help, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
		check(16.0 + w < 466.0, "the keyboard stash hint (raid %s: %d px) stops before the credits label at x=470" % [raid, w])
	check(StashScreen.help_text(false, false).ends_with("Undock: leave"), "docked, the hint says \"Undock: leave\"")
	screen.free()
	Profile.current = null


func test_fitted_gun_sell_and_salvage_show_combined_value() -> void:
	var screen := stash_screen()
	await process_frame
	var p := screen.profile
	clear(p.stash)
	var rifle := with(&"rifle", [&"scope"])
	p.stash.auto_place(rifle)
	var price := Profile.sell_price(rifle)
	screen.set_trader_open(true)
	check(screen.sell_label(rifle) == str(price) and price == Profile.sell_price(stack(&"rifle")) + 100,
			"the grid cell shows the combined price, attachments included")
	var credits := p.credits
	screen.on_item_clicked(rifle, false)
	check(p.credits == credits + price and rifle.owner_inventory == null, "clicking sells the fitted gun with its attachments")
	screen.set_trader_open(false)
	var gun := with(&"rifle", [&"scope"])
	p.stash.auto_place(gun)
	var wb: WorkbenchPanel = screen._workbench
	wb.set_salvage_mode(true)
	var row := -1
	for i in wb._entries.size():
		if wb._entries[i].get("salvage") == gun:
			row = i
	check(row >= 0 and not wb.row(row).disabled and not wb.row(row).text.contains("Remove"),
			"the Workbench salvage row for a fitted gun is live (%s)" % [wb.row(row).text if row >= 0 else "no row"])
	var scope_yield: Array = Workbench.salvage_yield(stack(&"scope"))
	check(row >= 0 and Workbench.salvage_yield(gun) != Workbench.salvage_yield(stack(&"rifle")) and not scope_yield.is_empty(),
			"the row's preview includes the attachment's salvage")
	screen.free()
	Profile.current = null


func test_trader_rows_fit_the_screen() -> void:
	var screen := stash_screen()
	await process_frame
	screen.set_trader_open(true)
	await process_frame
	var panel: Control = screen._trader_panel
	check(screen._stock_buttons.size() == 11, "the trader lists 11 stock rows")
	var worst := 0.0
	var prev: Button
	var ok := true
	for b: Button in screen._stock_buttons:
		var r := Rect2(panel.global_position + b.position, b.size)
		worst = maxf(worst, r.end.y)
		ok = ok and Rect2(Vector2.ZERO, Vector2(640, 360)).encloses(r) and (prev == null or b.position.y >= prev.position.y + prev.size.y)
		prev = b
	check(ok, "every stock row is on the 640x360 screen and below the one above (last row ends at y %d)" % worst)
	var box: Control = screen._repair_box
	check(box.global_position.y >= worst, "the repair section starts below the last stock row")
	screen.free()
	Profile.current = null
