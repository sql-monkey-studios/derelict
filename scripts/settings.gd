extends Node
## Player settings autoload (#108). Loads and saves user://settings.cfg and applies the values: master, SFX and
## Ambience volume, fullscreen, integer-scale lock, screen-shake intensity and the damage-number toggle.
## Shares the file with the older per-feature settings (SFX dB, F8 shake, F9 ambience), which keep their own keys;
## save() preserves every section and key it does not own. No class_name: the autoload is named Settings.
## Volumes are linear 0..1. The SFX slider maps 0 to mute and 1 to 0 dB over Sfx's 30 dB range, so it is the same
## state the - / = keys step. The Ambience slider drives Ambience.volume; Ambience owns the bus.

const MASTER_BUS := &"Master"
const MacGpuFixScript := preload("res://scripts/mac_gpu_fix.gd")

var path := "user://settings.cfg"
var master := 1.0
var sfx := 1.0
var ambience := 1.0
var fullscreen := false
var integer_scale := true
var shake_intensity := 1.0
var damage_numbers := true


func _ready() -> void:
	load_file()
	apply()


## Reads the file (missing keys keep their current values). The SFX volume comes from the existing sfx_volume_db key.
func load_file() -> void:
	sfx = sfx_from_bus()
	var cfg := ConfigFile.new()
	if cfg.load(path) != OK:
		return
	# Wrong-typed or non-finite values keep the current value (#603); see Sfx.finite_or / Sfx.bool_or.
	master = clampf(Sfx.finite_or(cfg.get_value("audio", "master_volume", master), master), 0.0, 1.0)
	ambience = clampf(Sfx.finite_or(cfg.get_value("audio", "ambience_volume", ambience), ambience), 0.0, 1.0)
	if cfg.has_section_key("audio", "sfx_volume_db"):
		var db := Sfx.finite_or(cfg.get_value("audio", "sfx_volume_db"), NAN)
		if not is_nan(db):
			sfx = 0.0 if db <= Sfx.MUTE_DB else clampf((db - Sfx.MIN_VOLUME_DB) / -Sfx.MIN_VOLUME_DB, 0.0, 1.0)
	fullscreen = Sfx.bool_or(cfg.get_value("video", "fullscreen", fullscreen), fullscreen)
	integer_scale = Sfx.bool_or(cfg.get_value("video", "integer_scale", integer_scale), integer_scale)
	shake_intensity = clampf(Sfx.finite_or(cfg.get_value("video", "shake_intensity", shake_intensity), shake_intensity), 0.0, 1.0)
	damage_numbers = Sfx.bool_or(cfg.get_value("video", "damage_numbers", damage_numbers), damage_numbers)


func save() -> void:
	var cfg := ConfigFile.new()
	cfg.load(path) # keep any other sections and keys
	cfg.set_value("audio", "master_volume", master)
	cfg.set_value("audio", "ambience_volume", ambience)
	cfg.set_value("audio", "sfx_volume_db", Sfx.MUTE_DB if sfx <= 0.0 else sfx_db())
	cfg.set_value("video", "fullscreen", fullscreen)
	cfg.set_value("video", "integer_scale", integer_scale)
	cfg.set_value("video", "shake_intensity", shake_intensity)
	cfg.set_value("video", "damage_numbers", damage_numbers)
	cfg.save(path)


## Pushes every value into the game: buses, window, content scale, camera shake and damage numbers.
func apply() -> void:
	var m := AudioServer.get_bus_index(MASTER_BUS)
	if m != -1:
		AudioServer.set_bus_volume_db(m, linear_to_db(maxf(master, 0.0001)))
		AudioServer.set_bus_mute(m, master <= 0.0)
	Ambience.volume = ambience # Ambience owns its bus (SFX send, BUS_DB trim); same ambience_volume key
	Ambience.apply_volume()
	if sfx <= 0.0:
		Sfx.set_volume_db(Sfx.MIN_VOLUME_DB)
		var s := AudioServer.get_bus_index(Sfx.BUS)
		if s != -1:
			AudioServer.set_bus_mute(s, true)
	else:
		Sfx.set_volume_db(sfx_db())
	var tree := Engine.get_main_loop() as SceneTree
	if tree != null and tree.root != null:
		tree.root.content_scale_stretch = Window.CONTENT_SCALE_STRETCH_INTEGER if integer_scale \
				else Window.CONTENT_SCALE_STRETCH_FRACTIONAL
		if sets_window_mode(DisplayServer.get_name()):
			tree.root.mode = Window.MODE_FULLSCREEN if fullscreen else Window.MODE_WINDOWED
	CombatFeedback.shake_scale = shake_intensity
	CombatFeedback.damage_numbers = damage_numbers


## Not headless, and not in a process that is exiting for a relaunch (#819): a fullscreen player sees one transition.
static func sets_window_mode(display: String) -> bool:
	return display != "headless" and not MacGpuFixScript.relaunching


## The SFX slider (0..1) as dB: 0 is Sfx.MIN_VOLUME_DB (-30 dB), 1 is 0 dB, linear in dB over that range.
func sfx_db() -> float:
	return Sfx.MIN_VOLUME_DB * (1.0 - sfx)


func sfx_from_bus() -> float:
	return 0.0 if Sfx.is_muted() else clampf((Sfx.volume_db() - Sfx.MIN_VOLUME_DB) / -Sfx.MIN_VOLUME_DB, 0.0, 1.0)
