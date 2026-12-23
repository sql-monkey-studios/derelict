class_name WorkbenchPanel
extends Control
## Workbench panel on the stash screen (#126): one button per Workbench recipe, showing the output and the have/need
## count of every input ("scrap 2/3"). Disabled while locked ("Lvl N"), short of inputs or without room. Crafting itself
## is Workbench.craft; this only draws and reports. The header's mode button (#379) switches to Salvage: one row per
## salvageable stash item (Workbench.salvage_yield), and a row worth more than Workbench.SALVAGE_CONFIRM_VALUE needs a
## second press (the first arms it and says so), so a click never destroys good gear.

const STATUS_H := 26 # the status label may wrap to two lines (#410)
const ROW_H := 26 # two text lines: the output, then the inputs (#56 pixel font is too wide for one)
## Salvage rows listed at once (the screen is 360 px tall); more salvageable items wait until these are gone.
const SALVAGE_ROWS := 8

var profile: Profile
var _status: Label
var _bg: ColorRect
var _rows := {} # entry index -> Button
var _entries: Array = [] # {"recipe": Dictionary} per craftable recipe, then {"learn": blueprint id} per unlearned blueprint (#378);
	# in salvage mode {"salvage": ItemStack} per salvageable stash stack (#379)
var salvage_mode := false # #379
var _mode_btn: Button
var _armed: ItemStack # salvage row waiting for its confirming second press (#379)
var _key := ""
var pad_anchor: Control # the Workbench toggle: Left, Up and B from a recipe row land here (#299)


func setup(p_profile: Profile) -> void:
	profile = p_profile
	_bg = ColorRect.new()
	_bg.color = Color(0.06, 0.07, 0.09)
	_bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg)
	var head := Label.new()
	head.text = "WORKBENCH"
	head.add_theme_font_size_override("font_size", 8)
	add_child(head)
	_mode_btn = Button.new() # Craft <-> Salvage (#379)
	_mode_btn.add_theme_font_size_override("font_size", 8)
	_mode_btn.focus_mode = Control.FOCUS_NONE # relink_pad_focus sets it with the rows
	_mode_btn.gui_input.connect(_row_input)
	_mode_btn.pressed.connect(func() -> void: set_salvage_mode(not salvage_mode))
	add_child(_mode_btn)
	_mode_btn.position = Vector2(96, 0)
	_mode_btn.size = Vector2(72, 12)
	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 8)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART # the longest prompt is wider than the 168 px panel (#410)
	_status.custom_minimum_size = Vector2(168, 0)
	_status.add_theme_color_override("font_color", Color(1.0, 0.8, 0.3))
	add_child(_status)
	profile.stash.changed.connect(refresh)
	profile.recipes_changed.connect(refresh)
	visibility_changed.connect(func() -> void: # closing the panel disarms a pending salvage and drops its stale prompt (#379, #410)
		_armed = null
		_status.text = "")
	visibility_changed.connect(refresh) # the level may have changed since it was last open
	refresh()


func _make_entries() -> Array:
	var out := []
	if salvage_mode:
		var scav: Array = profile.stash.items().filter(func(s: ItemStack) -> bool: return s.scav)
		# #420: scav issue stays listed, greyed out, with the reason; #455: one row is reserved for it so the cap can't hide it
		var keep := SALVAGE_ROWS - (1 if not scav.is_empty() else 0)
		for s in Workbench.salvageable(profile).slice(0, keep):
			out.append({"salvage": s})
		for s in scav:
			if out.size() >= SALVAGE_ROWS:
				break
			out.append({"salvage": s})
		return out
	for r in Workbench.recipes(profile):
		out.append({"recipe": r})
	for id in Workbench.learnable(profile):
		out.append({"learn": id})
	return out


static func _entries_key(entries: Array) -> String:
	var parts: Array[String] = []
	for e: Dictionary in entries:
		if e.has("salvage"):
			parts.append("S%d" % e.salvage.get_instance_id())
		else:
			parts.append("L%s" % e.learn if e.has("learn") else "%s%s" % [e.recipe.output, e.recipe.inputs])
	return "|".join(parts)


## Rebuilds the rows when the recipe list changed (a blueprint learned, or one arrived in the stash).
func _build(entries: Array) -> void:
	var vp := get_viewport() if is_inside_tree() else null
	var had_focus: Control = vp.gui_get_focus_owner() if vp != null else null
	var lost_at := -1
	for i in _rows:
		if _rows[i] == had_focus:
			lost_at = i
	for b: Button in _rows.values():
		remove_child(b)
		b.queue_free()
	_rows.clear()
	_entries = entries
	size = Vector2(168, 12 + _entries.size() * ROW_H + STATUS_H)
	_bg.size = size
	for i in _entries.size():
		var b := Button.new()
		b.add_theme_font_size_override("font_size", 8)
		b.position = Vector2(0, 12 + i * ROW_H)
		b.clip_text = true
		b.focus_mode = Control.FOCUS_NONE # relink_pad_focus sets FOCUS_ALL while the pad is active and the row usable (#299)
		b.gui_input.connect(_row_input)
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.pressed.connect(craft.bind(i))
		add_child(b)
		b.size = Vector2(size.x, ROW_H - 2) # after add_child, so the font minimum does not override it
		_rows[i] = b
	_status.position = Vector2(0, 12 + _entries.size() * ROW_H)
	_status.size = Vector2(168, STATUS_H)
	_key = _entries_key(entries)
	if lost_at >= 0 and pad_anchor != null:
		_refocus.call_deferred(lost_at) # the focused row is gone: the row now in its place, else the mode button


## The button for a recipe index.
func row(i: int) -> Button:
	return _rows[i]


## Row text on two lines: the output (after the unlocking level while locked), then each input as have/need.
func row_text(recipe: Dictionary) -> String:
	var parts: Array[String] = []
	for pair in recipe.inputs:
		parts.append("%s %d/%d" % [pair[0], Workbench.have(profile, pair[0]), pair[1]])
	var out := ItemRegistry.get_def(recipe.output).name
	var head := "%s%s" % [out, "" if recipe.count == 1 else " x%d" % recipe.count]
	if not profile.has_reward_level(Workbench.unlock_level(recipe)):
		head = "Lvl %d  %s" % [Workbench.unlock_level(recipe), head]
	return "%s\n%s" % [head, "  ".join(parts)]


## Switches between the recipe rows and the salvage rows (#379). Any switch disarms a pending salvage.
func set_salvage_mode(on: bool) -> void:
	salvage_mode = on
	_armed = null
	_status.text = ""
	refresh()


func refresh() -> void:
	_mode_btn.text = "< Craft" if salvage_mode else "Salvage >"
	var entries := _make_entries()
	if _armed != null and not entries.any(func(e: Dictionary) -> bool: return e.get("salvage") == _armed):
		_armed = null # the armed stack left the stash or the list
	if _entries_key(entries) != _key:
		_build(entries)
	for i in _rows:
		var e: Dictionary = _entries[i]
		if e.has("salvage"):
			_rows[i].text = salvage_text(e.salvage)
			_rows[i].disabled = Workbench.salvage_status(profile, e.salvage) != Workbench.OK
		elif e.has("learn"):
			_rows[i].text = learn_text(e.learn)
			_rows[i].disabled = false
		else:
			_rows[i].text = row_text(e.recipe)
			_rows[i].disabled = Workbench.status(profile, e.recipe) != Workbench.OK
	if salvage_mode and _rows.is_empty() and _status.text == "": # keep "Salvaged X" after the last row (#410)
		_status.text = "Nothing to salvage in the stash"
	relink_pad_focus()


## Two-line text of a salvage row: the item (or the confirm prompt once armed), then what it yields.
func salvage_text(s: ItemStack) -> String:
	var parts: Array[String] = []
	for pair in Workbench.salvage_yield(s):
		parts.append("%d %s" % [pair[1], ItemRegistry.get_def(pair[0]).name])
	var item := s.def.name if s.count == 1 else "%s x%d" % [s.def.name, s.count]
	if s.scav: # #420: say why the row is disabled
		return "%s\nScav issue: can't be salvaged" % item
	var head := ("Sure? %s" % item) if s == _armed else ("Salvage %s" % item)
	return "%s\n-> %s" % [head, ", ".join(parts)]


## Two-line text of a learn row: the blueprint, then the recipe it adds.
func learn_text(id: StringName) -> String:
	var r := Blueprints.recipe(id)
	return "Learn %s\nnew recipe: %s" % [_bp_name(id), ItemRegistry.get_def(r.output).name]


func _bp_name(id: StringName) -> String:
	return ItemRegistry.get_def(id).name.trim_suffix(" Blueprint")


func _row_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel") and pad_anchor != null and InputDevice.is_pad():
		get_viewport().set_input_as_handled()
		pad_anchor.grab_focus()


## Pad focus (#299): only usable rows (not locked, short of inputs or full) take focus while the pad is active,
## chained top to bottom, so focus never rests on a button that just became disabled. A focused row that was just
## disabled (the craft used its inputs) hands focus to the nearest usable row, else the toggle.
func relink_pad_focus() -> void:
	if pad_anchor == null:
		return
	var pad := InputDevice.is_pad()
	var vp := get_viewport() if is_inside_tree() else null
	var had_focus: Control = vp.gui_get_focus_owner() if vp != null else null
	var focused_i := -1
	var usable: Array[Button] = []
	for i in _rows:
		var b: Button = _rows[i]
		var ok := pad and is_visible_in_tree() and not b.disabled
		b.focus_mode = Control.FOCUS_ALL if ok else Control.FOCUS_NONE
		if ok:
			usable.append(b)
		if b == had_focus:
			focused_i = i
	for k in usable.size():
		var b := usable[k]
		var up: Control = usable[k - 1] if k > 0 else pad_anchor
		var down: Control = usable[k + 1] if k < usable.size() - 1 else b
		b.set_focus_neighbor(SIDE_TOP, b.get_path_to(up))
		b.set_focus_neighbor(SIDE_BOTTOM, b.get_path_to(down))
		b.set_focus_neighbor(SIDE_LEFT, b.get_path_to(pad_anchor))
		b.set_focus_neighbor(SIDE_RIGHT, b.get_path_to(b))
	# The mode button (#379) sits in the header, between the toggle and the rows: toggle -> mode -> rows.
	var mode_ok := pad and is_visible_in_tree()
	_mode_btn.focus_mode = Control.FOCUS_ALL if mode_ok else Control.FOCUS_NONE
	var first: Control = usable[0] if not usable.is_empty() else (_mode_btn if mode_ok else pad_anchor)
	if mode_ok:
		pad_anchor.set_focus_neighbor(SIDE_BOTTOM, pad_anchor.get_path_to(_mode_btn))
		_mode_btn.set_focus_neighbor(SIDE_TOP, _mode_btn.get_path_to(pad_anchor))
		_mode_btn.set_focus_neighbor(SIDE_LEFT, _mode_btn.get_path_to(pad_anchor))
		_mode_btn.set_focus_neighbor(SIDE_RIGHT, _mode_btn.get_path_to(_mode_btn))
		_mode_btn.set_focus_neighbor(SIDE_BOTTOM, _mode_btn.get_path_to(first))
		if not usable.is_empty():
			usable[0].set_focus_neighbor(SIDE_TOP, usable[0].get_path_to(_mode_btn))
	else:
		pad_anchor.set_focus_neighbor(SIDE_BOTTOM, pad_anchor.get_path_to(first))
	if focused_i >= 0 and _rows[focused_i].focus_mode == Control.FOCUS_NONE:
		var target: Control = pad_anchor
		for i in range(focused_i - 1, -1, -1): # nearest usable row above, else below
			if _rows[i].focus_mode == Control.FOCUS_ALL:
				target = _rows[i]
				break
		if target == pad_anchor:
			for i in range(focused_i + 1, _rows.size()):
				if _rows[i].focus_mode == Control.FOCUS_ALL:
					target = _rows[i]
					break
		target.grab_focus()


func craft(i: int) -> void:
	var e: Dictionary = _entries[i]
	if e.has("salvage"):
		_salvage_row(e.salvage)
		return
	_armed = null
	if e.has("learn"):
		if Workbench.learn(profile, e.learn):
			_status.text = "Learned %s" % _bp_name(e.learn)
		refresh()
		return
	var r: Dictionary = e.recipe
	var st := Workbench.craft(profile, r)
	if st == Workbench.OK:
		_status.text = "Crafted %s" % ItemRegistry.get_def(r.output).name
	elif st == Workbench.FULL:
		_status.text = "No room for the result"
	elif st == Workbench.LOCKED:
		_status.text = "Unlocks at Lvl %d" % Workbench.unlock_level(r)
	else:
		_status.text = "Missing inputs"
	refresh()


## A salvage row was pressed (#379): a stack above the confirm value arms on the first press and salvages on the second.
func _salvage_row(s: ItemStack) -> void:
	if s.scav: # #420: never armed, never salvaged (the row is disabled; this guards a pad or scripted press)
		_armed = null
		_status.text = "Scav issue can't be salvaged"
		refresh()
		return
	if Workbench.needs_confirm(s) and _armed != s:
		_armed = s
		_status.text = "Press again to salvage %s%s" % [s.def.name, " (loses its perk)" if s.perk != &"" else ""]
		refresh()
		return
	_armed = null
	var item_name := s.def.name
	var st := Workbench.salvage(profile, s)
	if st == Workbench.OK:
		_status.text = "Salvaged %s" % item_name
	elif st == Workbench.FULL:
		_status.text = "No room for the materials"
	else:
		_status.text = "Can't salvage that"
	refresh()


## After a rebuild freed the focused row: focus the usable row now at that index (or the last one above it), else the
## mode button, else the toggle, so a pad player salvaging down the list stays in it (#379).
func _refocus(at: int) -> void:
	for i in range(mini(at, _rows.size() - 1), -1, -1):
		if _rows[i].focus_mode == Control.FOCUS_ALL:
			_rows[i].grab_focus()
			return
	if _mode_btn.focus_mode == Control.FOCUS_ALL:
		_mode_btn.grab_focus()
	else:
		pad_anchor.grab_focus()
