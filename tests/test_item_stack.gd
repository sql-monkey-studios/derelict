extends SceneTree
## Headless ItemStack guard tests (#484). Run: godot --headless --path . -s tests/test_item_stack.gd
## is_valid, space_left, merge_from guards, split field copy, footprint, total_weight. Exits 1 on any failed check.

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_is_valid()
	test_space_left()
	test_merge_guards()
	test_merge_limit_and_cap()
	test_split()
	test_footprint_and_weight()
	print("item stack tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func ammo() -> ItemDef:
	return ItemDef.make(&"t_ammo", "Ammo", Vector2i.ONE, 0.1, 10)


func rifle() -> ItemDef:
	return ItemDef.make(&"t_rifle", "Rifle", Vector2i(3, 1), 3.0)


func test_is_valid() -> void:
	var d := ammo()
	check(not ItemStack.new(null, 1).is_valid(), "null def is invalid")
	check(not ItemStack.new(d, 0).is_valid(), "count 0 is invalid")
	check(not ItemStack.new(d, 11).is_valid(), "count over the limit is invalid")
	check(ItemStack.new(d, 1).is_valid(), "count 1 is valid")
	check(ItemStack.new(d, 10).is_valid(), "count at the limit is valid")
	check(not ItemStack.new(rifle(), 2).is_valid(), "non-stackable with count 2 is invalid")


func test_space_left() -> void:
	var d := ammo()
	check(ItemStack.new(d, 4).space_left() == 6, "space_left = limit - count")
	check(ItemStack.new(d, 10).space_left() == 0, "space_left 0 when full")


func test_merge_guards() -> void:
	var d := ammo()
	var dst := ItemStack.new(d, 3)
	check(dst.merge_from(null) == 0, "merge from null moves 0")
	check(dst.merge_from(dst) == 0 and dst.count == 3, "merge from self moves 0")
	var other := ItemStack.new(ItemDef.make(&"t_other", "Other", Vector2i.ONE, 0.1, 10), 2)
	check(dst.merge_from(other) == 0 and other.count == 2, "different def moves 0")
	var r := rifle()
	var ra := ItemStack.new(r, 1)
	var rb := ItemStack.new(r, 1)
	check(ra.merge_from(rb) == 0 and rb.count == 1, "non-stackable def moves 0")
	var marked := ItemStack.new(d, 2)
	marked.scav = true
	check(dst.merge_from(marked) == 0 and marked.count == 2, "scav -> plain mismatch moves 0")
	check(marked.merge_from(dst) == 0 and dst.count == 3, "plain -> scav mismatch moves 0")
	var marked2 := ItemStack.new(d, 2)
	marked2.scav = true
	check(marked.merge_from(marked2) == 2, "matching scav flags merge")


func test_merge_limit_and_cap() -> void:
	var d := ammo()
	var dst := ItemStack.new(d, 3)
	var src := ItemStack.new(d, 5)
	check(dst.merge_from(src, 0) == 0 and dst.count == 3 and src.count == 5, "limit 0 moves nothing")
	var n := dst.merge_from(src, 2)
	check(n == 2 and dst.count == 5 and src.count == 3, "limit 2 moves exactly 2")
	n = dst.merge_from(src)
	check(n == 3 and dst.count == 8 and src.count == 0, "no limit moves all that fit")
	var full := ItemStack.new(d, 8)
	var big := ItemStack.new(d, 9)
	var total := full.count + big.count
	n = full.merge_from(big)
	check(n == 2 and full.count == 10 and full.count <= d.stack_limit(), "never passes the stack limit")
	check(full.count + big.count == total and big.count == 7, "units conserved across the merge")
	check(full.merge_from(big) == 0, "full stack accepts nothing")
	var a := ItemStack.new(d, 1)
	var b := ItemStack.new(d, 5)
	check(a.merge_from(b, 3) == 3 and a.count == 4 and b.count == 2, "returned number equals the count delta both sides")


func test_split() -> void:
	var d := ammo()
	var s := ItemStack.new(d, 5)
	check(s.split(0) == null and s.split(-1) == null, "split n<1 is null")
	check(s.split(6) == null and s.count == 5, "split n>count is null and leaves source alone")
	var gun_def := rifle()
	var scope := ItemDef.make_attachment(&"t_scope", "Scope", 0.3, 10, &"optic")
	var g := ItemStack.new(gun_def, 3)
	g.mag = 7
	g.perk = &"t_perk"
	g.scav = true
	g.durability = 12.5
	g.max_durability = 40.0
	g.attachments[&"optic"] = scope
	var out := g.split(2)
	check(out != null and out.count == 2 and g.count == 1, "split moves n and lowers the source")
	check(out.def == gun_def and out.uid != g.uid, "copy shares def, has a new uid")
	check(out.mag == 7 and out.perk == &"t_perk" and out.scav, "mag, perk and scav copied")
	check(out.durability == 12.5 and out.max_durability == 40.0, "durability and max_durability copied")
	check(out.attachments.get(&"optic") == scope, "attachments copied")
	out.attachments.erase(&"optic")
	check(g.attachments.has(&"optic"), "erasing from the copy leaves the source's attachments alone")
	g.attachments[&"muzzle"] = scope
	check(not out.attachments.has(&"muzzle"), "adding to the source leaves the copy alone")
	var all := ItemStack.new(d, 4).split(4)
	check(all != null and all.count == 4, "split of the whole count is allowed")


func test_footprint_and_weight() -> void:
	var s := ItemStack.new(rifle(), 1)
	check(s.footprint() == Vector2i(3, 1), "unrotated footprint is def.size")
	check(s.footprint(true) == Vector2i(1, 3), "rotated footprint swaps x/y")
	s.rotated = true
	check(s.footprint() == Vector2i(1, 3), "default arg follows the rotated field")
	var st := ItemStack.new(ammo(), 5)
	check(is_equal_approx(st.total_weight(), 0.5), "total_weight = weight * count")
	var g := ItemStack.new(rifle(), 1)
	g.attachments[&"optic"] = ItemDef.make_attachment(&"t_scope", "Scope", 0.3, 10, &"optic")
	g.attachments[&"muzzle"] = ItemDef.make_attachment(&"t_sup", "Sup", 0.2, 10, &"muzzle")
	check(is_equal_approx(g.total_weight(), 3.5), "total_weight includes mounted attachments")
