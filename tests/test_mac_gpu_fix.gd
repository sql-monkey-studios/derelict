extends SceneTree
## Headless MacGpuFix tests (#819): when the game relaunches itself for the macOS AMD shadow-buffer fix, and what it
## hands to the new process. Run: godot --headless --path . -s tests/test_mac_gpu_fix.gd

const FIX := preload("res://scripts/mac_gpu_fix.gd")
const SETTINGS := preload("res://scripts/settings.gd")
const HITCH_PATH := "user://test_mac_gpu_fix_hitches.log"
const FLAG := "useShadowBuffersWhenAppropriate"

## The case that relaunches: a windowed game on an AMD Mac, on ANGLE, not yet relaunched. Each test changes one input.
const AMD_MAC := {
	"os": "macOS",
	"driver": "opengl3_angle",
	"vendor": "Google Inc. (AMD)",
	"adapter": "ANGLE (AMD, ANGLE Metal Renderer: AMD Radeon Pro 5500M, Unspecified Version)",
	"display": "macOS",
	"custom_loop": false,
	"debugger": false,
	"args": [],
	"env": "",
}

var _failures := 0
var _checks := 0


func _initialize() -> void:
	await process_frame
	test_relaunch_on_amd_mac()
	test_platform_conditions()
	test_adapter_condition()
	test_run_conditions()
	test_marker_stops_a_loop()
	test_env_condition()
	test_env_appending()
	test_relaunch_args()
	test_opt_out()
	test_log_file_for_the_child()
	test_flags_that_keep_the_process()
	await test_exiting_boot_starts_nothing()
	await test_exiting_net_raid_starts_nothing()
	test_exiting_process_leaves_the_window_alone()
	await test_exiting_process_logs_no_hitch()
	test_exiting_process_cannot_write_the_profile()
	test_autoload_is_first()
	print("mac gpu fix tests: %d checks, %d failed" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)


func check(cond: bool, msg: String) -> void:
	_checks += 1
	if cond:
		print("PASS: " + msg)
	else:
		_failures += 1
		printerr("FAIL: " + msg)


func decide(changes := {}) -> bool:
	var c := AMD_MAC.merged(changes, true)
	return FIX.should_relaunch(c.os, c.driver, c.vendor, c.adapter, c.display, c.custom_loop, c.debugger,
			PackedStringArray(c.args), c.env)


func test_relaunch_on_amd_mac() -> void:
	check(decide(), "an AMD Mac on ANGLE relaunches")
	check(decide({"args": ["--dev", "--stalker"]}), "other user args do not stop the relaunch")


func test_platform_conditions() -> void:
	check(not decide({"os": "Windows"}), "Windows does not relaunch")
	check(not decide({"os": "Linux"}), "Linux does not relaunch")
	check(not decide({"driver": "opengl3"}), "native OpenGL does not relaunch")
	check(not decide({"driver": "vulkan"}), "Vulkan does not relaunch")


func test_adapter_condition() -> void:
	check(not decide({"vendor": "Google Inc. (Apple)", "adapter": "ANGLE (Apple, Apple M2)"}),
			"an Apple GPU does not relaunch")
	check(not decide({"vendor": "Google Inc. (Intel)", "adapter": "ANGLE (Intel, Intel UHD 630)"}),
			"an Intel GPU does not relaunch")
	check(decide({"vendor": "AMD", "adapter": "Radeon"}), "AMD in the vendor alone is enough")
	check(decide({"vendor": "Google Inc.", "adapter": "AMD Radeon Pro 580"}), "AMD in the adapter alone is enough")


func test_run_conditions() -> void:
	check(not decide({"display": "headless"}), "a headless run does not relaunch")
	check(not decide({"custom_loop": true}), "a `godot -s` run does not relaunch")
	check(not decide({"debugger": true}), "a run under the debugger does not relaunch")


func test_marker_stops_a_loop() -> void:
	check(not decide({"args": ["--mac-gpu-fix"]}), "the relaunched process does not relaunch, even with no env value")
	check(not decide({"args": ["--dev", "--mac-gpu-fix"]}), "the marker counts among other user args")


func test_env_condition() -> void:
	check(not decide({"env": FLAG}), "an environment that already has the feature does not relaunch")
	check(not decide({"env": "other:%s:more" % FLAG}), "the feature is found inside a colon-separated list")
	check(decide({"env": "other"}), "another feature alone still relaunches")
	check(decide({"env": FLAG + "Not"}), "a longer name is not the feature")


func test_env_appending() -> void:
	check(FIX.env_with_fix("") == "useShadowBuffersWhenAppropriate", "an empty value becomes the feature")
	check(FIX.env_with_fix("a") == "a:useShadowBuffersWhenAppropriate", "an existing value is kept, feature appended")
	check(FIX.env_with_fix("a:b") == "a:b:useShadowBuffersWhenAppropriate", "an existing list is kept")


func test_relaunch_args() -> void:
	check(FIX.relaunch_args(PackedStringArray(), PackedStringArray(), "") == PackedStringArray(["++", "--mac-gpu-fix"]),
			"with no args, only the marker follows ++")
	check(FIX.relaunch_args(PackedStringArray(), PackedStringArray(["--dev", "--stalker"]), "")
			== PackedStringArray(["++", "--dev", "--stalker", "--mac-gpu-fix"]),
			"user args are re-passed after ++, then the marker")
	check(FIX.relaunch_args(PackedStringArray(["--online", "host.example"]), PackedStringArray(["--dev"]), "")
			== PackedStringArray(["--online", "host.example", "++", "--dev", "--mac-gpu-fix"]),
			"game flags given before ++ stay before it (NetLaunch reads both lists)")


func test_opt_out() -> void:
	check(not decide({"args": ["--no-mac-gpu-fix"]}), "--no-mac-gpu-fix keeps the game in the process it started in")
	check(not decide({"args": ["--dev", "--no-mac-gpu-fix"]}), "the opt-out counts among other user args")


## A child given --log-file does not rotate the logs a second time, so the previous session's log survives.
func test_log_file_for_the_child() -> void:
	var path := "/Users/a b/logs/godot.log"
	check(FIX.relaunch_args(PackedStringArray(["--online", "host.example"]), PackedStringArray(), path)
			== PackedStringArray(["--online", "host.example", "--log-file", path, "++", "--mac-gpu-fix"]),
			"the log file is passed as an engine flag, before ++")


## A relaunch cannot carry engine flags; where losing one would break the run, the game stays in its process.
func test_flags_that_keep_the_process() -> void:
	for flag in ["--log-file /tmp/mine.log", "--quit", "--quit-after 100", "--write-movie out.avi",
			"--main-pack game.pck"]:
		check(FIX.has_uncarried_flag("godot --path . " + flag), "%s keeps the game in its process" % flag)
	check(not FIX.has_uncarried_flag("/Apps/Derelict.app/Contents/MacOS/Derelict"), "a plain launch relaunches")
	check(not FIX.has_uncarried_flag("godot --path . --resolution 800x600 -- --dev"),
			"a flag whose loss is harmless does not")
	check(not FIX.has_uncarried_flag("godot --path . -- --quit"), "a user arg after -- is not an engine flag")
	check(not FIX.has_uncarried_flag("godot --path . ++ --log-file x"), "a user arg after ++ is not an engine flag")


## The scene paths a Boot asks for; show_title_headless makes a headless boot ask for the title screen.
func boot_scene_changes(exiting: bool) -> Array[String]:
	var changed: Array[String] = []
	var boot := Boot.new()
	boot.scene_changer = func(path: String) -> void: changed.append(path)
	Boot.show_title_headless = true
	FIX.relaunching = exiting
	root.add_child(boot)
	await process_frame
	boot.free()
	FIX.relaunching = false
	Boot.show_title_headless = false
	return changed


func test_exiting_boot_starts_nothing() -> void:
	check(await boot_scene_changes(false) == [Boot.TITLE_SCENE], "a staying process boots to the title screen")
	check(await boot_scene_changes(true) == [], "an exiting process changes no scene")


func test_exiting_net_raid_starts_nothing() -> void:
	var raid: NetRaid = load(Boot.NET_SCENE).instantiate()
	raid.config = NetLaunch.parse(PackedStringArray(["--server", "--bind", "127.0.0.1", "--port", "47819"]))
	raid.standalone = false
	FIX.relaunching = true
	root.add_child(raid)
	await physics_frame
	await process_frame
	check(raid.server == null and root.multiplayer.multiplayer_peer is OfflineMultiplayerPeer,
			"a net raid opened directly binds no port in an exiting process")
	raid.free()
	FIX.relaunching = false


func test_exiting_process_leaves_the_window_alone() -> void:
	check(SETTINGS.sets_window_mode("macOS"), "a staying windowed game applies its window mode")
	check(not SETTINGS.sets_window_mode("headless"), "a headless run has no window mode")
	FIX.relaunching = true
	check(not SETTINGS.sets_window_mode("macOS"), "an exiting process does not switch to fullscreen")
	FIX.relaunching = false


func test_exiting_process_logs_no_hitch() -> void:
	DirAccess.remove_absolute(HITCH_PATH)
	FIX.relaunching = true
	var logger := HitchLogger.new()
	logger.log_path = HITCH_PATH
	root.add_child(logger)
	await process_frame
	OS.delay_msec(int(HitchLogger.THRESHOLD_MS) + 50) # the slow startup frame
	await process_frame
	await process_frame
	check(not FileAccess.file_exists(HITCH_PATH), "a slow frame in an exiting process is not logged as a hitch")
	logger.free()
	FIX.relaunching = false
	DirAccess.remove_absolute(HITCH_PATH)


func test_exiting_process_cannot_write_the_profile() -> void:
	var kept := Profile.current
	FIX.block_profile_writes()
	check(Profile.get_current().read_only and not Profile.get_current().save(),
			"an exiting process gets a profile that never writes")
	Profile.current = kept


func test_autoload_is_first() -> void:
	var project := ConfigFile.new()
	check(project.load("res://project.godot") == OK, "project.godot loads")
	check(project.get_section_keys("autoload")[0] == "MacGpuFix", "MacGpuFix is the first autoload")
