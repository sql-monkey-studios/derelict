extends SceneTree
## Headless tests for item icons, short labels, descriptions and tooltips (#115).
## Run: godot --headless --path . -s tests/test_items.gd

var _failures := 0
var _checks := 0


func _initialize() -> void:
	test_every_item_has_icon_description_short()
	test_tooltip_gun()
	test_tooltip_ammo()
	test_tooltip_med()
	test_tooltip_armor_and_null()
	test_icons_draw_without_error()
	test_no_substr_naming_left()
	print("item tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func test_every_item_has_icon_description_short() -> void:
	var shorts := {}
	for d: ItemDef in ItemRegistry.all():
		check(ItemIcons.has_icon(d.id), "%s has a dedicated icon" % d.id)
		check(d.description != "", "%s has a description" % d.id)
		check(d.short.length() >= 2 and d.short.length() <= 3, "%s has a 2-3 letter short label (%s)" % [d.id, d.short])
		check(not shorts.has(d.short), "short label %s is unique" % d.short)
		shorts[d.short] = true


func test_tooltip_gun() -> void:
	var t := ItemTooltip.tooltip_for(ItemStack.new(ItemRegistry.get_def(&"rifle")))
	check(t.begins_with("Rifle\n"), "gun tooltip starts with the full name")
	check(t.contains(ItemRegistry.get_def(&"rifle").description), "gun tooltip has the description")
	check(t.contains("Value: 700 cr"), "gun tooltip shows the value")
	check(t.contains("Durability: 800/800"), "gun tooltip shows durability")
	var worn := ItemStack.new(ItemRegistry.get_def(&"pistol"))
	worn.durability = 150.0
	check(ItemTooltip.tooltip_for(worn).contains("Durability: 150/600"), "worn gun tooltip shows current/max")


func test_tooltip_ammo() -> void:
	var t := ItemTooltip.tooltip_for(ItemStack.new(ItemRegistry.get_def(&"ammo"), 60))
	check(t.begins_with("5.56 Ammo x60\n"), "ammo tooltip shows the full name and x60")
	check(t.contains("Value: 1 cr each (60 total)"), "ammo tooltip shows per-unit and total value")
	check(not t.contains("Durability"), "ammo tooltip has no durability line")
	check(ItemIcons.count_text(60) == "x60", "stack count text is x60")


func test_tooltip_med() -> void:
	var t := ItemTooltip.tooltip_for(ItemStack.new(ItemRegistry.get_def(&"medkit")))
	check(t.begins_with("Medkit\n"), "med tooltip starts with the name")
	check(t.contains("Heals 60 HP over 5.0 s"), "med tooltip shows the heal")
	check(t.contains("Value: 150 cr"), "med tooltip shows the value")
	check(not t.contains("Durability"), "med tooltip has no durability line")


func test_tooltip_armor_and_null() -> void:
	var t := ItemTooltip.tooltip_for(ItemStack.new(ItemRegistry.get_def(&"vest")))
	check(t.contains("Armor 15 (chest)") and t.contains("Durability: 60/60"), "armor tooltip shows armor and durability")
	check(ItemTooltip.tooltip_for(null) == "", "no stack, no tooltip text")


class Probe extends Control:
	var stack: ItemStack

	func _draw() -> void:
		ItemIcons.draw_stack(self, stack, Rect2(0, 0, 20, 20))


func test_icons_draw_without_error() -> void:
	var host := Control.new()
	root.add_child(host)
	for d: ItemDef in ItemRegistry.all():
		var p := Probe.new()
		p.stack = ItemStack.new(d, 3 if d.stackable else 1)
		host.add_child(p)
	check(host.get_child_count() == ItemRegistry.all().size(), "a drawing probe exists per item")
	host.queue_free()


func test_no_substr_naming_left() -> void:
	var hits := scan("res://scripts")
	check(hits.is_empty(), "no substr(0, 3) / left(3) naming in scripts (%s)" % [hits])
	# No SHORT dict defined in the loot panel (reading Attachments.SLOT_SHORT, the slot captions' one home, is fine).
	var short_def := RegEx.create_from_string("(?m)^\\s*(const|var)\\s+\\w*SHORT\\w*\\s*:?=")
	check(short_def.search(FileAccess.get_file_as_string("res://scripts/loot/loot_panel.gd")) == null, "loot panel has no SHORT dict")


func scan(dir: String) -> Array:
	var hits := []
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".gd"):
			var src := FileAccess.get_file_as_string(dir + "/" + f)
			if src.contains("substr(0, 3)") or src.contains(".left(3)"):
				hits.append(dir + "/" + f)
	for d in DirAccess.get_directories_at(dir):
		hits.append_array(scan(dir + "/" + d))
	return hits
