class_name PauseMenu
extends CanvasLayer
## Esc menu (#108): Resume, Settings, Controls, Dev call, Join online (#821; online: Back to single player), Quit to desktop. Raids are live, so in a raid this does NOT pause
## the tree: the simulation keeps running under the menu and the menu says so. It only opens the panel and releases
## the mouse (the Esc that opens it is the same one MouseCapture reacts to). In a debug build a "freeze" toggle
## truly pauses. On the stash screen there is no raid and nothing to pause.
## Esc while a loot panel or bag is open is consumed there first and never reaches this node.
## Networked client (#269): `net` is the NetRaid it sits in. There is no local raid to restart or freeze (the server owns
## the clock and the result), so the status says the raid continues, true pause is off, the controls page drops the
## "Restart (result)" row, and Esc does nothing while the result screen is up.
## "Dev call" (#778): joins a recorded dev call by code, so the game's state lands beside the call notes (CallLink).
## While that page is open the keys and pad buttons are the page's: nothing typed there reaches the game (NetInput.keys_taken).
## With the screen recorder fetched (#790) the page also has the recorder's own unticked box and its status line, and the
## call code is hidden while joined: the window is what is recorded.
## In space (#777) SpaceMap owns one: the hooks below let its sector map keep Esc and save the ship before a quit, and
## `opaque` hides the map's labels behind the panel.

const FONT := 8
## Wide enough to cover the label of the dock the ship undocks beside.
const OPAQUE_WIDTH := 140.0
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

## The raid this menu sits in, or null on the stash screen and in space.
var raid: Raid
## The networked client's NetRaid (#269), or null offline.
var net: NetRaid
var settings: Node
var is_open := false
## The call telemetry link (#778); unset = the CallFeed autoload. Tests inject a recording one.
var call_link: CallLink
## The host's own overlay owns ui_cancel while this returns true (#777): the closed menu leaves the key for it.
var cancel_taken := Callable()
## Runs right before the quit (#777): get_tree().quit() sends no close request, so the host saves here.
var before_quit := Callable()
## The quit itself; unset = get_tree().quit(). Tests set it so the run does not exit.
var quit_call := Callable()
## The change to the join screen (#821); unset = switch the real scene.
var join_call := Callable()
## A solid dark panel instead of the theme's see-through one (#777); set before add_child.
var opaque := false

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
	if opaque:
		var back := StyleBoxFlat.new()
		back.bg_color = StashScreen.BACKGROUND
		back.set_content_margin_all(6.0)
		_panel.add_theme_stylebox_override("panel", back)
		_panel.custom_minimum_size.x = OPAQUE_WIDTH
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
## A focused text field is left alone (#778): releasing or moving the focus would let the next keys drive the avatar.
func _sync_focus() -> void:
	if not is_open:
		return
	var typing := get_viewport().gui_get_focus_owner() as LineEdit
	if typing != null and _panel.is_ancestor_of(typing):
		return
	if InputDevice.is_pad():
		if _first_focus != null and is_instance_valid(_first_focus) and _first_focus.is_inside_tree():
			_first_focus.grab_focus()
	else:
		var f := get_viewport().gui_get_focus_owner()
		if f != null and _panel.is_ancestor_of(f):
			f.release_focus()


func _process(_delta: float) -> void:
	if is_open and _page == "dev_call" and _result_up():
		_hide_menu() # the raid ended under the page: the result screen gets the focus, the keys and the free mouse
	if is_open and MouseCapture.captured:
		MouseCapture.release() # a click on the menu must not recapture the mouse underneath it


## Dev call page (#778): keys and pad buttons its controls did not use stop here, before any game hotkey
## (_unhandled_input). The GUI ran first, so typing, Tab / arrows / d-pad, Enter and A work; Esc / B goes on to go back.
## A raid that ended under the page closes it (_process); its result screen hears them even before that.
func _shortcut_input(event: InputEvent) -> void:
	if is_in_group(NetInput.KEYS_TAKEN_GROUP) and not event.is_action("ui_cancel") and not _result_up():
		get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("ui_cancel"):
		return
	if _result_up():
		return # the result screen owns the keyboard
	if not is_open and cancel_taken.is_valid() and cancel_taken.call():
		return
	get_viewport().set_input_as_handled()
	if is_open and _page != "main":
		_show("main")
	elif is_open:
		close()
	else:
		open()


## True while a raid result screen (offline or networked) is up.
func _result_up() -> bool:
	return (raid != null and raid.is_over()) or (net != null and net.summary != null)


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
	_hide_menu()
	if raid != null or net != null:
		MouseCapture.recapture()


## Closes without taking the mouse back. Hiding the panel drops its focus.
func _hide_menu() -> void:
	is_open = false
	_panel.visible = false
	_take_keys(false)
	set_true_pause(false)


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
	if before_quit.is_valid():
		before_quit.call()
	if quit_call.is_valid():
		quit_call.call()
	else:
		get_tree().quit()


## Leave single player for the join screen (#821): first what a quit does (before_quit: the space map saves).
func join_online() -> void:
	if before_quit.is_valid():
		before_quit.call()
	set_true_pause(false)
	if join_call.is_valid():
		join_call.call()
	else:
		get_tree().change_scene_to_file.call_deferred(PlaytestJoin.SCENE)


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
	_take_keys(page == "dev_call")
	match page:
		"settings":
			_build_settings()
		"controls":
			_build_controls()
		"dev_call":
			_build_dev_call()
		_:
			_build_main()
	_sync_focus()


func _take_keys(on: bool) -> void:
	if not on:
		if is_in_group(NetInput.KEYS_TAKEN_GROUP):
			remove_from_group(NetInput.KEYS_TAKEN_GROUP)
		return
	add_to_group(NetInput.KEYS_TAKEN_GROUP)
	get_tree().call_group(LootPanel.GROUP, &"dismiss") # the bag stays shut


func _build_main() -> void:
	_add_button("Resume", close)
	_add_button("Settings", _show.bind("settings"))
	_add_button("Controls", _show.bind("controls"))
	if _link() != null:
		_add_button("Dev call", _show.bind("dev_call"))
	if can_true_pause():
		_add_check("Freeze game (debug)", _true_pause, set_true_pause)
	if net != null:
		_add_button("Back to single player", net.leave_to_menu)
		_add_label("Your avatar stays in the raid.", Color(0.6, 0.65, 0.7))
	else:
		var join := _add_button("Join online", join_online)
		if raid != null: # leaving a live raid counts as a death, which would change the single-player save
			join.disabled = true
			join.focus_mode = Control.FOCUS_NONE
			_add_label("Finish your raid to join online", Color(0.6, 0.65, 0.7))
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


func _add_button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.add_theme_font_size_override("font_size", FONT)
	b.pressed.connect(cb)
	_body.add_child(b)
	if _first_focus == null:
		_first_focus = b
	return b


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


# --- dev call (#778) -------------------------------------------------------------

## The line under the Dev call page's button: all of what joining sends.
const CALL_SENDS := "Joining sends your name and game state (build, scene, mode, health, weapon, ammo, load, time left, kills, result, exit, what killed you, item value, ship speed) to the call. No account, server address or files."
const CALL_SENDS_PICTURE := " With the recording box ticked, the game's picture is sent too."

var _call_name: LineEdit
var _call_code: LineEdit
var _call_button: Button
var _call_back: Button
var _call_status: Label
var _call_note: Label # the recorder's line (#790); null without a recorder


func _link() -> CallLink:
	return call_link if call_link != null else get_node_or_null("/root/CallFeed") as CallLink


## Name, code, Join / Leave and the status line. The name and code of this launch are filled in; neither is saved.
func _build_dev_call() -> void:
	var link := _link()
	_call_name = _add_field("Name", "" if link.player_name() == CallLink.DEFAULT_NAME else link.player_name(), CallLink.NAME_MAX)
	_call_code = _add_field("Call code", link.code(), CallLink.CODE_LENGTH + 2) # room for a pasted space
	_call_button = _add_button("Join", _toggle_call)
	_call_note = null
	var recorder := link.screen_recorder() # null without the addon: the page is then as before (#790)
	if recorder != null:
		_add_record_box(recorder)
	_call_status = _label("")
	_body.add_child(_call_status)
	if recorder != null:
		_call_note = _label("")
		_call_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_call_note.custom_minimum_size.x = 240
		_body.add_child(_call_note)
	var sends := _label(CALL_SENDS + ("" if recorder == null else CALL_SENDS_PICTURE))
	sends.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	sends.custom_minimum_size.x = 240
	sends.add_theme_color_override("font_color", Color(0.6, 0.65, 0.7))
	_body.add_child(sends)
	_call_back = _add_button("Back", _show.bind("main"))
	if not link.state_changed.is_connected(_refresh_call):
		link.state_changed.connect(_refresh_call)
		link.status_changed.connect(_on_call_status)
	_refresh_call()


## The recorder's own box: unticked, never saved, and it follows the recorder. A click lets the focus go again, so a
## jump key cannot flip it.
func _add_record_box(recorder: Node) -> void:
	var box: CheckBox = recorder.make_consent_box()
	box.add_theme_font_size_override("font_size", FONT)
	box.toggled.connect(func(_on: bool) -> void:
		if not InputDevice.is_pad():
			box.release_focus())
	_body.add_child(box)


func _add_field(text: String, value: String, max_length: int) -> LineEdit:
	var row := HBoxContainer.new()
	var l := _label(text)
	l.custom_minimum_size.x = 60
	row.add_child(l)
	var field := LineEdit.new()
	field.text = value
	field.max_length = max_length
	field.keep_editing_on_text_submit = true # keys typed after Enter still land here, not on the game
	field.add_theme_font_size_override("font_size", FONT)
	field.custom_minimum_size.x = 150
	field.text_submitted.connect(func(_text: String) -> void: _join_call())
	row.add_child(field)
	_body.add_child(row)
	return field


func _toggle_call() -> void:
	var link := _link()
	if link.is_joined():
		link.leave(CallState.read(get_tree().current_scene))
	else:
		_join_call()


func _join_call() -> void:
	var link := _link()
	if not link.is_joined():
		link.join(_call_code.text, _call_name.text, CallState.build(), CallState.read(get_tree().current_scene))


func _on_call_status(_text: String) -> void:
	_refresh_call()


## Updates the open page in place, so a hub answer never takes the focus or the typed text.
func _refresh_call() -> void:
	if _page != "dev_call" or not is_instance_valid(_call_status):
		return
	var link := _link()
	var joined := link.is_joined()
	var action := "Leave" if joined else "Join"
	# A jump key (Space, pad A) also presses the focused button: when it turns into the other one (joined or left), the
	# focus neither stays on it nor comes back to it by itself.
	if _call_button.text != action:
		_call_button.text = action
		_first_focus = _call_back
		if _call_button.has_focus():
			if InputDevice.is_pad():
				_call_back.grab_focus()
			else:
				_call_button.release_focus()
	_call_status.text = link.status_line()
	_call_code.secret = link.recorder != null and link.is_joined()
	if _call_note != null:
		_call_note.text = link.recorder_note
		_call_note.visible = not link.recorder_note.is_empty()
