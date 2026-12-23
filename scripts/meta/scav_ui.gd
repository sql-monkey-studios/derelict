class_name ScavUi
extends RefCounted
## Scav kit state text for the stash screen and the raid start (#336). Presentation only: every number comes from Profile
## (scav_seconds_left, is_broke, scav_kit_name), nothing is computed here beyond formatting.


## mm:ss, rounded up so the text never says 0:00 while the cooldown still runs.
static func clock(seconds: float) -> String:
	var t := ceili(maxf(seconds, 0.0))
	return "%d:%02d" % [t / 60, t % 60]


## The stash line: "" with a gun in the loadout, or when no kit could be issued (not broke: a stash or hold gun, or enough credits).
static func stash_text(profile: Profile, now := -1.0) -> String:
	if profile.loadout_has_gun() or not profile.is_broke():
		return ""
	var left := profile.scav_seconds_left(now)
	if left > 0.0:
		return "Scav kit in " + clock(left)
	# Ready only when begin_raid would issue it (same Profile rule); a full loadout gets no kit.
	return "Scav kit ready" if profile.can_issue_scav_kit(now) else "Loadout full: no room for a scav kit"


## The raid-start HUD line, shown once: the issued kit, or the unarmed-on-cooldown warning; "" otherwise.
static func raid_start_text(profile: Profile) -> String:
	if profile.free_kit_issued and profile.scav_kit_name != "":
		return "Scav kit issued: " + profile.scav_kit_name
	var left := profile.scav_seconds_left()
	if left > 0.0 and not profile.loadout_has_gun() and profile.is_broke():
		return "No gun. Scav kit in " + clock(left) + "."
	return ""
