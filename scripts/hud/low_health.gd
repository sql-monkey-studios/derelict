class_name LowHealth
extends Control
## HUD low-health cue (#776): while the player is alive at THRESHOLD of max HP or less (where the health bar turns red)
## and their raid is running, a `low_health` sound on entering and every REPEAT_SEC after, a LOW HEALTH line beside the
## health bar and a gently pulsing red edge. Shared by the offline HUD and the networked client's (NetRaidHud).
## Presentation only: reads Player.hp / max_hp, never changes them.

const HudScript := preload("res://scripts/hud.gd")

const THRESHOLD := HealthBar.LOW_RATIO
const REPEAT_SEC := 1.6
const SOUND := &"low_health"
const TEXT := "LOW HEALTH"
## The red edge's alpha at its faintest and, on each beat, its strongest.
const EDGE_MIN_ALPHA := 0.07
const EDGE_MAX_ALPHA := 0.2
## Right of the health bar and its HP number, on the same line.
const TEXT_GAP := 26.0

var player: Player
## Returns true once this player's raid is over (extracted, MIA or dead); unset: never.
var is_over := Callable()
## True while the player is low: the cue is on screen and the sound repeats.
var active := false
var since_beat := 0.0


func _init() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	process_mode = Node.PROCESS_MODE_ALWAYS # a raid's end pauses the tree: the cue must still see it and go
	z_index = -1 # under the other HUD widgets
	visible = false


func _process(delta: float) -> void:
	step(0.0 if get_tree().paused else delta)
	if visible:
		queue_redraw()


## Advance the cue by delta: start, repeat or stop it from the player's HP now.
func step(delta: float) -> void:
	if not _low():
		active = false
		visible = false
		return
	since_beat += delta
	if not active or since_beat >= REPEAT_SEC:
		since_beat = 0.0 # also after a long hitch: one sound, not a burst
		Sfx.play(SOUND)
	active = true
	visible = true


func _low() -> bool:
	if player == null or not is_instance_valid(player) or (is_over.is_valid() and is_over.call()):
		return false
	return player.hp > 0.0 and player.hp <= player.max_hp * THRESHOLD


func _draw() -> void:
	var pulse := 0.5 + 0.5 * cos(TAU * since_beat / REPEAT_SEC)
	HudScript.draw_vignette(self, lerpf(EDGE_MIN_ALPHA, EDGE_MAX_ALPHA, pulse))
	var font := ThemeDB.fallback_font
	var pos := HealthBar.ORIGIN + Vector2(HealthBar.bar_width() + TEXT_GAP, HealthBar.SEG.y)
	draw_string_outline(font, pos, TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, 2, Color.BLACK)
	draw_string(font, pos, TEXT, HORIZONTAL_ALIGNMENT_LEFT, -1, 8, Color(1.0, 0.35, 0.3))
