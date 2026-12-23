class_name Boot
extends Node
## Main scene. Loads the profile, resolves a raid that was quit mid-way as a death, then routes:
## space map (#157) when a saved profile existed and its guided raid is done, the stash screen before that, straight into a raid on a first launch.

const STASH_SCENE := "res://scenes/stash_screen.tscn"
const RAID_SCENE := "res://scenes/main.tscn"
const SPACE_SCENE := "res://scenes/space_map.tscn"
const HEADLESS_PROFILE := "user://profile_headless.json"
const NET_SCENE := "res://scenes/net_raid.tscn"

## Test seam: where Boot loads the profile from instead of the real one ("" = the usual path).
static var save_path_override := ""
## Headless runs (smoke, agents) skip the abandoned-raid summary so they never wait on UI; tests turn this on.
static var show_summary_headless := false


static func route(profile_existed: bool, tutorial_done := true) -> String:
	if not profile_existed:
		return RAID_SCENE
	return SPACE_SCENE if tutorial_done else STASH_SCENE


## What to do with the parsed launch flags: "net" (start a networked raid), "offline" (single-player), or "exit" (quit
## non-zero). A bad flag never takes a single-player game down; only a dedicated `--server` with bad flags exits, so a
## misconfigured server is loud instead of silently running offline (#197).
static func net_decision(net: Dictionary) -> String:
	if net.error != "":
		return "exit" if net.mode == NetLaunch.Mode.SERVER else "offline"
	return "offline" if net.mode == NetLaunch.Mode.OFFLINE else "net"


## Headless runs (CI smoke, agents) save to their own profile so they never clobber the player's real one.
## An abandoned boarding that lost hold stacks leaves the same stash notice a lost boarding does (#631). Client-side
## only: the profile (also resolved on the dedicated server) never writes the static ShipState.
static func apply_abandoned_notice(profile: Profile) -> void:
	if not profile.abandoned_hold_loss.is_empty():
		ShipState.last_notice = Profile.hold_loss_notice(profile.abandoned_hold_loss)


static func profile_path_for(display_server: String) -> String:
	return HEADLESS_PROFILE if display_server == "headless" else Profile.save_path


func _ready() -> void:
	# Networked raid (#154): --server / --connect skip the profile entirely; no flag keeps the single-player path.
	var net := NetLaunch.current()
	var decision := net_decision(net)
	if net.error != "":
		print("NET: bad launch flags: %s" % net.error)
		if decision == "exit":
			get_tree().quit(1)
			return
		print("NET: starting single-player instead")
	if decision == "net":
		get_tree().change_scene_to_file.call_deferred(NET_SCENE)
		return
	MouseCapture.release() # non-raid screen: show the OS cursor; the raid HUD recaptures (#55)
	Profile.save_path = save_path_override if save_path_override != "" else profile_path_for(DisplayServer.get_name())
	var existed := FileAccess.file_exists(Profile.save_path)
	var profile := Profile.get_current()
	var abandoned := profile.resolve_abandoned_raid()
	apply_abandoned_notice(profile)
	if abandoned and (show_summary_headless or DisplayServer.get_name() != "headless"):
		_show_abandoned_summary(RaidStats.for_abandoned(profile.abandoned_loss), existed)
		return
	_go(existed)


func _go(existed: bool) -> void:
	var profile := Profile.get_current()
	if not existed:
		profile.begin_raid() # first raid: free kit, since the stash screen is skipped
	get_tree().change_scene_to_file.call_deferred(route(existed, profile.tutorial_done))


## A raid quit mid-way counts as a death (#40): show it as KIA, then route on as usual (#139).
func _show_abandoned_summary(stats: RaidStats, existed: bool) -> void:
	var summary := RaidSummary.new()
	add_child(summary)
	summary.setup(stats)
	summary.continued.connect(_go.bind(existed))
