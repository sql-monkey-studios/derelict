class_name TitleScreen
extends Control
## The title screen (#817): the game's name over a wreck in space, with Play, Join online (#821), Settings and Quit. Boot
## opens it first;
## Play hands back to Boot, which then does what it always did (profile, abandoned raid, route). Presentation only:
## it reads and writes no profile, so quitting from here changes nothing. Settings is the pause menu's page.
## The first button always holds the focus, so arrows / d-pad / stick, Enter and A work without a mouse.

const BOOT_SCENE := "res://scenes/boot.tscn"
const VIEW := Vector2(640, 360)
const SPACE := Color(0.02, 0.02, 0.05)
const STAR := Color(0.7, 0.75, 0.9)
const HULL := Color(0.14, 0.16, 0.2)
const HULL_EDGE := Color(0.35, 0.37, 0.45)
const LAMP := Color(1.0, 0.8, 0.3)
const COLD := Color(0.3, 0.8, 1.0)

## The quit itself; unset = get_tree().quit(). Tests set it so the run does not exit.
var quit_call := Callable()
var settings_menu: TitleSettings
var play_button: Button
var join_button: Button
var settings_button: Button
var quit_button: Button

var _title: Label
var _buttons: VBoxContainer


## The pause menu opened straight on its Settings page: Back and Esc / B close it instead of showing the game menu.
class TitleSettings extends PauseMenu:
	signal closed

	var _opening := false

	func open() -> void:
		_opening = true
		super()
		_opening = false

	func close() -> void:
		var was_open := is_open
		super()
		if was_open:
			closed.emit()

	func _show(page: String) -> void:
		if page == "main" and not _opening:
			close()
		else:
			super("settings")

	## Focused for every device (not only the pad, #318): the title screen is driven by keyboard too. A control that
	## already holds the focus keeps it when the device changes.
	func _sync_focus() -> void:
		var f := get_viewport().gui_get_focus_owner()
		if is_open and _first_focus != null and (f == null or not _panel.is_ancestor_of(f)):
			_first_focus.grab_focus()


func _ready() -> void:
	MouseCapture.release() # menu screen: show the OS cursor (#55)
	get_tree().paused = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	_title = Label.new()
	_title.text = "DERELICT"
	_title.add_theme_font_size_override("font_size", 64)
	_title.add_theme_color_override("font_color", Color(0.9, 0.9, 0.95))
	_title.add_theme_color_override("font_shadow_color", Color(0.6, 0.3, 0.15))
	_title.add_theme_constant_override("shadow_offset_x", 4)
	_title.add_theme_constant_override("shadow_offset_y", 4)
	_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_title.position = Vector2(0, 48)
	_title.size = Vector2(VIEW.x, 72)
	add_child(_title)

	_buttons = VBoxContainer.new()
	_buttons.position = Vector2(VIEW.x / 2 - 72, 176)
	_buttons.custom_minimum_size.x = 144
	_buttons.add_theme_constant_override("separation", 8)
	add_child(_buttons)
	play_button = _add_button("Play", play)
	join_button = _add_button("Join online", join_online)
	settings_button = _add_button("Settings", open_settings)
	quit_button = _add_button("Quit", quit_game)

	settings_menu = TitleSettings.new()
	settings_menu.opaque = true
	settings_menu.cancel_taken = func() -> bool: return true # Esc on the title itself opens no game menu
	settings_menu.closed.connect(_on_settings_closed)
	add_child(settings_menu)
	play_button.grab_focus()


func play() -> void:
	Boot.play_requested = true
	get_tree().change_scene_to_file.call_deferred(BOOT_SCENE)


## Straight to the join screen (#821): a first launch can join without playing first. No profile is read or written.
func join_online() -> void:
	get_tree().change_scene_to_file.call_deferred(PlaytestJoin.SCENE)


func open_settings() -> void:
	_buttons.visible = false # nothing under the panel takes a click or the focus
	_title.visible = false
	settings_menu.open()


func quit_game() -> void:
	if quit_call.is_valid():
		quit_call.call()
	else:
		get_tree().quit()


func _on_settings_closed() -> void:
	_buttons.visible = true
	_title.visible = true
	settings_button.grab_focus()


func _add_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.add_theme_font_size_override("font_size", 16)
	b.custom_minimum_size.y = 28
	b.pressed.connect(cb)
	_buttons.add_child(b)
	return b


# --- backdrop ------------------------------------------------------------------
# Drawn in code like the space map and the ship: stars, the broken wreck, and the player's four-jet ship drifting by.

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, VIEW), SPACE)
	var rng := RandomNumberGenerator.new()
	rng.seed = 817
	for i in 110:
		var p := Vector2(rng.randi_range(0, 319), rng.randi_range(0, 179)) * 2.0
		draw_rect(Rect2(p, Vector2(2, 2)), Color(STAR, rng.randf_range(0.15, 0.7)))
	_draw_wreck()
	_draw_ship(Vector2(128, 208))


## Two halves of a hull torn apart, on a 16 px grid, with a few lamps still on.
func _draw_wreck() -> void:
	for r: Rect2 in [Rect2(448, 224, 80, 64), Rect2(528, 208, 112, 96), Rect2(560, 176, 48, 32),
			Rect2(432, 240, 16, 32), Rect2(0, 304, 96, 56), Rect2(96, 320, 48, 40), Rect2(32, 288, 32, 16)]:
		_draw_plate(r)
	# The torn edge between them: loose plates and a bent mast.
	for r: Rect2 in [Rect2(400, 272, 16, 16), Rect2(376, 312, 8, 8), Rect2(168, 336, 16, 8), Rect2(416, 208, 8, 8)]:
		_draw_plate(r)
	draw_line(Vector2(584, 176), Vector2(584, 144), HULL_EDGE, 2.0)
	draw_line(Vector2(584, 152), Vector2(604, 140), HULL_EDGE, 2.0)
	for lamp: Vector2 in [Vector2(472, 248), Vector2(552, 232), Vector2(600, 264), Vector2(40, 328)]:
		draw_rect(Rect2(lamp - Vector2(4, 4), Vector2(14, 14)), Color(LAMP, 0.15))
		draw_rect(Rect2(lamp, Vector2(6, 6)), LAMP)
	for dark: Vector2 in [Vector2(496, 248), Vector2(576, 232), Vector2(552, 264), Vector2(64, 328), Vector2(112, 336)]:
		draw_rect(Rect2(dark, Vector2(6, 6)), SPACE)
	draw_rect(Rect2(584, 140, 2, 2), COLD)


func _draw_plate(r: Rect2) -> void:
	draw_rect(r, HULL)
	for x in range(16, int(r.size.x), 16):
		draw_rect(Rect2(r.position + Vector2(x, 1), Vector2(1, r.size.y - 2)), Color(HULL_EDGE, 0.35))
	draw_rect(Rect2(r.position, Vector2(r.size.x, 2)), HULL_EDGE)
	draw_rect(Rect2(r.position, Vector2(2, r.size.y)), Color(HULL_EDGE, 0.6))


func _draw_ship(p: Vector2) -> void:
	for dir: Vector2 in [Vector2.LEFT, Vector2.UP, Vector2.DOWN, Vector2.RIGHT]:
		var nozzle := p + dir * 18.0
		draw_rect(Rect2(nozzle - Vector2(6, 6), Vector2(12, 12)), Color(0.45, 0.47, 0.55))
	var back := p + Vector2.LEFT * 24.0
	draw_colored_polygon(PackedVector2Array([back + Vector2(0, -5), back + Vector2(-22, 0), back + Vector2(0, 5)]), Color(1.0, 0.6, 0.2))
	draw_colored_polygon(PackedVector2Array([back + Vector2(0, -2), back + Vector2(-12, 0), back + Vector2(0, 2)]), Color(1, 1, 0.85))
	draw_rect(Rect2(p - Vector2(14, 14), Vector2(28, 28)), Color(0.9, 0.9, 0.95))
	draw_rect(Rect2(p - Vector2(14, 14), Vector2(28, 28)), HULL_EDGE, false, 2.0)
	draw_circle(p, 8.0, Color(0.3, 0.32, 0.4))
	draw_line(p, p + Vector2(22, -10), Color(0.95, 0.4, 0.3), 4.0)
