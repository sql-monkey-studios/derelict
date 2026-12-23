class_name SteamWebValidator
extends AuthValidator
## Validates a ticket with Steam's Web API (ISteamUserAuth/AuthenticateUserTicket). The Steam app id and the publisher
## Web API key are SERVER configuration, read from the environment (DERELICT_STEAM_APP_ID, DERELICT_STEAM_WEB_KEY), never
## from the command line (visible in process lists) and never committed or logged. Until both are set every ticket is
## refused as "unavailable": the owner adds them (see design.md "Login (#156)").
## The key travels in the request URL, so the URL is never printed and a failed request reports only a reject code.
## UNVERIFIED against the live Steam service (no app id yet); parse_response is covered with canned replies.

const ENDPOINT := "https://api.steampowered.com/ISteamUserAuth/AuthenticateUserTicket/v1/"
const ENV_APP_ID := "DERELICT_STEAM_APP_ID"
const ENV_KEY := "DERELICT_STEAM_WEB_KEY"
const TIMEOUT_SEC := 8.0

var app_id := ""
var web_key := ""
var _host: Node


## From the environment. `host` is a node in the tree that owns the HTTPRequest children.
static func from_env(host: Node) -> SteamWebValidator:
	var v := SteamWebValidator.new()
	v._host = host
	v.app_id = OS.get_environment(ENV_APP_ID)
	v.web_key = OS.get_environment(ENV_KEY)
	return v


## A positive integer app id and a key that is not blank (an env var set to a space or newline counts as unset).
func is_configured() -> bool:
	return app_id.is_valid_int() and int(app_id) > 0 and not web_key.strip_edges().is_empty()


## The request URL for `ticket` (as upper-case hex). Contains the key: never print it.
func build_url(ticket: PackedByteArray) -> String:
	return "%s?key=%s&appid=%s&ticket=%s" % [ENDPOINT, web_key.uri_encode(), app_id.uri_encode(), ticket.hex_encode().to_upper()]


func validate(ticket: PackedByteArray) -> Dictionary:
	if not is_configured() or _host == null or not _host.is_inside_tree():
		return _fail("unavailable")
	if ticket.is_empty() or ticket.size() > NetAuth.MAX_TICKET_BYTES:
		return _fail("invalid_ticket")
	var req := HTTPRequest.new()
	req.timeout = TIMEOUT_SEC
	_host.add_child(req)
	if req.request(build_url(ticket)) != OK:
		req.queue_free()
		return _fail("unavailable")
	var done: Array = await req.request_completed # [result, response code, headers, body]
	req.queue_free()
	if int(done[0]) != HTTPRequest.RESULT_SUCCESS or int(done[1]) != 200:
		return _fail("unavailable") # Steam unreachable or erroring: not the player's fault, and not a login
	return parse_response((done[3] as PackedByteArray).get_string_from_utf8())


## The reply of AuthenticateUserTicket: {"response": {"params": {"result": "OK", "steamid": "...", "vacbanned": false,
## "publisherbanned": false}}} on success, {"response": {"error": {...}}} on a bad ticket. A ticket is good only with
## result "OK", a well-formed SteamID64 and no publisher ban; anything else is "invalid_ticket", and an unreadable reply
## is "unavailable".
static func parse_response(body: String) -> Dictionary:
	var data: Variant = JSON.parse_string(body)
	if typeof(data) != TYPE_DICTIONARY or typeof(data.get("response")) != TYPE_DICTIONARY:
		return _fail("unavailable")
	var response: Dictionary = data["response"]
	if typeof(response.get("params")) != TYPE_DICTIONARY:
		return _fail("invalid_ticket")
	var params: Dictionary = response["params"]
	if str(params.get("result", "")) != "OK" or bool(params.get("publisherbanned", false)):
		return _fail("invalid_ticket")
	var steam_id := str(params.get("steamid", ""))
	if NetAuth.steam_player_id(steam_id).is_empty():
		return _fail("invalid_ticket")
	return {"ok": true, "steam_id": steam_id, "error": ""}


static func _fail(code: String) -> Dictionary:
	return {"ok": false, "steam_id": "", "error": code}
