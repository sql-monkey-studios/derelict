class_name ItemIcons
extends RefCounted
## Code-drawn pixel icons for every item (#115), one shared helper for the stash, bag, loot panel and trader.
## Icons are authored on a 16x16 grid and scaled into whatever rect the caller gives: draw(canvas_item, def, rect).
## Guns are authored horizontally and turn to fit a tall footprint (a rifle in a 1x4 slot lies along the slot).

const U := 16.0
const STEEL := Color(0.66, 0.7, 0.76)
const DARK := Color(0.28, 0.3, 0.36)
const BLACK := Color(0.1, 0.11, 0.14)
const BRASS := Color(0.92, 0.72, 0.28)
const RED := Color(0.86, 0.22, 0.22)
const WHITE := Color(0.95, 0.96, 0.98)
const OLIVE := Color(0.42, 0.55, 0.34)
const BROWN := Color(0.5, 0.34, 0.2)
const TEAL := Color(0.3, 0.9, 0.8)
const BLUE := Color(0.3, 0.5, 0.85)

static var _ci: CanvasItem


## Draws `def`'s icon inside `rect` (canvas-item local coordinates). Unknown ids get a plain crate.
static func draw(ci: CanvasItem, def: ItemDef, rect: Rect2) -> void:
	if def == null:
		return
	_ci = ci
	var is_gun := def.has_durability() and not def.is_armor()
	var rot := 0.0
	var sc := Vector2.ONE * (minf(rect.size.x, rect.size.y) / U)
	if is_gun:
		var l := maxf(rect.size.x, rect.size.y)
		var sh := minf(rect.size.x, rect.size.y)
		sc = Vector2(l / U, sh / U)
		if rect.size.y > rect.size.x:
			rot = PI / 2.0
	ci.draw_set_transform(rect.get_center(), rot, sc)
	_draw_id(def.id)
	ci.draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	_ci = null


## The stack count as the tooltip prints it: "x60".
static func count_text(count: int) -> String:
	return "x%d" % count


## The stack count as it is printed in a cell corner: just the digits ("60"), so it fits a 16 px item rect in the
## 8 px pixel font (#56); the tooltip keeps "x60" (count_text).
static func cell_count_text(count: int) -> String:
	return str(count)


## Icon plus the "60" count in the bottom-right corner (hidden for a single item), inside the rect.
static func draw_stack(ci: CanvasItem, stack: ItemStack, rect: Rect2, font_size := 8) -> void:
	draw(ci, stack.def, rect)
	var k := 0
	for slot in Attachments.SLOTS: # #380: one 1 px dot per mounted attachment, along the cell's top edge
		if Attachments.mounted(stack, slot) != null:
			ci.draw_rect(Rect2(rect.end.x - 3.0 - 2.0 * k, rect.position.y + 1.0, 1, 1), Color(1, 0.85, 0.3))
			k += 1
	if stack.count > 1:
		var font := ThemeDB.fallback_font
		var t := cell_count_text(stack.count)
		var w := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
		var x := maxf(rect.position.x + 1.0, rect.end.x - w)
		var pos := Vector2(x, rect.end.y - 1.0 - (3.0 if stack.max_durability > 0.0 else 0.0)).floor()
		ci.draw_string_outline(font, pos, t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, 2, Color.BLACK)
		ci.draw_string(font, pos, t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(1, 0.9, 0.5))


## True for every id this helper has a dedicated icon for.
static func has_icon(id: StringName) -> bool:
	return ICON_IDS.has(id) or Blueprints.is_blueprint(id)


const ICON_IDS: Array[StringName] = [&"ammo", &"bandage", &"medkit", &"frag", &"pistol", &"smg", &"rifle", &"alien_alloy",
		&"scrap", &"battery", &"captain_id", &"cap", &"helmet", &"vest", &"plate", &"pants", &"greaves", &"runners", &"combat_boots",
		&"ext_mag", &"scope", &"suppressor",
		&"fuel_cells", &"ore", &"medical_supplies", &"alien_artifacts"]


## A filled rect in icon units (0..16), origin at the icon's top-left.
static func _r(x: float, y: float, w: float, h: float, c: Color) -> void:
	_ci.draw_rect(Rect2(x - U / 2.0, y - U / 2.0, w, h), c)


## A blueprint (#378): a blue sheet with white lines; a rare one has a brass frame.
static func _draw_blueprint(id: StringName) -> void:
	if Blueprints.is_rare(id):
		_r(1, 1, 14, 14, BRASS)
	_r(2, 2, 12, 12, BLUE)
	_r(4, 4, 8, 1, WHITE); _r(4, 7, 8, 1, WHITE); _r(4, 10, 5, 1, WHITE); _r(10, 9, 2, 3, WHITE)


static func _draw_id(id: StringName) -> void:
	if Blueprints.is_blueprint(id):
		_draw_blueprint(id)
		return
	match id:
		&"pistol":
			_r(2, 5, 11, 3, STEEL); _r(1, 5, 2, 2, DARK); _r(9, 8, 3, 5, BROWN); _r(7, 8, 2, 1, DARK); _r(4, 5, 6, 1, WHITE)
		&"smg":
			_r(2, 5, 11, 3, STEEL); _r(0, 6, 2, 1, DARK); _r(7, 8, 2, 6, DARK); _r(11, 8, 2, 4, BROWN); _r(13, 5, 3, 2, DARK)
			_r(4, 5, 6, 1, WHITE)
		&"rifle":
			_r(0, 6, 5, 1, DARK); _r(4, 5, 7, 3, STEEL); _r(11, 5, 5, 4, BROWN); _r(7, 8, 2, 4, DARK); _r(10, 8, 2, 3, BROWN)
			_r(5, 3, 4, 2, DARK); _r(5, 3, 4, 1, TEAL)
		&"ammo":
			_r(2, 6, 12, 8, OLIVE); _r(2, 6, 12, 2, Color(0.3, 0.4, 0.25)); _r(7, 9, 2, 2, BRASS)
			for x in [4, 7, 10]:
				_r(x, 3, 2, 3, BRASS); _r(x, 2, 2, 1, WHITE)
		&"bandage":
			_r(2, 5, 12, 7, WHITE); _r(6, 5, 4, 7, Color(0.85, 0.75, 0.6)); _r(7, 7, 2, 3, RED); _r(2, 11, 12, 1, STEEL)
		&"medkit":
			_r(6, 1, 4, 2, STEEL); _r(2, 3, 12, 11, WHITE); _r(7, 5, 2, 7, RED); _r(5, 7, 6, 3, RED); _r(2, 13, 12, 1, STEEL)
		&"frag":
			_r(4, 5, 8, 9, OLIVE); _r(5, 4, 6, 1, OLIVE); _r(4, 8, 8, 1, DARK); _r(4, 11, 8, 1, DARK); _r(6, 2, 4, 2, STEEL)
			_r(10, 1, 4, 1, BRASS); _r(13, 1, 1, 3, BRASS); _r(10, 3, 4, 1, BRASS)
		&"alien_alloy":
			_r(7, 1, 2, 2, TEAL); _r(5, 3, 6, 2, TEAL); _r(3, 5, 10, 5, Color(0.2, 0.7, 0.65)); _r(5, 10, 6, 2, Color(0.15, 0.5, 0.5))
			_r(7, 12, 2, 2, Color(0.15, 0.5, 0.5)); _r(5, 4, 2, 4, WHITE); _r(8, 6, 3, 2, TEAL)
		&"scrap":
			_r(4, 4, 8, 8, STEEL); _r(7, 1, 2, 3, STEEL); _r(7, 12, 2, 3, STEEL); _r(1, 7, 3, 2, STEEL); _r(12, 7, 3, 2, STEEL)
			_r(2, 2, 2, 2, STEEL); _r(12, 2, 2, 2, STEEL); _r(2, 12, 2, 2, STEEL); _r(12, 12, 2, 2, STEEL); _r(6, 6, 4, 4, BLACK)
		&"battery":
			_r(6, 1, 4, 2, STEEL); _r(4, 3, 8, 12, BLACK); _r(5, 4, 6, 10, DARK); _r(5, 9, 6, 5, BRASS); _r(7, 5, 2, 3, WHITE)
		&"captain_id":
			_r(1, 3, 14, 10, BLUE); _r(3, 5, 4, 5, WHITE); _r(8, 5, 5, 1, WHITE); _r(8, 7, 5, 1, WHITE); _r(8, 10, 3, 1, BRASS)
			_r(1, 3, 14, 1, STEEL)
		&"cap":
			_r(3, 5, 10, 6, OLIVE); _r(5, 4, 6, 1, OLIVE); _r(2, 10, 12, 2, DARK); _r(7, 4, 2, 1, BRASS)
		&"helmet":
			_r(4, 2, 8, 1, STEEL); _r(3, 3, 10, 8, STEEL); _r(4, 8, 8, 2, BLACK); _r(2, 11, 12, 2, DARK); _r(4, 4, 3, 2, WHITE)
		&"vest":
			_r(3, 2, 3, 3, OLIVE); _r(10, 2, 3, 3, OLIVE); _r(3, 4, 10, 10, OLIVE); _r(6, 2, 4, 1, BLACK)
			_r(5, 9, 2, 3, DARK); _r(9, 9, 2, 3, DARK); _r(7, 5, 2, 9, Color(0.3, 0.42, 0.25))
		&"plate":
			_r(2, 2, 3, 3, DARK); _r(11, 2, 3, 3, DARK); _r(2, 4, 12, 11, DARK); _r(4, 5, 8, 8, STEEL); _r(5, 6, 6, 6, Color(0.5, 0.54, 0.6))
			_r(5, 6, 6, 1, WHITE)
		&"pants":
			_r(3, 2, 10, 3, BROWN); _r(3, 5, 4, 10, Color(0.6, 0.45, 0.28)); _r(9, 5, 4, 10, Color(0.6, 0.45, 0.28)); _r(4, 8, 2, 2, BROWN)
			_r(10, 8, 2, 2, BROWN)
		&"greaves":
			_r(3, 2, 4, 12, STEEL); _r(9, 2, 4, 12, STEEL); _r(3, 6, 4, 2, WHITE); _r(9, 6, 4, 2, WHITE); _r(3, 13, 4, 1, DARK)
			_r(9, 13, 4, 1, DARK)
		&"runners":
			_r(2, 5, 7, 6, BLUE); _r(9, 8, 5, 3, BLUE); _r(1, 11, 14, 2, WHITE); _r(4, 6, 4, 1, WHITE); _r(2, 5, 3, 1, WHITE)
		&"combat_boots":
			_r(2, 2, 6, 9, BROWN); _r(2, 9, 12, 3, BROWN); _r(1, 12, 14, 2, BLACK); _r(4, 4, 3, 1, BRASS); _r(4, 6, 3, 1, BRASS)
		# Regional goods (#721): ship-hold trade goods.
		&"fuel_cells": # a squat canister with a glowing core
			_r(5, 1, 6, 2, STEEL); _r(3, 3, 10, 11, DARK); _r(5, 5, 6, 7, Color(0.25, 0.8, 0.4)); _r(7, 6, 2, 5, WHITE); _r(3, 13, 10, 1, BLACK)
		&"ore": # a lumpy rock with brass flecks
			_r(4, 3, 8, 2, BROWN); _r(2, 5, 12, 8, BROWN); _r(4, 13, 8, 1, DARK); _r(4, 6, 2, 2, BRASS); _r(9, 9, 2, 2, BRASS); _r(7, 5, 2, 1, STEEL)
		&"medical_supplies": # a small pouch with a red cross
			_r(3, 3, 10, 11, WHITE); _r(3, 3, 10, 2, STEEL); _r(7, 6, 2, 6, RED); _r(5, 8, 6, 2, RED)
		&"alien_artifacts": # a glowing teal relic, drawn over the whole 2x2 footprint
			_r(7, 0, 2, 2, TEAL); _r(5, 2, 6, 2, TEAL); _r(3, 4, 10, 8, Color(0.2, 0.7, 0.65)); _r(5, 12, 6, 2, Color(0.15, 0.5, 0.5))
			_r(7, 14, 2, 2, Color(0.15, 0.5, 0.5)); _r(6, 5, 2, 5, WHITE); _r(9, 7, 2, 3, BRASS)
		# Weapon attachments (#380).
		&"ext_mag": # a long curved box magazine with rounds showing at the top
			_r(5, 1, 6, 3, DARK); _r(5, 4, 7, 5, DARK); _r(6, 9, 7, 6, DARK); _r(6, 4, 4, 9, STEEL); _r(6, 1, 4, 1, BRASS)
			_r(6, 2, 4, 1, WHITE)
		&"scope": # a tube with two lens bells and a mount
			_r(0, 4, 4, 6, BLACK); _r(12, 4, 4, 6, BLACK); _r(3, 5, 10, 4, DARK); _r(4, 6, 8, 1, STEEL); _r(1, 5, 1, 4, TEAL)
			_r(5, 9, 2, 3, DARK); _r(9, 9, 2, 3, DARK)
		&"suppressor": # a long matte cylinder with baffle rings
			_r(0, 6, 2, 4, STEEL); _r(2, 5, 14, 6, BLACK); _r(3, 6, 12, 4, DARK); _r(5, 6, 1, 4, STEEL); _r(9, 6, 1, 4, STEEL)
			_r(13, 6, 1, 4, STEEL)
		_:
			_r(2, 2, 12, 12, DARK); _r(2, 2, 12, 12, STEEL)
			_ci.draw_rect(Rect2(2 - U / 2.0, 2 - U / 2.0, 12, 12), Color.WHITE, false, 1.0)
