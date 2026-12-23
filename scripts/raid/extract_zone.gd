class_name ExtractZone
extends Area2D
## An exit point. Stand inside it (while open) to extract; the Raid owns the
## countdown. Kinds (#98): open (always), conditional (opened by the power switch),
## smuggler (opened by paying the fee at the zone), oneshot (seals after one extract).
## A hidden zone is not drawn until the Raid reveals it. Detects the player layer only.

const SMUGGLER_FEE := 250

var zone_name := ""
var size := Vector2.ZERO
var kind := "open"
var conditional := false
var concealed := false
var revealed := true
var sealed := false
## The player's credits, kept current by the Raid so the smuggler label can show them.
var credits_have := 0
var is_open := true
## What a closed conditional zone says (#161: a boarding's cockpit says BOARDERS ABOARD, not NO POWER).
var closed_label := "NO POWER"
## Hull breach (#107): closed for the whole raid; the power switch cannot reopen it.
var breached := false
var progress := 0.0: # 0..1, set by the Raid for drawing
	set(value):
		if value == progress:
			return
		progress = value
		queue_redraw()

var _inside: Array[Node2D] = [] # the players standing in the zone (one run each, #260)
var _drawn_label := ""
var _pay_text := "" # the filled pay prompt, rebuilt only when the active device changes (label() runs every frame)
var _pay_device := -1
var _top: WorldLabel # the name again on the untinted layer in a dark raid, only while in sight (#181)


func setup(p_name: String, rect: Rect2, p_conditional: bool, p_kind := "", p_hidden := false) -> void:
	zone_name = p_name
	size = rect.size
	position = rect.position
	kind = p_kind if p_kind != "" else ("conditional" if p_conditional else "open")
	conditional = kind == "conditional"
	concealed = p_hidden
	revealed = not concealed
	visible = revealed
	is_open = kind == "open" or kind == "oneshot"
	collision_layer = 0
	collision_mask = Layers.PLAYER
	monitorable = false
	var shape := RectangleShape2D.new()
	shape.size = size
	var cs := CollisionShape2D.new()
	cs.shape = shape
	cs.position = size / 2.0
	add_child(cs)
	body_entered.connect(_on_body.bind(true))
	body_exited.connect(_on_body.bind(false))


func _on_body(body: Node2D, entered: bool) -> void:
	if not body is Player:
		return
	if entered and not _inside.has(body):
		_inside.append(body)
	elif not entered:
		_inside.erase(body)


func open() -> void:
	if sealed or breached: # a breached zone stays shut all raid (#107)
		return
	is_open = true
	queue_redraw()


## A one-shot extract closes for good once someone has left through it.
func seal() -> void:
	sealed = true
	is_open = false
	queue_redraw()


func reveal() -> void:
	revealed = true
	visible = true


func breach() -> void:
	breached = true
	is_open = false
	progress = 0.0
	queue_redraw()


## Seconds standing in the (open) zone to extract, given the raid's regular `base`. The paid smuggler is instant (#310):
## no stay timer, so a standing player leaves on the next raid tick and damage has nothing to interrupt.
func extract_seconds(base: float) -> float:
	return 0.0 if kind == "smuggler" else base


## True while `player` stands in the zone; with no player given, while any player does.
func has_player(player: Node2D = null) -> bool:
	for i in range(_inside.size() - 1, -1, -1): # a freed player has left
		if not is_instance_valid(_inside[i]):
			_inside.remove_at(i)
	return _inside.has(player) if player != null else not _inside.is_empty()


## What the zone says: its kind, the smuggler's price and the player's balance, or SEALED.
func label() -> String:
	if breached:
		return zone_name + " (BREACHED)"
	if sealed:
		return "SEALED"
	match kind:
		"smuggler":
			if is_open:
				return "SMUGGLER (PAID): " + zone_name
			if credits_have >= SMUGGLER_FEE:
				return _pay_prompt()
			return "SMUGGLER — %d cr (you have %d)" % [SMUGGLER_FEE, credits_have]
		"oneshot":
			return "ONE-SHOT: " + zone_name
		"conditional":
			return "EXTRACT: " + zone_name if is_open else zone_name + " (%s)" % closed_label
	return "EXTRACT: " + zone_name


func _pay_prompt() -> String:
	if _pay_device != InputDevice.current:
		_pay_device = InputDevice.current
		_pay_text = InputGlyphs.fill("SMUGGLER — [{interact}] pay %d cr") % SMUGGLER_FEE
	return _pay_text


func _process(_delta: float) -> void:
	_sync_top_label()
	var text := label()
	if is_open or text != _drawn_label: # pulse; progress changes redraw via the setter; a device change re-words the prompt (#152)
		_drawn_label = text
		queue_redraw()


func _draw() -> void:
	var col := Color(0.3, 1.0, 0.5) if is_open else Color(1.0, 0.3, 0.25)
	if kind == "smuggler" and not is_open:
		col = Color(1.0, 0.8, 0.25)
	var pulse := 0.12 + 0.06 * sin(Time.get_ticks_msec() / 250.0) if is_open else 0.08
	draw_rect(Rect2(Vector2.ZERO, size), Color(col, pulse))
	draw_rect(Rect2(Vector2.ZERO, size), Color(col, 0.8), false, 1.0)
	# floor beacon strip
	draw_rect(Rect2(0, size.y - 2, size.x, 2), Color(col, 0.9))
	if progress > 0.0:
		draw_rect(Rect2(0, 0, size.x * progress, 2), Color(1, 1, 1, 0.9))
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(0, -3), label(), HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(col, 0.95))


## Dark raid (#181): the in-place name is dimmed by the tint, so while the zone is in sight the same text is also drawn
## outlined on the untinted layer, over the dim one. The fog hides that copy when the zone is out of sight, so the
## dim in-place name (remembered terrain) is all that shows there, as before.
func _sync_top_label() -> void:
	if _top != null and not is_instance_valid(_top):
		_top = null
	if _top == null:
		if get_tree().get_first_node_in_group(Darkness.TOP_GROUP) == null:
			return
		_top = WorldLabel.attach(self, Vector2(0, -3), "", Color.WHITE, 120.0)
		_top.centered = false
		_top.fog_extra = PackedVector2Array([size / 2.0])
		_top.lift_above_darkness()
		if not _top.is_raised():
			_top.free() # no darkness layer: nothing to lift onto, and no new child per frame
			_top = null
			return
	_top.text = label()
	var col := Color(0.3, 1.0, 0.5) if is_open else Color(1.0, 0.3, 0.25)
	if kind == "smuggler" and not is_open:
		col = Color(1.0, 0.8, 0.25)
	_top.color = Color(col, 0.95)
	_top.shown = revealed

