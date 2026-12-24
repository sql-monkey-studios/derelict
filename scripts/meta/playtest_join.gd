class_name PlaytestJoin
extends RefCounted
## Join online (#821, design.md "Join online"): where the hosted playtest server is, the name and join code remembered on
## this computer (its own file, never the profile), the client config that joins it, and the plain-words messages.

const HOST := "derelict-raid.fly.dev"
const PORT := NetLaunch.DEFAULT_PORT
const GATE_URL := "https://derelict-raid.fly.dev/join"
const SCENE := "res://scenes/playtest_join.tscn"
## Back to single player: Boot, which opens the title screen while NetLaunch.net_disabled is set.
const MENU_SCENE := "res://scenes/boot.tscn"
const SAVE_PATH := "user://playtest.cfg"

const NAME_RULE := "Use 1 to 28 letters, numbers, _ or - for the name."
const NEED_CODE := "Type the join code."
const WRONG_CODE := "That join code is not right."
const TOO_MANY := "Too many wrong codes. Wait a minute."
const WILL_NOT_START := "The server will not start. Check your internet, then try again in a minute."
const STILL_IN_RAID := "Your team is still in the raid. Join again when it ends."
const OTHER_VERSION := "Your game and the server are different versions. Update the game, or try again in a few minutes."
const OTHER_MAP := "Your game builds a different map from the server's. Update the game, then join again."
const UNREADABLE := "The server sent something this game cannot read. Update the game, then join again."
const NAME_IN_USE := "Your name is already in the raid. If that was you, wait half a minute and join again. If not, use another name."
const FULL := "This raid is full. Try again later."

const TITLE_WRONG_CODE := "Wrong join code"
const TITLE_VERSIONS := "Different versions"
const TITLE_NO_JOIN := "Could not join"
const TITLE_LOST := "Connection lost"

## Where the name and code are kept. Tests point it elsewhere.
static var path := SAVE_PATH
## One-shot: the next join screen waits before it probes (Join again: the server may be starting a fresh raid).
static var rejoin := false
## One-shot: the next join screen asks for the name and code again (the server refused the code).
static var ask_again := false


## {name, code} as remembered; empty strings when there is nothing.
static func load_saved() -> Dictionary:
	var f := ConfigFile.new()
	if f.load(path) != OK:
		return {"name": "", "code": ""}
	return {"name": str(f.get_value("join", "name", "")), "code": str(f.get_value("join", "code", ""))}


static func save(player_name: String, code: String) -> void:
	var f := ConfigFile.new()
	f.set_value("join", "name", player_name)
	f.set_value("join", "code", code)
	if f.save(path) != OK:
		push_warning("PlaytestJoin: could not save %s" % path)


## The server's dev-login rule: the name is the identity (`dev_<name>`).
static func valid_name(player_name: String) -> bool:
	return not NetAuth.dev_player_id(player_name).is_empty()


## The client config for the playtest server: what NetLaunch.pending takes. `playtest` is what lets a release build send
## the debug login and token; only this function sets it, never a command line.
static func config(ip: String, port: int, player_name: String, code: String) -> Dictionary:
	var c := NetLaunch.parse(PackedStringArray(), false)
	c.mode = NetLaunch.Mode.CLIENT
	c.host = ip
	c.port = port
	c.dev_login = player_name
	c.token = code
	c.playtest = true
	return c


## True when both sides name a release and they are not the same one (a source checkout has none).
static func versions_differ(server: String, game: String) -> bool:
	return not server.is_empty() and not game.is_empty() and server != game


static func game_version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", ""))


## The failure screen's title for a server reject code.
static func reject_title(code: String) -> String:
	match code:
		"token":
			return TITLE_WRONG_CODE
		"version":
			return TITLE_VERSIONS
	return TITLE_NO_JOIN


## What a playtest player reads for a server reject code.
static func reject_message(code: String) -> String:
	match code:
		"token":
			return WRONG_CODE
		"version":
			return OTHER_VERSION
		"played":
			return STILL_IN_RAID
		"in_use":
			return NAME_IN_USE
		"full": # #836: these players have no dock to go back to
			return FULL
	return NetAuth.message_for(code)
