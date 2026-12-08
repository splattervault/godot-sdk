class_name SplatterVaultAuth
extends RefCounted
## Player sign-in and the player's account ([code]/rest/player-auth/*[/code]). Reach it as
## [code]SplatterVault.auth[/code].
##
## [b]Tokens.[/b] The player token (about an hour) lives in memory only ([method get_player_token]). The refresh token
## of an email or SplatterVault-account sign-in and a guest's device secret go to storage ([SplatterVaultStorage]) and
## are never handed out. Every player request carries the token; when it runs out the SDK renews it by itself where it
## can: an email or SplatterVault-account sign-in with its refresh token (one refresh at a time; the new refresh token
## is saved before the new player token is used), a guest with this device's secret. Other sign-ins (Meta, Steam,
## Xsolla, PlayFab, Supabase, your backend) need a fresh proof: the SDK emits [signal sign_in_required] and, when
## [member reauthenticate] is set, awaits it and sends the request again once.[br][br]
## [b]Expiry[/b] is measured on this device's clock: the token's lifetime (its [code]exp[/code] minus its
## [code]iat[/code], else one hour) counted from when the sign-in request was sent, so a device clock that is off by
## hours changes nothing.[br][br]
## [b]Storage.[/b] Storage that cannot be read is never taken as "nothing stored": the SDK then refuses to make a new
## guest over the old one ([code]storage_unreadable[/code]) and reads again next time.[br][br]
## Every function that talks to the API is a coroutine: [code]var r = await SplatterVault.auth.get_me()[/code], then
## check [code]r.ok[/code] / [code]r.error[/code] ([SplatterVaultResult], [SplatterVaultError]).

## A player signed in (any way, renewals included). [param result]: [code]method[/code], [code]expires_at[/code],
## [code]player[/code] (the API's [code]{ id, displayName, createdAt, newPlayer }[/code]), [code]identities[/code],
## [code]renewable[/code], [code]saved_to_device[/code], [code]new_player[/code].
signal signed_in(result: Dictionary)
## The player signed out, or the sign-in ended (see [signal sign_in_required]).
signal signed_out()
## The player must sign in again with a fresh proof. [param info]: [code]reason[/code] (one of the REASON_
## constants), [code]method[/code] (how they had signed in) and [code]error_code[/code] (the API's code). Emitted once
## per ended sign-in.
signal sign_in_required(info: Dictionary)
## Storage could not read, write or delete something (never carries a value). [param info]: [code]item[/code]
## ([code]refresh_token[/code], [code]guest_secret[/code], [code]last_sign_in[/code] or
## [code]pending_store_changes[/code]) and [code]operation[/code] ([code]read[/code], [code]write[/code],
## [code]delete[/code]). A failed write of a new guest secret means that guest exists in memory only: tell the
## player, or call [method retry_saving_secrets].
signal storage_failed(info: Dictionary)
## Internal: the player was erased (the store forgets their unanswered changes).
signal _player_erased(player_id: String)

const SVError = preload("core/error.gd")
const SVResult = preload("core/result.gd")
const Util = preload("core/util.gd")
const SingleFlight = preload("core/single_flight.gd")
const AsyncLock = preload("core/async_lock.gd")

## A SplatterVault email account.
const EMAIL := "email"
## A guest on this device.
const DEVICE := "device"
const META := "meta"
const STEAM := "steam"
const XSOLLA := "xsolla"
const PLAYFAB := "playfab"
const SUPABASE := "supabase"
## Your backend vouched for the player (organization API key, on your server only).
const STUDIO := "studio"
## The player's SplatterVault account, approved on the SplatterVault website ([method sign_in_with_splattervault]).
const SPLATTERVAULT := "splattervault"

## The player token ran out and the SDK cannot renew it (no refresh token or guest secret).
const REASON_TOKEN_EXPIRED := "token_expired"
## The token is not valid any more (the game changed owner, or it is not one of ours).
const REASON_TOKEN_INVALID := "token_invalid"
## The player was erased.
const REASON_PLAYER_DELETED := "player_deleted"
## The email or SplatterVault-account sign-in ended (password changed elsewhere, signed out, expired, game moved, the
## game disconnected on the SplatterVault website).
const REASON_REFRESH_INVALID := "refresh_invalid"
## No guest has this device's secret any more (unlinked or erased).
const REASON_DEVICE_SECRET_REJECTED := "device_secret_rejected"

const REFRESH_ITEM := "refresh_token"
const GUEST_ITEM := "guest_secret"
const LAST_ITEM := "last_sign_in"
const DEFAULT_LIFETIME := 3600.0
const MIN_LIFETIME := 60.0
const MAX_LIFETIME := 86400.0
const CLOCK_MARGIN := 5.0
## A refresh token is spent when the API reads it; a lost answer may be resent with it only within 30 seconds.
const REFRESH_RESEND_WINDOW := 25.0

## Seconds between two polls of [method sign_in_with_splattervault] when the API does not say (RFC 8628).
const ACTIVATION_DEFAULT_INTERVAL := 5.0
## The poll interval is kept within these bounds whatever the API answers.
const _ACTIVATION_MIN_INTERVAL := 1.0
const _ACTIVATION_MAX_INTERVAL := 600.0
## A slow_down answer adds this many seconds to the interval (RFC 8628; the API's new interval is the old one plus 5).
const _ACTIVATION_SLOW_DOWN_STEP := 5.0
## After polls that got no answer (or 408, 429, 5xx), the wait doubles from the interval (at least 5 s) up to this.
const _ACTIVATION_MAX_BACKOFF := 60.0
## How long a code lasts when the API does not say.
const _ACTIVATION_DEFAULT_LIFETIME := 600.0
## A stopped flow leaves its wait between two polls within this many seconds (the caller was answered at once).
const _ACTIVATION_WAIT_SLICE := 0.25

## The sign-ins that come with a refresh token: renewed with it, and restored with it after a restart.
const _REFRESH_METHODS := [EMAIL, SPLATTERVAULT]

## An answer that a newer sign-in or a sign-out replaced while it was on its way (SplatterVaultError.SUPERSEDED).
const _SUPERSEDED := "superseded"

const _MODE_AUTO := 0
const _MODE_REFRESH_ONLY := 1
const _MODE_FORCE_REFRESH := 2

## Optional: called (once, with requests waiting) when a player token runs out and cannot be renewed, with the
## same [code]info[/code] as [signal sign_in_required]. Sign the player in again inside it (for example get a new
## Steam ticket and call [method sign_in_with_steam]) and return true: the waiting requests are then sent again once
## with the new token. Return false to let them fail with [code]token_expired[/code]. It may be a coroutine, and
## it must return (requests made meanwhile wait for it).
var reauthenticate: Callable = Callable()


class _Session:
	var token: String = ""
	var expires_at: String = ""
	## Device wall clock (Unix seconds); -1 unknown.
	var expiry: float = -1.0
	var renew_at: float = -1.0
	## The same two moments on the monotonic clock (a time sync cannot move them).
	var mono_expiry: float = -1.0
	var mono_renew_at: float = -1.0
	var method: String = ""
	var player: Dictionary = {}
	var identities: Array = []
	## Set when the API ended this sign-in's renewal (refresh_invalid, a refused guest secret).
	var end_reason: String = ""
	var end_code: String = ""


var _ctx = null
var _quiet_renew := SingleFlight.new()
var _ask_game := SingleFlight.new()
var _guest_flight := SingleFlight.new()
var _guest_lock := AsyncLock.new()

var _session: _Session = null
var _last_method: String = ""
var _dead_token: String = ""
var _device_rejected: bool = false
var _last_renew_reason: String = REASON_TOKEN_EXPIRED
var _last_renew_code: String = ""
var _last_renew_error: SVError = null

var _refresh_loaded: bool = false
## { token, player } or null.
var _refresh = null
var _refresh_unsaved: bool = false
var _device_loaded: bool = false
## { secret, player } or null.
var _device = null
var _device_unsaved: bool = false
## Counts session changes: a renewal answer that arrives after a newer sign-in or sign-out is dropped.
var _epoch: int = 0
## erase_me() is waiting for its answer (a player_deleted then is the expected outcome, not news for the game).
var _erasing: bool = false
## The sign_in_with_splattervault() that is running, or null (one at a time).
var _activation: _Activation = null


## A sign_in_with_splattervault() in progress. Holds no secret: the device code stays inside the coroutine.
class _Activation:
	## Emitted once, when [member result] is set: the waiting sign_in_with_splattervault() answers it.
	signal finished
	## Why it must stop (SplatterVaultError.CANCELLED or SUPERSEDED), or empty while it runs.
	var stop_code: String = ""
	## The answer for the caller, set once: by the flow when it ends, or at once by a stop (the flow, possibly still
	## waiting for a request, then ends on its own and its answer is not used).
	var result = null
	var answered: bool = false

	func answer(r) -> void:
		if answered:
			return
		answered = true
		result = r
		finished.emit()


func _init(ctx) -> void:
	_ctx = ctx


## Internal: forgets everything held in memory (a new configure()).
func _reset() -> void:
	var had := _session != null
	var waiting := _activation
	_activation = null
	_epoch += 1
	_session = null
	_last_method = ""
	_dead_token = ""
	_device_rejected = false
	_refresh_loaded = false
	_refresh = null
	_refresh_unsaved = false
	_device_loaded = false
	_device = null
	_device_unsaved = false
	if had:
		signed_out.emit()
	_stop_flow(waiting, SVError.SUPERSEDED)


# ─── state ──────────────────────────────────────────────────────────────────────────────────────────────────────

## A player is signed in (their token may still need renewing).
func is_signed_in() -> bool:
	return _session != null


## The player token, for your own game servers to check (offline, with [code]GET /rest/player-auth/keys[/code]).
## Keep it in memory: never log it or write it anywhere. Empty when nobody is signed in.
func get_player_token() -> String:
	return _session.token if _session != null else ""


## The SplatterVault player id (the token's [code]sub[/code]), or empty.
func get_player_id() -> String:
	return Util.str_of(_session.player, "id") if _session != null else ""


## The signed-in player ([code]{ id, displayName, createdAt, newPlayer }[/code]), or empty.
func get_player() -> Dictionary:
	return _session.player.duplicate(true) if _session != null else {}


## How the player signed in (EMAIL, DEVICE, META, ...), or empty.
func get_method() -> String:
	return _session.method if _session != null else ""


## The ways the player can sign in, as last answered ([code][{ provider, linkedAt }][/code]).
func get_identities() -> Array:
	return _session.identities.duplicate(true) if _session != null else []


## True when [param provider] is one of the player's ways to sign in (as last answered).
func has_identity(provider: String) -> bool:
	for identity in get_identities():
		if Util.str_of(identity, "provider") == provider:
			return true
	return false


## When the player token runs out as the API said it (ISO 8601, the API's clock), or empty.
func get_token_expires_at() -> String:
	return _session.expires_at if _session != null else ""


## When the player token runs out on THIS device's clock (Unix seconds; what the SDK uses), or -1.0.
func get_token_expires_at_unix() -> float:
	return _session.expiry if _session != null else -1.0


# ─── restore ────────────────────────────────────────────────────────────────────────────────────────────────────

## Signs the player back in without asking them, the way they signed in last on this device: an email or
## SplatterVault-account sign-in with its stored refresh token, a guest with this device's secret. Call it once at
## start-up. Never another player:
## after a Meta, Steam, Xsolla, PlayFab, Supabase or studio sign-in, or a sign-out, [code]data[/code] is false even
## when a guest is stored (sign in with that platform again: [method get_last_sign_in_method] says which).
## [code]data[/code] is also false when nothing is stored or the API refused it. A network failure is an error
## ([method SplatterVaultError.is_network_error]), and unreadable storage is [code]storage_unreadable[/code], so
## "offline" or "storage locked" is never "signed out". A SplatterVault sign-in while the game has Sign in with
## SplatterVault switched off is [code]sign_in_paused[/code] (403): its refresh token is kept, and a later restore
## signs it in once the studio switches it back on.
func restore() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var s := _session
	if s != null and not _is_expired(s) and s.token != _dead_token:
		return _ok(true)
	var last_r := _read_last_sign_in(true)
	if not last_r.ok:
		return last_r
	var last = last_r.data
	var method := Util.str_of(last, "method")
	if method.is_empty():
		return _ok(false)
	if _REFRESH_METHODS.has(method):
		var usable := _usable_refresh_token(s, last)
		if not usable.ok:
			return usable
		if str(usable.data).is_empty():
			return _ok(false)
		var used := s.token if s != null else ""
		var renewed: SVResult = await _quiet_renew.run(_renew_quiet_core.bind(used, _MODE_REFRESH_ONLY, _epoch))
		if not renewed.ok:
			return renewed
		# A sign-in or sign-out made meanwhile wins; this says whether a player is signed in now.
		return _ok(_session != null and not _is_expired(_session))
	if method != DEVICE:
		return _ok(false)
	var dev := _get_device()
	if not dev.ok:
		return dev
	if dev.data == null or _device_rejected:
		return _ok(false)
	var owner := Util.str_of(dev.data, "player")
	var last_player := Util.str_of(last, "player")
	if not owner.is_empty() and not last_player.is_empty() and owner != last_player:
		return _ok(false)
	var signed: SVResult = await _device_sign_in_core(dev.data, _epoch)
	if signed.ok:
		return _ok(true)
	if signed.error.is_code(_SUPERSEDED):
		return _ok(_session != null)
	if signed.error.is_code("proof_invalid"):
		return _ok(false)
	return signed


## How the player last signed in on this device (EMAIL, DEVICE, META, ...) as [code]data[/code], or "" when nobody
## did or they signed out. Use it at start-up to sign a platform player in again with that platform.
## [b]Synchronous:[/b] it only reads this device's storage (no request), so it answers at once; [code]await[/code] it
## like every other call if you like (awaiting a value that is not a coroutine returns it immediately).
func get_last_sign_in_method() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var r := _read_last_sign_in(true)
	if not r.ok:
		return r
	return _ok(Util.str_of(r.data, "method"))


## Saves again a refresh token or guest secret that storage could not save earlier (they are kept in memory
## meanwhile). [code]data[/code] is true when nothing is left unsaved.
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func retry_saving_secrets() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var ok := true
	if _refresh_unsaved and _refresh != null:
		ok = _save_refresh_token(Util.str_of(_refresh, "token"), Util.str_of(_refresh, "player")) and ok
	if _device_unsaved and _device != null:
		ok = _save_device(Util.str_of(_device, "secret"), Util.str_of(_device, "player")) and ok
	return _ok(ok)


# ─── platform proofs ────────────────────────────────────────────────────────────────────────────────────────────

## Meta Quest: [param user_id] is the logged-in user's id from the Meta Platform SDK (with godot-meta-toolkit:
## [code]MetaPlatformSDK_User.id[/code], an int, or its digits as a String) and [param nonce] the user proof's
## [code]nonce[/code] ([code]MetaPlatformSDK_UserProof.nonce[/code]); see the README. A nonce works once: get a new
## one for every sign-in, also after [code]provider_unavailable[/code]. [param app_id] is needed only when the game
## has several Meta apps. [code]data[/code] is the sign-in result (see [signal signed_in]).
func sign_in_with_meta(user_id, nonce: String, app_id: String = "") -> SVResult:
	var proof := _meta_proof(user_id, nonce)
	if proof.is_empty():
		return _invalid("user_id must be the Meta user id (1 to 20 digits) and nonce is required.")
	return await _exchange(META, proof, app_id)


## Steam: the Web API ticket from [code]Steam.getAuthTicketForWebApi("splattervault")[/code] (GodotSteam; see the
## README): its bytes as a PackedByteArray (or an Array of byte values), with [param length] to keep only the first
## bytes (-1: all), or already as a hex String. A ticket works once; cancel it with Steam after this answers.
func sign_in_with_steam(ticket, app_id: String = "", length: int = -1) -> SVResult:
	var ticket_hex := _steam_ticket_hex(ticket, length)
	if ticket_hex.is_empty():
		return _invalid("ticket must be the Steam ticket: its bytes (PackedByteArray) or hex (String).")
	return await _exchange(STEAM, {"ticket": ticket_hex}, app_id)


## Xsolla: the player's Xsolla Login token. [param app_id] is the Login project id.
func sign_in_with_xsolla(token: String, app_id: String = "") -> SVResult:
	if token.is_empty():
		return _invalid("token is required.")
	return await _exchange(XSOLLA, {"token": token}, app_id)


## PlayFab: the [code]SessionTicket[/code] of the player's PlayFab login. [param app_id] is the title id.
func sign_in_with_playfab(session_ticket: String, app_id: String = "") -> SVResult:
	if session_ticket.is_empty():
		return _invalid("session_ticket is required.")
	return await _exchange(PLAYFAB, {"sessionTicket": session_ticket}, app_id)


## Supabase: the player's access token. [param app_id] is the project ref.
func sign_in_with_supabase(access_token: String, app_id: String = "") -> SVResult:
	if access_token.is_empty():
		return _invalid("access_token is required.")
	return await _exchange(SUPABASE, {"token": access_token}, app_id)


## Uses a player token your backend got from [code]POST /rest/player-auth/studio[/code] (with its organization key,
## on your server). The token is checked with [code]GET /player-auth/me[/code] first: a refused one changes nothing.
## It cannot be renewed: when it runs out, [signal sign_in_required] is emitted and your backend issues a new one.
## [param expires_at] (the API's [code]expiresAt[/code]) is optional: the token's [code]exp[/code] is used
## otherwise, corrected for this device's clock with the answer's Date. [code]data[/code] is the player's profile
## ([code]{ player, game, identities }[/code]).
func sign_in_with_studio_token(player_token: String, expires_at: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if player_token.is_empty():
		return _invalid("player_token is required.")
	var claims := Util.jwt_claims(player_token)
	var method := STUDIO
	var amr = claims.get("amr")
	if typeof(amr) == TYPE_ARRAY:
		var amr_list: Array = amr
		if amr_list.size() > 0 and typeof(amr_list[0]) == TYPE_STRING:
			method = str(amr_list[0])
	var sub := Util.str_of(claims, "sub")
	var server_expiry := Util.parse_iso8601(expires_at) if not expires_at.is_empty() else -1.0
	var token_exp := Util.num_of(claims, "exp", -1.0)
	if server_expiry < 0.0 and token_exp >= 0.0:
		server_expiry = token_exp

	# Checked BEFORE anything stored is touched: a refused token leaves the current sign-in as it was.
	var epoch := _begin_sign_in()
	var r: SVResult = await _ctx.pipeline.send({"method": "GET", "path": "/player-auth/me", "safe": true}, player_token)
	r = _ctx.pipeline.require_object(r)
	if not r.ok:
		return r
	if epoch != _epoch:
		return SVResult.new(false, null, SVError.new(0, _SUPERSEDED, ""))
	var arrived := _stamp()
	var answer: Dictionary = r.data

	# The token's age is unknown (your backend issued it), so its expiry is the API's: corrected for this device's
	# clock with the answer's Date when there is one, else taken as it is.
	var local_expiry := server_expiry
	var server_now := Util.parse_http_date(str(r.headers.get("date", "")))
	if server_expiry >= 0.0 and server_now >= 0.0:
		local_expiry = server_expiry - (server_now - float(arrived["wall"]))
	var mono_expiry := -1.0
	if local_expiry >= 0.0:
		mono_expiry = float(arrived["mono"]) + (local_expiry - float(arrived["wall"]))

	_drop_refresh_token(true)
	var p := Util.dict_of(answer, "player")
	var player := {
		"id": Util.str_of(p, "id", sub),
		"displayName": p.get("displayName"),
		"createdAt": p.get("createdAt"),
		"newPlayer": false,
	}
	var s := _Session.new()
	s.token = player_token
	if not expires_at.is_empty():
		s.expires_at = expires_at
	elif server_expiry >= 0.0:
		s.expires_at = Util.iso8601(server_expiry)
	s.expiry = local_expiry
	s.mono_expiry = mono_expiry
	s.method = method
	s.player = player
	s.identities = Util.array_of(answer, "identities")
	_set_session(s)
	_write_last_sign_in(method, str(player["id"]))
	signed_in.emit(_to_result(s, false, true))
	return _ok(_profile(answer))


# ─── email accounts ─────────────────────────────────────────────────────────────────────────────────────────────

## Emails a one-time code (sign in, sign up, reset the password). Always answers the same, whether or not the
## address has an account. At most one a minute per address. [code]data[/code]:
## [code]{ expiresInSeconds, resendAfterSeconds }[/code].
func request_email_code(email: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if email.is_empty():
		return _invalid("email is required.")
	var body := _game_body()
	body["email"] = email
	return _ctx.pipeline.require_object(await _ctx.pipeline.send(_post("/player-auth/email/code", body, false), ""))


## Signs in with the emailed code. With no account yet a player is made (when the game lets players sign up).
## [param new_password] sets (or resets) the password and signs out the player's other devices. Renewable: the
## refresh token is kept in storage. [code]data[/code] is the sign-in result (see [signal signed_in]).
func verify_email_code(email: String, code: String, new_password: String = "", display_name: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if email.is_empty() or code.is_empty():
		return _invalid("email and code are required.")
	var body := _game_body()
	body["email"] = email
	body["code"] = code
	if not new_password.is_empty():
		body["password"] = new_password
	if not display_name.is_empty():
		body["displayName"] = display_name
	var epoch := _begin_sign_in()
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/email/code/verify", body, false), "")
	return _accept_answer(r, EMAIL, false, started, epoch)


## Signs in with an email and password. A wrong pair is always [code]invalid_credentials[/code].
func sign_in_with_password(email: String, password: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if email.is_empty() or password.is_empty():
		return _invalid("email and password are required.")
	var body := _game_body()
	body["email"] = email
	body["password"] = password
	var epoch := _begin_sign_in()
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/email/password", body, false), "")
	return _accept_answer(r, EMAIL, false, started, epoch)


## Renews an email or SplatterVault-account sign-in now with its refresh token (the SDK also does this by itself
## before the token runs out). [code]refresh_invalid[/code] when the sign-in has ended; [code]sign_in_paused[/code]
## (403) while the game has Sign in with SplatterVault switched off, which is not final (nothing is dropped: try again
## later). [code]data[/code] is the sign-in result.
func refresh() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var usable := _usable_refresh_token(_session, null)
	if not usable.ok:
		return usable
	if str(usable.data).is_empty():
		return _invalid("There is no email or SplatterVault sign-in of this player to refresh on this device.")
	var used := get_player_token()
	var r: SVResult = await _quiet_renew.run(_renew_quiet_core.bind(used, _MODE_FORCE_REFRESH, _epoch))
	if not r.ok:
		return r
	if str(r.data).is_empty():
		if _last_renew_error != null:
			return SVResult.new(false, null, _last_renew_error)
		return SVResult.new(false, null, SVError.new(401, "refresh_invalid", "This sign-in has ended. Sign in again."))
	return _ok(_to_result(_session, _is_renewable_now(_session), not _refresh_unsaved))


## Signs out on this device: ends the email or SplatterVault-account sign-in (its refresh token) and forgets the
## player token. The next [method restore] answers false. The guest secret stays unless [param forget_guest] is true:
## it is the guest's only way back in, so forget it only when the player has another way to sign in (an email) or
## really wants a new guest. A [method sign_in_with_splattervault] still waiting ends ([code]superseded[/code]).
func sign_out(forget_guest: bool = false) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var refresh_token := ""
	var rec := _get_refresh_record()
	if rec.ok and rec.data != null:
		refresh_token = Util.str_of(rec.data, "token")
	_delete_refresh_token()
	if forget_guest:
		forget_guest_on_device()
	_write_last_sign_in("", "")
	_clear_session(true)
	# Last, once this device is signed out: the waiting call's caller resumes now and sees that state.
	_stop_activation(SVError.SUPERSEDED)
	if refresh_token.is_empty():
		return _ok(null)
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/sign-out", {"refreshToken": refresh_token}, false), "")
	if not r.ok:
		_ctx.log_line("warning", "Signed out on this device; the server sign-out failed (%s)." % _code_or_status(r.error))
	return _ok(null)


# ─── SplatterVault account ──────────────────────────────────────────────────────────────────────────────────────

## Signs the player in with their SplatterVault account, approved on the SplatterVault website (the device flow).
## The SDK asks the API for a short code and hands it to [param on_code], which shows it; the player opens the
## address on a phone or computer, signs in to SplatterVault there and approves the game; meanwhile the SDK asks the
## API every few seconds and answers once the player decided. The game gets a player of this studio (the same one each
## time this account signs in to a game of the studio): never the account's email or its website sign-in. Renewable
## like an email sign-in: the refresh token is kept in storage, and [method restore] brings the player back after a
## restart.[br][br]
## [param on_code] is called once, not awaited, with [code]{ user_code, verification_uri,
## verification_uri_complete, expires_in, expires_at, interval }[/code]: show [code]user_code[/code] (such as
## [code]BCDF-GHJK[/code]) and [code]verification_uri[/code]. [code]verification_uri_complete[/code] carries the code
## already (a QR code of it saves typing; on a headset, opening a browser leaves the game). [code]expires_at[/code] is
## Unix seconds on this device's clock. Tell the player to enter only a code their own game shows.[br][br]
## Polling (the same in every SplatterVault engine SDK): every [code]interval[/code] seconds (the API's, 5 unless it
## names another; kept within 1 to 600). [code]slow_down[/code]: 5 s more from then on, or the longer interval the
## answer names. No answer, 408, 429 and 5xx: polled again after a wait that doubles with each such failure in a row
## (from the interval, at least 5 s: 10, 20, 40, then at most 60 s; never shorter than the interval, never sooner than
## Retry-After), until the code runs out. No poll is sent when the wait would reach the code's end (the API could only
## answer [code]slow_down[/code]): the call then answers [code]expired_token[/code] with status 0 at that end.[br][br]
## [code]data[/code] is the sign-in result (see [signal signed_in]), method [constant SPLATTERVAULT]. It fails with
## [code]access_denied[/code] (the player declined), [code]expired_token[/code] (the code ran out, or its approval was
## already used: start again; status 0 when the SDK stopped at the code's end), [code]cancelled[/code]
## ([method cancel_splattervault_sign_in], or [param on_code]'s object was freed before the code could be shown),
## [code]superseded[/code] (another sign-in, a sign-out or an erase made meanwhile, or a newer call of this
## function), or a sign-in refusal of the API ([code]provider_not_enabled[/code], [code]game_not_found[/code],
## [code]rate_limited[/code] for the first request, ...). The player signed in now stays signed in (and renewed)
## while it waits: the new sign-in replaces them once approved. A sign-in the API ends meanwhile (a refused token)
## does not end the wait.
func sign_in_with_splattervault(on_code: Callable) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if not on_code.is_valid():
		return _invalid("on_code is required: it shows the player the code to enter on the SplatterVault website.")
	# One at a time: a newer call ends the older one. This one is registered first: the older caller resumes inside
	# the stop below, and a call it starts then replaces this one (the last one started runs, and can be cancelled).
	var previous := _activation
	var flow := _Activation.new()
	_activation = flow
	_stop_flow(previous, SVError.SUPERSEDED)
	# Not awaited: a stop answers this call at once, even while a request of the flow is still on its way.
	if flow.stop_code.is_empty():
		_run_activation(flow, on_code)
	if not flow.answered:
		await flow.finished
	if _activation == flow:
		_activation = null
	var r: SVResult = flow.result
	return r


## Stops the running [method sign_in_with_splattervault]: it answers [code]cancelled[/code] at once. A request
## already on its way is abandoned: its answer is not used (when it brings the approval, that sign-in is ended on the
## server). True when one was running.
## [b]Synchronous[/b] (no request): it answers at once.
func cancel_splattervault_sign_in() -> bool:
	if _activation == null:
		return false
	_stop_activation(SVError.CANCELLED)
	return true


func _run_activation(flow: _Activation, on_code: Callable) -> void:
	var r: SVResult = await _activation_core(flow, on_code)
	flow.answer(r)


## The device flow. The device code is a secret: it stays in this coroutine (never logged, stored or handed out).
func _activation_core(flow: _Activation, on_code: Callable) -> SVResult:
	var begun := _stamp()
	var start: SVResult = await _ctx.pipeline.send(_post("/player-auth/splattervault/activation", _game_body(), false), "")
	if not flow.stop_code.is_empty():
		return _activation_stopped(flow)
	start = _ctx.pipeline.require_object(start)
	if not start.ok:
		return start
	var answer: Dictionary = start.data
	var device_code := Util.str_of(answer, "deviceCode")
	var user_code := Util.str_of(answer, "userCode")
	if device_code.is_empty() or user_code.is_empty():
		return SVResult.new(false, null, SVError.new(start.status, SVError.INVALID_RESPONSE, "The answer had no code."))
	var lifetime := Util.num_of(answer, "expiresIn", _ACTIVATION_DEFAULT_LIFETIME)
	if not is_finite(lifetime) or lifetime <= 0.0:
		lifetime = _ACTIVATION_DEFAULT_LIFETIME
	var interval := _activation_interval(Util.num_of(answer, "interval", ACTIVATION_DEFAULT_INTERVAL))
	# Counted on this device's clock from when the start was sent: it ends a little before the API's own expiry.
	var deadline: float = float(begun["mono"]) + lifetime
	# Checked again here: the object that shows the code may have been freed while the start was on its way.
	if not on_code.is_valid():
		return SVResult.new(false, null, SVError.new(0, SVError.CANCELLED, "on_code's object was freed before the code could be shown."))
	on_code.call({
		"user_code": user_code,
		"verification_uri": Util.str_of(answer, "verificationUri"),
		"verification_uri_complete": Util.str_of(answer, "verificationUriComplete"),
		"expires_in": lifetime,
		"expires_at": float(begun["wall"]) + lifetime,
		"interval": interval,
	})
	var body := _game_body()
	body["deviceCode"] = device_code
	var wait := interval
	# Polls in a row that got no answer (or 408, 429, 5xx): the wait doubles with each.
	var unanswered := 0
	while true:
		var left: float = deadline - float(_ctx.clock.mono())
		if wait >= left:
			# A poll at (or after) the code's end could only be answered slow_down: wait for the end, send nothing.
			await _activation_wait(flow, maxf(left, 0.0))
			if not flow.stop_code.is_empty():
				return _activation_stopped(flow)
			return SVResult.new(false, null, SVError.new(0, "expired_token", "The code ran out before the player approved it. Start again."))
		await _activation_wait(flow, wait)
		if not flow.stop_code.is_empty():
			return _activation_stopped(flow)
		if float(_ctx.clock.mono()) >= deadline:
			return SVResult.new(false, null, SVError.new(0, "expired_token", "The code ran out before the player approved it. Start again."))
		# Never re-sent by the pipeline: this loop polls again at its own pace.
		var started := _stamp()
		var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/splattervault/activation/poll", body, false), "")
		if not flow.stop_code.is_empty():
			# Stopped while this poll was on its way (the caller was answered then).
			if r.ok and typeof(r.data) == TYPE_DICTIONARY:
				# Approved meanwhile, but nobody here will use it: that sign-in is ended on the server.
				var unused := Util.str_of(r.data, "refreshToken")
				if not unused.is_empty():
					_sign_out_quietly(unused)
			return _activation_stopped(flow)
		if r.ok:
			# Taken like any game sign-in, the session count moving NOW (not when the flow started: renewals of the
			# player signed in meanwhile stayed valid) so a renewal still on its way is dropped.
			if _activation == flow:
				_activation = null
			var epoch := _begin_sign_in()
			return _accept_answer(r, SPLATTERVAULT, false, started, epoch)
		var e: SVError = r.error
		if e.is_code("authorization_pending"):
			unanswered = 0
			wait = interval
			continue
		if e.is_code("slow_down"):
			# RFC 8628: 5 s more for this and every later poll; the API names the interval it now expects (it also
			# grew when an earlier slow_down was lost on the way): the longer of the two.
			unanswered = 0
			interval = _activation_interval(maxf(interval + _ACTIVATION_SLOW_DOWN_STEP, e.interval))
			wait = interval
			continue
		if e.is_transient():
			# No answer, 408, 429 or 5xx: the player may still approve. Back off (RFC 8628 section 3.5), never sooner
			# than Retry-After. A lost answer of an APPROVED poll cannot be fetched again: the next poll then answers
			# expired_token.
			unanswered += 1
			var backoff := minf(_ACTIVATION_MAX_BACKOFF, maxf(interval, ACTIVATION_DEFAULT_INTERVAL) * pow(2.0, mini(unanswered, 4)))
			wait = maxf(interval, backoff)
			if e.has_retry_after():
				wait = maxf(wait, e.retry_after)
			continue
		return r
	return SVResult.new(false, null, SVError.new(0, SVError.NETWORK_ERROR, ""))


## Waits [param seconds] on the SDK's clock in short steps, so a stopped flow lets go within a moment.
func _activation_wait(flow: _Activation, seconds: float) -> void:
	var until: float = float(_ctx.clock.mono()) + seconds
	# Bounded: a clock that does not move (no SceneTree to wait on) never makes this spin.
	var steps := int(seconds / _ACTIVATION_WAIT_SLICE) + 2
	while steps > 0 and flow.stop_code.is_empty():
		var left: float = until - float(_ctx.clock.mono())
		if left <= 0.0:
			return
		steps -= 1
		await _ctx.clock.delay(minf(left, _ACTIVATION_WAIT_SLICE))


## Ends the running sign_in_with_splattervault() with [param code], if one runs: its caller is answered now.
func _stop_activation(code: String) -> void:
	var flow := _activation
	_activation = null
	_stop_flow(flow, code)


## Ends [param flow] (if it still runs) with [param code]: its caller is answered now, synchronously. Call it after
## the state change that caused it, so that caller sees the new state.
func _stop_flow(flow: _Activation, code: String) -> void:
	if flow != null and flow.stop_code.is_empty():
		flow.stop_code = code
		flow.answer(_activation_stopped(flow))


static func _activation_stopped(flow: _Activation) -> SVResult:
	var message := "Cancelled by the game." if flow.stop_code == SVError.CANCELLED else "Another sign-in, a sign-out or a newer call replaced this one."
	return SVResult.new(false, null, SVError.new(0, flow.stop_code, message))


## The API's poll interval, kept within bounds (whole or not).
static func _activation_interval(seconds: float) -> float:
	if not is_finite(seconds):
		return ACTIVATION_DEFAULT_INTERVAL
	return clampf(seconds, _ACTIVATION_MIN_INTERVAL, _ACTIVATION_MAX_INTERVAL)


# ─── guests ─────────────────────────────────────────────────────────────────────────────────────────────────────

## Signs in as this device's guest, making one on the first launch. The device secret is saved to storage before the
## player token is used; it is the guest's only way back in. When storage cannot be read this is
## [code]storage_unreadable[/code] and NO new guest is made (the old one may still be there); check
## [code]data.saved_to_device[/code] after a new guest. Two callers at once share ONE sign-in (never two guests).
func sign_in_as_guest(display_name: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return await _guest_flight.run(_guest_locked.bind(_guest_sign_in_or_create.bind(display_name)))


## Makes a new guest. Refused when this device already has one ([code]storage_unreadable[/code] when storage cannot
## tell), unless [param replace_existing_guest] is true: the old guest is then lost unless it has an email. That is
## also the way out when storage stays unreadable (for example files copied from another device).
func create_guest(display_name: String = "", replace_existing_guest: bool = false) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return await _guest_locked(_create_guest_checked.bind(display_name, replace_existing_guest))


## Signs in with this device's guest secret. [code]proof_invalid[/code] when no guest has it any more.
func sign_in_with_device() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return await _guest_locked(_device_sign_in_stored)


## [code]data[/code] is true when this device holds a guest secret ([code]storage_unreadable[/code] when storage
## cannot tell).
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func has_guest_on_device() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var dev := _get_device()
	if not dev.ok:
		return dev
	return _ok(dev.data != null)


## Forgets this device's guest secret (the guest is lost unless it has another way to sign in). [code]data[/code]
## is false when storage could not delete it ([signal storage_failed] was emitted).
## [b]Synchronous[/b] (storage only, no request): it answers at once; awaiting it is harmless.
func forget_guest_on_device() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	_device = null
	_device_loaded = true
	_device_rejected = false
	_device_unsaved = false
	var deleted := _delete_key(_key(GUEST_ITEM), GUEST_ITEM)
	if not deleted:
		_device_loaded = false  # still stored: read it again next time
	return _ok(deleted)


# ─── the signed-in player ───────────────────────────────────────────────────────────────────────────────────────

## The signed-in player, their game and their ways to sign in. [code]data[/code]:
## [code]{ player: { id, displayName, createdAt, lastSignedInAt }, game: { gameKey }, identities }[/code].
func get_me() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return _profile_result(await _send_as_player({"method": "GET", "path": "/player-auth/me", "safe": true}))


## Erases the player and everything every studio service keeps about them (sign-in links, data in every game, store
## balances and items). It cannot be undone. Signs out on this device and forgets what this device kept for that
## player (its refresh token, its guest secret, its unanswered store changes); a [method sign_in_with_splattervault]
## still waiting ends ([code]superseded[/code]).
func erase_me() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var player_id := get_player_id()
	_erasing = true
	var r: SVResult = await _send_as_player({"method": "DELETE", "path": "/player-auth/me", "safe": false, "expected_player": player_id})
	_erasing = false
	if not r.ok and not r.error.is_code("player_deleted"):
		return r
	# Already erased (an earlier answer was lost) is the outcome asked for. Only that player's records are forgotten,
	# and their session ended only if it is still the one signed in (someone may have signed in during the DELETE).
	_forget_erased_player(player_id)
	if not player_id.is_empty() and get_player_id() == player_id:
		_clear_session(true)
		_stop_activation(SVError.SUPERSEDED)
	return _ok(null)


## Links a Meta account to the signed-in player (a fresh nonce, as for sign-in). [code]data[/code] is the profile.
func link_meta(user_id, nonce: String, app_id: String = "") -> SVResult:
	var proof := _meta_proof(user_id, nonce)
	if proof.is_empty():
		return _invalid("user_id must be the Meta user id (1 to 20 digits) and nonce is required.")
	return await _link(META, proof, app_id)


## Links a Steam account: a fresh ticket, given as for [method sign_in_with_steam] (bytes with an optional
## [param length], or hex).
func link_steam(ticket, app_id: String = "", length: int = -1) -> SVResult:
	var ticket_hex := _steam_ticket_hex(ticket, length)
	if ticket_hex.is_empty():
		return _invalid("ticket must be the Steam ticket: its bytes (PackedByteArray) or hex (String).")
	return await _link(STEAM, {"ticket": ticket_hex}, app_id)


## Links an Xsolla account (its Login token).
func link_xsolla(token: String, app_id: String = "") -> SVResult:
	if token.is_empty():
		return _invalid("token is required.")
	return await _link(XSOLLA, {"token": token}, app_id)


## Links a PlayFab account (its SessionTicket).
func link_playfab(session_ticket: String, app_id: String = "") -> SVResult:
	if session_ticket.is_empty():
		return _invalid("session_ticket is required.")
	return await _link(PLAYFAB, {"sessionTicket": session_ticket}, app_id)


## Links a Supabase account (its access token).
func link_supabase(access_token: String, app_id: String = "") -> SVResult:
	if access_token.is_empty():
		return _invalid("access_token is required.")
	return await _link(SUPABASE, {"token": access_token}, app_id)


## Unlinks a way to sign in: xsolla, meta, steam, playfab, supabase, splattervault or device. Unlinking the device
## also forgets its secret here, when it is this player's. Unlinking splattervault ends every SplatterVault sign-in of
## the player (the API's rule; the account's next sign-in makes a new player): when this device's sign-in is one, its
## refresh token is deleted here too, so it lasts until its player token runs out and then raises
## [signal sign_in_required]. The email has its own call ([method remove_email]); the studio link cannot be removed by
## the player. Refused ([code]last_identity[/code]) for the player's only way in.
func unlink(provider: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if provider.is_empty():
		return _invalid("provider is required.")
	if provider == EMAIL:
		return _invalid("Remove the email with remove_email() (it needs proof).")
	if provider == STUDIO:
		return _invalid("Only your backend can remove the studio link.")
	var player_id := get_player_id()
	var r: SVResult = await _send_as_player({"method": "DELETE", "path": "/player-auth/link/" + Util.uri(provider), "safe": false})
	var profile := _profile_result(r)
	if profile.ok and provider == DEVICE:
		_forget_device_if_owned_by(player_id)
	if profile.ok and provider == SPLATTERVAULT and not player_id.is_empty() and get_player_id() == player_id and get_method() == SPLATTERVAULT:
		# The API has just ended this sign-in's refresh token.
		_delete_refresh_token()
	return profile


## Emails a code to [param email] to add it (or change to it). Then [method add_email] or [method change_email].
func request_link_email_code(email: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if email.is_empty():
		return _invalid("email is required.")
	return _ctx.pipeline.require_object(await _send_as_player(_post("/player-auth/link/email/code", {"email": email}, false)))


## Emails a code to the CURRENT address of an account without a password: the [code]old_code[/code] that
## [method remove_email] needs.
func request_email_removal_code() -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	return _ctx.pipeline.require_object(await _send_as_player(_post("/player-auth/link/email/code", {"unlink": true}, false)))


## Adds a verified email to the signed-in player (a guest keeps their player), with an optional password.
## [code]identity_in_use[/code]: another player of the studio has that email.
func add_email(email: String, code: String, password: String = "") -> SVResult:
	if email.is_empty() or code.is_empty():
		return _invalid("email and code are required.")
	var body := {"email": email, "code": code}
	if not password.is_empty():
		body["password"] = password
	return await _link_email(body)


## Changes the email: [param code] from the new address, plus [param current_password] (an account with a password)
## or [param old_code] (sent to the current address). Signs out the player's other devices; this device keeps its
## sign-in (a new refresh token is saved).
func change_email(new_email: String, code: String, current_password: String = "", old_code: String = "") -> SVResult:
	if new_email.is_empty() or code.is_empty():
		return _invalid("new_email and code are required.")
	var body := {"email": new_email, "code": code}
	if not current_password.is_empty():
		body["currentPassword"] = current_password
	if not old_code.is_empty():
		body["oldCode"] = old_code
	return await _link_email(body)


## Removes the email (and its password): [param current_password], or for an account without a password
## [param old_code] from [method request_email_removal_code]. The API then ends every refresh-token sign-in of the
## player (email and SplatterVault), this device's too: its refresh token is deleted here (unless another player
## signed in on this device meanwhile). Sent as
## [code]POST /player-auth/link/email/remove[/code]; an API without that route answers 404 and the same body is sent
## once as [code]DELETE /player-auth/link/email[/code] (the older form).
func remove_email(current_password: String = "", old_code: String = "") -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var body := {}
	if not current_password.is_empty():
		body["currentPassword"] = current_password
	if not old_code.is_empty():
		body["oldCode"] = old_code
	var player_id := get_player_id()
	var r: SVResult = await _send_as_player(_post("/player-auth/link/email/remove", body, false))
	if not r.ok and _is_route_missing(r.error):
		# Nothing was removed (the route does not exist there): the older API's form, once.
		r = await _send_as_player({"method": "DELETE", "path": "/player-auth/link/email", "body": body, "safe": false})
	var profile := _profile_result(r)
	# Only while that player is still the one signed in here: another one signed in meanwhile keeps theirs.
	if profile.ok and not player_id.is_empty() and get_player_id() == player_id:
		_delete_refresh_token()
	return profile


## Changes the password (never sets a first one: use [method verify_email_code] with a new password). Signs out the
## player's other devices; this device keeps its sign-in (a new refresh token is saved).
func change_password(current_password: String, new_password: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	if current_password.is_empty() or new_password.is_empty():
		return _invalid("current_password and new_password are required.")
	var player_id := get_player_id()
	var body := {"currentPassword": current_password, "newPassword": new_password}
	var r: SVResult = await _send_as_player({"method": "PUT", "path": "/player-auth/me/password", "body": body, "safe": false, "expected_player": player_id})
	r = _ctx.pipeline.require_object(r)
	if not r.ok:
		return r
	_keep_grant(Util.str_of(r.data, "refreshToken"), player_id)
	return _ok(null)


## A Steam ticket's bytes (a PackedByteArray, or an Array of byte values as some GodotSteam versions answer) as the
## hex the API takes. [param length] keeps only the first bytes (-1: all).
static func ticket_to_hex(ticket, length: int = -1) -> String:
	var bytes := PackedByteArray()
	if typeof(ticket) == TYPE_PACKED_BYTE_ARRAY:
		bytes = ticket
	elif typeof(ticket) == TYPE_ARRAY:
		var values: Array = ticket
		for v in values:
			bytes.append(int(v) & 0xFF)
	if length >= 0 and length < bytes.size():
		bytes = bytes.slice(0, length)
	return bytes.hex_encode()


## A Meta user id (an int from the Platform SDK) as the digits the API takes. Meta ids are unsigned 64-bit numbers:
## one above 2^63 arrives in Godot as a negative int, and is turned back into its unsigned digits here.
static func meta_user_id(id: int) -> String:
	if id >= 0:
		return str(id)
	# unsigned = 2 * (id >>> 1) + (id & 1), done in decimal (it does not fit an int).
	var half: int = (id >> 1) & 0x7FFFFFFFFFFFFFFF
	var digits := str(half)
	var out := ""
	var carry := id & 1
	for i in range(digits.length() - 1, -1, -1):
		var d := digits.unicode_at(i) - 48
		var v := d * 2 + carry
		out = str(v % 10) + out
		carry = 1 if v >= 10 else 0
	if carry > 0:
		out = str(carry) + out
	return out


# ─── the request path for player routes ─────────────────────────────────────────────────────────────────────────

## Internal: sends a player request. Renews the token first when it is about to run out (renewable sign-ins), and
## after a 401 token_expired renews once and sends once more. With [code]expected_player[/code] in [param spec], it is
## sent only while that player is signed in (else player_changed, nothing sent). [code]attempts[/code] counts every
## send, the one before a renewal included.
func _send_as_player(spec: Dictionary) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var tr: SVResult = await _token_for_request(str(spec.get("expected_player", "")))
	if not tr.ok:
		return tr
	var token: String = tr.data
	var player_id := get_player_id()
	# The session this request belongs to: a 401 that comes back after a sign-out or another sign-in never renews or
	# asks the game to sign anyone in again.
	var epoch := _epoch
	var r: SVResult = await _ctx.pipeline.send(spec, token)
	if r.ok:
		return r
	if r.error.status == 401 and r.error.is_code("token_expired"):
		var renewed: SVResult = await _renew_after_expiry(token, epoch)
		if not renewed.ok:
			return renewed
		var fresh: String = str(renewed.data)
		if fresh.is_empty():
			return r
		if get_player_id() != player_id:
			# Another player signed in meanwhile: this request was made for the first one.
			return _player_changed()
		var again: SVResult = await _ctx.pipeline.send(spec, fresh)
		again.attempts += r.attempts
		if not again.ok and again.error.status == 401:
			_on_token_refused(fresh, again.error)
		return again
	if r.error.status == 401:
		_on_token_refused(token, r.error)
	return r


func _token_for_request(expected_player: String = "") -> SVResult:
	var s := _session
	if s == null:
		return SVResult.new(false, null, SVError.new(0, SVError.NOT_SIGNED_IN, ""))
	var player_id := Util.str_of(s.player, "id")
	# Ids compare case-sensitively, exactly as the API sends them.
	if not expected_player.is_empty() and player_id != expected_player:
		return _player_changed()
	# Already refused by the API and not renewable: nothing is sent (status 0), so a dead sign-in never spends the
	# player's 60 requests a minute. While the game is signing the player in again (reauthenticate), wait for it.
	if s.token == _dead_token:
		if _ask_game.running:
			var asked: SVResult = await _ask_game.run(_ask_game_core.bind(s.token, _epoch))
			if asked.ok and not str(asked.data).is_empty() and get_player_id() == player_id:
				return asked
		return SVResult.new(false, null, SVError.new(0, "token_expired", "Token expired. Sign in again."))
	if _is_due(s.renew_at, s.mono_renew_at) and s.end_reason.is_empty() and _is_renewable_quiet(s):
		var renewed: SVResult = await _quiet_renew.run(_renew_quiet_core.bind(s.token, _MODE_AUTO, _epoch))
		if renewed.ok and not str(renewed.data).is_empty():
			if get_player_id() != player_id:
				return _player_changed()
			return renewed
		if not renewed.ok:
			# No answer, a busy or failing server, storage that cannot be read, or renewals paused by the studio:
			# the current token still works for a little while, so use it. Any other refusal ends here.
			var tolerable: bool = renewed.error.is_transient() or renewed.error.status >= 500 or renewed.error.is_code(SVError.STORAGE_UNREADABLE) or renewed.error.is_code(SVError.SIGN_IN_PAUSED)
			if not tolerable or _is_expired(s):
				return renewed
		s = _session
		if s == null:
			return SVResult.new(false, null, SVError.new(0, SVError.NOT_SIGNED_IN, ""))
		if Util.str_of(s.player, "id") != player_id:
			return _player_changed()
	return _ok(s.token)


func _renew_after_expiry(used_token: String, epoch: int) -> SVResult:
	var r: SVResult = await _quiet_renew.run(_renew_quiet_core.bind(used_token, _MODE_AUTO, epoch))
	if not r.ok or not str(r.data).is_empty():
		return r
	return await _ask_game.run(_ask_game_core.bind(used_token, epoch))


## Renews without the player: the refresh token, else (a guest session, _MODE_AUTO) the device secret of that same
## guest. data: the new token, or "" when neither works. Network failures, other refusals and unreadable storage are
## errors (nothing stored is dropped). [param epoch] is the session count the caller's request belongs to: when a
## sign-in or sign-out moved it (checked before each step, after every await), nothing is renewed, deleted or sent.
func _renew_quiet_core(used_token: String, mode: int, epoch: int) -> SVResult:
	var cur := _session
	if mode != _MODE_FORCE_REFRESH and cur != null and cur.token != used_token and cur.token != _dead_token and not _is_expired(cur):
		return _ok(cur.token)
	if _epoch != epoch:
		return _ok("")
	_last_renew_reason = cur.end_reason if cur != null and not cur.end_reason.is_empty() else REASON_TOKEN_EXPIRED
	_last_renew_code = cur.end_code if cur != null and not cur.end_code.is_empty() else "token_expired"
	_last_renew_error = null

	# Only this player's own refresh token: a leftover of another player would silently switch the session to that
	# player. A refresh_invalid may race a newer token saved meanwhile (a changed password): that one is tried once.
	var sent := ""
	for _attempt in 2:
		# A sign-in or sign-out during the previous attempt: its refresh token is not ours to spend or delete.
		if _epoch != epoch:
			return _ok("")
		var usable := _usable_refresh_token(cur, null)
		if not usable.ok:
			return usable
		var refresh_token: String = str(usable.data)
		if refresh_token.is_empty() or refresh_token == sent:
			break
		sent = refresh_token
		var r: SVResult = await _refresh_core(refresh_token, epoch)
		if r.ok:
			return _ok(get_player_token())
		if r.error.is_code(_SUPERSEDED):
			return _ok("")
		if r.error.is_code("refresh_invalid"):
			_delete_refresh_token_if(refresh_token)
			_mark_ended(cur, REASON_REFRESH_INVALID, r.error)
			continue
		return r

	if mode != _MODE_AUTO or _epoch != epoch:
		return _ok("")
	var method := cur.method if cur != null else _last_method
	if method != DEVICE or _device_rejected:
		return _ok("")
	var dev := _get_device()
	if not dev.ok:
		return dev
	if dev.data == null:
		return _ok("")
	# Only that guest's own secret renews a guest session: never another player's.
	var player_id := Util.str_of(cur.player, "id") if cur != null else ""
	var owner := Util.str_of(dev.data, "player")
	if not player_id.is_empty() and not owner.is_empty() and owner != player_id:
		return _ok("")
	var signed: SVResult = await _device_sign_in_core(dev.data, epoch)
	if signed.ok:
		return _ok(get_player_token())
	if signed.error.is_code(_SUPERSEDED):
		return _ok("")
	if signed.error.is_code("proof_invalid"):
		_mark_ended(cur, REASON_DEVICE_SECRET_REJECTED, signed.error)
		return _ok("")
	return signed


func _mark_ended(session: _Session, reason: String, e: SVError) -> void:
	_last_renew_reason = reason
	_last_renew_code = e.code
	_last_renew_error = e
	if session != null:
		session.end_reason = reason
		session.end_code = e.code


## Tells the game (once per ended sign-in) and awaits reauthenticate.
func _ask_game_core(used_token: String, epoch: int) -> SVResult:
	var cur := _session
	if cur != null and cur.token != used_token and cur.token != _dead_token and not _is_expired(cur):
		return _ok(cur.token)
	if not used_token.is_empty() and used_token == _dead_token:
		return _ok("")
	# A late 401 of a request sent before a sign-out or another sign-in: never ask the game to sign anyone in again.
	if _epoch != epoch:
		return _ok("")
	_dead_token = used_token
	var reason := cur.end_reason if cur != null and not cur.end_reason.is_empty() else _last_renew_reason
	var code := cur.end_code if cur != null and not cur.end_code.is_empty() else _last_renew_code
	if code.is_empty():
		code = "token_expired"
	var info := {"reason": reason, "method": cur.method if cur != null else _last_method, "error_code": code}
	sign_in_required.emit(info)
	if not reauthenticate.is_valid():
		return _ok("")
	var answered = await reauthenticate.call(info)
	var after := _session
	if typeof(answered) == TYPE_BOOL and answered and after != null and after.token != used_token:
		return _ok(after.token)
	return _ok("")


## A 401 on a player route: the sign-in codes end the session; other codes are the route's own.
func _on_token_refused(token: String, e: SVError) -> void:
	var cur := _session
	if cur == null or cur.token != token:
		return
	if e.is_code("token_invalid"):
		_clear_session(true)
		sign_in_required.emit({"reason": REASON_TOKEN_INVALID, "method": cur.method, "error_code": e.code})
	elif e.is_code("player_deleted"):
		_clear_session(true)
		_forget_erased_player(Util.str_of(cur.player, "id"))
		if not _erasing:
			sign_in_required.emit({"reason": REASON_PLAYER_DELETED, "method": cur.method, "error_code": e.code})


## The player no longer exists: forget what this device kept for them, and only for them (their refresh token, their
## guest secret, their unanswered store changes, the last sign-in when it was theirs): another player who signed in
## meanwhile keeps everything.
func _forget_erased_player(player_id: String) -> void:
	if player_id.is_empty():
		return
	var rec := _get_refresh_record()
	if rec.ok and rec.data != null and Util.str_of(rec.data, "player") == player_id:
		_delete_refresh_token()
	_forget_device_if_owned_by(player_id)
	_player_erased.emit(player_id)
	var last := _read_last_sign_in(false)
	if last.ok and last.data != null and Util.str_of(last.data, "player") == player_id:
		_write_last_sign_in("", "")


# ─── sign-in plumbing ───────────────────────────────────────────────────────────────────────────────────────────

func _exchange(provider: String, proof: Dictionary, app_id: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var body := _game_body()
	if not app_id.is_empty():
		body["appId"] = app_id
	body.merge(proof, true)
	var epoch := _begin_sign_in()
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/" + provider, body, false), "")
	return _accept_answer(r, provider, false, started, epoch)


func _link(provider: String, proof: Dictionary, app_id: String) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var body := proof.duplicate()
	if not app_id.is_empty():
		body["appId"] = app_id
	return _profile_result(await _send_as_player(_post("/player-auth/link/" + provider, body, false)))


func _link_email(body: Dictionary) -> SVResult:
	if not _ctx.configured:
		return _ctx.not_configured()
	var player_id := get_player_id()
	var spec := _post("/player-auth/link/email", body, false)
	spec["expected_player"] = player_id
	var r: SVResult = await _send_as_player(spec)
	var profile := _profile_result(r)
	if profile.ok:
		# A changed email signs out every other device and answers this device's new refresh token.
		_keep_grant(Util.str_of(r.data, "refreshToken"), player_id)
	return profile


## Keeps a refresh token the API answered to an account change of [param player_id] (a password or email change), only
## while that player is still the one signed in (the session count moved only by their own renewals); otherwise it is
## ended on the server, since nobody here will use it.
func _keep_grant(grant: String, player_id: String) -> void:
	if grant.is_empty():
		return
	if not player_id.is_empty() and get_player_id() == player_id:
		_save_refresh_token(grant, player_id)
	else:
		_sign_out_quietly(grant)


func _guest_locked(work: Callable) -> SVResult:
	await _guest_lock.acquire()
	var r: SVResult = await work.call()
	_guest_lock.release()
	return r


func _guest_sign_in_or_create(display_name: String) -> SVResult:
	var dev := _get_device()
	if not dev.ok:
		return dev
	if dev.data != null:
		return await _device_sign_in_core(dev.data)
	return await _create_guest_core(display_name)


func _create_guest_checked(display_name: String, replace_existing_guest: bool) -> SVResult:
	if not replace_existing_guest:
		var dev := _get_device()
		if not dev.ok:
			return dev
		if dev.data != null:
			return _invalid("This device already has a guest. Sign in with sign_in_as_guest(), or pass replace_existing_guest = true to make a new one.")
	return await _create_guest_core(display_name)


func _device_sign_in_stored() -> SVResult:
	var dev := _get_device()
	if not dev.ok:
		return dev
	if dev.data == null:
		return _invalid("There is no guest on this device.")
	return await _device_sign_in_core(dev.data)


func _create_guest_core(display_name: String) -> SVResult:
	var body := _game_body()
	if not display_name.is_empty():
		body["displayName"] = display_name
	var epoch := _begin_sign_in()
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/device/new", body, false), "")
	return _accept_answer(r, DEVICE, false, started, epoch)


## [param epoch]: for a renewal or restore, the session count it started from; -1 for a game sign-in, which starts a
## new count itself.
func _device_sign_in_core(device: Dictionary, epoch: int = -1) -> SVResult:
	if epoch < 0:
		epoch = _begin_sign_in()
	var body := _game_body()
	body["deviceSecret"] = Util.str_of(device, "secret")
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(_post("/player-auth/device", body, false), "")
	if not r.ok and r.error.is_code("proof_invalid"):
		# No guest has this secret any more. Never sent again by the SDK; the secret stays stored, and the game
		# decides (forget_guest_on_device() / create_guest(name, true)).
		_device_rejected = true
	return _accept_answer(r, DEVICE, false, started, epoch)


func _refresh_core(refresh_token: String, epoch: int) -> SVResult:
	var spec := _post("/player-auth/refresh", {"refreshToken": refresh_token}, true)
	# The token is spent when the API reads it, and a lost answer may be resent with the same token only within 30
	# seconds: short sends (refresh_timeout) and no new send after 25 s keep every resend inside that grace.
	spec["retry_window"] = REFRESH_RESEND_WINDOW
	spec["timeout"] = _ctx.refresh_timeout
	var started := _stamp()
	var r: SVResult = await _ctx.pipeline.send(spec, "")
	return _accept_answer(r, _refreshed_method(r), true, started, epoch)


## The method a refresh answer renews: its token's [code]amr[/code] when that is a method with a refresh token (the API
## signs the sign-in's own method), else the method of the sign-in being renewed, else email (an older API, which
## renews email sign-ins only).
func _refreshed_method(r: SVResult) -> String:
	if r.ok:
		var amr := _amr_of(Util.str_of(r.data, "token"))
		if _REFRESH_METHODS.has(amr):
			return amr
	var current := _session.method if _session != null else _last_method
	if _REFRESH_METHODS.has(current):
		return current
	return EMAIL


## The first method of a token's [code]amr[/code] claim, or "".
static func _amr_of(token: String) -> String:
	var amr = Util.jwt_claims(token).get("amr")
	if typeof(amr) == TYPE_ARRAY:
		var amr_list: Array = amr
		if amr_list.size() > 0 and typeof(amr_list[0]) == TYPE_STRING:
			return str(amr_list[0])
	return ""


## Takes a sign-in answer: the refresh token and the device secret are saved BEFORE the new player token is used;
## a sign-in without a refresh token ends the stored email sign-in (another way in replaced it). The token's expiry
## is counted on this device's clock from [param started]. [param epoch] is the session count the request started
## from (a game sign-in starts a new one before sending): an answer that arrives after a newer sign-in or a sign-out is
## dropped (its new refresh token is ended on the server) and never undoes them.
func _accept_answer(r: SVResult, method: String, from_refresh: bool, started: Dictionary, epoch: int) -> SVResult:
	if not r.ok:
		return r
	if epoch != _epoch:
		var spent := Util.str_of(r.data, "refreshToken")
		if not spent.is_empty():
			_sign_out_quietly(spent)
		return SVResult.new(false, null, SVError.new(0, _SUPERSEDED, ""))
	var token := Util.str_of(r.data, "token")
	var player := Util.dict_of(r.data, "player")
	if token.is_empty() or player.is_empty():
		return SVResult.new(false, null, SVError.new(r.status, SVError.INVALID_RESPONSE, "The sign-in answer had no token."))
	var answer: Dictionary = r.data
	var player_id := Util.str_of(player, "id")
	var saved := true
	var refresh_token := Util.str_of(answer, "refreshToken")
	if not refresh_token.is_empty():
		saved = _save_refresh_token(refresh_token, player_id) and saved
	elif not from_refresh:
		_drop_refresh_token(true)
	var secret := Util.str_of(answer, "deviceSecret")
	if not secret.is_empty():
		saved = _save_device(secret, player_id) and saved
	elif method == DEVICE:
		_record_device_owner(player_id)
	if method == DEVICE:
		_device_rejected = false

	var expires_at := Util.str_of(answer, "expiresAt")
	var lifetime := _lifetime(token, expires_at)
	var valid := lifetime - CLOCK_MARGIN
	# Renew ahead of expiry, but never more often than every half lifetime.
	var lead := minf(_ctx.renew_before_expiry, lifetime / 2.0)
	var s := _Session.new()
	s.token = token
	s.expires_at = expires_at
	s.expiry = float(started["wall"]) + valid
	s.renew_at = float(started["wall"]) + valid - lead
	s.mono_expiry = float(started["mono"]) + valid
	s.mono_renew_at = float(started["mono"]) + valid - lead
	s.method = method
	s.player = player
	s.identities = Util.array_of(answer, "identities")
	_set_session(s)
	_write_last_sign_in(method, player_id)
	var result := _to_result(s, _is_renewable_now(s), saved)
	signed_in.emit(result)
	return _ok(result)


## The token's lifetime: its exp (or the answer's expiresAt) minus its iat, kept within 60 s to 24 h; one hour when
## they are missing, unreadable, out of range or not increasing.
static func _lifetime(token: String, expires_at: String) -> float:
	var claims := Util.jwt_claims(token)
	var iat := Util.num_of(claims, "iat", -1.0)
	var end := Util.num_of(claims, "exp", -1.0)
	if end < 0.0:
		end = Util.parse_iso8601(expires_at)
	if iat >= 0.0 and end >= 0.0:
		var life := end - iat
		if life > 0.0:
			return clampf(life, MIN_LIFETIME, MAX_LIFETIME)
	return DEFAULT_LIFETIME


func _profile(answer: Dictionary) -> Dictionary:
	var player := Util.dict_of(answer, "player")
	var identities := Util.array_of(answer, "identities")
	var profile := {"player": player, "game": Util.dict_of(answer, "game"), "identities": identities}
	if _session != null and not player.is_empty():
		var session_player := Util.str_of(_session.player, "id")
		var answer_player := Util.str_of(player, "id")
		if session_player.is_empty() or session_player == answer_player:
			_session.identities = identities.duplicate(true)
			_session.player["id"] = answer_player
			_session.player["displayName"] = player.get("displayName")
			if player.get("createdAt") != null:
				_session.player["createdAt"] = player.get("createdAt")
	return profile


func _profile_result(r: SVResult) -> SVResult:
	r = _ctx.pipeline.require_object(r)
	if not r.ok:
		return r
	var out := _ok(_profile(r.data))
	out.status = r.status
	out.headers = r.headers
	return out


func _to_result(s: _Session, renewable: bool, saved: bool) -> Dictionary:
	if s == null:
		return {}
	return {
		"method": s.method,
		"expires_at": s.expires_at,
		"player": s.player.duplicate(true),
		"identities": s.identities.duplicate(true),
		"renewable": renewable,
		"saved_to_device": saved,
		"new_player": typeof(s.player.get("newPlayer")) == TYPE_BOOL and bool(s.player.get("newPlayer")),
	}


# ─── session ────────────────────────────────────────────────────────────────────────────────────────────────────

func _is_expired(s: _Session) -> bool:
	return _is_due(s.expiry, s.mono_expiry)


## Due on EITHER clock: the monotonic one (a time sync backwards cannot delay it) or the wall clock (it keeps counting
## while the device sleeps, when some monotonic clocks stop).
func _is_due(wall: float, mono: float) -> bool:
	return (wall >= 0.0 and _ctx.clock.now() >= wall) or (mono >= 0.0 and _ctx.clock.mono() >= mono)


func _stamp() -> Dictionary:
	return {"wall": _ctx.clock.now(), "mono": _ctx.clock.mono()}


## Renewable after a restart too: a saved refresh token, or (a guest) its saved device secret.
func _is_renewable_now(s: _Session) -> bool:
	if s == null:
		return false
	var player_id := Util.str_of(s.player, "id")
	if _refresh != null and not _refresh_unsaved:
		var refresh_owner := Util.str_of(_refresh, "player")
		if not refresh_owner.is_empty() and refresh_owner == player_id:
			return true
	if s.method == DEVICE and _device != null and not _device_unsaved:
		var owner := Util.str_of(_device, "player")
		return owner.is_empty() or player_id.is_empty() or owner == player_id
	return false


## The SDK can renew this session without the player (in memory counts). Storage errors: no.
func _is_renewable_quiet(s: _Session) -> bool:
	var usable := _usable_refresh_token(s, null)
	if not usable.ok:
		return false
	if not str(usable.data).is_empty():
		return true
	if s.method != DEVICE or _device_rejected:
		return false
	var dev := _get_device()
	return dev.ok and dev.data != null


## A game sign-in starts a new session count before it sends anything: renewals and restores still on their way are
## then dropped, and of two sign-ins the last one started wins (a sign_in_with_splattervault() still waiting ends;
## its own accepted answer starts the count only once approved).
func _begin_sign_in() -> int:
	_epoch += 1
	var epoch := _epoch
	# After the count moved: the waiting call's caller resumes inside this, and a sign-in it starts then is the later
	# one (this one's answer is then dropped).
	_stop_activation(SVError.SUPERSEDED)
	return epoch


func _set_session(s: _Session) -> void:
	_epoch += 1
	_session = s
	_last_method = s.method
	_dead_token = ""


func _clear_session(announce: bool) -> void:
	var had := _session != null
	_epoch += 1
	_session = null
	if announce and had:
		signed_out.emit()


# ─── storage ────────────────────────────────────────────────────────────────────────────────────────────────────

func _key(item: String) -> String:
	var names := {REFRESH_ITEM: "refresh_token", GUEST_ITEM: "device_secret", LAST_ITEM: "last_sign_in"}
	return _ctx.prefix + str(names.get(item, item))


func _raise_storage_failed(item: String, operation: String) -> void:
	_ctx.log_line("warning" if operation == "read" else "error", "Storage: %s of %s failed." % [operation, item])
	storage_failed.emit({"item": item, "operation": operation})


func _unreadable(item: String) -> SVResult:
	var what := "guest secret" if item == GUEST_ITEM else ("sign-in" if item == REFRESH_ITEM else item.replace("_", " "))
	return SVResult.new(false, null, SVError.new(0, SVError.STORAGE_UNREADABLE, "The %s stored on this device could not be read. Nothing was changed; try again." % what))


## A stored value ("" only when there is certainly none). Unreadable: storage_unreadable, nothing cached.
func _read_key(key: String, item: String) -> SVResult:
	var got: Array = _ctx.storage.read(key)
	if not bool(got[0]):
		_raise_storage_failed(item, "read")
		return _unreadable(item)
	return _ok(str(got[1]))


func _write_key(key: String, item: String, value: String) -> bool:
	var ok: bool = _ctx.storage.write(key, value)
	if not ok:
		_raise_storage_failed(item, "write")
	return ok


func _delete_key(key: String, item: String) -> bool:
	var ok: bool = _ctx.storage.remove(key)
	if not ok:
		_raise_storage_failed(item, "delete")
	return ok


## A stored record: data null when nothing is stored, else { <field>: value, player }. A bare value with the API's
## prefix (an older format) has no player: a refresh token without one is never used; a guest secret without one is
## used for this device's guest sign-in and gets its player recorded (as the Unity SDK does).
static func _parse_record(stored: String, field: String, bare_prefix: String) -> SVResult:
	if stored.is_empty():
		return SVResult.new(true, null)
	if stored.begins_with(bare_prefix):
		return SVResult.new(true, {field: stored, "player": ""})
	var parsed := Util.parse_json(stored)
	if parsed[0] and typeof(parsed[1]) == TYPE_DICTIONARY:
		var value := Util.str_of(parsed[1], field)
		if not value.is_empty():
			return SVResult.new(true, {field: value, "player": Util.str_of(parsed[1], "player")})
	return SVResult.new(false, null)


static func _record_json(field: String, value: String, player_id: String) -> String:
	var o := {"v": 1, field: value}
	if not player_id.is_empty():
		o["player"] = player_id
	return Util.to_json(o)


func _get_refresh_record() -> SVResult:
	if _refresh_loaded:
		return _ok(_refresh)
	var stored := _read_key(_key(REFRESH_ITEM), REFRESH_ITEM)
	if not stored.ok:
		return stored
	var record := _parse_record(str(stored.data), "token", "svpr1_")
	if not record.ok:
		_raise_storage_failed(REFRESH_ITEM, "read")
		return _unreadable(REFRESH_ITEM)
	_refresh = record.data
	_refresh_loaded = true
	return _ok(_refresh)


## The stored refresh token when it is THIS player's: the signed-in player's ([param session]), or with no session
## the player of the last sign-in when that was an email or SplatterVault-account sign-in. Anything else is a leftover
## (another player's, one whose delete failed, one without a player): never used, and deleted again. data: the token
## or "".
func _usable_refresh_token(session: _Session, last) -> SVResult:
	var rec := _get_refresh_record()
	if not rec.ok:
		return rec
	if rec.data == null:
		return _ok("")
	var expected := ""
	if session != null:
		expected = Util.str_of(session.player, "id")
	else:
		if last == null:
			var lr := _read_last_sign_in(true)
			if not lr.ok:
				return lr
			last = lr.data
		if _REFRESH_METHODS.has(Util.str_of(last, "method")):
			expected = Util.str_of(last, "player")
	if not expected.is_empty() and Util.str_of(rec.data, "player") == expected:
		return _ok(Util.str_of(rec.data, "token"))
	_ctx.log_line("info", "A stored refresh token of another player (or of none) was not used, and is deleted.")
	_delete_refresh_token_if(Util.str_of(rec.data, "token"))
	return _ok("")


func _save_refresh_token(token: String, player_id: String) -> bool:
	_refresh = {"token": token, "player": player_id}
	_refresh_loaded = true
	var ok := _write_key(_key(REFRESH_ITEM), REFRESH_ITEM, _record_json("token", token, player_id))
	_refresh_unsaved = not ok
	if not ok:
		_ctx.log_line("error", "The refresh token could not be saved: it is kept in memory, and the player signs in again after a restart.")
	return ok


func _delete_refresh_token() -> void:
	_refresh = null
	_refresh_loaded = true
	_refresh_unsaved = false
	if not _delete_key(_key(REFRESH_ITEM), REFRESH_ITEM):
		_refresh_loaded = false  # still stored: read (and checked) again next time


## Deletes the refresh token only when it is still the one that was sent: a newer one (another refresh, a new
## sign-in, a changed password) may have been saved meanwhile.
func _delete_refresh_token_if(sent: String) -> void:
	if _refresh_loaded and _refresh != null and Util.str_of(_refresh, "token") != sent:
		return
	var got: Array = _ctx.storage.read(_key(REFRESH_ITEM))
	if bool(got[0]):
		var stored := _parse_record(str(got[1]), "token", "svpr1_")
		if stored.ok and stored.data != null and Util.str_of(stored.data, "token") != sent:
			_refresh = stored.data
			_refresh_loaded = true
			return
	_delete_refresh_token()


## Forgets the stored email or SplatterVault-account sign-in, and ends it on the server in the background.
func _drop_refresh_token(sign_out_on_server: bool) -> void:
	var rec := _get_refresh_record()
	if not rec.ok:
		_delete_refresh_token()
		return
	if rec.data == null:
		return
	var old := Util.str_of(rec.data, "token")
	_delete_refresh_token()
	if sign_out_on_server and not old.is_empty():
		_sign_out_quietly(old)


func _sign_out_quietly(refresh_token: String) -> void:
	# Best effort: nobody holds that refresh token any more.
	await _ctx.pipeline.send(_post("/player-auth/sign-out", {"refreshToken": refresh_token}, false), "")


func _get_device() -> SVResult:
	if _device_loaded:
		return _ok(_device)
	var stored := _read_key(_key(GUEST_ITEM), GUEST_ITEM)
	if not stored.ok:
		return stored
	var record := _parse_record(str(stored.data), "secret", "svpd1_")
	if not record.ok:
		_raise_storage_failed(GUEST_ITEM, "read")
		return _unreadable(GUEST_ITEM)
	_device = record.data
	_device_loaded = true
	return _ok(_device)


## Saves a guest secret with the player it belongs to, and reads it back. False when it is not safely stored.
func _save_device(secret: String, player_id: String) -> bool:
	_device = {"secret": secret, "player": player_id}
	_device_loaded = true
	var json := _record_json("secret", secret, player_id)
	var ok := _write_key(_key(GUEST_ITEM), GUEST_ITEM, json)
	if ok:
		var back: Array = _ctx.storage.read(_key(GUEST_ITEM))
		if not bool(back[0]):
			ok = false
			_raise_storage_failed(GUEST_ITEM, "read")
		elif str(back[1]) != json:
			ok = false
			_raise_storage_failed(GUEST_ITEM, "write")
	_device_unsaved = not ok
	if not ok:
		_ctx.log_line("error", "The guest secret could not be saved: it is kept in memory, and the guest is lost when the game quits unless the player adds an email.")
	return ok


## A guest secret stored without its player gets the player (best effort).
func _record_device_owner(player_id: String) -> void:
	if not _device_loaded or _device == null or _device_unsaved or player_id.is_empty():
		return
	if not Util.str_of(_device, "player").is_empty():
		return
	_device["player"] = player_id
	_write_key(_key(GUEST_ITEM), GUEST_ITEM, _record_json("secret", Util.str_of(_device, "secret"), player_id))


## Forgets this device's guest secret only when it belongs to [param player_id].
func _forget_device_if_owned_by(player_id: String) -> void:
	if player_id.is_empty():
		return
	var dev := _get_device()
	if not dev.ok or dev.data == null:
		return  # unreadable: it may be another player's; keep it
	if Util.str_of(dev.data, "player") != player_id:
		return
	forget_guest_on_device()


## The last sign-in record: data null when there is none, else { method, player } (method "" = signed out).
func _read_last_sign_in(fail_if_unreadable: bool) -> SVResult:
	var got: Array = _ctx.storage.read(_key(LAST_ITEM))
	if not bool(got[0]):
		_raise_storage_failed(LAST_ITEM, "read")
		return _unreadable(LAST_ITEM) if fail_if_unreadable else _ok(null)
	var stored := str(got[1])
	if stored.is_empty():
		return _ok(null)
	var parsed := Util.parse_json(stored)
	if not parsed[0] or typeof(parsed[1]) != TYPE_DICTIONARY:
		_raise_storage_failed(LAST_ITEM, "read")
		return _unreadable(LAST_ITEM) if fail_if_unreadable else _ok(null)
	return _ok({"method": Util.str_of(parsed[1], "method"), "player": Util.str_of(parsed[1], "player")})


## Records how the player signed in ("" = signed out), for restore().
func _write_last_sign_in(method: String, player_id: String) -> bool:
	var o := {"method": method if not method.is_empty() else null, "player": player_id if not player_id.is_empty() else null}
	return _write_key(_key(LAST_ITEM), LAST_ITEM, Util.to_json(o))


# ─── small helpers ──────────────────────────────────────────────────────────────────────────────────────────────

func _game_body() -> Dictionary:
	return _ctx.game_fields.duplicate()


static func _post(path: String, body: Dictionary, safe: bool) -> Dictionary:
	return {"method": "POST", "path": path, "body": body, "safe": safe}


## The Steam ticket as hex: from bytes (PackedByteArray or an Array of byte values, cut to [param length] when >= 0) or
## from a hex String. "" when it is neither, empty, or not hex.
static func _steam_ticket_hex(ticket, length: int) -> String:
	var hex := ""
	if typeof(ticket) == TYPE_STRING or typeof(ticket) == TYPE_STRING_NAME:
		hex = str(ticket)
	elif typeof(ticket) == TYPE_PACKED_BYTE_ARRAY or typeof(ticket) == TYPE_ARRAY:
		hex = ticket_to_hex(ticket, length)
	return hex if Util.is_hex(hex) else ""


static func _meta_proof(user_id, nonce: String) -> Dictionary:
	var id := ""
	if typeof(user_id) == TYPE_INT:
		id = meta_user_id(user_id)
	elif typeof(user_id) == TYPE_STRING or typeof(user_id) == TYPE_STRING_NAME:
		id = str(user_id)
	if not Util.is_digits(id, 20) or nonce.is_empty():
		return {}
	return {"userId": id, "nonce": nonce}


## A 404 for a route the API does not have: not_found, or an older API's framework answer (no error code). Never a
## 404 with another error code.
static func _is_route_missing(e: SVError) -> bool:
	return e.status == 404 and (e.code.is_empty() or e.is_code("not_found"))


static func _code_or_status(e: SVError) -> String:
	return e.code if not e.code.is_empty() else str(e.status)


static func _player_changed() -> SVResult:
	return SVResult.new(false, null, SVError.new(0, SVError.PLAYER_CHANGED, ""))


static func _ok(value: Variant) -> SVResult:
	return SVResult.new(true, value)


static func _invalid(message: String) -> SVResult:
	return SVResult.new(false, null, SVError.new(0, SVError.INVALID_ARGUMENT, message))
