class_name StashScreen
extends Control
## Between-raid screen (640x360): stash, loadout and pouch grids. Click quick-moves an item between stash and
## loadout, shift-click moves it to the pouch. Start Raid / Enter begins the next raid with the loadout.
## Pad (#102): while the pad is the active device the grids, armor boxes and attachment boxes take focus; the d-pad
## moves a cell cursor and focus neighbours link the panels; A clicks, Y shift-clicks. No pad focus while keyboard/mouse
## is active.

const CELL := 20
const BACKGROUND := Color(0.06, 0.07, 0.09)
## The stash grid shows at most this many rows; a taller one (upgraded, #688) scrolls (mouse wheel, pad cursor), so the
## armor, buttons and level line below it keep their places inside 640x360 at the 10x14 top tier.
const STASH_VIEW_ROWS := 8
const LOADOUT_HINT := "Guns in your loadout are the guns you raid with."
const MAIN_SCENE := "res://scenes/main.tscn"
## One-time hint on the first hub visit after the guided raid (#691). Short enough to end well left of the tab at x 470.
const HUB_HINT := "Sell loot at the Trader.  Your loadout is your raid kit.  Undock to find raids."
## Small dim hint (#186): Esc opens the menu, which has Quit to desktop.
const ESC_HINT := "{menu}: menu" # {menu} = Esc / the pad Menu button (#152)
const KBM_HELP := "Click: hold  Right-click: half  Shift: move  Ctrl: pouch  On gun: attach  {ui_accept}: raid" # #179, #380
const PAD_HELP := "{ui_accept}: move, wear, attach   {ui_select}: pouch   {dpad}: move   {ui_accept} on Start Raid: start"

const KBM_HELP_DOCKED := "Click: hold  Right-click: half  Shift: move  Ctrl: pouch  On gun: attach  Undock: leave" # #179, #380
const PAD_HELP_DOCKED := "{ui_accept}: move, wear, attach   {ui_select}: pouch   {dpad}: move   Undock to leave"

var profile: Profile
var _start_btn: Button # #199: shown only while a raid may start from here
var _undock_btn: Button
var _dev_btn: Button # #269: "Join dev server", debug builds only (null otherwise)
## Tests set this to spy on the dev-join scene change (#269); invalid = switch the real scene.
var dev_join_changer := Callable()
var _notice: Label
## Scav kit state line (#336), near Start Raid / Undock; empty text when it does not apply.
var _scav_label: Label
var _scav_accum := 0.0
var _hint: Label
var _upgrade_btn: Button # stash upgrade (#688)
var _upgrade_why: Label # why the upgrade cannot be bought; empty when it can
var _esc_hint: Label
var _credits_label: Label
var _trader_panel: Control
var _trader_hint: Label
var _trader_on := false
## Repair section of the trader tab (#99): one button per worn stash item, rebuilt by refresh_repairs.
var _repair_box: Control
var _repair_buttons := {}
## Pad focus chain of the trader (#298): the tab, the stock buttons, then the repair rows; Left returns to the loadout.
var _trader_tab: Button
var _loadout_grid: Control
var _stock_buttons: Array[Button] = []
var _bench_btn: Button # Workbench toggle (#299)
var _replay_btn: Button # Replay tutorial (#299)
var _workbench: WorkbenchPanel
var _level_label: Label
var _xp_bar: ProgressBar
## Hover tooltip (#115): shown by the grids and armor slots; a pad cursor calls show_tip / hide_tip the same way.
var _tip: ItemTooltip
var _help: Label
var _hub_hint: Label
var quit_btn: Button
## The Esc menu (#108); the Quit button (#186) goes through its quit_to_desktop, and tests swap in a spy.
var pause_menu: PauseMenu
## Focusable only while the pad is active (#102): the grids and armor boxes.
var _pad_nav: Array[Control] = []
## Stack on the mouse cursor (#179: right-click half, drag-paint). All count changes happen inside StackCursor / Inventory.
var cursor := StackCursor.new()
var _drag: Dictionary = {} # a press made while holding: {button, targets}, resolved on release
var _held_view: Control


## The grid this screen calls home: what quick-move, taking armor off, removing an attachment and putting a held stack
## back use. The stash here; ShipInventory (#777) answers with the ship's hold.
func home_grid() -> Inventory:
	return profile.stash


func home_name() -> String:
	return "stash"


func _add_background() -> void:
	var bg := ColorRect.new()
	bg.color = BACKGROUND
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)


func _ready() -> void:
	MouseCapture.release() # menu screen: show the OS cursor (#55)
	get_tree().paused = false
	pause_menu = PauseMenu.new() # Esc menu (#108)
	add_child(pause_menu)
	profile = Profile.get_current()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	_add_background()
	var stash_grid := _add_grid("STASH", profile.stash, Vector2(16, 40), STASH_VIEW_ROWS)
	var loadout_grid := _add_grid("LOADOUT", profile.loadout, Vector2(250, 40))
	var pouch_grid := _add_grid("POUCH (kept on death)", profile.pouch, Vector2(250, 190))
	_build_upgrade_button()
	_add_armor_slots(Vector2(16, 228))
	_add_attachment_boxes()
	_help = _label(help_text(true, InputDevice.is_pad()), Vector2(12, 8))
	_help.add_theme_color_override("font_color", Color(0.6, 0.65, 0.7))
	if profile.hub_hint_pending:
		_hub_hint = _label(HUB_HINT, Vector2(12, 20))
		_hub_hint.add_theme_color_override("font_color", Color(1.0, 0.9, 0.5))
		profile.mark_hub_hint_shown()
	_notice = _label("", Vector2(250, 250))
	_notice.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	if not ShipState.last_notice.is_empty(): # the hub dock's refuel result (#160)
		_notice.text = ShipState.last_notice if _notice.text.is_empty() else _notice.text + "  |  " + ShipState.last_notice
		ShipState.last_notice = ""
	var btn := Button.new()
	btn.text = "Start Raid"
	btn.add_theme_font_size_override("font_size", 8)
	btn.position = Vector2(16, 320)
	btn.pressed.connect(start_raid)
	btn.visible = can_start_raid() # #199: past the tutorial raids start by docking at a derelict
	add_child(btn)
	btn.size = Vector2(100, 24) # after add_child: the minimum size reflects the 8 px override, not the 16 px default
	if dev_join_available(): # #269: debug builds only; absent (not just hidden) in a release build
		_dev_btn = Button.new()
		_dev_btn.text = "Join dev server"
		_dev_btn.add_theme_font_size_override("font_size", 8)
		_dev_btn.position = Vector2(224, 296) # beside Undock (x 124..206), clear of Start Raid and the hint
		_dev_btn.pressed.connect(join_dev_server)
		add_child(_dev_btn)
		_dev_btn.size = Vector2(100, 24)
		_dev_btn.focus_mode = Control.FOCUS_NONE
		_pad_nav.append(_dev_btn)
	_hint = _label(LOADOUT_HINT, Vector2(270, 326))
	_scav_label = _label("", Vector2(270, 340)) # #336
	_scav_label.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	refresh_scav_label()
	profile.loadout.changed.connect(refresh_scav_label) # a gun dragged in or out updates the line at once
	profile.stash.changed.connect(refresh_scav_label)
	profile.stash.changed.connect(refresh_stash_upgrade) # alloy in the stash gates the upgrade
	_hint.add_theme_color_override("font_color", Color(0.6, 0.65, 0.7))
	btn.focus_mode = Control.FOCUS_NONE # Tab never lands on a button; Enter is handled by the screen (#100)
	var replay := Button.new()
	replay.text = "Replay tutorial"
	replay.add_theme_font_size_override("font_size", 8)
	replay.position = Vector2(16, 296)
	replay.focus_mode = Control.FOCUS_NONE # matches the other stash buttons (#100)
	replay.pressed.connect(replay_tutorial)
	add_child(replay)
	replay.size = Vector2(100, 18)
	var undock := Button.new() # #157: back out to the space map
	undock.text = "Undock"
	undock.add_theme_font_size_override("font_size", 8)
	undock.position = Vector2(124, 296)
	undock.size = Vector2(60, 18)
	undock.focus_mode = Control.FOCUS_NONE
	undock.pressed.connect(undock_to_space)
	add_child(undock)
	_esc_hint = _label(InputGlyphs.fill(ESC_HINT), Vector2(572, 320)) # #186: Esc opens the menu with Quit
	_esc_hint.add_theme_color_override("font_color", Color(0.6, 0.65, 0.7))
	quit_btn = Button.new() # #186: the stash is the first screen after boot, so this is also the title-screen quit
	quit_btn.text = "Quit"
	quit_btn.add_theme_font_size_override("font_size", 8)
	quit_btn.position = Vector2(572, 336)
	quit_btn.focus_mode = Control.FOCUS_NONE
	quit_btn.pressed.connect(quit_game)
	add_child(quit_btn)
	quit_btn.size = Vector2(52, 18)
	_credits_label = _label("", Vector2(470, 8))
	_credits_label.add_theme_color_override("font_color", Color(0.5, 1.0, 0.6))
	var tab := Button.new()
	tab.text = "Trader"
	tab.toggle_mode = true
	tab.add_theme_font_size_override("font_size", 8)
	tab.position = Vector2(470, 22)
	tab.toggled.connect(set_trader_open)
	tab.focus_mode = Control.FOCUS_NONE
	add_child(tab)
	tab.size = Vector2(60, 16)
	var bench := Button.new() # Workbench (#126): crafts ammo and meds from stash salvage; the panel is WorkbenchPanel
	bench.text = "Workbench"
	bench.toggle_mode = true
	bench.add_theme_font_size_override("font_size", 8)
	bench.position = Vector2(534, 22)
	bench.focus_mode = Control.FOCUS_NONE
	add_child(bench)
	bench.size = Vector2(70, 16) # after add_child, like tab: the font's minimum size would override it before
	_workbench = WorkbenchPanel.new()
	_workbench.position = Vector2(470, 44) # the trader column; the two toggles are mutually exclusive
	_workbench.visible = false
	add_child(_workbench)
	_workbench.setup(profile)
	bench.toggled.connect(func(on: bool) -> void:
		_workbench.visible = on
		if on:
			tab.button_pressed = false)
	tab.toggled.connect(func(on: bool) -> void:
		if on:
			bench.button_pressed = false)
	_trader_tab = tab
	_loadout_grid = loadout_grid
	_pad_nav.append(tab) # #298: the trader is pad-reachable
	_bench_btn = bench # #299: so are the Workbench toggle and Replay tutorial
	_replay_btn = replay
	_pad_nav.append(bench)
	_pad_nav.append(replay)
	_link(tab, SIDE_RIGHT, bench)
	bench.set_focus_neighbor(SIDE_RIGHT, bench.get_path_to(bench)) # the stash's right edge: Right and Up stay put
	bench.set_focus_neighbor(SIDE_TOP, bench.get_path_to(bench))
	_workbench.pad_anchor = bench
	_workbench.relink_pad_focus()
	_build_trader_panel()
	_update_credits()
	_build_level_display()
	_tip = ItemTooltip.attach(self)
	_link_pad_focus(stash_grid, loadout_grid, pouch_grid, btn, tab)
	_start_btn = btn
	_undock_btn = undock
	_pad_nav.append(quit_btn) # #186: pad A reaches Quit; appended last so the grids keep initial focus
	_relink_exit_focus()
	_add_held_view()
	InputDevice.hub.device_changed.connect(_apply_device)
	_apply_device(InputDevice.current, false)


## The stack on the cursor (#179): added last, so drawn on top.
func _add_held_view() -> void:
	_held_view = HeldView.new()
	_held_view.screen = self
	_held_view.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_held_view)


## Explicit focus neighbours for pad navigation (#102); anything not linked falls back to Godot's nearest control.
func _link_pad_focus(stash_grid: Control, loadout_grid: Control, pouch_grid: Control, start: Control, trader_tab: Control) -> void:
	_link(stash_grid, SIDE_BOTTOM, _upgrade_btn)
	_link_gear_focus(stash_grid, _upgrade_btn, loadout_grid, pouch_grid)
	_link(loadout_grid, SIDE_RIGHT, trader_tab)
	_link_exit_focus(start)


## The focus links every screen with these grids and gear boxes has: `home` is the left grid, `above_armor` the control
## over the armor row.
func _link_gear_focus(home: Control, above_armor: Control, loadout_grid: Control, pouch_grid: Control) -> void:
	var armor := _pad_nav.filter(func(c: Control) -> bool: return c is ArmorSlotView)
	_link(home, SIDE_RIGHT, loadout_grid)
	_link(above_armor, SIDE_BOTTOM, armor[0])
	_link(loadout_grid, SIDE_BOTTOM, pouch_grid)
	for i in armor.size():
		armor[i].set_focus_neighbor(SIDE_TOP, armor[i].get_path_to(above_armor))
		if i > 0:
			_link(armor[i - 1], SIDE_RIGHT, armor[i])
	# #380: the attachment boxes, a column between the last armor box and the pouch; Down from the last is the exit
	# (_link_exit_focus).
	var att := _att_boxes
	_link(armor[armor.size() - 1], SIDE_RIGHT, att[0])
	_link(att[0], SIDE_RIGHT, pouch_grid)
	att[0].set_focus_neighbor(SIDE_TOP, att[0].get_path_to(home))
	for i in range(1, att.size()):
		_link(att[i - 1], SIDE_BOTTOM, att[i])
		att[i].set_focus_neighbor(SIDE_LEFT, att[i].get_path_to(armor[armor.size() - 1]))
		att[i].set_focus_neighbor(SIDE_RIGHT, att[i].get_path_to(pouch_grid))


## a's neighbour on `side` is b, and b's on the opposite side is a.
func _link(a: Control, side: Side, b: Control) -> void:
	a.set_focus_neighbor(side, a.get_path_to(b))
	b.set_focus_neighbor((side + 2) % 4 as Side, b.get_path_to(a))


## The help line for one device (#152): raid is true when Start Raid is available, false when docked.
static func help_text(raid: bool, pad: bool) -> String:
	var t: String = (PAD_HELP if raid else PAD_HELP_DOCKED) if pad else (KBM_HELP if raid else KBM_HELP_DOCKED)
	return InputGlyphs.fill_for(t, pad)


## The Trader tab's hint for one device (#152).
static func trader_hint_text(pad: bool) -> String:
	if pad:
		return InputGlyphs.fill_for("{ui_accept}: sell item (%d%%)\n{ui_accept} below: buy" % Profile.SELL_PERCENT, true)
	return "Click item: sell (%d%%)\nClick below: buy" % Profile.SELL_PERCENT


## Pad focus follows the active device (#102): focusable and focused while the pad is active; released (so Tab and
## Space behave as before) when keyboard/mouse takes over.
func _apply_device(_device: int, release := true) -> void:
	var pad := InputDevice.is_pad()
	refresh_raid_ui()
	_help.text = help_text(can_start_raid(), pad)
	_trader_hint.text = trader_hint_text(pad)
	_esc_hint.text = InputGlyphs.fill(ESC_HINT) # prompts follow the device (#152)
	_set_pad_focus(pad)
	for b: Button in _repair_buttons.values(): # rebuilt by refresh_repairs, so not in _pad_nav (#298)
		b.focus_mode = Control.FOCUS_ALL if pad else Control.FOCUS_NONE
	_workbench.relink_pad_focus() # recipe rows (#299)
	_follow_focus(pad, release)


func _set_pad_focus(pad: bool) -> void:
	for c in _pad_nav:
		c.focus_mode = Control.FOCUS_ALL if pad else Control.FOCUS_NONE


## Focuses the first pad control while the pad is active, or releases the focus when keyboard/mouse takes over.
func _follow_focus(pad: bool, release: bool) -> void:
	if pad and get_viewport().gui_get_focus_owner() == null:
		_pad_nav[0].grab_focus()
	elif not pad and release and not get_viewport().gui_get_focus_owner() is LineEdit: # #778: typing a call code
		get_viewport().gui_release_focus()


func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo \
			and (event.keycode == KEY_ENTER or event.keycode == KEY_KP_ENTER):
		get_viewport().set_input_as_handled() # swallowed even when no raid starts: Enter must not leak to other UI
		start_raid()


## #186: quit to desktop from the stash. The profile is saved first, then the Esc menu's own quit path runs.
func quit_game() -> void:
	if not release_held():
		return
	profile.save()
	pause_menu.quit_to_desktop()


func undock_to_space() -> void:
	if not release_held():
		return
	ShipState.raid_from_space = false
	ShipState.raid_dock = &""
	get_tree().change_scene_to_file(SpaceMap.SPACE_SCENE)


## #199: the hub stash starts a raid only for the guided first raid (tutorial pending) or in debug builds.
static func raid_start_allowed(tutorial_done: bool, debug: bool) -> bool:
	return debug or not tutorial_done


## Tests set this to 0 (gate off) or 1 (gate on) to pin the debug gate; -1 reads DebugGate.
var debug_gate_override := -1
## #269: -1 lets the build decide the dev join (OS.is_debug_build()); 0 pins it off for a test. It can only turn the feature
## off: a release build never joins, whatever is set.
var dev_join_override := -1


func can_start_raid() -> bool:
	var debug := DebugGate.on() if not (OS.is_debug_build() and debug_gate_override >= 0) else debug_gate_override == 1
	return raid_start_allowed(profile.tutorial_done, debug)


## #199: recompute the Start Raid button and pad focus from the current route; runs on every device change too.
func refresh_raid_ui() -> void:
	if _start_btn != null:
		_start_btn.visible = can_start_raid()
		_relink_exit_focus()


## With Start Raid hidden the pad's way down is Undock (it joins the pad focus set), never the hidden button.
func _relink_exit_focus() -> void:
	var exit: Control = _start_btn if _start_btn.visible else _undock_btn
	if not _start_btn.visible and not _pad_nav.has(_undock_btn):
		_pad_nav.append(_undock_btn)
		_undock_btn.focus_mode = Control.FOCUS_ALL if InputDevice.is_pad() else Control.FOCUS_NONE
	_link_exit_focus(exit)
	var first_armor: Control = _pad_nav.filter(func(n: Control) -> bool: return n is ArmorSlotView)[0]
	# Replay tutorial (#299) hangs off the exit the way it sits on screen: left of Undock, above Start Raid. Down from
	# the armor still lands on the exit, so a pad player never resets the tutorial by accident.
	_replay_btn.set_focus_neighbor(SIDE_TOP, _replay_btn.get_path_to(first_armor))
	_replay_btn.set_focus_neighbor(SIDE_LEFT, _replay_btn.get_path_to(_replay_btn))
	if exit == _undock_btn:
		_link(_replay_btn, SIDE_RIGHT, exit)
		_replay_btn.set_focus_neighbor(SIDE_BOTTOM, _replay_btn.get_path_to(_replay_btn))
	else:
		_link(_replay_btn, SIDE_BOTTOM, exit)
		_replay_btn.set_focus_neighbor(SIDE_RIGHT, _replay_btn.get_path_to(_replay_btn))
	if _dev_btn != null: # #269: always visible in debug, so a pad can reach it from the exit button
		exit.set_focus_neighbor(SIDE_RIGHT, exit.get_path_to(_dev_btn))
		_dev_btn.set_focus_neighbor(SIDE_LEFT, _dev_btn.get_path_to(exit))
		_dev_btn.set_focus_neighbor(SIDE_TOP, _dev_btn.get_path_to(exit))


## Down from the armor row and the last attachment box is `exit`; Up from it is the first armor box.
func _link_exit_focus(exit: Control) -> void:
	var armor := _pad_nav.filter(func(c: Control) -> bool: return c is ArmorSlotView)
	for c: Control in armor:
		c.set_focus_neighbor(SIDE_BOTTOM, c.get_path_to(exit))
	_att_boxes.back().set_focus_neighbor(SIDE_BOTTOM, _att_boxes.back().get_path_to(exit)) # #380
	exit.set_focus_neighbor(SIDE_TOP, exit.get_path_to(armor[0]))


## #336: the scav kit line, read from Profile (its clock is injectable). Counts down while the screen is open, refreshed at most once a second.
func _process(delta: float) -> void:
	_scav_accum += delta
	if _scav_accum >= 1.0:
		_scav_accum = 0.0
		refresh_scav_label()


func refresh_scav_label() -> void:
	if _scav_label != null and profile != null:
		_scav_label.text = ScavUi.stash_text(profile)


func start_raid() -> void:
	if not release_held():
		return
	if not can_start_raid():
		return
	_enter_raid()


## #269: the dev join button exists only in a debug build (OS.is_debug_build()), deliberately not behind DebugGate (#119), so
## HG2 works from `godot --path .`; `dev_join_override` 0 pins the release branch for tests.
func dev_join_available() -> bool:
	return OS.is_debug_build() and dev_join_override != 0


## #269: leave for a networked raid on the local dev server. Releases the held stack and saves like the other exits.
func join_dev_server() -> void:
	if not dev_join_available() or not release_held():
		return
	profile.begin_raid() # #408: a dev-join raid is a raid start too, so it gets the kit and the cooldown
	profile.save()
	HitchLog.note("scene change: dev join")
	NetLaunch.start_dev_join(get_tree(), dev_join_changer, true)


## The raid hand-off; a seam so tests can spy on it without changing scene.
func _enter_raid() -> void:
	ShipState.raid_from_space = false # a raid from the stash returns to the stash
	ShipState.raid_dock = &"" # #414: no dock id, no count
	profile.begin_raid() # #408: the kit and its cooldown belong to the raid start, never to opening the screen
	_load_raid_scene()


## The scene change itself; a seam so tests can run the real kit logic without leaving the screen.
func _load_raid_scene() -> void:
	HitchLog.note("scene change: raid")
	get_tree().change_scene_to_file(MAIN_SCENE)


## The hover tooltip text for a stack (#115); the hook a pad cursor uses too.
func tooltip_for(stack: ItemStack) -> String:
	return ItemTooltip.tooltip_for(stack)


## Shows the tooltip for `stack` near `at` (screen coordinates); null hides it.
func show_tip(stack: ItemStack, at: Vector2) -> void:
	if _tip != null:
		_tip.show_for(stack, at, size)


func hide_tip() -> void:
	if _tip != null:
		_tip.hide_tip()


## "Replay tutorial" (#103): the next raid is the guided one, started now.
func replay_tutorial() -> void:
	profile.replay_tutorial()
	start_raid()


func _label(text: String, pos: Vector2) -> Label:
	var l := Label.new()
	l.text = text
	l.position = pos
	l.add_theme_font_size_override("font_size", 8)
	l.add_theme_color_override("font_color", Color(0.9, 0.95, 1))
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 2)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(l)
	return l


func _add_grid(title: String, inv: Inventory, pos: Vector2, max_rows := 0) -> GridView:
	_label(title, pos - Vector2(0, 12))
	var g := GridView.new()
	g.inv = inv
	g.max_rows = max_rows
	g.clip_contents = true
	g.screen = self
	g.position = pos
	g.fit()
	g.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(g)
	inv.changed.connect(g.queue_redraw)
	inv.changed.connect(g.fit) # pockets add a row (#14); bound to g so it disconnects when the screen is freed
	g.focus_mode = Control.FOCUS_NONE
	g.focus_entered.connect(g.queue_redraw)
	g.focus_exited.connect(g.queue_redraw)
	_pad_nav.append(g)
	return g


func on_item_clicked(stack: ItemStack, shift: bool) -> void:
	hide_tip()
	if not release_held(): # these actions save the profile: the held stack goes back into a grid first (#179)
		return
	if _trader_on:
		# Trader tab: click sells a whole stack from the stash or pouch (Profile decides; loadout is ignored).
		var paid := profile.sell(stack)
		if paid > 0:
			_toast("Sold %s for %d" % [stack.def.name, paid])
			_update_credits()
		return
	profile.quick_move(stack, shift, home_grid())


# --- stack splitting (#179) ----------------------------------------------
# Mouse gestures on the grids, translated into StackCursor calls; no counts are computed here.
# Left click holds / places the stack, right click holds half / places one, shift-click quick-moves
# (stash <-> loadout, wearing armor), ctrl-click moves to the pouch, dragging with a held stack paints it over cells.

func on_cell_pressed(inv: Inventory, cell: Vector2i, button: int, shift := false, ctrl := false) -> void:
	hide_tip()
	if button == MOUSE_BUTTON_LEFT:
		note_focus(inv.item_at(cell))
	if not _trader_on and button == MOUSE_BUTTON_LEFT and _attach_gesture(inv.item_at(cell), shift):
		return
	var armor_click := button == MOUSE_BUTTON_LEFT and not cursor.is_holding() and inv != profile.pouch \
			and inv.item_at(cell) != null and ArmorSet.fits(inv.item_at(cell)) # a plain click still wears armor
	if _trader_on or shift or ctrl or armor_click:
		var s := inv.item_at(cell)
		if s != null and button == MOUSE_BUTTON_LEFT:
			on_item_clicked(s, ctrl and not shift)
		return
	if not cursor.is_holding():
		_cell_click(inv, cell, button)
		return
	_drag = {"button": button, "targets": [{"inv": inv, "cell": cell}]}


# --- weapon attachments (#380) --------------------------------------------
# Three boxes (MUZ, OPT, MAG) beside the worn-armor slots show the gun in focus, the last gun the mouse or pad cursor
# touched. Out of a raid mounting and removing are instant (Profile.attach / detach), so no timer and no bag to close.
# Pad: the boxes take focus like the armor boxes; A on a filled box removes, A on an attachment in a grid mounts it on
# the gun in focus.

const ATT_BOX := 24
const ATT_GAP := 2 # between two attachment boxes
const ATT_AT := Vector2(212, 214) # right of the armor boxes (x 16..200), left of the pouch (x 250), under the stash (y 200)
const ATT_CAPTION_OFFSET := Vector2(0, 12) # the "GUN" caption sits this far above the first box
var _focus_gun: ItemStack
var _att_boxes: Array[Control] = []


## Makes `s` the gun in focus when it is a gun (anything else leaves the focus alone) and redraws the boxes.
func note_focus(s: ItemStack) -> void:
	if s != null and not Attachments.slots_for(s.def).is_empty():
		_focus_gun = s
		_refresh_att_boxes()


## The gun the boxes show while it is still in the home grid, loadout or pouch; else the first gun in the loadout.
func focus_gun() -> ItemStack:
	if _focus_gun != null and _focus_gun.owner_inventory != null \
			and [home_grid(), profile.loadout, profile.pouch].has(_focus_gun.owner_inventory):
		return _focus_gun
	for s in profile.loadout.items():
		if not Attachments.slots_for(s.def).is_empty():
			return s
	return null


## True when the gun in focus has no such slot: its box is drawn crossed out.
func slot_crossed_out(slot: StringName) -> bool:
	var gun := focus_gun()
	return gun != null and not Attachments.slots_for(gun.def).has(slot)


## Rect of attachment box `i` (Attachments.SLOTS order, muzzle first, top to bottom) in screen coordinates.
func att_box_rect(i: int) -> Rect2:
	return Rect2(ATT_AT + Vector2(0, i * (ATT_BOX + ATT_GAP)), Vector2(ATT_BOX, ATT_BOX))


func _refresh_att_boxes() -> void:
	for v in _att_boxes:
		v.queue_redraw()


func _add_attachment_boxes() -> void:
	_label("GUN", ATT_AT - ATT_CAPTION_OFFSET)
	for i in Attachments.SLOTS.size():
		var v := AttachSlotView.new()
		v.slot = Attachments.SLOTS[i]
		v.screen = self
		v.position = att_box_rect(i).position
		v.size = Vector2(ATT_BOX, ATT_BOX)
		v.mouse_filter = Control.MOUSE_FILTER_STOP
		v.focus_mode = Control.FOCUS_NONE # FOCUS_ALL only while the pad is active (_apply_device)
		add_child(v)
		_att_boxes.append(v)
		_pad_nav.append(v)
		v.focus_entered.connect(v.queue_redraw)
		v.focus_exited.connect(v.queue_redraw)
		for inv: Inventory in [home_grid(), profile.loadout, profile.pouch]:
			inv.changed.connect(v.queue_redraw)


## Gestures on a grid cell: a held attachment dropped on a gun mounts it; shift-click on an attachment mounts it on the
## gun in focus. True when the click was one of those (handled, even if refused).
func _attach_gesture(target: ItemStack, shift: bool) -> bool:
	if cursor.is_holding():
		var held := cursor.held
		if held.def.is_attachment() and target != null and not Attachments.slots_for(target.def).is_empty():
			_mount_held(target)
			return true
		return false
	if shift and target != null and target.def.is_attachment():
		var gun := focus_gun()
		if gun != null and Attachments.fits(gun, target.def, target.def.attach_slot):
			_mount(gun, target)
			return true
	return false


## A click on a box: a held attachment for that slot mounts; an empty hand on a filled box removes what is there.
func on_att_slot_clicked(slot: StringName) -> void:
	hide_tip()
	var gun := focus_gun()
	if gun == null:
		return
	if cursor.is_holding():
		if cursor.held.def.is_attachment() and cursor.held.def.attach_slot == slot:
			_mount_held(gun)
		else:
			_toast("Doesn't fit the %s slot" % Attachments.SLOT_NAMES[slot].to_lower())
		return
	var m := Attachments.mounted(gun, slot)
	if m == null:
		return
	if profile.detach(gun, slot, home_grid()):
		_toast("Removed %s" % m.name)
	else:
		_toast("No room: make space first")
	_refresh_att_boxes()


func _mount_held(gun: ItemStack) -> void:
	var held := cursor.held
	if not Attachments.fits(gun, held.def, held.def.attach_slot):
		_toast("%s has no %s slot" % [gun.def.name, Attachments.SLOT_NAMES[held.def.attach_slot].to_lower()])
		return
	if release_held(): # back into a grid first: Profile.attach takes stacks from grids
		_mount(gun, held)


func _mount(gun: ItemStack, att: ItemStack) -> void:
	if profile.attach(gun, att):
		_toast("Mounted %s on %s" % [att.def.name, gun.def.name])
	else:
		_toast("No room for the old attachment")
	_held_view.queue_redraw()
	_refresh_att_boxes()


## One attachment box: the mounted attachment or the slot's name; crossed out when the gun has no such slot.
class AttachSlotView extends Control:
	var slot: StringName
	var screen: StashScreen

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		var gun := screen.focus_gun()
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.14, 0.16, 0.2))
		var held := screen.cursor.held
		var edge := Color(0.55, 0.6, 0.65)
		if has_focus() or (held != null and Attachments.fits(gun, held.def, slot)
				and Rect2(Vector2.ZERO, size).has_point(get_local_mouse_position())):
			edge = Color(1, 0.85, 0.3) # the pad's focus, or a valid drop target under the held attachment
		draw_rect(Rect2(Vector2.ZERO, size), edge, false, 1.0)
		var m := Attachments.mounted(gun, slot)
		if m != null:
			ItemIcons.draw(self, m, Rect2(4, 4, 16, 16))
		else:
			draw_string(font, Vector2(2, 15), Attachments.SLOT_SHORT[slot], HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.45, 0.5, 0.55))
		if screen.slot_crossed_out(slot):
			draw_line(Vector2(2, 2), size - Vector2(2, 2), Color(0.9, 0.3, 0.3), 1.0)
			draw_line(Vector2(size.x - 2, 2), Vector2(2, size.y - 2), Color(0.9, 0.3, 0.3), 1.0)

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			screen.hide_tip()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			var m := Attachments.mounted(screen.focus_gun(), slot)
			screen.show_tip(ItemStack.new(m) if m != null else null, position + event.position)
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			screen.on_att_slot_clicked(slot)
		elif has_focus() and event is InputEventJoypadButton and event.is_action_pressed(&"ui_accept"):
			accept_event() # pad A: a filled box removes what is there (instant), an empty one does nothing
			screen.on_att_slot_clicked(slot)


## Mouse motion while a press is pending (position in screen coordinates): adds the cell under it to the paint.
func on_drag_motion(at: Vector2) -> void:
	if _drag.is_empty():
		return
	for g in _pad_nav:
		if g is GridView and Rect2(g.position, g.size).has_point(at):
			var cell: Vector2i = g.cell_at(at - g.position)
			var hit: bool = _drag.targets.any(func(t: Dictionary) -> bool: return t.inv == g.inv and t.cell == cell)
			if not hit:
				_drag.targets.append({"inv": g.inv, "cell": cell})


func on_cell_released() -> void:
	if _drag.is_empty():
		return
	var d := _drag
	_drag = {}
	if d.targets.size() == 1:
		_cell_click(d.targets[0].inv, d.targets[0].cell, d.button)
	else:
		cursor.paint(d.targets, d.button == MOUSE_BUTTON_RIGHT)
		_after_gesture()


func _cell_click(inv: Inventory, cell: Vector2i, button: int) -> void:
	if button == MOUSE_BUTTON_RIGHT:
		cursor.right(inv, cell)
	else:
		cursor.left(inv, cell)
	_after_gesture()


## Saved only with an empty hand: a held stack is in no grid, so saving mid-hold would drop it from the file.
func _after_gesture() -> void:
	if not cursor.is_holding():
		profile.save()
	_held_view.queue_redraw()


## Puts a held stack back (its origin, else any grid with room) before the screen is left.
## True when the hand is empty afterwards; false (stack still held, nothing saved) if no grid has room.
func release_held() -> bool:
	_drag = {}
	if not cursor.is_holding():
		return true
	if not cursor.release([home_grid(), profile.loadout, profile.pouch]):
		_toast("Hand full: make room")
		return false
	profile.save()
	_held_view.queue_redraw()
	return true


func _exit_tree() -> void:
	if profile != null and cursor.is_holding():
		release_held() # releases, then saves: the file never lacks the held stack
		if cursor.is_holding():
			push_error("StashScreen: left with a stack still held")


func set_trader_open(on: bool) -> void:
	_trader_on = on
	_trader_panel.visible = on
	var focused := get_viewport().gui_get_focus_owner()
	# Only rescue focus that the closing panel strands; opening the Workbench closes the trader with focus on its
	# toggle, which must stay there (#299).
	if not on and (focused == null or _trader_panel.is_ancestor_of(focused)):
		if InputDevice.is_pad() and _trader_tab != null:
			_trader_tab.grab_focus() # #298: the pad stays on the tab, never on a hidden button
		else:
			get_viewport().gui_release_focus() # never leave Space / Enter on a hidden button (#100)
	for g in find_children("*", "Control", true, false):
		if g is GridView:
			g.queue_redraw() # sell prices show only while the trader is open


## The total credits the trader pays for `stack` (its mounted attachments included, #687), as shown on its grid cell while selling.
func sell_label(stack: ItemStack) -> String:
	return str(Profile.sell_price(stack))


## Click handler for a stock row. The price and the room check are Profile.buy's call; this only reports.
func buy_item(item_id: StringName) -> void:
	if not release_held():
		return
	var def := ItemRegistry.get_def(item_id)
	if not profile.is_unlocked(item_id):
		_toast("Unlocks at Lvl %d" % Profile.unlock_level(item_id))
	elif profile.buy(item_id):
		_toast("Bought %s for %d" % [def.name, Profile.buy_price(item_id)])
	elif profile.credits < Profile.buy_price(item_id):
		_toast("Not enough credits")
	else:
		_toast("Stash is full")
	_update_credits()


func _toast(text: String) -> void:
	_notice.text = text


func _update_credits() -> void:
	_credits_label.text = "Credits: %d" % profile.credits
	refresh_scav_label() # credits decide whether the player is still broke (#336)
	refresh_repairs()
	if _upgrade_btn != null:
		refresh_stash_upgrade()


func _build_trader_panel() -> void:
	_trader_panel = Control.new()
	_trader_panel.visible = false
	_trader_panel.position = Vector2(470, 44)
	add_child(_trader_panel)
	_trader_hint = Label.new()
	_trader_hint.text = trader_hint_text(InputDevice.is_pad())
	_trader_hint.add_theme_font_size_override("font_size", 8)
	_trader_panel.add_child(_trader_hint)
	_repair_box = Control.new()
	_trader_panel.add_child(_repair_box)
	var y := 24 # 11 stock rows (#380) at a 19 px pitch (the button's real height) end at y 277; the repair rows follow
	for id in Profile.TRADER_STOCK:
		var def := ItemRegistry.get_def(id)
		var b := Button.new()
		var n := Profile.buy_count(def)
		b.text = "%s%s  %d" % [def.name, "" if n == 1 else " x%d" % n, Profile.buy_price(id)]
		if not profile.is_unlocked(id):
			b.text += "  Lvl %d" % Profile.unlock_level(id)
			b.modulate = Color(0.5, 0.5, 0.5) # greyed out; the click still toasts why (Profile refuses the buy)
		b.add_theme_font_size_override("font_size", 8)
		b.clip_text = true # a long label must not widen the row past 150 px (and off the 640 px viewport)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT # keeps the text clear of the item icon at the right end
		b.position = Vector2(0, y)
		b.pressed.connect(buy_item.bind(id))
		b.focus_mode = Control.FOCUS_NONE
		_stock_buttons.append(b)
		_pad_nav.append(b) # #298
		_trader_panel.add_child(b)
		b.size = Vector2(150, 16) # after add_child: the minimum size now reflects the 8 px override, not the 16 px default
		var icon := IconView.new() # the item's icon at the right end of its stock row (#115)
		icon.def = def
		icon.position = Vector2(134, 1)
		icon.size = Vector2(14, 14)
		icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(icon)
		y += 19
	_repair_box.position = Vector2(0, y + 4)
	profile.stash.changed.connect(refresh_repairs)
	refresh_repairs()


## Rows listed in the Repair section at once (the screen is 360 px tall).
const REPAIR_ROWS := 3


## Click handler for a repair row. The price and the stash check are Profile.repair's call; this only reports.
func repair_item(stack: ItemStack) -> void:
	if not release_held():
		return
	var cost := Profile.repair_cost(stack)
	if profile.repair(stack) > 0:
		_toast("Repaired %s for %d" % [stack.def.name, cost])
	else:
		_toast("Not enough credits")
	_update_credits()
	refresh_repairs()


## The Repair button for a stash item, or null when it is not listed (nothing to repair, or past the row cap).
func repair_button(stack: ItemStack) -> Button:
	return _repair_buttons.get(stack)


## Rebuilds the Repair section: stash guns and armor below their current max, each button showing the price and
## disabled while credits fall short.
func refresh_repairs() -> void:
	if _repair_box == null:
		return
	var vp := get_viewport() if is_inside_tree() else null
	var row := _repair_buttons.values().find(vp.gui_get_focus_owner()) if vp != null else -1
	for c in _repair_box.get_children():
		c.queue_free()
		_repair_box.remove_child(c)
	_repair_buttons.clear()
	var worn: Array = profile.stash.items().filter(func(s: ItemStack) -> bool: return Profile.repair_cost(s) > 0)
	var head := Label.new()
	head.text = "Repair (max -5% each)" if not worn.is_empty() else "Repair: nothing worn"
	head.add_theme_font_size_override("font_size", 8)
	_repair_box.add_child(head)
	var y := 12
	for s: ItemStack in worn.slice(0, REPAIR_ROWS):
		var cost := Profile.repair_cost(s)
		var b := Button.new()
		b.text = "%s %d%%  %d cr" % [s.def.name, roundi(s.durability / s.max_durability * 100.0), cost]
		b.disabled = profile.credits < cost
		b.add_theme_font_size_override("font_size", 8)
		b.clip_text = true # a long label must not widen the row past 150 px (and off the 640 px viewport)
		b.position = Vector2(0, y)
		b.pressed.connect(repair_item.bind(s))
		_repair_box.add_child(b)
		b.size = Vector2(150, 16)
		_repair_buttons[s] = b
		b.focus_mode = Control.FOCUS_ALL if InputDevice.is_pad() else Control.FOCUS_NONE
		y += 19
	_relink_trader_focus()
	if row >= 0 and InputDevice.is_pad(): # the focused row was freed: land on a live control (#298)
		var rows := _repair_buttons.values()
		var target: Control = rows[mini(row, rows.size() - 1)] if not rows.is_empty() else _stock_buttons.back()
		target.grab_focus()


## Chains tab -> stock rows -> repair rows with d-pad Up/Down; every row's Left is the loadout grid (#298).
## Runs after each refresh_repairs, since the repair buttons are new every time.
func _relink_trader_focus() -> void:
	if _trader_tab == null:
		return
	var chain: Array[Control] = [_trader_tab]
	chain.append_array(_stock_buttons)
	for b in _repair_buttons.values():
		chain.append(b)
	for i in chain.size():
		var c := chain[i]
		c.set_focus_neighbor(SIDE_TOP, c.get_path_to(chain[maxi(i - 1, 0)]))
		c.set_focus_neighbor(SIDE_BOTTOM, c.get_path_to(chain[mini(i + 1, chain.size() - 1)]))
		if i > 0:
			c.set_focus_neighbor(SIDE_LEFT, c.get_path_to(_loadout_grid))
			c.set_focus_neighbor(SIDE_RIGHT, c.get_path_to(c))


## Level and XP bar (read-only: the numbers come from Profile).
func _build_level_display() -> void:
	var p := profile.level_progress()
	_level_label = _label("Level %d  %d/%d XP" % [profile.level(), p.x, p.y], Vector2(130, 320))
	_xp_bar = ProgressBar.new()
	_xp_bar.position = Vector2(130, 332)
	_xp_bar.size = Vector2(120, 8)
	_xp_bar.show_percentage = false
	_xp_bar.max_value = maxi(p.y, 1)
	_xp_bar.value = p.x if p.y > 0 else _xp_bar.max_value
	add_child(_xp_bar)


## A small control drawing one item's icon (trader stock rows).
class IconView extends Control:
	var def: ItemDef

	func _draw() -> void:
		ItemIcons.draw(self, def, Rect2(Vector2.ZERO, size))


## One inventory drawn as cells with item icons and stack counts.
class GridView extends Control:
	var inv: Inventory
	var screen: StashScreen
	## Pad cell cursor (#102), drawn while focused.
	var cursor := Vector2i.ZERO
	## Rows shown at once (0 = all of them); a taller grid scrolls by `scroll` rows (#688).
	var max_rows := 0
	var scroll := 0

	func visible_rows() -> int:
		return inv.height if max_rows <= 0 else mini(inv.height, max_rows)

	func fit() -> void:
		size = Vector2(inv.width, visible_rows()) * CELL
		scroll = clampi(scroll, 0, inv.height - visible_rows())
		queue_redraw()

	## The grid cell under a point local to this control, allowing for the scroll.
	func cell_at(local: Vector2) -> Vector2i:
		return Vector2i(local / CELL) + Vector2i(0, scroll)

	func scroll_by(rows: int) -> void:
		var to := clampi(scroll + rows, 0, inv.height - visible_rows())
		if to != scroll:
			scroll = to
			queue_redraw()

	## Scrolls just enough that grid row `row` is visible (the pad cursor walking off the shown rows).
	func show_row(row: int) -> void:
		var last := scroll + visible_rows() - 1
		scroll_by(row - scroll if row < scroll else maxi(row - last, 0))

	func _draw() -> void:
		draw_set_transform(Vector2(0, -scroll * CELL)) # clip_contents cuts the rows outside the view
		for y in inv.height:
			for x in inv.width:
				draw_rect(Rect2(x * CELL, y * CELL, CELL - 1, CELL - 1), Color(0.14, 0.16, 0.2))
		var font := ThemeDB.fallback_font
		for s in inv.items():
			var fp := s.footprint()
			var r := Rect2(Vector2(s.pos) * CELL, Vector2(fp) * CELL - Vector2.ONE)
			draw_rect(r, Color(0.25, 0.4, 0.55))
			ItemIcons.draw_stack(self, s, r.grow(-1.0))
			if s.max_durability > 0.0: # durability bar along the bottom of the cell (#99)
				var k := s.durability / s.max_durability
				draw_rect(Rect2(r.position.x + 1, r.end.y - 4, r.size.x - 2, 3), Color(0, 0, 0, 0.8))
				draw_rect(Rect2(r.position.x + 1, r.end.y - 4, (r.size.x - 2) * k, 3), Color(0.3, 0.8, 1.0) if k > 0.3 else Color(1, 0.3, 0.3))
			if screen._trader_on and inv != screen.profile.loadout: # the stack's total sell price (#100)
				draw_string_outline(font, r.position + Vector2(2, 9), screen.sell_label(s), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 2, 8, 2, Color.BLACK)
				draw_string(font, r.position + Vector2(2, 9), screen.sell_label(s), HORIZONTAL_ALIGNMENT_LEFT, r.size.x - 2, 8, Color(0.5, 1.0, 0.6))
		if has_focus(): # pad cell cursor (#102)
			draw_rect(Rect2(Vector2(cursor) * CELL, Vector2(CELL, CELL) - Vector2.ONE), Color(1, 0.85, 0.3), false, 1.0)
		draw_set_transform(Vector2.ZERO)
		if inv.height > visible_rows(): # scroll bar, along the right edge
			var track := float(visible_rows() * CELL)
			var bar := track * visible_rows() / inv.height
			var top := (track - bar) * scroll / (inv.height - visible_rows())
			draw_rect(Rect2(size.x - 3, top, 3, bar), Color(0.7, 0.75, 0.8, 0.8))

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			screen.hide_tip()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			screen.show_tip(inv.item_at(cell_at(event.position)), position + event.position)
			screen.note_focus(inv.item_at(cell_at(event.position))) # #380: the gun the boxes show
			screen.on_drag_motion(position + event.position) # #179
		if event is InputEventMouseButton and event.pressed \
				and (event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN):
			scroll_by(-1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1)
			accept_event()
		elif event is InputEventMouseButton and (event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT):
			if event.pressed:
				screen.on_cell_pressed(inv, cell_at(event.position), event.button_index, event.shift_pressed, event.ctrl_pressed)
			else:
				screen.on_cell_released()
		elif has_focus() and event is InputEventJoypadButton:
			_pad_input(event)

	## D-pad moves the cursor (off the edge, focus moves to the neighbour); A clicks, Y shift-clicks (#102). The cursor
	## resting on a gun puts it in focus, and A on an attachment mounts it on the gun in focus, as shift-click does (#380).
	func _pad_input(event: InputEvent) -> void:
		cursor = cursor.clamp(Vector2i.ZERO, Vector2i(inv.width - 1, inv.height - 1))
		var step := InputDevice.nav_step(event)
		if step != Vector2i.ZERO:
			var c := cursor + step
			if c.x >= 0 and c.y >= 0 and c.x < inv.width and c.y < inv.height:
				cursor = c
				show_row(c.y)
				accept_event()
				queue_redraw()
				screen.note_focus(inv.item_at(cursor))
			return
		var shift := event.is_action_pressed(&"ui_select")
		if shift or event.is_action_pressed(&"ui_accept"):
			accept_event()
			var s := inv.item_at(cursor)
			if not shift and not screen._trader_on and screen._attach_gesture(s, true):
				return
			if s != null:
				screen.on_item_clicked(s, shift)


## The stack on the cursor (#179), drawn centred on the mouse above everything else.
class HeldView extends Control:
	var screen: StashScreen

	func _ready() -> void:
		set_anchors_preset(Control.PRESET_FULL_RECT)

	func _process(_delta: float) -> void:
		if screen.cursor.is_holding():
			queue_redraw()

	func _draw() -> void:
		var s := screen.cursor.held
		if s == null:
			return
		var fp := Vector2(s.footprint()) * CELL
		var r := Rect2(get_local_mouse_position() - fp / 2.0, fp).grow(-1.0)
		draw_rect(r, Color(0.22, 0.3, 0.26, 0.95))
		draw_rect(r, Color(1, 0.85, 0.3), false, 1.0)
		ItemIcons.draw_stack(self, s, r, 8)


# --- stash upgrade (#688) ---------------------------------------------------

## The button under the stash and the line saying why it is off. The rules live in Profile (stash_upgrade_block).
func _build_upgrade_button() -> void:
	_upgrade_why = _label("", Vector2(60, 28))
	_upgrade_why.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	_upgrade_btn = Button.new()
	_upgrade_btn.add_theme_font_size_override("font_size", 8)
	_upgrade_btn.position = Vector2(16, 202)
	_upgrade_btn.pressed.connect(buy_stash_upgrade)
	_upgrade_btn.focus_mode = Control.FOCUS_NONE
	add_child(_upgrade_btn)
	_upgrade_btn.size = Vector2(190, 13) # after add_child: the 8 px font override sets the minimum size
	_pad_nav.append(_upgrade_btn)
	refresh_stash_upgrade()


## Button text (next tier's size and cost), enabled state and the reason line, from the profile.
func refresh_stash_upgrade() -> void:
	var up := profile.next_stash_upgrade()
	if up.is_empty():
		_upgrade_btn.text = "Stash fully upgraded (%dx%d)" % [profile.stash_size().x, profile.stash_size().y]
	else:
		var to := Profile.stash_size_for(profile.stash_tier + 1)
		_upgrade_btn.text = "Upgrade to %dx%d: %d cr + %d alloy" % [to.x, to.y, up["credits"], up["alloy"]]
	var why := profile.stash_upgrade_block()
	_upgrade_btn.disabled = not why.is_empty()
	_upgrade_why.text = "" if up.is_empty() else why


## Buy the next stash tier. Profile decides and charges; this reports.
func buy_stash_upgrade() -> void:
	if not release_held():
		return
	var why := profile.stash_upgrade_block()
	if not why.is_empty():
		_toast(why)
	elif profile.upgrade_stash():
		var size := profile.stash_size()
		_toast("Stash is now %dx%d" % [size.x, size.y])
	_update_credits()


# --- armor (#14) ----------------------------------------------------------

## Four worn-armor boxes (head, chest, legs, boots) in a row. Clicking armor in a grid wears it (Profile.quick_move);
## clicking a box takes the piece off into the home grid.
func _add_armor_slots(pos: Vector2) -> void:
	_label("ARMOR (lost on death)", pos - Vector2(0, 12))
	for i in ArmorSet.SLOTS.size():
		var v := ArmorSlotView.new()
		v.slot = ArmorSet.SLOTS[i]
		v.screen = self
		v.position = pos + Vector2(i * (ArmorSlotView.BOX + 8), 0)
		v.size = Vector2(ArmorSlotView.BOX, ArmorSlotView.BOX + 10)
		v.mouse_filter = Control.MOUSE_FILTER_STOP
		v.focus_mode = Control.FOCUS_NONE
		add_child(v)
		profile.armor.changed.connect(v.queue_redraw)
		v.focus_entered.connect(v.queue_redraw)
		v.focus_exited.connect(v.queue_redraw)
		_pad_nav.append(v)


func on_armor_slot_clicked(slot: StringName) -> void:
	if not release_held():
		return
	if profile.armor.piece(slot) != null and not profile.take_off_armor(slot, home_grid()):
		_notice.text = "Can't take it off: %s full or pocket row in use" % home_name()


## One worn-armor slot: the piece's short name, its perk and a durability bar.
class ArmorSlotView extends Control:
	const BOX := 40
	var slot: StringName
	var screen: StashScreen

	func _draw() -> void:
		var font := ThemeDB.fallback_font
		draw_rect(Rect2(0, 0, BOX, BOX), Color(0.14, 0.16, 0.2))
		draw_string(font, Vector2(0, BOX + 9), String(slot).to_upper(), HORIZONTAL_ALIGNMENT_LEFT, BOX, 8, Color(0.6, 0.65, 0.7))
		if has_focus():
			draw_rect(Rect2(0, 0, BOX, BOX), Color(1, 0.85, 0.3), false, 1.0)
		var s := screen.profile.armor.piece(slot)
		if s == null:
			return
		draw_rect(Rect2(1, 1, BOX - 2, BOX - 2), Color(0.35, 0.4, 0.3))
		ItemIcons.draw(self, s.def, Rect2(4, 3, BOX - 8, BOX - 14))
		draw_string_outline(font, Vector2(2, 9), s.def.short, HORIZONTAL_ALIGNMENT_LEFT, BOX - 2, 8, 2, Color.BLACK)
		draw_string(font, Vector2(2, 9), s.def.short, HORIZONTAL_ALIGNMENT_LEFT, BOX - 2, 8, Color.WHITE)
		if s.perk != &"":
			draw_string(font, Vector2(2, BOX - 8), String(s.perk).substr(0, 6), HORIZONTAL_ALIGNMENT_LEFT, BOX - 2, 8, Color(1.0, 0.85, 0.4))
		var k := s.durability / s.max_durability if s.max_durability > 0.0 else 0.0
		draw_rect(Rect2(2, BOX - 6, BOX - 4, 3), Color(0, 0, 0, 0.8))
		draw_rect(Rect2(2, BOX - 6, (BOX - 4) * k, 3), Color(0.3, 0.8, 1.0) if k > 0.0 else Color(1, 0.3, 0.3))

	func _notification(what: int) -> void:
		if what == NOTIFICATION_MOUSE_EXIT:
			screen.hide_tip()

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseMotion:
			screen.show_tip(screen.profile.armor.piece(slot), position + event.position)
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			screen.hide_tip()
			screen.on_armor_slot_clicked(slot)
		elif has_focus() and event is InputEventJoypadButton and event.is_action_pressed(&"ui_accept"):
			accept_event() # pad A (#102)
			screen.on_armor_slot_clicked(slot)
