class_name PauseMenu
extends CanvasLayer
## Esc menu (#108): Resume, Settings, Controls, Quit to desktop. Raids are live, so in a raid this does NOT pause
## the tree: the simulation keeps running under the menu and the menu says so. It only opens the panel and releases
## the mouse (the Esc that opens it is the same one MouseCapture reacts to). In a debug build a "freeze" toggle
## truly pauses. On the stash screen there is no raid and nothing to pause.
## Esc while a loot panel or bag is open is consumed there first and never reaches this node.
## Networked client (#269): `net` is the NetRaid it sits in. There is no local raid to restart or freeze (the server owns
## the clock and the result), so the status says the raid continues, true pause is off, the controls page drops the
## "Restart (result)" row, and Esc does nothing while the result screen is up.

const FONT := 8
## Controls page rows: [label, action]. Read-only; bindings come from the InputMap.
const CONTROL_ACTIONS := [
	["Move left", &"move_left"], ["Move right", &"move_right"], ["Move up (ladder)", &"move_up"],
	["Move down (ladder)", &"move_down"], ["Jump", &"jump"], ["Fire", &"fire"], ["Melee", &"melee"], ["Reload", &"reload"],
	["Heal (hold: pick)", &"use_med"], ["Throw (hold: pick)", &"throw_grenade"], ["Use item (no items yet)", &"use_item"],
	["Interact / loot", &"interact"],
	["Inventory", &"inventory"], ["Flashlight", &"flashlight"], ["Minimap", &"toggle_minimap"],
	["Screen shake", &"toggle_shake"], ["Ambience", &"toggle_ambience"],
	["SFX volume down", &"sfx_volume_down"], ["SFX volume up", &"sfx_volume_up"], ["Restart (result)", &"restart"],
]

## Actions with no pad button that a Settings page control covers on a pad: action -> that control's label (#345).
const PAD_SETTINGS := {
	&"toggle_shake": "Screen shake", &"toggle_ambience": "Ambience volume",
	&"sfx_volume_down": "SFX volume", &"sfx_volume_up": "SFX volume",
}

## The raid this menu sits in, or null on the stash screen.
var raid: Raid
## The networked client's NetRaid (#269), or null offline.
var net: NetRaid
var settings: Node
var is_open := false

var _page := "main"
var _panel: PanelContainer
var _body: VBoxContainer
var _true_pause := false
## First interactive control of the current page (pad focus target).
var _first_focus: Control


## [label, binding text] rows for the controls page, for the device used last (#152); Esc / Menu is listed too (fixed, not rebindable).
static func controls(pad := InputDevice.is_pad(), networked := false) -> Array:
	var rows := [["Menu / release mouse", InputGlyphs.label_for(&"menu", pad)]]
	for r in CONTROL_ACTIONS:
		if networked and r[1] == &"restart":
			continue # the server owns the raid's end: nothing to restart on a client
		var parts := InputGlyphs.labels_for(r[1], pad)
		var text := "unbound"
		if not parts.is_empty():
			text = " / ".join(parts)
		elif pad and PAD_SETTINGS.has(r[1]):
			text = "Settings: " + String(PAD_SETTINGS[r[1]])
		rows.append([r[0], text])
	return rows


func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_panel = PanelContainer.new()
	_panel.set_anchors_preset(Control.PRESET_CENTER)
	_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_panel.visible = false
	add_child(_panel)
	_body = VBoxContainer.new()
	_panel.add_child(_body)
	InputDevice.hub.device_changed.connect(_on_device_changed)


## The controls page re-lists its bindings for the new device without reopening (#152).
func _on_device_changed(_device: int) -> void:
	if not is_open:
		return
	if _page == "controls":
		_show("controls") # rebuilds and re-grabs or releases focus itself
	else:
		_sync_focus()


## Pad active: focus the page's first interactive control (#318). Keyboard/mouse: release it, never force focus.
func _sync_focus() -> void:
	if not is_open:
		return
	if InputDevice.is_pad():
		if _first_focus != null and is_instance_valid(_first_focus) and _first_focus.is_inside_tree():
			_first_focus.grab_focus()
	else:
		var f := get_viewport().gui_get_focus_owner()
		if f != null and _panel.is_ancestor_of(f):
			f.release_focus()


func _process(_delta: float) -> void:
	if is_open and MouseCapture.captured:
		MouseCapture.release() # a click on the menu must not recapture the mouse underneath it


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_cancel"):
		return
	if raid != null and raid.is_over():
		return # the result screen owns the keyboard
	if net != null and net.summary != null:
		return # the networked result screen owns it
	get_viewport().set_input_as_handled()
	if is_open and _page != "main":
		_show("main")
	elif is_open:
		close()
	else:
		open()


func open() -> void:
	if is_open:
		return
	is_open = true
	MouseCapture.release()
	_panel.visible = true # before _show: a hidden control cannot take the pad focus
	_show("main")


func close() -> void:
	if not is_open:
		return
	is_open = false
	_panel.visible = false
	set_true_pause(false)
	if raid != null or net != null:
		MouseCapture.recapture()


func status_text() -> String:
	return "Paused" if _true_pause else ("Game is not paused: raid continues" if raid != null or net != null else "Menu")


func can_true_pause() -> bool:
	return raid != null and net == null and DebugGate.on()


func set_true_pause(on: bool) -> void:
	if on and not can_true_pause():
		return
	_true_pause = on
	get_tree().paused = on


func quit_to_desktop() -> void:
	get_tree().quit()


func set_master_percent(v: float) -> void:
	_settings().master = v / 100.0
	_commit()


func set_sfx_percent(v: float) -> void:
	_settings().sfx = v / 100.0
	_commit()


func set_ambience_percent(v: float) -> void:
	_settings().ambience = v / 100.0
	_commit()


func set_shake_percent(v: float) -> void:
	_settings().shake_intensity = v / 100.0
	_commit()


func set_fullscreen(on: bool) -> void:
	_settings().fullscreen = on
	_commit()


func set_integer_scale(on: bool) -> void:
	_settings().integer_scale = on
	_commit()


func set_damage_numbers(on: bool) -> void:
	_settings().damage_numbers = on
	_commit()


func _settings() -> Node:
	if settings == null:
		settings = get_node_or_null("/root/Settings")
	if settings == null: # no autoload (tests, odd launches): a private instance on the default file
		settings = (load("res://scripts/settings.gd") as GDScript).new()
		add_child(settings)
	return settings


func _commit() -> void:
	_settings().apply()
	_settings().save()


# --- pages ---------------------------------------------------------------------

func _show(page: String) -> void:
	_page = page
	_first_focus = null
	_body.remove_theme_constant_override("separation")
	for c in _body.get_children():
		_body.remove_child(c)
		c.queue_free()
	_add_label(status_text() if page == "main" else page.capitalize(), Color(1.0, 0.8, 0.3))
	match page:
		"settings":
			_build_settings()
		"controls":
			_build_controls()
		_:
			_build_main()
	_sync_focus()


func _build_main() -> void:
	_add_button("Resume", close)
	_add_button("Settings", _show.bind("settings"))
	_add_button("Controls", _show.bind("controls"))
	if can_true_pause():
		_add_check("Freeze game (debug)", _true_pause, set_true_pause)
	_add_button("Quit to desktop", quit_to_desktop)


func _build_settings() -> void:
	var s := _settings()
	_add_slider("Master volume", s.master, set_master_percent)
	_add_slider("SFX volume", s.sfx, set_sfx_percent)
	_add_slider("Ambience volume", s.ambience, set_ambience_percent)
	_add_slider("Screen shake", s.shake_intensity, set_shake_percent)
	_add_check("Fullscreen", s.fullscreen, set_fullscreen)
	_add_check("Integer scale lock", s.integer_scale, set_integer_scale)
	_add_check("Show damage numbers", s.damage_numbers, set_damage_numbers)
	_add_button("Back", _show.bind("main"))


func _build_controls() -> void:
	_body.add_theme_constant_override("separation", 2) # the full list is tall: tighter so it fits 360 px
	for r in controls(InputDevice.is_pad(), net != null):
		var row := HBoxContainer.new()
		var a := _label(String(r[0]))
		a.custom_minimum_size.x = 110
		row.add_child(a)
		row.add_child(_label(String(r[1])))
		_body.add_child(row)
	_add_button("Back", _show.bind("main"))


func _label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", FONT)
	return l


func _add_label(text: String, col: Color) -> void:
	var l := _label(text)
	l.add_theme_color_override("font_color", col)
	_body.add_child(l)


func _add_button(text: String, cb: Callable) -> void:
	var b := Button.new()
	b.text = text
	b.add_theme_font_size_override("font_size", FONT)
	b.pressed.connect(cb)
	_body.add_child(b)
	if _first_focus == null:
		_first_focus = b


func _add_check(text: String, on: bool, cb: Callable) -> void:
	var c := CheckBox.new()
	c.text = text
	c.button_pressed = on
	c.add_theme_font_size_override("font_size", FONT)
	c.toggled.connect(cb)
	_body.add_child(c)


func _add_slider(text: String, value01: float, cb: Callable) -> void:
	var row := HBoxContainer.new()
	var l := _label(text)
	l.custom_minimum_size.x = 90
	row.add_child(l)
	var s := HSlider.new()
	s.min_value = 0
	s.max_value = 100
	s.step = 1
	s.value = roundf(value01 * 100.0)
	s.custom_minimum_size = Vector2(100, 10)
	s.value_changed.connect(cb)
	row.add_child(s)
	_body.add_child(row)
	if _first_focus == null:
		_first_focus = s
