class_name DockScan
extends RefCounted
## Pure dock hold-scan rules (#558, docs/design.md "Contraband" and "Ships and modules"). No state, no clock, no save,
## no networking: callers pass whether the dock is friendly, whether the hold has contraband, and the ship's module ids.
## Server code only; a client must never decide a scan result.


## True only at a friendly dock.
static func scans_hold(dock_is_friendly: bool) -> bool:
	return dock_is_friendly


## True when the dock scans, the hold has contraband, and the shielded hold module is not among `modules`
## (an Array of StringName module ids). Never true at a non-friendly dock.
static func finds_contraband(dock_is_friendly: bool, hold_has_contraband: bool, modules: Array) -> bool:
	if not scans_hold(dock_is_friendly) or not hold_has_contraband:
		return false
	return not modules.has(ShipModules.SHIELDED_HOLD)
