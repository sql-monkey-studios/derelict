extends CanvasLayer
## HUD (#119): HP bar, a fading objective hint, an over-the-limit weight warning, a compact raid timer and extract
## progress bar, and a code-drawn crosshair (the OS cursor is hidden). Ammo lives on the weapon bar; dev text only
## shows in debug builds with the debug gate on.
## - / = step the SFX volume (a real setting, not debug) and flash it briefly.

const SFX_TOAST_TIME := 1.5
const ESC_HINT := "{menu}: menu" # {menu} = Esc / the pad Menu button (#152)

@export var player_path: NodePath
@export var raid_path: NodePath

var _player: Player
var _raid: Raid
var _raid_panel: Control
## Brief "SFX -6 dB" readout after a volume key.
var sfx_toast: Label
var _toast_left := 0.0
@onready var _label: Label = $Label
@onready var _crosshair: Control = $Crosshair
var _vignette: Control
## Fading objective/extract hint (drawn by the scene's Label), the weight warning and the dev text.
var hint := HintFeed.new()
var _weight_label: Label
## One-time scav kit line at raid start (#336): the issued kit or "No gun. Scav kit in mm:ss."; its own feed so the objective hint does not replace it.
var scav_hint := HintFeed.new()
var _scav_label: Label
var _debug_label: Label
## "Esc: menu" (#186): sits under the controls hints and is gated like them.
var _esc_hint: Label
var _health_bar: HealthBar


## Prompts follow the active device (#152).
func _on_device_changed(_device: int) -> void:
	_esc_hint.text = InputGlyphs.fill(ESC_HINT)


func _ready() -> void:
	_player = get_node_or_null(player_path) as Player
	MouseCapture.reset()
	_crosshair.draw.connect(_draw_crosshair)
	_vignette = Control.new()
	_vignette.set_anchors_preset(Control.PRESET_FULL_RECT)
	_vignette.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_vignette)
	move_child(_vignette, _crosshair.get_index())
	_vignette.draw.connect(_draw_vignette)
	_raid = get_node_or_null(raid_path) as Raid
	_raid_panel = Control.new()
	_raid_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_raid_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_raid_panel)
	move_child(_raid_panel, _crosshair.get_index())
	_raid_panel.draw.connect(_draw_raid)
	if _player != null:
		_health_bar = HealthBar.new()
		_health_bar.player = _player
		add_child(_health_bar)
		move_child(_health_bar, _crosshair.get_index())
		var bar := WeaponBar.new()
		bar.player = _player
		add_child(bar)
		move_child(bar, _crosshair.get_index())
		var quick_bar := QuickKeyBar.new() # Heal / Throw / Use cells (#182)
		quick_bar.player = _player
		add_child(quick_bar)
		move_child(quick_bar, _crosshair.get_index())
		var wheel := QuickWheel.new() # radial pick wheel while a quick key is held (#182)
		wheel.player = _player
		add_child(wheel)
		var gauge := BatteryGauge.new() # flashlight state + charge (#143)
		gauge.player = _player
		add_child(gauge)
		move_child(gauge, _crosshair.get_index())
	_scav_label = _make_label(104.0, Color(1.0, 0.8, 0.3)) # free row: below the esc hint (90), clear of the objective hint (20), weight (30) and debug text (44+)
	var profile := Profile.current # not get_current(): the HUD must never load a profile as a side effect
	if profile != null and profile.take_scav_start_notice():
		scav_hint.set_text(ScavUi.raid_start_text(profile))
	_weight_label = _make_label(30.0, Color(1, 0.75, 0.3))
	_debug_label = _make_label(44.0, Color(0.9, 0.95, 1))
	_esc_hint = _make_label(90.0, Color(0.6, 0.65, 0.7))
	_esc_hint.text = InputGlyphs.fill(ESC_HINT)
	InputDevice.hub.device_changed.connect(_on_device_changed)
	sfx_toast = Label.new()
	sfx_toast.set_anchors_preset(Control.PRESET_CENTER_TOP)
	sfx_toast.grow_horizontal = Control.GROW_DIRECTION_BOTH
	sfx_toast.position.y = 40.0
	sfx_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sfx_toast.add_theme_font_size_override("font_size", 8)
	sfx_toast.add_theme_color_override("font_outline_color", Color.BLACK)
	sfx_toast.add_theme_constant_override("outline_size", 2)
	sfx_toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
	sfx_toast.visible = false
	add_child(sfx_toast)
	if _player != null:
		var low_health := LowHealth.new() # the low-health cue (#776), shared with NetRaidHud
		low_health.player = _player
		low_health.is_over = func() -> bool: return _raid != null and _raid.is_over()
		add_child(low_health)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_shake"):
		CombatFeedback.toggle_shake()
		_show_toast(CombatFeedback.shake_label())
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("toggle_ambience"):
		Ambience.toggle()
		_show_toast(Ambience.label())
		get_viewport().set_input_as_handled()
		return
	var steps := 0
	if event.is_action_pressed("sfx_volume_down"):
		steps = -1
	elif event.is_action_pressed("sfx_volume_up"):
		steps = 1
	if steps == 0:
		return
	Sfx.step_volume(steps)
	_show_toast(Sfx.volume_label())
	get_viewport().set_input_as_handled()


func _show_toast(text: String) -> void:
	sfx_toast.text = text
	sfx_toast.visible = true
	_toast_left = SFX_TOAST_TIME


func _make_label(top: float, color: Color) -> Label:
	var l := Label.new()
	l.position = Vector2(6.0, top)
	l.add_theme_font_size_override("font_size", 8)
	l.add_theme_color_override("font_color", color)
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 2)
	l.mouse_filter = Control.MOUSE_FILTER_IGNORE
	l.visible = false
	add_child(l)
	return l


func _process(delta: float) -> void:
	CombatFeedback.tick(delta)
	_vignette.queue_redraw()
	if _toast_left > 0.0:
		_toast_left -= delta
		if _toast_left <= 0.0:
			sfx_toast.visible = false
	_esc_hint.visible = _debug_hints_on() # before the player gate: the hint must not depend on a player
	if _player == null:
		return
	hint.set_text(_objective_hint())
	hint.tick(delta)
	_update_hint_label()
	scav_hint.tick(delta)
	_scav_label.text = scav_hint.text
	_scav_label.modulate.a = scav_hint.alpha()
	_scav_label.visible = scav_hint.alpha() > 0.0
	_update_weight_label(_player)
	_update_debug_label(_player)
	_crosshair.visible = crosshair_shown(_player)
	_crosshair.queue_redraw()
	_raid_panel.queue_redraw()


## The current objective / extract hint; "" while extracting (the progress bar says it) or once the raid is over.
func _objective_hint() -> String:
	if _raid == null or _raid.is_over() or _raid.current_zone != null:
		return ""
	if _raid.boarding and _raid.boarders_left > 0:
		return "Repel the boarders (%d left)" % _raid.boarders_left
	var names := _raid.revealed_extracts()
	return "EXTRACT: " + ", ".join(names) if not names.is_empty() else "FIND AN EXTRACT"


func _update_hint_label() -> void:
	_label.text = hint.text
	_label.modulate.a = hint.alpha()
	_label.visible = hint.alpha() > 0.0


## True when the player is at or over the carry limit.
static func over_weight_limit(p: Player) -> bool:
	return p.weight >= 1.0


## Weight at which the HUD starts showing the penalty (#314), so it is visible as the bag fills.
const HEAVY_SHOW_WEIGHT := 0.5


## What the current weight costs, straight from the Player tunables (#314): "jump -51%, climb -55%, run -15%".
## Jump is the apex height (the velocity factor squared); each term is dropped when it rounds to 0%.
static func weight_penalty_text(p: Player) -> String:
	var jump := 1.0 - pow(p.jump_factor(), 2.0)
	var climb := 1.0 - p.climb_factor()
	var run := 1.0 - p.run_factor()
	var parts: PackedStringArray = []
	for pair in [["jump", jump], ["climb", climb], ["run", run]]:
		if roundi(pair[1] * 100.0) > 0:
			parts.append("%s -%d%%" % [pair[0], roundi(pair[1] * 100.0)])
	return ", ".join(parts)


## "OVERLOADED  jump -36%, climb -55%, run -15%  40.0/40.0 kg" at the limit (jump -51% at the worst load);
## "HEAVY  jump -19% ..." from half load; else "".
static func weight_label_text(p: Player) -> String:
	if p.weight < HEAVY_SHOW_WEIGHT:
		return ""
	var text := "OVERLOADED" if over_weight_limit(p) else "HEAVY"
	var penalty := weight_penalty_text(p)
	if penalty != "":
		text += "  " + penalty
	if p.carry_capacity() > 0.0:
		text += "  %.1f/%.1f kg" % [p.carried_kg(), p.carry_capacity()]
	return text


func _update_weight_label(p: Player) -> void:
	var text := weight_label_text(p)
	_weight_label.visible = text != ""
	_weight_label.text = text
	# Amber at the limit, paler while merely heavy.
	_weight_label.add_theme_color_override("font_color", Color(1, 0.75, 0.3) if over_weight_limit(p) else Color(0.85, 0.8, 0.6))


## Debug builds only, and only with the debug gate on.
func _debug_hints_on() -> bool:
	return OS.is_debug_build() and DebugGate.on()


## Dev readouts: debug builds only, and only with the debug gate on.
func _update_debug_label(p: Player) -> void:
	var show := _debug_hints_on()
	_debug_label.visible = show
	if not show:
		_debug_label.text = ""
		return
	var armor := "  ARMOR %d%%" % roundi(p.armor.soak() * 100.0) if p.armor != null and not p.armor.pieces().is_empty() else ""
	_debug_label.text = InputGlyphs.fill("HP %d/%d  WEIGHT %.2f%s  (jump x%.2f, climb x%.2f)\n{move} run  {climb} ladder  {move_down} crouch  {jump} jump  wheel/1-3 gun  {fire} fire  {melee} melee  {reload} reload  [ ] weight  {interact} use  {use_med} heal  {throw_grenade} throw  {use_item} item (none yet)\ndebug: K hurt 10  T timer->30s  Y next event") % [
		p.hp, p.max_hp, p.weight, armor, p.jump_factor(), p.climb_factor()]


## A raid event line, top centre of `panel`, `width` wide (#107); the networked client's HUD draws it the same (#493).
static func draw_announcement(panel: Control, width: float, text: String) -> void:
	var font := ThemeDB.fallback_font
	var aw := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	var apos := Vector2((width - aw) / 2.0, 70.0)
	panel.draw_string_outline(font, apos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 3, Color.BLACK)
	panel.draw_string(font, apos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color(1.0, 0.85, 0.35))


func _draw_raid() -> void:
	if _raid == null:
		return
	var vp := _raid_panel.size
	draw_clock(_raid_panel, _raid.time_left)
	# Raid event announcement (#107), top centre.
	if _raid.events != null and _raid.events.announcement_left > 0.0 and not _raid.is_over():
		draw_announcement(_raid_panel, vp.x, _raid.events.announcement)
	# Extract progress bar, lower centre, while standing in an open zone.
	if extract_shown():
		draw_extract(_raid_panel, _raid.current_zone.zone_name, _raid.current_zone.kind, _raid.extract_fraction(),
			extract_remaining())


## Seconds the current zone takes to extract; the instant paid smuggler (#310) has no stay timer, so 0.
func extract_seconds() -> float:
	return 0.0 if _raid == null or _raid.current_zone == null else _raid.current_zone.extract_seconds(_raid.extract_time)


## Seconds left on the stay timer in the current zone.
func extract_remaining() -> float:
	return maxf(extract_seconds() - _raid.extract_progress, 0.0)


## True while the extract bar and countdown are on screen: standing in a zone with a timed stay (#324).
func extract_shown() -> bool:
	return _raid != null and _raid.current_zone != null and not _raid.is_over() and extract_seconds() > 0.0


## The compact raid timer, top right of `panel`; turns red in the last minute. Called from a draw callback: the offline
## HUD draws it from the local Raid, the networked client's from the server's clock (NetRaidHud, #268 D2).
static func draw_clock(panel: Control, time_left: float) -> void:
	var font := ThemeDB.fallback_font
	var vp := panel.size
	var t := RaidStats.format_time(time_left)
	var tcol := Color(1, 0.35, 0.3) if time_left <= 60.0 else Color(0.9, 0.95, 1)
	var tw := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, 16).x
	panel.draw_string_outline(font, Vector2(vp.x - tw - 8, 18), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, 2, Color.BLACK)
	panel.draw_string(font, Vector2(vp.x - tw - 8, 18), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 16, tcol)


## The extract progress bar and its line, lower centre of `panel`: `fraction` 0..1 of the zone's time, `remaining` seconds.
static func draw_extract(panel: Control, zone_name: String, kind: String, fraction: float, remaining: float) -> void:
	var font := ThemeDB.fallback_font
	var vp := panel.size
	var w := 160.0
	var r := Rect2((vp.x - w) / 2.0, vp.y - 60.0, w, 6.0)
	panel.draw_rect(r.grow(1.0), Color(0, 0, 0, 0.8))
	panel.draw_rect(Rect2(r.position, Vector2(w * fraction, r.size.y)), Color(0.3, 1.0, 0.5))
	var msg := "EXTRACTING %s (%s)  %.1fs" % [zone_name, kind.to_upper(), remaining]
	var mw := font.get_string_size(msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 8).x
	panel.draw_string_outline(font, Vector2((vp.x - mw) / 2.0, r.position.y - 4), msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, 2, Color.BLACK)
	panel.draw_string(font, Vector2((vp.x - mw) / 2.0, r.position.y - 4), msg, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(1, 1, 1))


func _draw_crosshair() -> void:
	draw_crosshair(_crosshair, _player)


## True while the crosshair stands in for the OS cursor: the game holds the mouse and `p` has no quick-use wheel open.
static func crosshair_shown(p: Player) -> bool:
	return MouseCapture.captured and not p.quick.is_open()


## Where the crosshair sits on `canvas`: on the mouse, or on `p`'s right-stick aim point.
static func crosshair_point(canvas: Control, p: Player) -> Vector2:
	if p and p.pad_aiming: # right-stick aim (#102): the crosshair sits on the stick's aim point
		var screen := p.get_viewport().get_canvas_transform() * p.aim_target()
		return (canvas.get_global_transform_with_canvas().affine_inverse() * screen).round()
	return canvas.get_local_mouse_position().round()


## The crosshair with its hit markers, reload / med / armor / attachment rings and throw charge bar, drawn on `canvas`
## for `p` (null: the bare crosshair) at crosshair_point. Shared with NetRaidHud.
static func draw_crosshair(canvas: Control, p: Player) -> void:
	var m := crosshair_point(canvas, p)
	var c := Color(1, 1, 1, 0.9)
	for d in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		canvas.draw_line(m + d * 3.0, m + d * 6.0, c, 1.0)
	draw_hit_markers(canvas, m)
	if p and p.reloading:
		canvas.draw_arc(m, 9.0, -PI / 2.0, -PI / 2.0 + TAU * p.reload_progress, 16, Color(1, 0.8, 0.3), 1.0)
	if p and p.med_using:
		canvas.draw_arc(m, 12.0, -PI / 2.0, -PI / 2.0 + TAU * p.med_progress, 16, Color(0.3, 1.0, 0.4), 1.0)
	if p and p.quick.charge > 0.0: # the grenade throw charge (#183): a thin bar under the crosshair
		var cp := p.throw_charge_progress()
		canvas.draw_rect(Rect2(m + Vector2(-8, 10), Vector2(16, 2)), Color(0.15, 0.15, 0.15, 0.8))
		canvas.draw_rect(Rect2(m + Vector2(-8, 10), Vector2(16.0 * cp, 2)), Color(1.0, 0.7, 0.2))
	if p and p.equipping:
		canvas.draw_arc(m, 12.0, -PI / 2.0, -PI / 2.0 + TAU * p.equip_progress, 16, Color(0.4, 0.8, 1.0), 1.0)
	if p and p.attaching: # an attachment swap (#380): the equip ring
		canvas.draw_arc(m, 12.0, -PI / 2.0, -PI / 2.0 + TAU * p.attach_progress, 16, Color(0.4, 0.8, 1.0), 1.0)


## The hit and kill markers around the crosshair at `m` (CombatFeedback's timers), drawn on `canvas` (part of
## draw_crosshair). A networked client shows hit markers only (no kill marker: the server sends none).
static func draw_hit_markers(canvas: Control, m: Vector2) -> void:
	var c := Color(1, 1, 1, 0.9)
	if CombatFeedback.hit_marker_active():
		for d in [Vector2(1, 1), Vector2(-1, 1), Vector2(1, -1), Vector2(-1, -1)]:
			canvas.draw_line(m + d * 3.0, m + d * 5.0, c, 1.0)
	if CombatFeedback.kill_marker_active():
		var red := Color(1, 0.15, 0.1)
		canvas.draw_line(m + Vector2(-5, -5), m + Vector2(5, 5), red, 1.0)
		canvas.draw_line(m + Vector2(-5, 5), m + Vector2(5, -5), red, 1.0)


func _draw_vignette() -> void:
	draw_vignette(_vignette, CombatFeedback.vignette_alpha())


## Red edge vignette: bands that fade toward the centre of `panel`, scaled by the hurt alpha. Shared with NetRaidHud.
static func draw_vignette(panel: Control, a: float) -> void:
	if a <= 0.0:
		return
	var sz := panel.size
	var bands := 8
	var w := 6.0
	for i in bands:
		var col := Color(0.9, 0.05, 0.05, a * (1.0 - float(i) / bands))
		var o := w * i
		panel.draw_rect(Rect2(0, o, sz.x, w), col)
		panel.draw_rect(Rect2(0, sz.y - o - w, sz.x, w), col)
		panel.draw_rect(Rect2(o, 0, w, sz.y), col)
		panel.draw_rect(Rect2(sz.x - o - w, 0, w, sz.y), col)
