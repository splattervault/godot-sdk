extends RefCounted
## Internal: what the SplatterVault node shares with auth, player_data and store once configure() succeeded.

const SVError = preload("error.gd")
const SVResult = preload("result.gd")

## configure() succeeded.
var configured: bool = false
## The request pipeline (core/pipeline.gd).
var pipeline = null
## SplatterVaultStorage.
var storage = null
## SplatterVaultClock.
var clock = null
## Prefix of every stored key ("sv4.<16 hex>.").
var prefix: String = ""
## { "gameId": id } or { "gameKey": key }.
var game_fields: Dictionary = {}
var game_id: int = 0
var game_key: String = ""
## Seconds before expiry that a renewable sign-in is renewed.
var renew_before_expiry: float = 120.0
## Seconds one refresh send may take.
var refresh_timeout: float = 8.0
## Callable(level: String, message: String), or empty (default output).
var logger: Callable = Callable()
## Also print debug lines.
var debug_logging: bool = false


## Writes one log line. Lines never carry a token, secret or key: callers pass only methods, paths and codes.
func log_line(level: String, message: String) -> void:
	if logger.is_valid():
		logger.call(level, message)
		return
	if level == "error":
		push_error("SplatterVault: " + message)
	elif level == "warning":
		push_warning("SplatterVault: " + message)
	elif debug_logging:
		print("SplatterVault: " + message)


## The failed result of a call made before configure().
func not_configured() -> SVResult:
	return SVResult.new(false, null, SVError.new(0, SVError.NOT_CONFIGURED, ""))
