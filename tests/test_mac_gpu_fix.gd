extends SceneTree
## Headless MacGpuFix tests (#819): when the game relaunches itself for the macOS AMD shadow-buffer fix, and what it
## hands to the new process. Run: godot --headless --path . -s tests/test_mac_gpu_fix.gd

const FIX := preload("res://scripts/mac_gpu_fix.gd")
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
	check(FIX.relaunch_args(PackedStringArray(), PackedStringArray()) == PackedStringArray(["++", "--mac-gpu-fix"]),
			"with no args, only the marker follows ++")
	check(FIX.relaunch_args(PackedStringArray(), PackedStringArray(["--dev", "--stalker"]))
			== PackedStringArray(["++", "--dev", "--stalker", "--mac-gpu-fix"]),
			"user args are re-passed after ++, then the marker")
	check(FIX.relaunch_args(PackedStringArray(["--online", "host.example"]), PackedStringArray(["--dev"]))
			== PackedStringArray(["--online", "host.example", "++", "--dev", "--mac-gpu-fix"]),
			"game flags given before ++ stay before it (NetLaunch reads both lists)")


func test_autoload_is_first() -> void:
	var project := ConfigFile.new()
	check(project.load("res://project.godot") == OK, "project.godot loads")
	check(project.get_section_keys("autoload")[0] == "MacGpuFix", "MacGpuFix is the first autoload")
