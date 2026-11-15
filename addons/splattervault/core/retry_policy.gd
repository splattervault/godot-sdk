class_name SplatterVaultRetryPolicy
extends RefCounted
## When the SDK sends a request again by itself.
##
## It applies only to requests that are safe to repeat: reads (GET), store changes (they carry the same
## Idempotency-Key every time), player-data writes whose every op has [code]ifVersion[/code], and a refresh, only
## within the API's 30-second resend window. Sign-ins, email codes, new guests, account changes, sign-out, the Meta
## purchase check and data writes without [code]ifVersion[/code] are never repeated by the SDK.[br][br]
## Only transient failures are repeated: no answer (network error, timeout), 408, 429, 500, 502, 503 and 504. Any
## other status (3xx redirects included) is never repeated. Player-data writes whose every op has
## [code]if_version[/code] are repeated only after 408, 429 or 503 (answers that prove nothing was applied). A [code]Retry-After[/code] is always honoured: the request waits at least that long,
## and when the wait is longer than [member max_retry_after] it is not repeated at all (the error carries
## [member SplatterVaultError.retry_after] for the game to schedule).

const SVError = preload("error.gd")

## Sends in all, the first one included. 1 turns retries off.
var max_attempts: int = 3
## Seconds before the first repeat when the answer named no wait; it doubles each time.
var base_delay: float = 0.5
## The longest wait (seconds) between repeats when the answer named none.
var max_backoff: float = 4.0
## The longest [code]Retry-After[/code] (seconds) the SDK waits out by itself.
var max_retry_after: float = 10.0
## Spreads waits: 0 = exact waits, 1 = anywhere from half to all of the wait. Never shortens a Retry-After.
var jitter: float = 1.0
## The random source of the jitter (set its [code]seed[/code] in tests).
var rng: RandomNumberGenerator = RandomNumberGenerator.new()


func _init() -> void:
	rng.randomize()


## The wait in seconds before sending again a request that failed with [param error] on send number
## [param attempt] (1 for the first), or -1.0 when it should not be sent again.
func retry_delay(error: SVError, attempt: int) -> float:
	if error == null or attempt >= max_attempts or not error.is_transient():
		return -1.0
	if error.has_retry_after():
		if error.retry_after > max_retry_after:
			return -1.0
		return error.retry_after
	return backoff(attempt)


## Empty when the settings are usable, else why not (configure() refuses a policy with NaN, infinite or negative
## numbers, max_attempts below 1, or jitter outside 0..1).
func validate() -> String:
	if max_attempts < 1 or max_attempts > 100:
		return "retry_policy.max_attempts must be 1 to 100."
	for pair in [["base_delay", base_delay], ["max_backoff", max_backoff], ["max_retry_after", max_retry_after]]:
		var value: float = pair[1]
		if not is_finite(value) or value < 0.0 or value > 2147483.0:
			return "retry_policy.%s must be a finite number of seconds, 0 or more." % str(pair[0])
	if not is_finite(jitter) or jitter < 0.0 or jitter > 1.0:
		return "retry_policy.jitter must be 0 to 1."
	return ""


## The wait (seconds) after send number [param attempt] when the answer named none: [member base_delay] doubled
## per attempt, at most [member max_backoff], then jittered.
func backoff(attempt: int) -> float:
	var wait := base_delay * pow(2.0, float(maxi(0, attempt - 1)))
	wait = minf(wait, max_backoff)
	var j := clampf(jitter, 0.0, 1.0)
	if j > 0.0:
		wait = wait * (1.0 - j / 2.0) + wait * (j / 2.0) * rng.randf()
	return wait
