extends SceneTree
## Headless tests for small Player helpers (#574): throw_blocked, carry_capacity, same_move_state, can_attach and
## shot_noise_mult. Run: godot --headless --path . -s tests/test_player_helpers.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_throw_blocked()
	test_carry_capacity()
	test_same_move_state()
	test_can_attach()
	test_shot_noise_mult()
	print("player helper tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func stack(id: StringName, n := 1) -> ItemStack:
	return ItemStack.new(ItemRegistry.get_def(id), n)


## A bare Player with a 10x6 bag and no armor (physics off); free it with `p.free()`.
func make_player() -> Player:
	var p: Player = PLAYER_SCENE.instantiate()
	root.add_child(p)
	p.set_physics_process(false)
	p.inventory = Inventory.new(10, 6)
	p.armor = ArmorSet.new()
	return p


func test_throw_blocked() -> void:
	var p := make_player()
	check(not p.throw_blocked(), "a fresh living player can throw")
	p.hp = 0.0
	check(p.throw_blocked(), "dead: throw blocked")
	p.hp = p.max_hp
	check(not p.throw_blocked(), "hp restored: throw allowed again")
	for flag in ["looting", "med_using", "equipping", "attaching", "reloading"]:
		p.set(flag, true)
		check(p.throw_blocked(), "%s blocks the throw" % flag)
		p.set(flag, false)
		check(not p.throw_blocked(), "clearing %s unblocks the throw" % flag)
	p.free()


func test_carry_capacity() -> void:
	var p := make_player()
	p.max_carry_kg = 40.0
	check(is_equal_approx(p.carry_capacity(), 40.0), "no carry perk: capacity is max_carry_kg")
	var vest := stack(&"vest")
	vest.perk = &"carry"
	check(p.armor.wear(vest), "the carry-perk vest is worn")
	check(is_equal_approx(p.carry_capacity(), 40.0 * ArmorSet.CARRY_MULT), "carry perk: capacity times CARRY_MULT")
	check(p.carry_capacity() > 40.0, "the perk raises capacity")
	p.free()
	# Without the perk the capacity is exactly max_carry_kg, whatever armor is around.
	p = make_player()
	p.max_carry_kg = 40.0
	check(p.armor.pieces().is_empty(), "a fresh player wears no armor")
	check(p.carry_capacity() == 40.0, "no armor at all: capacity is exactly max_carry_kg")
	var helmet := stack(&"helmet")
	check(p.armor.wear(helmet), "a plain helmet is worn")
	check(not p.has_perk(&"carry"), "a perk-less helmet gives no carry perk")
	check(p.carry_capacity() == 40.0, "armor worn without the carry perk: capacity is exactly max_carry_kg")
	var perk_vest := stack(&"vest")
	perk_vest.perk = &"carry"
	check(p.inventory.auto_place(perk_vest), "the carry-perk vest goes in the bag")
	check(not p.has_perk(&"carry"), "a carry-perk piece held in the bag is not worn, so no perk")
	check(p.carry_capacity() == 40.0, "carry-perk armor held but not worn: capacity is exactly max_carry_kg")
	p.free()


func test_same_move_state() -> void:
	var a := [Vector2(10, 20), Vector2(1, 2), true, false, 1, true, 0, 0, 0, false, 0, true, 0.5]
	check(a.size() == Player.MOVE_STATE_FIELDS, "the fixture has MOVE_STATE_FIELDS entries")
	var eps := 0.5
	check(Player.same_move_state(a, a.duplicate(), eps), "identical arrays match")
	check(not Player.same_move_state(a, a.slice(0, 12), eps), "a short array never matches")
	check(not Player.same_move_state(a, a + [0], eps), "a long array never matches")
	check(not Player.same_move_state(a.slice(0, 12), a, eps), "a short first array never matches")
	var b := a.duplicate()
	b[0] = Vector2(10.3, 20)
	check(Player.same_move_state(a, b, eps), "position within eps matches")
	b[0] = Vector2(11, 20)
	check(not Player.same_move_state(a, b, eps), "position beyond eps differs")
	b = a.duplicate()
	b[1] = Vector2(1.3, 2)
	check(Player.same_move_state(a, b, eps), "velocity within eps matches")
	b[1] = Vector2(2, 2)
	check(not Player.same_move_state(a, b, eps), "velocity beyond eps differs")
	for i in [2, 3, 5, 9, 11]:
		b = a.duplicate()
		b[i] = not bool(a[i])
		check(not Player.same_move_state(a, b, eps), "flag %d differing breaks the match" % i)
	b = a.duplicate()
	b[12] = 0.5 + 1e-7
	check(Player.same_move_state(a, b, eps), "weight within 1e-6 matches")
	b[12] = 0.5 + 1e-5
	check(not Player.same_move_state(a, b, eps), "weight over 1e-6 apart differs")
	# Fields the comparison deliberately ignores: harmless timer drift must not force a reconciliation.
	var ignored := {4: 5.0, 6: 0.25, 7: 0.25, 8: 0.25, 10: 0.25}
	for i in ignored:
		b = a.duplicate()
		b[i] = ignored[i]
		check(b[i] != a[i], "ignored field %d really differs in the fixture" % i)
		check(Player.same_move_state(a, b, eps), "ignored field %d differing still matches" % i)
		check(Player.same_move_state(b, a, eps), "ignored field %d differing still matches (swapped)" % i)
	# Tie the layout to the real state, not a hand-built fixture.
	var p := make_player()
	var s1 := p.get_move_state()
	check(s1.size() == Player.MOVE_STATE_FIELDS, "get_move_state has MOVE_STATE_FIELDS entries")
	check(Player.same_move_state(s1, p.get_move_state(), eps), "a fresh player's state matches itself")
	var s2 := p.get_move_state()
	s2[12] = float(s1[12]) + 0.5
	check(not Player.same_move_state(s1, s2, eps), "a weight differing by 0.5 breaks the match")
	p.free()


func test_can_attach() -> void:
	var p := make_player()
	var smg := stack(&"smg")
	var ext := stack(&"ext_mag")
	p.inventory.auto_place(smg)
	p.inventory.auto_place(ext)
	check(p.can_attach(smg, ext, Attachments.MAG), "a valid mag swap from the bag is allowed")
	check(not p.can_attach(null, ext, Attachments.MAG), "no gun: refused")
	var stray := stack(&"smg")
	check(not p.can_attach(stray, ext, Attachments.MAG), "a gun not in the bag: refused")
	var pouch := Inventory.secure_pouch()
	var pouch_mag := stack(&"ext_mag")
	pouch.auto_place(pouch_mag)
	check(p.can_attach(smg, pouch_mag, Attachments.MAG), "a mag from a secure pouch is allowed")
	var other := Inventory.new(4, 4)
	var foreign := stack(&"ext_mag")
	other.auto_place(foreign)
	check(not p.can_attach(smg, foreign, Attachments.MAG), "an item in a non-secure foreign grid: refused")
	var loose := stack(&"ext_mag")
	check(not p.can_attach(smg, loose, Attachments.MAG), "an item in no grid: refused")
	# Detach path (item null): needs something mounted.
	check(not p.can_attach(smg, null, Attachments.MAG), "null item with nothing mounted: refused")
	p.inventory.remove(ext)
	smg.attachments[Attachments.MAG] = ItemRegistry.get_def(&"ext_mag")
	check(p.can_attach(smg, null, Attachments.MAG), "null item takes the detach path when the slot is filled")
	p.inventory = null
	check(not p.can_attach(smg, null, Attachments.MAG), "no inventory: refused")
	p.inventory = Inventory.new(10, 6)
	smg = stack(&"smg")
	ext = stack(&"ext_mag")
	p.inventory.auto_place(smg)
	p.inventory.auto_place(ext)
	check(p.can_attach(smg, ext, Attachments.MAG), "restored with fresh stacks: allowed again")
	p.hp = 0.0
	check(not p.can_attach(smg, ext, Attachments.MAG), "dead: refused")
	p.free()


func test_shot_noise_mult() -> void:
	var p := make_player()
	var smg := stack(&"smg")
	p.inventory.auto_place(smg)
	p.equip([GunRegistry.get_def(&"smg")])
	p.sync_guns(Main.carried_guns(p.inventory))
	check(p.gun_stack() == smg, "the smg is the gun in hand")
	check(is_equal_approx(p.shot_noise_mult(), 1.0), "no attachment: noise 1.0")
	var sup := ItemRegistry.get_def(&"suppressor")
	smg.attachments[Attachments.MUZZLE] = sup
	var want := Attachments.noise_mult(smg)
	check(want < 1.0, "a suppressor quiets the shot")
	check(is_equal_approx(p.shot_noise_mult(), want), "suppressor mounted: noise is Attachments.noise_mult")
	p.free()
