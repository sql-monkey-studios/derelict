class_name NavMap
extends Control
## The sector map (#203): a full-screen overlay opened with M (sector_map). Lists every dock in Sector by name with the
## distance and fuel cost from the ship, and draws the sector with each dock and the ship on it. M or Esc closes it
## (SpaceMap handles the keys). Clicking a location (a row or its dot) sets a waypoint on it, clicking it again clears it
## (#201); on a pad Up/Down pick a row and A sets it. Later it opens the planet card (out of scope here).

## The sector (4000x3000) at 0.08.
const MAP_RECT := Rect2(300, 56, 320, 240)
const LIST_X := 16.0
const LIST_Y := 64.0
const ROW_H := 40.0
const ROW_W := 260.0
## Footer template; footer_text() fills in the active device's buttons (#152).
const FOOTER := "{sector_map} / {menu}: close"
## Second footer line: the waypoint controls (#201).
const FOOTER_WAYPOINT := "Click a location or Up/Down + {ui_accept}: set or clear a waypoint"
const WAYPOINT_COLOR := Color(1.0, 0.9, 0.3)
## A click this close to a dock's dot (screen px) picks it.
const DOT_PICK_RADIUS := 8.0

## The player toggled the waypoint on this dock (SpaceMap owns the state).
signal waypoint_toggled(dock_id: StringName)

var entries: Array[Dictionary] = []
var ship_pos := Vector2.ZERO
var ship_heading := 0.0
var fuel := 0.0
## Dock id the waypoint is set on; empty = none.
var waypoint := &""
## The row Up/Down move and ui_accept toggles; drawn once a key has moved it.
var selected := 0
var show_selection := false


static func footer_text(pad := InputDevice.is_pad()) -> String:
	return InputGlyphs.fill_for(FOOTER, pad)


static func waypoint_footer_text(pad := InputDevice.is_pad()) -> String:
	return InputGlyphs.fill_for(FOOTER_WAYPOINT, pad)


func _on_device_changed(_device: int) -> void:
	queue_redraw()


func _init() -> void:
	InputDevice.hub.device_changed.connect(_on_device_changed)
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	visible = false


func open(p_ship_pos: Vector2, p_heading: float, p_fuel: float, p_waypoint := &"") -> void:
	ship_pos = p_ship_pos
	ship_heading = p_heading
	fuel = p_fuel
	waypoint = p_waypoint
	selected = 0
	show_selection = false
	entries = NavInfo.entries(ship_pos)
	visible = true
	queue_redraw()


func close() -> void:
	visible = false


## Sector position to map overlay position.
static func map_point(p: Vector2) -> Vector2:
	return MAP_RECT.position + p * (MAP_RECT.size.x / Sector.SIZE.x)


static func header_text(p_fuel: float) -> String:
	return "Fuel in tank: %d. Red: not enough for a straight burn." % roundi(p_fuel)


## The list row of entry `i` (the click target for its name and numbers).
static func row_rect(i: int) -> Rect2:
	return Rect2(LIST_X - 4.0, LIST_Y + ROW_H * i - 2.0, ROW_W, ROW_H - 4.0)


## The dock under a click at `p` (a list row, or a dot on the map); empty when none. Rows win over dots.
func dock_at(p: Vector2) -> StringName:
	for i in entries.size():
		if row_rect(i).has_point(p):
			return entries[i].id
	var best := &""
	var best_d := DOT_PICK_RADIUS
	for e in entries:
		var d := map_point(e.position).distance_to(p)
		if d <= best_d:
			best = e.id
			best_d = d
	return best


## Up/Down on the list: moves the highlighted row (wraps).
func step_selection(dir: int) -> void:
	if entries.is_empty():
		return
	selected = posmod(selected + dir, entries.size())
	show_selection = true
	queue_redraw()


## ui_accept on the highlighted row: sets or clears the waypoint there.
func toggle_selected() -> void:
	if not entries.is_empty():
		waypoint_toggled.emit(entries[selected].id)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var id := dock_at(event.position)
		if id != &"":
			accept_event()
			waypoint_toggled.emit(id)


## The text rect of a dock's name on the map: centred above its dot, kept inside the map.
static func label_rect(title: String, p: Vector2) -> Rect2:
	var w := NavInfo.text_width(title)
	var r := Rect2(p + Vector2(-w * 0.5, -16.0), Vector2(w, 8.0))
	r.position.x = clampf(r.position.x, MAP_RECT.position.x + 2.0, MAP_RECT.end.x - 2.0 - w)
	r.position.y = clampf(r.position.y, MAP_RECT.position.y + 2.0, MAP_RECT.end.y - 10.0)
	return r


## A dock's name in the flight view: "WP " when it is the waypoint, then the title.
static func world_label_text(title: String, is_wp: bool) -> String:
	return ("WP " if is_wp else "") + title


## The text rect of a dock's name in the flight view for a dock at screen point `p`: centred, 30 px above the dock.
## Sized by the measured text, not a fixed box, so a long name is never cut off (#311).
static func world_label_rect(text: String, p: Vector2) -> Rect2:
	var w := NavInfo.text_width(text)
	return Rect2(p + Vector2(-w * 0.5, -30.0), Vector2(w, 8.0))


## The "YOU" tag under the ship's dot, kept inside the map.
static func ship_label_rect(p: Vector2) -> Rect2:
	var w := NavInfo.text_width("YOU")
	var r := Rect2(p + Vector2(-w * 0.5, 7.0), Vector2(w, 8.0))
	r.position.x = clampf(r.position.x, MAP_RECT.position.x + 2.0, MAP_RECT.end.x - 2.0 - w)
	r.position.y = clampf(r.position.y, MAP_RECT.position.y + 2.0, MAP_RECT.end.y - 10.0)
	return r


func _draw() -> void:
	var font := ThemeDB.fallback_font
	var asc := font.get_ascent(NavInfo.FONT_SIZE)
	draw_rect(Rect2(Vector2.ZERO, NavInfo.VIEW), Color(0.02, 0.02, 0.06))
	draw_string(font, Vector2(LIST_X, 30), "SECTOR MAP", HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color(0.9, 0.9, 0.95))
	draw_string(font, Vector2(LIST_X, 46), header_text(fuel), HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, Color(0.6, 0.65, 0.75))
	draw_rect(MAP_RECT, Color(0.04, 0.05, 0.1))
	draw_rect(MAP_RECT, Color(0.3, 0.35, 0.5), false, 1.0)
	for i in entries.size():
		var e: Dictionary = entries[i]
		var kind_col := NavInfo.dock_color(e.kind)
		var detail_col: Color = kind_col if e.fuel <= fuel else NavInfo.LOW_COLOR
		var y := LIST_Y + ROW_H * i
		var is_wp: bool = e.id == waypoint
		if show_selection and i == selected:
			draw_rect(row_rect(i), Color(0.2, 0.25, 0.4, 0.6))
		var title: String = e.title + ("  [WP]" if is_wp else "")
		draw_string(font, Vector2(LIST_X, y + asc), title, HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, WAYPOINT_COLOR if is_wp else kind_col)
		draw_string(font, Vector2(LIST_X, y + asc + 12.0), NavInfo.detail(e), HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, detail_col)
		var card := NavInfo.card_line(e.kind, e.extracts)
		if card != "":
			draw_string(font, Vector2(LIST_X, y + asc + 24.0), card, HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, Color(0.6, 0.65, 0.75))
		var p := map_point(e.position)
		draw_circle(p, 4.0 if e.kind == Sector.HUB else 3.0, kind_col)
		if is_wp:
			draw_arc(p, 7.0, 0.0, TAU, 20, WAYPOINT_COLOR, 1.0)
		var lr := label_rect(e.title, p)
		draw_string(font, Vector2(lr.position.x, lr.position.y + asc), e.title, HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, kind_col)
	var sp := map_point(ship_pos)
	var fwd := Vector2.UP.rotated(ship_heading)
	var side := fwd.orthogonal()
	draw_colored_polygon(PackedVector2Array([sp + fwd * 5.0, sp - fwd * 3.5 + side * 3.0, sp - fwd * 2.0, sp - fwd * 3.5 - side * 3.0]), Color(0.95, 0.95, 1.0))
	var yr := ship_label_rect(sp)
	draw_string(font, Vector2(yr.position.x, yr.position.y + asc), "YOU", HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, Color(0.95, 0.95, 1.0))
	draw_string(font, Vector2(LIST_X, 332), waypoint_footer_text(), HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, Color(0.6, 0.65, 0.75))
	draw_string(font, Vector2(LIST_X, 344), footer_text(), HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, Color(0.6, 0.65, 0.75))
