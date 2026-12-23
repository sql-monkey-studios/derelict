extends SceneTree
## Headless tests for ItemIcons (#670): the id table, the count text helpers, and a real render of draw / draw_stack.
## Run: godot --headless --path . -s tests/test_item_icons.gd

const VP := Vector2i(64, 64)

var _failures := 0
var _checks := 0
var _last_drawn := 0


## A Control that runs a callable inside _draw, so the draw calls happen on a real canvas item.
class Probe extends Control:
	var cb: Callable
	var drawn := 0

	func _draw() -> void:
		drawn += 1
		cb.call(self)


func _initialize() -> void:
	test_id_table()
	test_has_icon()
	test_count_text()
	test_draw_null_and_unknown()
	await test_render()
	print("item icon tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_id_table() -> void:
	var seen := {}
	var dupes := 0
	for id: StringName in ItemIcons.ICON_IDS:
		if seen.has(id):
			dupes += 1
		seen[id] = true
		check(ItemRegistry.get_def(id) != null, "ICON_IDS entry %s resolves in ItemRegistry" % id)
	check(dupes == 0, "ICON_IDS has no duplicates (%d found)" % dupes)
	check(ItemIcons.ICON_IDS.size() > 0, "ICON_IDS is not empty")


func test_has_icon() -> void:
	check(not ItemIcons.has_icon(&"definitely_not_an_item"), "has_icon is false for an unknown id")
	var bp: StringName = &""
	for d: ItemDef in ItemRegistry.all():
		if Blueprints.is_blueprint(d.id):
			bp = d.id
			break
	check(bp != &"", "a blueprint item exists in the registry")
	check(ItemIcons.has_icon(bp), "has_icon is true for blueprint %s" % bp)
	check(ItemIcons.has_icon(&"rifle"), "has_icon is true for a listed id")


func test_count_text() -> void:
	check(ItemIcons.count_text(60) == "x60", "count_text(60) is x60")
	check(ItemIcons.cell_count_text(60) == "60", "cell_count_text(60) is 60")
	check(ItemIcons.cell_count_text(1) == "1", "cell_count_text(1) is 1")


func unknown_def() -> ItemDef:
	var d := ItemDef.new()
	d.id = &"mystery_crate"
	return d


func test_draw_null_and_unknown() -> void:
	var ci := Control.new()
	root.add_child(ci)
	ItemIcons.draw(ci, null, Rect2(0, 0, 16, 16)) # returns before any draw call (a draw outside _draw would error); a SCRIPT ERROR here fails the run. The unknown-def crate is drawn for real in test_render.
	check(ItemIcons.has_icon(&"mystery_crate") == false, "the unknown def has no dedicated icon")
	ci.queue_free()


func fitted_rifle() -> ItemStack:
	var rifle := ItemStack.new(ItemRegistry.get_def(&"rifle"))
	rifle.attachments[Attachments.OPTIC] = ItemRegistry.get_def(&"scope")
	return rifle


## Renders one probe in its own SubViewport and returns the image (null when the renderer gives none).
func render(draw_fn: Callable) -> Image:
	var vp := SubViewport.new()
	vp.size = VP
	vp.transparent_bg = false
	vp.render_target_update_mode = SubViewport.UPDATE_ONCE
	var p := Probe.new()
	p.size = Vector2(VP)
	p.cb = draw_fn
	vp.add_child(p)
	root.add_child(vp)
	await process_frame
	await process_frame
	await process_frame
	_last_drawn = p.drawn
	var img: Image = null
	if DisplayServer.get_name() != "headless": # the dummy renderer errors on get_image, so only read it with a real one
		img = vp.get_texture().get_image()
	vp.queue_free()
	return img


func is_blank(img: Image) -> bool:
	if img == null or img.is_empty():
		return true
	var first := img.get_pixel(0, 0)
	for y in img.get_height():
		for x in img.get_width():
			if img.get_pixel(x, y) != first:
				return false
	return true


func test_render() -> void:
	var gun := ItemRegistry.get_def(&"rifle")
	var ammo := ItemRegistry.get_def(&"ammo")
	var wide := Rect2(4, 20, 56, 16)
	var tall := Rect2(24, 2, 16, 60)
	var box := Rect2(8, 8, 48, 48)
	var drawn: Array[int] = []

	var img_wide := await render(func(ci: CanvasItem) -> void: ItemIcons.draw(ci, gun, wide))
	drawn.append(_last_drawn)
	var img_tall := await render(func(ci: CanvasItem) -> void: ItemIcons.draw(ci, gun, tall))
	drawn.append(_last_drawn)
	var img_one := await render(func(ci: CanvasItem) -> void: ItemIcons.draw_stack(ci, ItemStack.new(ammo, 1), box))
	drawn.append(_last_drawn)
	var img_many := await render(func(ci: CanvasItem) -> void: ItemIcons.draw_stack(ci, ItemStack.new(ammo, 60), box))
	drawn.append(_last_drawn)
	var img_att := await render(func(ci: CanvasItem) -> void: ItemIcons.draw_stack(ci, fitted_rifle(), wide))
	drawn.append(_last_drawn)
	var img_plain := await render(func(ci: CanvasItem) -> void: ItemIcons.draw_stack(ci, ItemStack.new(gun), wide))
	drawn.append(_last_drawn)
	var img_crate := await render(func(ci: CanvasItem) -> void: ItemIcons.draw(ci, unknown_def(), box))
	drawn.append(_last_drawn)
	check(drawn.size() == 7 and not drawn.has(0), "every probe's _draw ran, so draw and draw_stack executed for all 7 cases")

	if is_blank(img_wide):
		print("NOTE: renderer gave a null/blank image (headless dummy renderer); skipping image-diff checks, draw calls still ran")
		return
	check(not is_blank(img_tall), "tall gun render is not blank")
	check(not is_blank(img_one), "count-1 stack render is not blank")
	check(not is_blank(img_crate), "unknown-id crate render is not blank")
	check(img_wide.get_data() != img_tall.get_data(), "wide and tall gun renders differ (rotated branch)")
	check(img_many.get_data() != img_one.get_data(), "count>1 stack image differs from the count-1 image of the same item")
	check(img_att.get_data() != img_plain.get_data(), "a mounted attachment adds a dot to the gun image")
