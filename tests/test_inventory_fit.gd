extends SceneTree
## Headless inventory layout tests (#312): every inventory panel stays inside the 640x360 viewport in its worst case.
## The raid loot panel (bag + pouch, container + bag, keyboard and pad hints, pockets row, an oversized pouch) and the
## stash screen (stash, loadout with the pockets row, pouch, armor boxes, trader and workbench columns, all labels and
## buttons). The panel's drawn box, grids, titles and hint line must lie inside it. Run:
## godot --headless --path . -s tests/test_inventory_fit.gd. Exits 1 on any failed check.

const PLAYER_SCENE := preload("res://scenes/player.tscn")
const VIEW := Rect2(0, 0, 640, 360)
const TILE := 16

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	await test_raid_loot_panel_fits_in_every_layout()
	await test_box_labels_fit_their_boxes()
	await test_stash_screen_controls_fit()
	InputDevice.current = InputDevice.KBM
	print("inventory fit tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func inside(r: Rect2, outer: Rect2) -> bool:
	return r.position.x >= outer.position.x and r.position.y >= outer.position.y and r.end.x <= outer.end.x and r.end.y <= outer.end.y


func make_world(bag: Inventory, pouch: Inventory) -> Dictionary:
	var root_node := Node2D.new()
	var level := Level.fixed()
	level.name = "Level"
	root_node.add_child(level)
	var player: Player = PLAYER_SCENE.instantiate()
	player.name = "Player"
	player.level_path = NodePath("../Level")
	player.inventory = bag
	root_node.add_child(player)
	var looting := Looting.new()
	looting.setup(player)
	looting.pouch = pouch
	root_node.add_child(looting)
	var hud := CanvasLayer.new()
	var panel := LootPanel.new()
	panel.setup(looting, player)
	hud.add_child(panel)
	root_node.add_child(hud)
	root.add_child(root_node)
	return {"root": root_node, "looting": looting, "panel": panel, "player": player}


func test_raid_loot_panel_fits_in_every_layout() -> void:
	# [label, bag size, pouch size (0 = none), container grid (0 = bag view)]
	var layouts := [
		["bag + 2x2 pouch", Vector2i(10, 6), Vector2i(2, 2), Vector2i.ZERO],
		["bag with pockets row + 2x2 pouch", Vector2i(10, 7), Vector2i(2, 2), Vector2i.ZERO],
		["bag with pockets row + oversized 4x3 pouch", Vector2i(10, 7), Vector2i(4, 3), Vector2i.ZERO],
		["bag without a profile (no pouch)", Vector2i(10, 6), Vector2i.ZERO, Vector2i.ZERO],
		["crate + bag", Vector2i(10, 6), Vector2i(2, 2), Vector2i(4, 3)],
		["body + bag with pockets row", Vector2i(10, 7), Vector2i(2, 2), Vector2i(10, 6)],
		["body + bag with pockets row (pouch absent)", Vector2i(10, 7), Vector2i.ZERO, Vector2i(10, 7)],
	]
	for device in [InputDevice.KBM, InputDevice.PAD]:
		InputDevice.current = device
		for l in layouts:
			var pouch: Inventory = Inventory.secure_pouch(l[2].x, l[2].y) if l[2] != Vector2i.ZERO else null
			var w := make_world(Inventory.new(l[1].x, l[1].y), pouch)
			var panel: LootPanel = w.panel
			var looting: Looting = w.looting
			var label := "%s, %s" % [l[0], "pad" if device == InputDevice.PAD else "keyboard"]
			if l[3] == Vector2i.ZERO:
				check(looting.open_bag(), label + ": the bag opens")
			else:
				var c := LootContainer.crate(1)
				c.inventory = Inventory.new(l[3].x, l[3].y)
				w.root.add_child(c)
				looting.current = c
				looting.opened.emit(c)
			await process_frame
			await process_frame
			panel.size = Vector2(640, 360) # the HUD layer is the viewport; a CanvasLayer child has no parent size headless
			var lay := panel.layout()
			var box: Rect2 = lay.box
			check(inside(box, VIEW), "%s: the panel box %s is inside 640x360" % [label, box])
			var g := panel.grids()
			for i in 2:
				if g[i] == null:
					continue
				var o: Vector2 = lay.a if i == 0 else lay.b
				var r := Rect2(o, Vector2(g[i].width, g[i].height) * LootPanel.CELL)
				check(inside(r, box), "%s: grid %d %s is inside the box %s" % [label, i, r, box])
				check(inside(Rect2(o - Vector2(0, LootPanel.TITLE_H), Vector2(LootPanel.CELL, LootPanel.TITLE_H)), box), "%s: grid %d title is inside the box" % [label, i])
			if l[3] == Vector2i.ZERO:
				for i in ArmorSet.SLOTS.size():
					var r := panel.slot_rect(i)
					check(inside(r, box) and r.end.x <= lay.a.x,
							"%s: armor box %d %s is inside the box, left of the bag" % [label, i, r])
				for i in Attachments.SLOTS.size():
					var r := panel.att_rect(i)
					check(inside(r, box) and r.end.x <= lay.a.x,
							"%s: attachment box %d %s is inside the box, left of the bag" % [label, i, r])
			var hint_w := ThemeDB.fallback_font.get_string_size(panel._hint(), HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
			var hint_r := Rect2(lay.hint_at - Vector2(0, 8), Vector2(hint_w, 8))
			check(inside(hint_r, box), "%s: the hint line %s is inside the box %s" % [label, hint_r, box])
			var r2 := w.root as Node
			r2.get_parent().remove_child(r2)
			r2.free()
			MouseCapture.reset()


## #773: every armor and attachment label is drawn whole, centred inside its box, in the panel's font at size 8.
func test_box_labels_fit_their_boxes() -> void:
	var w := make_world(Inventory.new(10, 6), null)
	var panel: LootPanel = w.panel
	check((w.looting as Looting).open_bag(), "box labels: the bag opens")
	await process_frame
	panel.size = Vector2(640, 360)
	var boxes := []
	for i in ArmorSet.SLOTS.size():
		boxes.append([panel.slot_rect(i), LootPanel.armor_label(ArmorSet.SLOTS[i])])
	for i in Attachments.SLOTS.size():
		boxes.append([panel.att_rect(i), Attachments.SLOT_SHORT[Attachments.SLOTS[i]]])
	check(boxes.slice(0, 4).map(func(b: Array) -> String: return b[1]) == ["head", "chest", "legs", "boots"],
			"the armor slots are named in full")
	for b: Array in boxes:
		var r: Rect2 = b[0]
		var text_w := ThemeDB.fallback_font.get_string_size(b[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
		var at := LootPanel.label_pos(ThemeDB.fallback_font, r, b[1])
		var left := at.x - r.position.x
		var right := r.end.x - (at.x + text_w)
		check(left >= 1.0 and right >= 1.0, "'%s' (%.0f px) fits inside its %.0f px box" % [b[1], text_w, r.size.x])
		check(absf(left - right) <= 1.0, "'%s' is centred (%.0f px left, %.0f px right)" % [b[1], left, right])
		var icon := LootPanel.icon_rect(r)
		check(icon.size == Vector2(16, 16) and icon.get_center() == r.get_center(),
				"the icon is centred in the '%s' box" % b[1])
	var node := w.root as Node
	node.get_parent().remove_child(node)
	node.free()
	MouseCapture.reset()


## Every visible control of the stash screen (grids, armor boxes, labels, buttons, trader and workbench columns).
func test_stash_screen_controls_fit() -> void:
	InputDevice.current = InputDevice.KBM
	Profile.save_path = "user://test_inventory_fit_tmp.json"
	Profile.current = Profile.new()
	Profile.current.loadout.resize(Profile.LOADOUT_SIZE.x, Profile.LOADOUT_SIZE.y + ArmorSet.POCKET_ROWS) # pockets worn
	var screen: Control = load("res://scenes/stash_screen.tscn").instantiate()
	root.add_child(screen)
	await process_frame
	await process_frame
	for mode in ["none", "trader", "workbench"]:
		screen.set_trader_open(mode == "trader")
		if mode != "trader":
			screen._workbench.visible = mode == "workbench"
		await process_frame
		await process_frame
		var n := 0
		var stack: Array[Node] = [screen]
		while not stack.is_empty():
			var node: Node = stack.pop_back()
			stack.append_array(node.get_children())
			if node is Control and node != screen and node.is_visible_in_tree() and not (node is ColorRect and node.size.x >= 640.0) \
					and not (node is ItemTooltip) and not (node is PauseMenu) and not (node.get_parent() is PauseMenu) and node.size.x > 0.0:
				var r: Rect2 = node.get_global_rect()
				if node is Label and node.text != "":
					r.size = node.get_minimum_size().max(r.size)
				n += 1
				check(inside(r, VIEW), "stash screen (%s): %s '%s' %s is inside 640x360" % [mode, node.get_class(), node.name, r])
		check(n >= 8, "stash screen (%s): %d controls measured" % [mode, n])
	screen.free()
	Profile.current = null
	DirAccess.remove_absolute(ProjectSettings.globalize_path("user://test_inventory_fit_tmp.json"))
