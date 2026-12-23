class_name HealthBar
extends Control
## HUD health bar (#119): a segmented bar at the top left. Taking damage flashes the bar and leaves a pale ghost over
## the lost segments that drains away; healing lights the regained segments green for a moment (the heal tick). A
## thin strip under it shows worn armor. Presentation only: reads Player.hp / max_hp / armor, never changes them.

const SEGMENTS := 10
const SEG := Vector2(7, 6)
const GAP := 1.0
const ORIGIN := Vector2(6, 6)
const FLASH_TIME := 0.25
const TICK_TIME := 0.5
const GHOST_DRAIN := 0.6 # fraction of max HP per second the ghost shrinks
## At this fraction of max HP or less the bar is red (and the low-health cue starts, #776).
const LOW_RATIO := 0.25

var player: Player

## Seconds left on the damage flash / heal tick, and the HP the ghost / tick started from.
var flash_left := 0.0
var tick_left := 0.0
var ghost_hp := 0.0
var tick_from := 0.0
var _last_hp := -1.0


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = ORIGIN
	size = Vector2(bar_width() + 24.0, SEG.y + 5.0)


static func bar_width() -> float:
	return SEGMENTS * SEG.x + (SEGMENTS - 1) * GAP


## HP as a fraction of max HP, 0..1: what the filled part of the bar shows.
func fill_ratio() -> float:
	if player == null or player.max_hp <= 0.0:
		return 0.0
	return clampf(player.hp / player.max_hp, 0.0, 1.0)


## How full segment i is (0..1) when the whole bar is at ratio.
static func segment_fill(i: int, ratio: float) -> float:
	return clampf(ratio * SEGMENTS - i, 0.0, 1.0)


func _process(delta: float) -> void:
	step(delta)
	queue_redraw()


## Advance the animations by delta and notice HP changes since the last step.
func step(delta: float) -> void:
	if player == null:
		return
	var hp := player.hp
	if _last_hp < 0.0:
		_last_hp = hp
		ghost_hp = hp
	if hp < _last_hp:
		ghost_hp = maxf(ghost_hp, _last_hp)
		flash_left = FLASH_TIME
		tick_left = 0.0
	elif hp > _last_hp:
		tick_from = _last_hp if tick_left <= 0.0 else minf(tick_from, _last_hp)
		tick_left = TICK_TIME
		ghost_hp = hp
	_last_hp = hp
	flash_left = maxf(flash_left - delta, 0.0)
	tick_left = maxf(tick_left - delta, 0.0)
	ghost_hp = maxf(ghost_hp - GHOST_DRAIN * player.max_hp * delta, hp)


func _fill_color(ratio: float) -> Color:
	if ratio > 0.5:
		return Color(0.35, 0.85, 0.4)
	if ratio > LOW_RATIO:
		return Color(0.95, 0.75, 0.25)
	return Color(0.95, 0.3, 0.25)


func _draw() -> void:
	if player == null or player.max_hp <= 0.0:
		return
	var ratio := fill_ratio()
	var ghost := clampf(ghost_hp / player.max_hp, 0.0, 1.0)
	var tick_ratio := clampf(tick_from / player.max_hp, 0.0, 1.0)
	var col := _fill_color(ratio)
	var flash := flash_left / FLASH_TIME
	for i in SEGMENTS:
		var r := Rect2(i * (SEG.x + GAP), 0.0, SEG.x, SEG.y)
		draw_rect(r.grow(1.0), Color(0, 0, 0, 0.7))
		draw_rect(r, Color(0.12, 0.13, 0.16, 0.9))
		var g := segment_fill(i, ghost)
		if g > 0.0:
			draw_rect(Rect2(r.position, Vector2(r.size.x * g, r.size.y)), Color(1, 0.9, 0.85, 0.75))
		var f := segment_fill(i, ratio)
		if f > 0.0:
			draw_rect(Rect2(r.position, Vector2(r.size.x * f, r.size.y)), col)
		if tick_left > 0.0:
			# The regained part of this segment (between the old and new HP) glows.
			var lo := segment_fill(i, tick_ratio)
			if f > lo:
				var a := tick_left / TICK_TIME
				draw_rect(Rect2(r.position + Vector2(r.size.x * lo, 0), Vector2(r.size.x * (f - lo), r.size.y)), Color(0.8, 1, 0.85, a))
		if flash > 0.0:
			draw_rect(r, Color(1, 0.2, 0.15, 0.6 * flash))
	var font := ThemeDB.fallback_font
	var t := str(ceili(player.hp))
	var pos := Vector2(bar_width() + 4.0, SEG.y)
	draw_string_outline(font, pos, t, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, 2, Color.BLACK)
	draw_string(font, pos, t, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(0.9, 0.95, 1))
	if player.armor != null and not player.armor.pieces().is_empty():
		var y := SEG.y + 3.0
		draw_rect(Rect2(0, y, bar_width(), 2.0), Color(0, 0, 0, 0.7))
		draw_rect(Rect2(0, y, bar_width() * clampf(player.armor.soak(), 0.0, 1.0), 2.0), Color(0.55, 0.7, 0.95))
