class_name SplatterVaultError
extends RefCounted
## A refusal from the SplatterVault API, or a request that got no answer.
##
## Act on [member code] (the API's stable [code]error[/code] code, such as [code]token_expired[/code] or
## [code]insufficient_funds[/code]), never on [member message]: the message is a plain sentence to log or show and
## may change. The set of codes is open: handle a code you do not know by its [member status].[br][br]
## Two answer shapes are read: the studio services' [code]{ "error", "message", "details"? }[/code], and the
## framework's [code]{ "name", "message", "status", "errors" }[/code] (an unknown route, for example), which has no
## code: [member code] is then empty and [member error_name] holds [code]name[/code].[br][br]
## [member status] 0 means no HTTP answer came with this error: either nothing was sent (the SDK refused the call
## itself) or no answer arrived. Codes made by the SDK itself: [constant NETWORK_ERROR], [constant TIMEOUT],
## [constant NOT_SIGNED_IN], [constant NOT_CONFIGURED], [constant INVALID_ARGUMENT],
## [constant STORAGE_UNREADABLE], [constant PLAYER_CHANGED], [constant SUPERSEDED], [constant CANCELLED];
## [constant REDIRECT_REFUSED] keeps the 3xx status; [code]token_expired[/code] with status 0 is the SDK repeating the API's earlier
## answer for a token it already refused (nothing was sent). [constant INVALID_RESPONSE] keeps the HTTP status of
## an answer the SDK could not read.

## No answer: no connection, a reset, a TLS failure. The request may or may not have arrived.
const NETWORK_ERROR := "network_error"
## No answer in time. The request may or may not have arrived.
const TIMEOUT := "timeout"
## A player route was called with no signed-in player.
const NOT_SIGNED_IN := "not_signed_in"
## The answer was not the JSON the SDK expected.
const INVALID_RESPONSE := "invalid_response"
## [code]user://[/code] storage could not be read (a damaged file, a file written on another device or install).
## Nothing was changed: in particular no new guest was made over the old one. To give up on the old guest, call
## [code]create_guest(name, true)[/code].
const STORAGE_UNREADABLE := "storage_unreadable"
## A function was called with a missing or malformed argument. Nothing was sent.
const INVALID_ARGUMENT := "invalid_argument"
## [code]SplatterVault.configure()[/code] has not succeeded yet. Nothing was sent.
const NOT_CONFIGURED := "not_configured"
## The request was made for one player but another one is signed in now (a sign-in while it waited, or a pending
## store change of another player): it was not sent.
const PLAYER_CHANGED := "player_changed"
## A sign-in, renewal or restore whose answer arrived after a newer sign-in or a sign-out: it was not used (any
## refresh token it carried was ended on the server). The newer sign-in or the sign-out stands.
const SUPERSEDED := "superseded"
## The game cancelled the call ([code]SplatterVault.auth.cancel_splattervault_sign_in()[/code]). Nothing changed.
const CANCELLED := "cancelled"
## The API's answer (403) to renewing a SplatterVault sign-in while the game has Sign in with SplatterVault switched
## off for now ([code]refresh()[/code], [code]restore()[/code], or a request whose token ran out). Not final: the
## sign-in and its refresh token are kept, and the same refresh token renews again once the studio switches it back
## on. Try again later; only [code]refresh_invalid[/code] ends a sign-in.
const SIGN_IN_PAUSED := "sign_in_paused"
## The API answered with a redirect (3xx). The SDK never follows one, so the player token never travels to another
## origin; [member status] holds the 3xx status (0 when the engine did not report it). Check base_url.
const REDIRECT_REFUSED := "redirect_refused"

## HTTP status; 0 when no answer arrived or the SDK refused the call itself.
var status: int = 0
## The API's [code]error[/code] code, an SDK code (status 0), or empty (a framework-shaped answer).
var code: String = ""
## A plain sentence for people. Never parse it.
var message: String = ""
## The answer's [code]Retry-After[/code] in seconds: do not send this request again sooner. -1.0 when absent.
var retry_after: float = -1.0
## [code]details[/code] of the refusal (for example the current versions of a [code]version_conflict[/code]), or null.
var details: Variant = null
## A [code]slow_down[/code] answer's [code]interval[/code] (Sign in with SplatterVault): the seconds the API wants
## between two polls from now on. -1.0 when the answer named none.
var interval: float = -1.0
## The framework answer's [code]name[/code] (such as [code]NOT_FOUND[/code]), or empty.
var error_name: String = ""
## The framework answer's [code]errors[/code], or null.
var errors: Variant = null
## The change may or may not have been applied: no answer came (network error, timeout), or 500, 502 or 504, or a
## [code]version_conflict[/code] after the SDK had sent the write more than once. Set on player-data writes, which
## have no Idempotency-Key. To recover, read the key again: if its version moved and the value is yours, it applied.
var outcome_unknown: bool = false
## Store changes: true when the change is still kept on this device for [code]resume_pending()[/code] (no answer, a
## busy server (408, 429, 5xx), a token problem, another player signed in): it may still be applied later. While it is
## true, offer to FINISH the change (resume_pending(), or the same call with [member idempotency_key]), never to make
## it again. False for a refusal (nothing changed) and for every non-store request.
var pending: bool = false
## Store changes: the Idempotency-Key the change was sent with (send it again with this key, or call
## [code]resume_pending()[/code]; never make the change again without it). Empty for other requests.
var idempotency_key: String = ""


func _init(p_status: int = 0, p_code: String = "", p_message: String = "", p_retry_after: float = -1.0, p_details: Variant = null) -> void:
	status = p_status
	code = p_code
	message = p_message if not p_message.is_empty() else default_message(p_status, p_code)
	retry_after = p_retry_after
	details = p_details


## True when [member code] is [param p_code].
func is_code(p_code: String) -> bool:
	return not code.is_empty() and code == p_code


## No answer arrived (network failure or timeout).
func is_network_error() -> bool:
	return status == 0 and (code == NETWORK_ERROR or code == TIMEOUT)


## The same request may succeed later: no answer arrived, or the API answered 408, 429, 500, 502, 503 or 504.
## Whether the SDK sends it again by itself depends on the request (see the README's retry rules).
func is_transient() -> bool:
	return is_network_error() or is_transient_status(status)


## The answer named a wait ([code]Retry-After[/code]).
func has_retry_after() -> bool:
	return retry_after >= 0.0


func _to_string() -> String:
	var shown := code if not code.is_empty() else ("HTTP %d" % status)
	return "SplatterVaultError(%s: %s)" % [shown, message]


## Statuses worth repeating a safe request for.
static func is_transient_status(p_status: int) -> bool:
	return p_status == 408 or p_status == 429 or p_status == 500 or p_status == 502 or p_status == 503 or p_status == 504


## Statuses that prove the API applied nothing (a write without an Idempotency-Key may be sent again after them).
static func is_proven_unapplied_status(p_status: int) -> bool:
	return p_status == 408 or p_status == 429 or p_status == 503


static func default_message(p_status: int, p_code: String) -> String:
	if p_code == NETWORK_ERROR:
		return "No answer from SplatterVault (network error)."
	if p_code == TIMEOUT:
		return "No answer from SplatterVault in time."
	if p_code == NOT_SIGNED_IN:
		return "No player is signed in."
	if p_code == STORAGE_UNREADABLE:
		return "The SplatterVault data stored on this device could not be read. Nothing was changed."
	if p_code == NOT_CONFIGURED:
		return "Call SplatterVault.configure() first."
	if p_code == PLAYER_CHANGED:
		return "Another player is signed in now; the request was not sent."
	if p_code == CANCELLED:
		return "Cancelled by the game."
	if p_code == REDIRECT_REFUSED:
		return "The API answered with a redirect, which the SDK does not follow. Check base_url."
	if not p_code.is_empty():
		return p_code
	if p_status > 0:
		return "HTTP %d" % p_status
	return "Request failed."
