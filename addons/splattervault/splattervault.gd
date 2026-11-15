class_name SplatterVaultClient
extends Node
## SplatterVault's studio services for game clients: player sign-in and accounts ([member auth]), player data
## ([member player_data]) and the store ([member store]). The plugin registers this script as the
## [code]SplatterVault[/code] autoload.
##
## [b]It never takes an API key[/b]: a game build must never hold one. Players sign in with a platform proof, a
## SplatterVault email account or a guest on the device, and every request then carries the player token.
## [codeblock]
## func _ready():
##     SplatterVault.configure(42)                  # your game id (Sign-in tab of the game console)
##     var r = await SplatterVault.auth.restore()   # the player of the last run, if any
##     if r.ok and not r.data:
##         r = await SplatterVault.auth.sign_in_as_guest()
##     if r.ok:
##         await SplatterVault.store.resume_pending()
## [/codeblock]

## This SDK's version.
const VERSION := "0.1.0"
## The production API, [code]/rest[/code] included.
const DEFAULT_BASE_URL := "https://splattervault.com/rest"

const SVError = preload("core/error.gd")
const SVResult = preload("core/result.gd")
const Util = preload("core/util.gd")
const Context = preload("core/context.gd")
const Pipeline = preload("core/pipeline.gd")
const RetryPolicy = preload("core/retry_policy.gd")
const Clock = preload("core/clock.gd")
const HttpTransport = preload("core/http_transport.gd")
const FileStorage = preload("core/file_storage.gd")
const Auth = preload("auth.gd")
const PlayerData = preload("player_data.gd")
const Store = preload("store.gd")

## Sign-in, accounts and the player token.
var auth: Auth
## The player's saved data and the game's public data.
var player_data: PlayerData
## Currencies, catalog, the player's inventory, purchases and consumption.
var store: Store

var _ctx: Context = Context.new()


func _init() -> void:
	# Requests and their retry waits keep going while the game is paused.
	process_mode = Node.PROCESS_MODE_ALWAYS
	auth = Auth.new(_ctx)
	player_data = PlayerData.new(_ctx, auth)
	store = Store.new(_ctx, auth)
	auth._player_erased.connect(store._forget_pending_for_player)
	auth.signed_out.connect(_on_signed_out)


## Sets the SDK up for your game. Name the game with exactly one of [param game_id] (the number on the game
## console's Sign-in tab; it never changes: prefer it) and [param game_key] (pass 0 as the id). [param options]:
## [br]- [code]base_url[/code] (String): the API, [code]/rest[/code] included. Default [constant DEFAULT_BASE_URL].
## [code]http://[/code] only for a loopback host (localhost, 127.0.0.1, ::1).
## [br]- [code]allow_insecure_http_dev_only[/code] (bool, false): also allow [code]http://[/code] to another host, for a
## development server only (player tokens would travel in clear text). Never ship it on.
## [br]- [code]request_timeout[/code] (seconds, 30; more than 0, at most 2147483), [code]refresh_timeout[/code] (8; more
## than 0, at most 10), [code]renew_before_expiry[/code] (120; 0 to 3600).
## [br]- [code]retry_policy[/code] ([SplatterVaultRetryPolicy]; checked with its validate()).
## [br]- [code]storage[/code] ([SplatterVaultStorage]); [code]storage_directory[/code] (default
## [code]user://splattervault[/code]); [code]storage_namespace[/code] (keeps a guest when you switch from game key to
## game id, or move the API: default the API's origin and the game).
## [br]- [code]transport[/code] ([SplatterVaultTransport]), [code]clock[/code] ([SplatterVaultClock]) for tests.
## [br]- [code]logger[/code] (Callable(level: String, message: String)), [code]debug_logging[/code] (bool).
## [br]Returns OK, or ERR_INVALID_PARAMETER (and pushes an error) for a bad setup: NaN, infinite or out-of-range
## numbers are refused here, never at the first request. Calling it again with the same game, base URL and storage
## keeps the signed-in player (only the other settings change); another game or API forgets the player in memory
## (what is stored stays).
func configure(game_id: int, game_key: String = "", options: Dictionary = {}) -> Error:
	var problem := _check_options(game_id, game_key, options)
	if not problem.is_empty():
		push_error("SplatterVault.configure: " + problem)
		return ERR_INVALID_PARAMETER
	var has_id := game_id != 0
	var url := check_base_url(str(options.get("base_url", DEFAULT_BASE_URL)), bool(options.get("allow_insecure_http_dev_only", false)))
	var storage_ns := str(options.get("storage_namespace", ""))
	if storage_ns.is_empty():
		storage_ns = default_storage_namespace(url, game_id if has_id else 0, "" if has_id else game_key)
	var prefix := "sv4." + storage_ns.sha256_text().left(16) + "."
	var storage_directory := str(options.get("storage_directory", "user://splattervault")) if options.get("storage") == null else ""

	var retry = options.get("retry_policy")
	if retry == null:
		retry = RetryPolicy.new()
	var request_timeout := float(options.get("request_timeout", 30.0))
	var refresh_timeout := float(options.get("refresh_timeout", 8.0))
	var renew_before_expiry := float(options.get("renew_before_expiry", 120.0))

	# The same game, API and storage: keep the session (a renewal in flight stays valid); change only the settings.
	var same: bool = (_ctx.configured and _ctx.pipeline != null and _ctx.game_id == (game_id if has_id else 0)
		and _ctx.game_key == ("" if has_id else game_key) and str(_ctx.pipeline.base_url) == url and _ctx.prefix == prefix
		and _same_or_unset(options, "storage", _ctx.storage) and _same_or_unset(options, "transport", _ctx.pipeline.transport)
		and _same_or_unset(options, "clock", _ctx.clock) and _storage_directory == storage_directory)
	if same:
		_ctx.pipeline.retry = retry
		_ctx.pipeline.timeout = request_timeout
		_ctx.refresh_timeout = refresh_timeout
		_ctx.renew_before_expiry = renew_before_expiry
		_ctx.logger = options.get("logger", Callable())
		_ctx.debug_logging = bool(options.get("debug_logging", false))
		return OK

	var clock = options.get("clock")
	if clock == null:
		clock = Clock.new()
	var transport = options.get("transport")
	if transport == null:
		var http := HttpTransport.new()
		http.host = self
		transport = http
	var storage = options.get("storage")
	if storage == null:
		storage = FileStorage.new(storage_directory)

	_reset_modules()
	_ctx.configured = false
	_storage_directory = storage_directory
	_ctx.game_id = game_id if has_id else 0
	_ctx.game_key = "" if has_id else game_key
	_ctx.game_fields = {"gameId": game_id} if has_id else {"gameKey": game_key}
	_ctx.clock = clock
	_ctx.storage = storage
	_ctx.logger = options.get("logger", Callable())
	_ctx.debug_logging = bool(options.get("debug_logging", false))
	_ctx.renew_before_expiry = renew_before_expiry
	_ctx.refresh_timeout = refresh_timeout
	_ctx.prefix = prefix

	var pipeline := Pipeline.new()
	pipeline.base_url = url
	pipeline.transport = transport
	pipeline.retry = retry
	pipeline.clock = clock
	pipeline.timeout = request_timeout
	pipeline.log_line = _ctx.log_line
	_ctx.pipeline = pipeline
	_ctx.configured = true
	return OK


const _KNOWN_OPTIONS := ["base_url", "allow_insecure_http_dev_only", "request_timeout", "refresh_timeout", "renew_before_expiry",
	"retry_policy", "storage", "storage_directory", "storage_namespace", "transport", "clock", "logger", "debug_logging"]

var _storage_directory: String = ""


## Why the setup cannot be used, or empty.
func _check_options(game_id: int, game_key: String, options: Dictionary) -> String:
	var has_id := game_id != 0
	var has_key := not game_key.is_empty()
	if has_id == has_key:
		return "name the game with exactly one of game_id or game_key."
	if has_id and game_id < 0:
		return "game_id must be a positive number."
	if options.has("allow_insecure_http"):
		return "allow_insecure_http is now allow_insecure_http_dev_only (development servers only)."
	for k in options:
		if not _KNOWN_OPTIONS.has(k):
			return "unknown option %s." % str(k)
	if options.has("allow_insecure_http_dev_only") and typeof(options["allow_insecure_http_dev_only"]) != TYPE_BOOL:
		return "allow_insecure_http_dev_only must be a bool."
	if check_base_url(str(options.get("base_url", DEFAULT_BASE_URL)), bool(options.get("allow_insecure_http_dev_only", false))).is_empty():
		return "base_url must be an absolute https URL such as %s (http only for localhost, 127.0.0.1 or ::1)." % DEFAULT_BASE_URL
	var limits := {"request_timeout": [0.0, 2147483.0, false], "refresh_timeout": [0.0, 10.0, false], "renew_before_expiry": [0.0, 3600.0, true]}
	for option_name in limits:
		if not options.has(option_name):
			continue
		var value = options[option_name]
		var range_of: Array = limits[option_name]
		if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
			return "%s must be a number of seconds." % option_name
		var seconds := float(value)
		var low: float = range_of[0]
		var high: float = range_of[1]
		var low_ok := seconds >= low if bool(range_of[2]) else seconds > low
		if not is_finite(seconds) or not low_ok or seconds > high:
			return "%s must be a finite number of seconds, %s %s and at most %s." % [option_name, "at least" if bool(range_of[2]) else "more than", str(low), str(high)]
	var retry = options.get("retry_policy")
	if retry != null:
		if typeof(retry) != TYPE_OBJECT or not retry.has_method("retry_delay"):
			return "retry_policy must be a SplatterVaultRetryPolicy."
		if retry.has_method("validate"):
			var why := str(retry.validate())
			if not why.is_empty():
				return why
	if options.has("logger") and typeof(options["logger"]) != TYPE_CALLABLE:
		return "logger must be a Callable."
	for option_name in ["storage", "transport", "clock"]:
		if options.get(option_name) != null and typeof(options[option_name]) != TYPE_OBJECT:
			return "%s must be an object." % option_name
	return ""


static func _same_or_unset(options: Dictionary, key: String, current) -> bool:
	var given = options.get(key)
	# Objects compare by identity.
	return given == null or (typeof(given) == TYPE_OBJECT and typeof(current) == TYPE_OBJECT and given == current)


## [code]configure()[/code] succeeded.
func is_configured() -> bool:
	return _ctx.configured


## The API this SDK talks to (after [code]configure()[/code]), or empty.
func get_base_url() -> String:
	return _ctx.pipeline.base_url if _ctx.pipeline != null else ""


## The game id given to [code]configure()[/code] (0 when the game is named by its key).
func get_game_id() -> int:
	return _ctx.game_id


## The game key given to [code]configure()[/code], or empty.
func get_game_key() -> String:
	return _ctx.game_key


## [param url] trimmed of a trailing slash when it is an absolute http(s) URL (http only for a loopback host unless
## [param allow_insecure]), else empty.
static func check_base_url(url: String, allow_insecure: bool) -> String:
	var u := url.strip_edges()
	while u.ends_with("/"):
		u = u.left(u.length() - 1)
	var lower := u.to_lower()
	var scheme := ""
	if lower.begins_with("https://"):
		scheme = "https"
	elif lower.begins_with("http://"):
		scheme = "http"
	else:
		return ""
	var host := _host_of(u)
	if host.is_empty():
		return ""
	if scheme == "http" and not allow_insecure and not is_loopback_host(host):
		return ""
	return u


## localhost, ::1 or an IPv4 address in 127.0.0.0/8 (exactly: "127.0.0.1.example.com" is not one).
static func is_loopback_host(host: String) -> bool:
	if host == "localhost" or host == "[::1]":
		return true
	var parts := host.split(".")
	if parts.size() != 4 or parts[0] != "127":
		return false
	for part in parts:
		var p: String = part
		if p.is_empty() or p.length() > 3 or not p.is_valid_int() or p.to_int() < 0 or p.to_int() > 255:
			return false
	return true


## The default storage namespace: [code]scheme://host[:port][/code] (lower case, no path, default port left out) and
## the game. Fixed: a change would orphan every stored guest.
static func default_storage_namespace(url: String, game_id: int, game_key: String) -> String:
	var lower := url.strip_edges().to_lower()
	var scheme := "https" if lower.begins_with("https://") else "http"
	var rest := lower.substr(scheme.length() + 3)
	var slash := rest.find("/")
	var authority := rest if slash < 0 else rest.left(slash)
	var at := authority.rfind("@")
	if at >= 0:
		authority = authority.substr(at + 1)
	var default_port := ":443" if scheme == "https" else ":80"
	if authority.ends_with(default_port):
		authority = authority.left(authority.length() - default_port.length())
	var game := ("id:%d" % game_id) if game_id != 0 else ("key:" + game_key)
	return scheme + "://" + authority + "|" + game


static func _host_of(url: String) -> String:
	var start := url.find("://")
	if start < 0:
		return ""
	var rest := url.substr(start + 3)
	var end := rest.length()
	for sep in ["/", "?", "#"]:
		var i := rest.find(sep)
		if i >= 0 and i < end:
			end = i
	var authority := rest.left(end)
	var at := authority.rfind("@")
	if at >= 0:
		authority = authority.substr(at + 1)
	if authority.begins_with("["):
		var close := authority.find("]")
		return authority.left(close + 1).to_lower() if close > 0 else ""
	var colon := authority.find(":")
	return (authority if colon < 0 else authority.left(colon)).to_lower()


func _reset_modules() -> void:
	auth._reset()
	player_data._reset()
	store._reset()


func _on_signed_out() -> void:
	player_data._reset()
	store._reset()
