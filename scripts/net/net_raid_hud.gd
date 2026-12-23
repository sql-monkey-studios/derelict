class_name NetRaidHud
extends Control
## The networked client's raid clock and own extract progress (#268 D2), drawn with the offline HUD's own widgets
## (HudScript.draw_clock, HudScript.draw_extract). It shows what the server last said (NetClient.time_left and the extract progress),
## counted on between updates; it decides nothing and ends nothing. Hidden until the server has said the time, and once
## this avatar's result has arrived.

const HudScript := preload("res://scripts/hud.gd")
## The crosshair's own canvas layer: above the net HUD and the loot panel's layer (both 1), below the raid result (10)
## and the pause menu (20).
const CROSSHAIR_LAYER := 2

var client: NetClient
## Set by NetRaid.build_presentation: this HUD also ticks and draws the combat feedback (hurt vignette, hit markers).
var presenting := false
## The offline HUD's crosshair (#815), standing in for the OS cursor the game hides. Built with a `client`.
var crosshair: Control


func _init() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## The crosshair, taking the mouse as a raid's start does offline; and the low-health cue (#776) on this client's own
## avatar, from the HP the server says, gone with its result.
func _ready() -> void:
	if client == null:
		return
	MouseCapture.reset()
	crosshair = Control.new()
	crosshair.set_anchors_preset(Control.PRESET_FULL_RECT)
	crosshair.mouse_filter = Control.MOUSE_FILTER_IGNORE
	crosshair.draw.connect(func() -> void: HudScript.draw_crosshair(crosshair, client.local))
	var layer := CanvasLayer.new()
	layer.layer = CROSSHAIR_LAYER
	add_child(layer)
	layer.add_child(crosshair)
	var low_health := LowHealth.new()
	low_health.player = client.local
	low_health.is_over = func() -> bool: return client.result != null
	add_child(low_health)


## True while the clock is on screen.
func clock_shown() -> bool:
	return client != null and client.time_left >= 0.0 and client.result == null


## True while the extract bar is on screen. The instant smuggler (#310, #319) has no stay timer, so no bar or countdown.
func extract_shown() -> bool:
	return clock_shown() and client.zone_name != "" and client.extract_seconds() > 0.0


## True while a raid event line is on screen (#493).
func announcement_shown() -> bool:
	return client != null and client.shown_text() != ""


func _process(delta: float) -> void:
	if presenting:
		CombatFeedback.tick(delta) # #269: the hurt vignette and hit marker timers run here, as the offline HUD's do
	if crosshair != null:
		crosshair.visible = HudScript.crosshair_shown(client.local)
		crosshair.queue_redraw()
	queue_redraw()


func _draw() -> void:
	if presenting:
		HudScript.draw_vignette(self, CombatFeedback.vignette_alpha())
	if announcement_shown():
		HudScript.draw_announcement(self, size.x, client.shown_text())
	if not clock_shown():
		return
	HudScript.draw_clock(self, client.time_left)
	if extract_shown():
		HudScript.draw_extract(self, client.zone_name, client.zone_kind, client.extract_fraction(),
			maxf(client.extract_seconds() - client.extract_progress, 0.0))
