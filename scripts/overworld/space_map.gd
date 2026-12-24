class_name SpaceMap
extends Node2D
## Overworld slice 1 (#157): a top-down space map with one sector. W thrusts, A/D turn, E docks. The hub opens the
## stash screen (and refuels), a derelict starts a raid; the raid's result screen puts you back beside it.
## In space (#777) Tab / View opens the ship inventory (ShipInventory) and Esc / Menu the PauseMenu.

const STASH_SCENE := "res://scenes/stash_screen.tscn"
const RAID_SCENE := "res://scenes/main.tscn"
const SPACE_SCENE := "res://scenes/space_map.tscn"

const FUEL_COLOR := Color(0.3, 0.8, 1.0)
const LOW_FUEL_COLOR := Color(0.9, 0.15, 0.15)
## The dock hint while the ship is too fast to dock (#779).
const TOO_FAST_COLOR := Color(1.0, 0.75, 0.3)
## First-undock flight prompts (#693, folding in the #203 hint): one at a time, each gone when you do it or after this.
const UNDOCK_HINT_SECONDS := 8.0
const FLIGHT_STEPS: Array[StringName] = [&"fly", &"map", &"dock"]
const UNDOCK_HINT_Y := 120.0
## Pirates (#161): the ENGINES STALLED text sits below the undock hint; the shield and hull bars share the fuel row.
const STALL_TEXT_Y := 140.0
const BAR_WIDTH := 50.0
const PIRATE_COLOR := Color(0.85, 0.25, 0.25)

## Four-jet flight (#201): flame look, jet loop volume, and the aim reticle.
const JET_SILENT_DB := -80.0
const JET_MIN_DB := -22.0
const JET_MAX_DB := -8.0
const JET_BOOST_DB := 3.0
const FLAME_COLOR := Color(1.0, 0.6, 0.2)
const BOOST_FLAME_COLOR := Color(0.6, 0.9, 1.0)
const FLAME_LENGTH := 14.0
## The turret is aimed at the right stick only past this deflection.
const PAD_AIM_DEADZONE := 0.25
## #269: the debug-build hint for the F7 dev join (bottom right).
const DEV_JOIN_HINT := "F7: join dev server (debug)"
## #777: the HUD line naming the two menu keys, and the ship inventory's layer (above the HUD, below the PauseMenu's 20).
const KEYS_HINT := "{inventory}: inventory    {menu}: menu"
const INVENTORY_LAYER := 10
## #777: the notice when the inventory is refused under pirate attack, and how long it stays.
const ENGAGED_NOTICE := "Pirates on you: cargo stays shut"
const NOTICE_SECONDS := 3.0

signal docked(dock_id: StringName)

var ship: ShipState
var camera: Camera2D
## Scene changes go through this so tests can intercept them; the default switches the real scene.
var scene_changer := Callable()
## #269: the F7 dev join and its hint exist only in a debug build (OS.is_debug_build()); a test sets this false before
## add_child to pin the release branch. It can only turn the feature off.
var debug_build := OS.is_debug_build()
var rng := RandomNumberGenerator.new()
## The Esc menu (#777).
var pause_menu: PauseMenu
## The ship inventory while it is open, else null (#777).
var inventory: ShipInventory
var _keys_hint: Label
## Pirates and ship combat (#161): the sim lives in SpaceCombat; this scene draws it and reacts to its signals.
var combat: SpaceCombat
## Where the ship was when a boarding began (tests read it; the win puts you back here).
var boarded_at := Vector2.ZERO
var _shield_bar: ProgressBar
var _hull_bar: ProgressBar
var _engines_label: Label
var _fuel_bar: ProgressBar
var _fuel_fill := StyleBoxFlat.new()
var _hint: Label
var _credits: Label
var _notice: Label
## Seconds until _notice clears; 0 = it stays.
var _notice_left := 0.0
var _tow_panel: PanelContainer
var _tow_text: Label
var _stars := PackedVector2Array()
var _nav_markers: NavMarkers
var _nav_map: NavMap
var _undock_hint: PanelContainer
var _undock_hint_text: Label
var _undock_hint_left := 0.0
var _undock_hint_active := false
## Which of FLIGHT_STEPS is on screen.
var _flight_step := 0
var _flight_label: Label
## The looping synth pad (#330), on the Ambience bus (which feeds SFX, so the SFX volume and ambience_volume scale it).
const PAD := &"space_pad"
const PAD_DB := -14.0 # the raid drone's own player level (Ambience.DRONE_DB), on the same bus
var _jet_player: AudioStreamPlayer
## Jet loop volume in dB, computed headless too (tests read it).
var jet_db := JET_SILENT_DB
## The last pad aim (right stick): the turret keeps it while the stick rests.
var _pad_aim := Vector2.UP

var _ok_button: Button


## The tow panel's Continue button follows the active device (#152).
func _on_device_changed(_device: int) -> void:
	_refresh_flight_label()
	_keys_hint.text = InputGlyphs.fill(KEYS_HINT)
	if _ok_button != null:
		_ok_button.text = InputGlyphs.fill("Continue ({interact})")
	if _undock_hint_active and _undock_hint_text != null: # the first-undock prompt re-words while it is on screen
		_undock_hint_text.text = flight_step_text(FLIGHT_STEPS[_flight_step], ship.scheme)
		_center_undock_hint()


func _ready() -> void:
	MouseCapture.release()
	ship = ShipState.new()
	ship.name = "ShipState"
	ship.bounds = Rect2(Vector2.ZERO, Sector.SIZE)
	add_child(ship)
	if ShipState.snapshot.is_empty():
		ShipState.snapshot = Profile.get_current().ship # relaunch: the saved ship (#160)
	if not ship.load_snapshot():
		var hub := Sector.dock_by_id(&"hub")
		ship.place(hub.position + Sector.UNDOCK_OFFSET, 0.0)
	if ship.scheme == ShipData.SCHEME_FOUR_JET:
		ship.heading = 0.0 # a four-jet hull never turns: a slice 1 save with a turned ship loads upright
	camera = Camera2D.new()
	add_child(camera)
	camera.position = ship.position
	var star_rng := RandomNumberGenerator.new()
	star_rng.seed = 157
	for i in 260:
		_stars.append(Vector2(star_rng.randf() * Sector.SIZE.x, star_rng.randf() * Sector.SIZE.y))
	rng.randomize()
	combat = SpaceCombat.new()
	combat.name = "SpaceCombat"
	combat.setup(ship, rng)
	add_child(combat)
	combat.boarded.connect(_on_boarded)
	combat.ship_lost.connect(_on_ship_lost)
	combat.spawn_pirates(ship.position) # pirates respawn on every map open (D10)
	_build_hud()
	pause_menu = PauseMenu.new()
	pause_menu.cancel_taken = func() -> bool: return _nav_map.visible # Esc closes the sector map only
	pause_menu.before_quit = persist
	pause_menu.opaque = true # or the world's dock labels show through the heading
	add_child(pause_menu)
	_build_jet_sound()
	Sfx.loop_start(PAD, PAD_DB, Ambience.BUS) # the space synth pad (#330): this scene only
	_maybe_show_undock_hint()


## Leaving the space map (a dock into a raid, the stash screen, quit to boot) ends the pad (#330).
func _exit_tree() -> void:
	Sfx.loop_stop(PAD)


## The first-undock flight prompts (#693, with the #203 derelict hint as the map step): shown once on the first undock
## after the guided raid (Profile.flight_prompts_pending; old saves never set it), then the profile clears the flag.
func _maybe_show_undock_hint() -> void:
	var profile := Profile.get_current()
	if not profile.tutorial_done or not profile.flight_prompts_pending or profile.undock_hint_seen:
		return
	_undock_hint_active = true
	_show_flight_step(0)


func _show_flight_step(i: int) -> void:
	_flight_step = i
	_undock_hint_text.text = flight_step_text(FLIGHT_STEPS[i], ship.scheme)
	_undock_hint.visible = true
	_center_undock_hint()
	_undock_hint_left = UNDOCK_HINT_SECONDS


## The current prompt is done (you did it, or its time ran out): the next one, or the end of the sequence.
func _advance_flight_prompt() -> void:
	if _flight_step + 1 < FLIGHT_STEPS.size():
		_show_flight_step(_flight_step + 1)
		return
	_end_flight_prompts()


func _end_flight_prompts() -> void:
	_undock_hint.visible = false
	_undock_hint_active = false
	Profile.get_current().mark_undock_hint_seen()


## Centred in the band no edge marker can reach (markers hug the edges and stack at most 3 deep inward).
func _center_undock_hint() -> void:
	_undock_hint.position = Vector2(roundf((640.0 - _undock_hint.get_combined_minimum_size().x) * 0.5), UNDOCK_HINT_Y)


## True while something covers the map and holds the ship still: the tow screen, the sector map, the ship inventory or
## the Esc menu (#777).
func _ship_held() -> bool:
	return _tow_panel.visible or _nav_map.visible or inventory != null or pause_menu.is_open


## The prompt hides while anything that holds the ship (_ship_held) covers the HUD, and its clock stops with it. Doing what it
## says (thrust, open the map) ends it early. The sequence is saved as seen only once it has run to its end, so it is
## never lost unread.
func _tick_undock_hint(delta: float) -> void:
	if not _undock_hint_active:
		return
	_undock_hint.visible = not _ship_held()
	if not _undock_hint.visible:
		return
	if FLIGHT_STEPS[_flight_step] == &"fly" and delta > 0.0 and _flight_input_active():
		_advance_flight_prompt()
		return
	_undock_hint_left -= delta
	if _undock_hint_left <= 0.0:
		_advance_flight_prompt()


func _flight_input_active() -> bool:
	for a in ["move_up", "move_left", "move_right", "jet_up", "jet_down", "jet_left", "jet_right"]:
		if Input.get_action_strength(a) > 0.0:
			return true
	return false


static func undock_hint_text() -> String:
	return "Raids are at the derelicts:\n%s\nFollow the edge arrows. %s: sector map." % [" and ".join(NavInfo.derelict_titles()), InputGlyphs.label(&"sector_map")]


## One flight prompt's text for the active device (thrust and steer by hull scheme; the map step is the #203 hint).
static func flight_step_text(step: StringName, scheme: StringName) -> String:
	match step:
		&"fly":
			if scheme == ShipData.SCHEME_FOUR_JET:
				return InputGlyphs.fill("Fire the jets to fly\n{jets}: thrust and steer")
			return InputGlyphs.fill("Fly your ship\n{move_up}: thrust    {move}: turn")
		&"dock":
			return InputGlyphs.fill("Fly close to a derelict and slow down\nthen {interact}: dock and start a raid")
	return undock_hint_text()


func _build_hud() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var label := Label.new()
	label.text = "FUEL"
	label.position = Vector2(8, 6)
	label.add_theme_font_size_override("font_size", 8)
	layer.add_child(label)
	_fuel_bar = ProgressBar.new()
	_fuel_bar.position = Vector2(34, 8)
	_fuel_bar.show_percentage = false
	_fuel_bar.max_value = ShipState.MAX_FUEL
	_fuel_fill.bg_color = FUEL_COLOR
	_fuel_bar.add_theme_stylebox_override("fill", _fuel_fill)
	var back := StyleBoxFlat.new() # no content margins, so the bar really is 8 px tall
	back.bg_color = Color(0.1, 0.1, 0.15)
	_fuel_bar.add_theme_stylebox_override("background", back)
	layer.add_child(_fuel_bar)
	_fuel_bar.size = Vector2(100, 8) # after the overrides: the default theme's minimum is taller
	_shield_bar = _make_bar(layer, "SHIELD", 140.0, Color(0.4, 0.6, 1.0), ship.hull_state.shield_max)
	_hull_bar = _make_bar(layer, "HULL", 246.0, Color(0.85, 0.4, 0.3), ship.hull_state.hull_max)
	_credits = Label.new()
	_credits.position = Vector2(8, 20)
	_credits.add_theme_font_size_override("font_size", 8)
	layer.add_child(_credits)
	_notice = Label.new()
	_notice.position = Vector2(8, 328)
	_notice.add_theme_font_size_override("font_size", 8)
	layer.add_child(_notice)
	_tow_panel = PanelContainer.new()
	_tow_panel.visible = false
	_tow_panel.position = Vector2(120, 120)
	_tow_panel.size = Vector2(400, 90)
	layer.add_child(_tow_panel)
	var box := VBoxContainer.new()
	_tow_panel.add_child(box)
	_tow_text = Label.new()
	_tow_text.add_theme_font_size_override("font_size", 8)
	box.add_child(_tow_text)
	var ok := Button.new()
	_ok_button = ok
	ok.text = InputGlyphs.fill("Continue ({interact})")
	InputDevice.hub.device_changed.connect(_on_device_changed)
	ok.add_theme_font_size_override("font_size", 8)
	ok.pressed.connect(_close_tow_panel)
	box.add_child(ok)
	_hint = Label.new()
	_hint.position = Vector2(8, 340)
	_hint.add_theme_font_size_override("font_size", 8)
	layer.add_child(_hint)
	_nav_markers = NavMarkers.new()
	layer.add_child(_nav_markers)
	_undock_hint = PanelContainer.new()
	_undock_hint.visible = false
	_undock_hint.position = Vector2(120, 44)
	layer.add_child(_undock_hint)
	_undock_hint_text = Label.new()
	_undock_hint_text.add_theme_font_size_override("font_size", 8)
	_undock_hint.add_child(_undock_hint_text)
	_engines_label = Label.new() # centred below the undock hint, out of the edge-marker band; before the sector map
	_engines_label.add_theme_font_size_override("font_size", 8)
	_engines_label.add_theme_color_override("font_color", LOW_FUEL_COLOR)
	_engines_label.position = Vector2(0, STALL_TEXT_Y)
	_engines_label.size = Vector2(640, 12)
	_engines_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_engines_label.visible = false
	layer.add_child(_engines_label)
	_flight_label = Label.new() # top right, above the edge markers: flight assist state and the jet keys
	_flight_label.position = Vector2(352, 6)
	_flight_label.size = Vector2(280, 20)
	_flight_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_flight_label.add_theme_font_size_override("font_size", 8)
	layer.add_child(_flight_label)
	if OS.is_debug_build() and debug_build: # #269: bottom right, below the flight label and edge markers
		var dev_hint := Label.new()
		dev_hint.text = DEV_JOIN_HINT
		dev_hint.position = Vector2(432, 340)
		dev_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		dev_hint.add_theme_font_size_override("font_size", 8)
		dev_hint.modulate = Color(1, 1, 1, 0.6)
		dev_hint.name = "DevJoinHint"
		layer.add_child(dev_hint)
		dev_hint.size = Vector2(200, 12) # after add_child, as below: else the 16 px minimum pushes it off the screen
	_keys_hint = Label.new() # #777: bottom right, a row above the dock hint (which can span the width) and the dev hint
	_keys_hint.text = InputGlyphs.fill(KEYS_HINT)
	_keys_hint.add_theme_font_size_override("font_size", 8)
	_keys_hint.position = Vector2(432, 328)
	_keys_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_keys_hint.modulate = Color(1, 1, 1, 0.6)
	layer.add_child(_keys_hint)
	_keys_hint.size = Vector2(200, 12) # after add_child: before it the minimum size is the 16 px default's
	_nav_map = NavMap.new() # last: it covers the HUD
	layer.add_child(_nav_map)
	_nav_map.waypoint_toggled.connect(_on_waypoint_toggled)


## A labelled 8 px bar on the fuel row (shield and hull).
func _make_bar(layer: CanvasLayer, text: String, x: float, color: Color, max_value: float) -> ProgressBar:
	var label := Label.new()
	label.text = text
	label.position = Vector2(x, 6)
	label.add_theme_font_size_override("font_size", 8)
	layer.add_child(label)
	var bar := ProgressBar.new()
	bar.position = Vector2(x + 34.0, 8)
	bar.show_percentage = false
	bar.max_value = max_value
	var fill := StyleBoxFlat.new()
	fill.bg_color = color
	bar.add_theme_stylebox_override("fill", fill)
	var back := StyleBoxFlat.new()
	back.bg_color = Color(0.1, 0.1, 0.15)
	bar.add_theme_stylebox_override("background", back)
	layer.add_child(bar)
	bar.size = Vector2(BAR_WIDTH, 8)
	return bar


## The jet loop, on its own player like the stalker's breath (none headless, so tests stay silent).
func _build_jet_sound() -> void:
	if DisplayServer.get_name() == "headless" and not Sfx.play_headless:
		return
	var s := Sfx.stream(&"jet_thrust")
	if s is AudioStreamWAV:
		var loop := (s as AudioStreamWAV).duplicate() as AudioStreamWAV
		loop.loop_mode = AudioStreamWAV.LOOP_FORWARD
		loop.loop_begin = 0
		loop.loop_end = roundi(loop.get_length() * loop.mix_rate) # samples (the import may compress the data)
		_jet_player = AudioStreamPlayer.new()
		_jet_player.stream = loop
		_jet_player.bus = Sfx.BUS
		_jet_player.volume_db = JET_SILENT_DB
		add_child(_jet_player)


## Jet loop volume for `power` (total jet power fired, 0 to 4): silent at 0, louder with more jets, +3 dB on boost.
static func jet_volume_db(power: float, boost: bool) -> float:
	if power <= 0.0:
		return JET_SILENT_DB
	return lerpf(JET_MIN_DB, JET_MAX_DB, clampf(power / 2.0, 0.0, 1.0)) + (JET_BOOST_DB if boost else 0.0)


func _physics_process(delta: float) -> void:
	var held := _ship_held()
	if held:
		ship.clear_jets()
	else:
		_fly(delta)
	combat.paused = held
	combat.step(delta)
	_update_jet_sound()
	_tick_undock_hint(delta)
	_tick_notice(delta)
	camera.position = ship.position
	_refresh_hud()
	queue_redraw()


func _tick_notice(delta: float) -> void:
	if _notice_left <= 0.0:
		return
	_notice_left -= delta
	# Only its own message: a later notice (a refuel) stays.
	if _notice_left <= 0.0 and _notice.text == ENGAGED_NOTICE:
		_notice.text = ""


## One tick of flight under the ship's own control scheme (ShipData): four jets, or rotate and thrust.
func _fly(delta: float) -> void:
	if ship.scheme == ShipData.SCHEME_ROTATE_THRUST:
		ship.step(delta, Input.get_action_strength("move_up"), Input.get_axis("move_left", "move_right"))
		return
	ship.step_jets(delta, Input.get_action_strength("jet_up"), Input.get_action_strength("jet_down"),
		Input.get_action_strength("jet_left"), Input.get_action_strength("jet_right"), Input.is_action_pressed("ship_boost"))
	ship.aim_turret(aim_direction())
	ship.tick_turret(delta, Input.is_action_pressed("ship_fire"))


## Where the turret points: at the mouse on keyboard and mouse, along the right stick on a pad (the last aim holds
## while the stick rests). Independent of the hull, which never turns.
func aim_direction() -> Vector2:
	if InputDevice.is_pad():
		var v := Input.get_vector("aim_left", "aim_right", "aim_up", "aim_down")
		if v.length() > PAD_AIM_DEADZONE:
			_pad_aim = v.normalized()
		return _pad_aim
	return get_global_mouse_position() - ship.position


func _update_jet_sound() -> void:
	jet_db = jet_volume_db(ship.jet_power(), ship.boosting)
	if _jet_player == null:
		return
	_jet_player.volume_db = jet_db
	_jet_player.pitch_scale = 1.25 if ship.boosting else 1.0
	if jet_db > JET_SILENT_DB and not _jet_player.playing:
		_jet_player.play()
	elif jet_db <= JET_SILENT_DB and _jet_player.playing:
		_jet_player.stop()


## "F: flight assist ON  BOOST" and the jet keys (follows the active device); empty for a ship that rotates.
func flight_hud_text() -> String:
	if ship.scheme != ShipData.SCHEME_FOUR_JET:
		return ""
	var assist := InputGlyphs.fill("{flight_assist}: flight assist ") + ("ON" if ship.flight_assist else "OFF")
	return assist + ("  BOOST" if ship.boosting else "") + "\n" + InputGlyphs.fill("{jets}: jets  {ship_boost}: boost  {ship_fire}: fire")


func _refresh_flight_label() -> void:
	if _flight_label != null:
		_flight_label.text = flight_hud_text()


## Sets or clears the waypoint on `id` (a click or A in the sector map), and saves it with the ship.
func _on_waypoint_toggled(id: StringName) -> void:
	ship.toggle_waypoint(id)
	_nav_map.waypoint = ship.waypoint
	_nav_map.queue_redraw()
	persist()


func _refresh_hud() -> void:
	_fuel_bar.value = ship.fuel
	_fuel_fill.bg_color = LOW_FUEL_COLOR if ship.is_low() else FUEL_COLOR
	var profile := Profile.get_current()
	_credits.text = "CREDITS %d  HOLD %d" % [profile.credits, profile.hold.items().size()]
	_shield_bar.max_value = ship.hull_state.shield_max
	_shield_bar.value = ship.hull_state.shield
	_hull_bar.max_value = ship.hull_state.hull_max
	_hull_bar.value = ship.hull_state.hull
	_engines_label.text = "ENGINES STALLED %.1f s" % combat.stall_time()
	_engines_label.visible = combat.engines_out() and not _undock_hint.visible and not _tow_panel.visible
	_nav_markers.refresh(ship.position, ship.fuel, ship.waypoint)
	_refresh_flight_label()
	var d := Sector.nearest_dock(ship.position)
	_hint.text = "" if d == null else dock_hint_text(d)
	_hint.modulate = Color.WHITE if d == null or ship.slow_enough_to_dock() else TOO_FAST_COLOR
	if not ship.has_fuel():
		_hint.text = "Out of fuel: drifting" + ("" if d == null else "  |  " + _hint.text)
		_hint.text += InputGlyphs.fill("  |  Distress beacon: {distress_beacon} (tow %d cr)") % ship.tow_fee(Sector.dock_by_id(&"hub").position)


## The hint for a dock in reach: the dock key, or how far over the docking speed the ship is (#779). The speed rounds
## up, so a refused ship never reads as being at the limit.
func dock_hint_text(d: Sector.Dock) -> String:
	if ship.slow_enough_to_dock():
		return InputGlyphs.fill("{interact}: dock at %s") % d.title
	return "Too fast to dock at %s: speed %d, max %d" % [d.title, ceili(ship.velocity.length()), int(ShipState.DOCK_MAX_SPEED)]


## Saves the ship (fuel, position, last dock) into the profile and writes it, so quitting in space resumes here.
## Called on a dock, a tow, a quit and a window close, never per frame. A stack held in the ship inventory is in no grid,
## so it goes back first; with no room for it nothing is written, and the last empty-hand save stays on disk (#777).
func persist() -> void:
	if inventory != null and not inventory.release_held():
		return
	ship.save_snapshot()
	var profile := Profile.get_current()
	profile.ship = ship.to_dict()
	profile.save()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and ship != null:
		persist()


func _unhandled_input(event: InputEvent) -> void:
	if pause_menu.is_open or inventory != null: # #777: no game key reaches the ship under them
		return
	if OS.is_debug_build() and debug_build and event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F7:
		get_viewport().set_input_as_handled()
		join_dev_server()
		return
	if _nav_map.visible: # the sector map (#203) owns the keys: M or Esc closes it, E and B do nothing under it
		if event.is_action_pressed("sector_map") or event.is_action_pressed("ui_cancel"):
			get_viewport().set_input_as_handled()
			_nav_map.close()
		elif (event.is_action_pressed("ui_down") or event.is_action_pressed("ui_up")) and not event is InputEventJoypadMotion: # the left stick wobbles: only keys and the D-pad pick a row
			get_viewport().set_input_as_handled() # pick a row (pad or keyboard)
			_nav_map.step_selection(1 if event.is_action_pressed("ui_down") else -1)
		elif event.is_action_pressed("ui_accept"):
			get_viewport().set_input_as_handled() # set or clear the waypoint on the picked row
			_nav_map.toggle_selected()
		elif event.is_action_pressed("interact") or event.is_action_pressed("distress_beacon"):
			get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("sector_map") and not _tow_panel.visible:
		get_viewport().set_input_as_handled()
		open_sector_map()
		return
	if event.is_action_pressed("inventory") and not _tow_panel.visible:
		get_viewport().set_input_as_handled()
		open_inventory()
		return
	if event.is_action_pressed("flight_assist") and not _tow_panel.visible and ship.scheme == ShipData.SCHEME_FOUR_JET:
		get_viewport().set_input_as_handled()
		toggle_flight_assist()
		return
	if event.is_action_pressed("interact"):
		get_viewport().set_input_as_handled()
		if _tow_panel.visible:
			_close_tow_panel()
		else:
			dock()
	elif event.is_action_pressed("distress_beacon") and not _tow_panel.visible and beacon():
		get_viewport().set_input_as_handled() # only when it acted: B is also the battery swap in a raid


## Flight assist on or off (F, a pad face button). Only a four-jet ship has it.
func toggle_flight_assist() -> void:
	ship.flight_assist = not ship.flight_assist
	_refresh_flight_label()


func open_sector_map() -> void:
	_nav_map.open(ship.position, ship.heading, ship.fuel, ship.waypoint)
	if _undock_hint_active and FLIGHT_STEPS[_flight_step] == &"map":
		_advance_flight_prompt() # opening the map is what that prompt asks for
	_tick_undock_hint(0.0) # hides the hint now, not next frame


## #777: the hold, loadout, pouch and worn gear, over the map. Refused while pirates are on the ship: the inventory pauses
## combat, so it would let cargo leave the hold ahead of a boarding.
func open_inventory() -> void:
	if inventory != null:
		return
	if combat.engaged():
		_notice.text = ENGAGED_NOTICE
		_notice_left = NOTICE_SECONDS
		return
	var layer := CanvasLayer.new()
	layer.layer = INVENTORY_LAYER
	add_child(layer)
	inventory = ShipInventory.new()
	inventory.closed.connect(_close_inventory)
	layer.add_child(inventory)
	_tick_undock_hint(0.0) # hides the hint now, not next frame


func _close_inventory() -> void:
	var layer := inventory.get_parent() as CanvasLayer
	layer.visible = false
	inventory.set_process_input(false) # freed at the end of the frame: no second close from it meanwhile
	layer.queue_free()
	inventory = null


func _close_tow_panel() -> void:
	_tow_panel.visible = false


## Sends the distress beacon. Only works when the tank is dry (false otherwise). Either a tow ship answers, and you
## pay the fee (what credits you have, if short, so a broke ship is never stranded), or, with PIRATE_CHANCE, pirates
## answer: a stub (the fight is the pirates ticket) that tows you anyway, free. Both drop you at the hub, refuelled.
## `roll` (0..1) forces the dice for tests; negative draws one.
func beacon(roll := -1.0) -> bool:
	if ship.has_fuel():
		return false
	if roll < 0.0:
		roll = rng.randf()
	var hub := Sector.dock_by_id(&"hub")
	var profile := Profile.get_current()
	var msg: String
	if roll < ShipState.PIRATE_CHANCE:
		msg = "Pirates answered!\n(The fight is not built yet.)\nThey tow you to the hub anyway. Tank refilled."
	else:
		var fee := mini(ship.tow_fee(hub.position), profile.credits)
		profile.credits -= fee
		msg = "A tow ship answers.\nFee: %d credits.\nTowed to %s. Tank refilled." % [fee, hub.title]
	ship.refuel()
	ship.place(hub.position + Sector.UNDOCK_OFFSET, 0.0)
	ship.last_dock = hub.id
	persist()
	_tow_text.text = msg
	_tow_panel.visible = true
	return true


## Docks at the dock point in reach; false when none is, or the ship is stalled or too fast (#779). Hub: refuel and open
## the stash. Derelict: start a raid.
func dock() -> bool:
	var d := Sector.nearest_dock(ship.position)
	if d == null or not combat.can_dock() or not ship.slow_enough_to_dock():
		return false
	docked.emit(d.id)
	if _undock_hint_active:
		_end_flight_prompts() # docking is what the last prompt teaches: done
	ship.last_dock = d.id
	if ship.waypoint == d.id: # arrived: the waypoint is done
		ship.waypoint = &""
	if d.kind == Sector.HUB:
		buy_fuel()
		Profile.get_current().unload_hold() # the hold's cargo goes to the stash (D1)
		ship.hull_state.repair() # free repairs at the hub (D6)
		ship.place(d.position + Sector.UNDOCK_OFFSET, 0.0)
		persist()
		_go(STASH_SCENE)
	else:
		ship.place(d.position + Sector.UNDOCK_OFFSET, 0.0) # a raid result puts you back beside the derelict
		persist()
		if not NetLaunch.online.is_empty(): # #801: the director names the raid; nothing is boarded or marked here
			FindingRaid.derelict = String(d.id)
			_go(FindingRaid.SCENE)
			return true
		ShipState.raid_from_space = true
		ShipState.raid_dock = d.id
		Profile.get_current().begin_raid()
		_go(RAID_SCENE)
	return true


## The sim says a pirate boarded the stalled ship: park it here with a full shield, save the ship and both flags in one
## write (a crash resolves as a lost boarding), then the boarding scene.
func _on_boarded(boarders: int, seed_value: int) -> void:
	boarded_at = ship.position
	ship.hull_state.prepare_for_boarding()
	ship.place(ship.position, 0.0)
	var profile := Profile.get_current()
	profile.mark_boarding_started(ship.to_dict())
	Boarding.begin(boarders, seed_value)
	profile.begin_raid()
	ShipState.raid_from_space = true
	ShipState.raid_dock = &""
	_go(RAID_SCENE)


## Hull 0 (D4 stub, one ship type): the same starter shuttle at the hub, hold gone, one save.
func _on_ship_lost() -> void:
	var hub := Sector.dock_by_id(&"hub")
	ship.place(hub.position + Sector.UNDOCK_OFFSET, 0.0)
	ship.hull_state.repair()
	ship.refuel()
	ship.last_dock = hub.id
	ship.waypoint = &""
	Profile.get_current().lose_ship(ship.to_dict())
	ShipState.last_notice = "Your ship was destroyed: the hold is lost. A new shuttle waits at the hub."
	_go(STASH_SCENE)


## Buys fuel at the hub, FUEL_PRICE credits per unit, as many units as the credits cover (a partial refuel). False
## when the tank is not full afterwards. The result goes to ShipState.last_notice, since the stash screen replaces
## this scene in the same call and shows it there.
func buy_fuel() -> bool:
	var profile := Profile.get_current()
	var before := ship.fuel
	var need := ship.refuel_cost()
	var cost := ship.buy_refuel(profile.credits)
	profile.credits -= cost
	var msg := ""
	if need == 0:
		msg = "" # already full
	elif cost == 0:
		msg = "No fuel bought: need %d credits" % need
	elif cost < need:
		msg = "Bought %d fuel for %d credits: tank not full" % [roundi(ship.fuel - before), cost]
	else:
		msg = "Refuelled: %d credits" % cost
	_notice.text = msg
	ShipState.last_notice = msg
	return ship.fuel >= ShipState.MAX_FUEL


## #269: F7 in a debug build. Saves the ship first, then starts the dev join through the scene-change seam.
func join_dev_server() -> void:
	if not (OS.is_debug_build() and debug_build): # a release build never joins, whatever a caller set
		return
	Profile.get_current().begin_raid() # #408: a dev-join raid is a raid start too
	persist()
	NetLaunch.start_dev_join(get_tree(), _go, true)


func _go(path: String) -> void:
	if scene_changer.is_valid():
		scene_changer.call(path)
	else:
		get_tree().change_scene_to_file.call_deferred(path)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, Sector.SIZE), Color(0.02, 0.02, 0.05))
	for s in _stars:
		draw_rect(Rect2(s, Vector2(2, 2)), Color(0.7, 0.75, 0.9, 0.6))
	for d in Sector.docks():
		var col := Color(0.3, 0.8, 1.0) if d.kind == Sector.HUB else Color(0.9, 0.5, 0.3)
		draw_circle(d.position, 20.0 if d.kind == Sector.HUB else 14.0, col)
		draw_arc(d.position, Sector.DOCK_RADIUS, 0.0, TAU, 32, col * Color(1, 1, 1, 0.4))
		var is_wp: bool = d.id == ship.waypoint # the waypoint (#201): a yellow ring and a WP tag on its dock
		var wl_text := NavMap.world_label_text(d.title, is_wp)
		var wl := NavMap.world_label_rect(wl_text, d.position)
		draw_string(ThemeDB.fallback_font, wl.position + Vector2(0, ThemeDB.fallback_font.get_ascent(NavInfo.FONT_SIZE)), wl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, NavInfo.FONT_SIZE, NavMap.WAYPOINT_COLOR if is_wp else col)
		if is_wp:
			draw_arc(d.position, Sector.DOCK_RADIUS + 6.0, 0.0, TAU, 40, NavMap.WAYPOINT_COLOR, 1.0)
	_draw_pirates()
	var p := ship.position
	if ship.scheme == ShipData.SCHEME_FOUR_JET:
		_draw_four_jet_ship(p)
		return
	var fwd := Vector2.UP.rotated(ship.heading)
	var side := fwd.orthogonal()
	draw_colored_polygon(PackedVector2Array([p + fwd * 10, p - fwd * 7 + side * 6, p - fwd * 4, p - fwd * 7 - side * 6]), Color(0.9, 0.9, 0.95))


## Pirates and their shots, only those near the screen (no edge markers for them).
func _draw_pirates() -> void:
	var view := Rect2(camera.position - Vector2(340, 200), Vector2(680, 400))
	for pirate in combat.pirates:
		if not view.has_point(pirate.position):
			continue
		var pp: Vector2 = pirate.position
		draw_colored_polygon(PackedVector2Array([pp + Vector2(0, -9), pp + Vector2(8, 7), pp + Vector2(0, 3), pp + Vector2(-8, 7)]), PIRATE_COLOR)
		if pirate.hull_state.shield > 0.0:
			draw_arc(pp, 12.0, 0.0, TAU, 20, Color(0.4, 0.6, 1.0, 0.7), 1.0)
	for s in combat.shots:
		if view.has_point(s.pos):
			draw_circle(s.pos, 2.0, Color(1.0, 0.3, 0.2))


## The four-jet ship (#201): a hull that keeps its orientation, a nozzle on each side with a flame while its jet fires
## (the flame points away from the hull; the ship goes the other way), and a turret that follows the aim.
func _draw_four_jet_ship(p: Vector2) -> void:
	var outward := {ShipState.JET_BOTTOM: Vector2.DOWN, ShipState.JET_TOP: Vector2.UP, ShipState.JET_RIGHT: Vector2.RIGHT, ShipState.JET_LEFT: Vector2.LEFT}
	var flame_col := BOOST_FLAME_COLOR if ship.boosting else FLAME_COLOR
	for j in ShipState.JETS:
		var dir: Vector2 = outward[j]
		var side := dir.orthogonal()
		var nozzle := p + dir * 8.0
		draw_rect(Rect2(nozzle - Vector2(3, 3) + dir * 1.0, Vector2(6, 6)), Color(0.45, 0.47, 0.55)) # the visible thruster
		var power: float = ship.jets[j]
		if power > 0.0:
			var flame_len := FLAME_LENGTH * power * (1.0 + 0.25 * sin(Time.get_ticks_msec() * 0.05)) + 3.0
			var base := nozzle + dir * 3.0
			draw_colored_polygon(PackedVector2Array([base + side * 2.5, base + dir * flame_len, base - side * 2.5]), flame_col)
			draw_colored_polygon(PackedVector2Array([base + side * 1.2, base + dir * flame_len * 0.55, base - side * 1.2]), Color(1, 1, 0.85))
	draw_rect(Rect2(p - Vector2(7, 7), Vector2(14, 14)), Color(0.9, 0.9, 0.95))
	draw_rect(Rect2(p - Vector2(7, 7), Vector2(14, 14)), Color(0.35, 0.37, 0.45), false, 1.0)
	draw_circle(p, 4.0, Color(0.3, 0.32, 0.4))
	draw_line(p, p + ship.turret_dir() * 12.0, Color(0.95, 0.4, 0.3), 2.0)
	for b in ship.bolts:
		draw_circle(b.pos, 1.5, Color(1.0, 0.85, 0.4))
	if not InputDevice.is_pad(): # aim reticle at the mouse
		var m := get_global_mouse_position()
		draw_arc(m, 4.0, 0.0, TAU, 12, Color(0.95, 0.4, 0.3, 0.8), 1.0)
