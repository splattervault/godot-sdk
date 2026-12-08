# SplatterVault for Godot

SplatterVault's studio services for Godot game clients, as a pure GDScript add-on: player sign-in and accounts,
player data, and an in-game store with virtual currencies.

> **0.1.0 preview.** The test suite (`test/run.sh`) passes on Godot 4.2.2 and 4.7.2, unit and integration tests against the API mock. Real Meta Quest and Steam sign-ins and exported builds are not tested yet. Expect fixes in 0.1.x.

- **Engine:** Godot 4.2 or newer, the standard build (GDScript only: no GDExtension, no C#, no .NET build needed).
- **Platforms:** Windows, macOS, Linux and Android, Meta Quest included. iOS should work but is untested. Web exports
  need CORS from the API and keep their storage in the browser (see [Storage](#storage-and-security)).
- **License:** MIT.

## Contents

- [Install](#install)
- [Quick start](#quick-start)
- [Results and errors](#results-and-errors)
- [Signing players in](#signing-players-in) (guest, email, Sign in with SplatterVault, Meta Quest, Steam, Xsolla,
  PlayFab, Supabase, your backend)
- [Staying signed in](#staying-signed-in)
- [The player's account](#the-players-account)
- [Player data](#player-data)
- [Store](#store)
- [Retries](#retries)
- [Storage and security](#storage-and-security)
- [Configuration](#configuration)
- [API reference](#api-reference)
- [Testing](#testing)

## Install

**From the Asset Library:** in the editor open **AssetLib**, search for *SplatterVault*, download and install it
(only `addons/splattervault/` is installed).

**By hand:** copy the `addons/splattervault/` folder of this repository into your project's `addons/` folder.

Then enable it: **Project > Project Settings > Plugins > SplatterVault > Enable**. Enabling the plugin adds the
`SplatterVault` autoload (a node that is always present); disabling it removes the autoload again.

## Quick start

Your game id is on the **Sign-in** tab of your game in the SplatterVault game console.

```gdscript
func _ready() -> void:
	SplatterVault.configure(42)  # your game id

	# Sign the player of the last run back in (an email or SplatterVault sign-in, or a guest), if any.
	var r = await SplatterVault.auth.restore()
	if not r.ok:
		print("Offline? ", r.error.code)  # never "signed out": try again later
		return
	if not r.data:
		r = await SplatterVault.auth.sign_in_as_guest()  # first launch: a guest on this device
	if r.ok:
		# Finish store changes that were cut off last time (crash, lost connection).
		await SplatterVault.store.resume_pending()
		print("Hello, ", SplatterVault.auth.get_player_id())
```

Every call that talks to the API is a coroutine: `await` it. The calls that only read or write this device's storage
are synchronous and answer at once (awaiting them is harmless): `auth.get_last_sign_in_method()`,
`auth.has_guest_on_device()`, `auth.forget_guest_on_device()`, `auth.retry_saving_secrets()`, `store.get_pending()`,
`store.discard_pending(key)`, `store.discard_all_pending()`.

## Results and errors

Every call answers a `SplatterVaultResult`:

| Field | Meaning |
|---|---|
| `ok` | The call succeeded. |
| `data` | The answer: the API's JSON as Dictionaries and Arrays (whole numbers as `int`). Each function's doc comment says which part. |
| `error` | A `SplatterVaultError` when `ok` is false, else null. |
| `status` | The HTTP status (0 when nothing was answered). |
| `etag`, `not_modified` | Cached reads: the ETag, and true when the API answered 304 and `data` is the kept copy. |
| `idempotency_key` | Store changes: the key the change was sent with. |
| `attempts` | How many times the request was sent (retries included). |

`SplatterVaultError` has `status`, `code`, `message`, `retry_after` (seconds, -1.0 when absent), `details`,
`outcome_unknown` (a data write that may or may not have applied), `idempotency_key` (store changes) and helpers
`is_code(code)`, `is_transient()`, `is_network_error()`, `has_retry_after()`.

**Handle errors by `code`, never by `message`** (a sentence for people that may change). The set of codes is open:
handle a code you do not know by its `status`. Codes made by the SDK itself have status 0:

| Code | Meaning |
|---|---|
| `network_error`, `timeout` | No answer arrived (the request may or may not have reached the API). |
| `not_signed_in` | A player call with nobody signed in. Nothing was sent. |
| `not_configured` | `configure()` has not succeeded. Nothing was sent. |
| `invalid_argument` | A missing or malformed argument (an empty email, a quantity of 0). Nothing was sent. |
| `storage_unreadable` | Stored data exists but cannot be read. Nothing was changed. |
| `invalid_response` | A success answer the SDK could not read (keeps its HTTP status). |
| `token_expired` (status 0) | The SDK repeating an earlier `token_expired` for a sign-in that ended. Nothing was sent. |
| `player_changed` | The request was made for another player than the one signed in now (a sign-in while it waited, or another player's pending change): it was not sent. |
| `redirect_refused` | The API answered with a redirect, which the SDK never follows (keeps the 3xx status). |
| `superseded` | A sign-in (or the SDK's renewal or restore) whose answer arrived after a newer sign-in or a sign-out: it was not used; the newer one stands. Also a `sign_in_with_splattervault()` ended by another sign-in, a sign-out, an erase or a newer call. |
| `cancelled` | `cancel_splattervault_sign_in()` stopped a `sign_in_with_splattervault()` (or its `on_code`'s object was freed before the code could be shown). Nothing changed. |
| `sign_in_paused` | 403 from the API: renewals of a SplatterVault sign-in are paused (the studio switched Sign in with SplatterVault off for the game). Not final: the refresh token is kept, nobody is signed out, retry later. |
| `change_in_progress` | Store: this Idempotency-Key belongs to another change that is being sent or kept unanswered. Nothing was sent; `outcome_unknown` is true. |

```gdscript
var r = await SplatterVault.store.purchase("potion_small", "COINS", 20)
if not r.ok:
	match r.error.code:
		"insufficient_funds":
			show_message("Not enough coins.")
		"price_changed":
			refresh_shop()
		_:
			show_message(r.error.message)
```

## Signing players in

Every sign-in answers (in `data`, and through the `signed_in` signal) a Dictionary: `method`, `expires_at`,
`player` (`{ id, displayName, createdAt, newPlayer }`), `identities`, `renewable`, `saved_to_device` and
`new_player`. The player token stays inside the SDK (`get_player_token()` if your own game server needs it); refresh
tokens and guest secrets are never handed out.

### Guest on this device

```gdscript
var r = await SplatterVault.auth.sign_in_as_guest("Player One")  # makes a guest on the first launch
```

The guest's device secret is saved before the token is used, and is the guest's only way back in: let players add
an email (below) to keep their account on another device. Two calls at once share one sign-in (never two guests).
If stored data cannot be read the call fails with `storage_unreadable` and makes no new guest;
`create_guest(name, true)` replaces the old guest on purpose.

### Email (code or password)

```gdscript
await SplatterVault.auth.request_email_code("ada@example.com")             # at most one a minute
var r = await SplatterVault.auth.verify_email_code("ada@example.com", code)  # signs in, or signs up
var r2 = await SplatterVault.auth.sign_in_with_password("ada@example.com", "a long password")
```

Pass a `new_password` to `verify_email_code` to set or reset the password. Email sign-ins are renewed by the SDK
with their refresh token, also after a restart.

### Sign in with SplatterVault

Players who have a SplatterVault account approve the game on the SplatterVault website, on their phone or computer
(the device flow): the game shows a short code and an address, the player enters the code there, signs in to
SplatterVault and approves. Turn **Sign in with SplatterVault** on in the game console's Sign-in tab first.

```gdscript
var r = await SplatterVault.auth.sign_in_with_splattervault(func(info):
	# Show info.user_code (such as BCDF-GHJK) and info.verification_uri; info.verification_uri_complete carries the
	# code already (a QR code of it saves typing). Only the player's own game should show them a code.
	code_label.text = "Go to %s and enter %s" % [info.verification_uri, info.user_code])
if r.ok:
	print("Signed in: ", r.data.player.id)  # r.data.method is "splattervault"
elif r.error.code == "access_denied":
	show_message("Sign-in declined.")
elif r.error.code == "expired_token":
	show_message("The code expired: try again.")

# A "Cancel" button: the call above then answers "cancelled" at once.
SplatterVault.auth.cancel_splattervault_sign_in()
```

- `on_code` gets `{ user_code, verification_uri, verification_uri_complete, expires_in, expires_at, interval }`
  (`expires_at` in Unix seconds on this device's clock). It is called once and not awaited.
- The SDK asks the API every `interval` seconds (5 unless the API names another), and after a `slow_down` 5 seconds
  more from then on (or the longer interval that answer names). No answer, 408, 429 and 5xx are polled again after a
  wait that doubles with each such failure in a row (10, 20, 40, then at most 60 s; never shorter than the interval,
  never sooner than Retry-After), until the code runs out (10 minutes). It sends no poll that would land at the code's
  end (the API could only answer `slow_down`): the call then answers `expired_token` with status 0 (400 when the API
  said so). `access_denied` means the player declined. The first request is never sent again by itself: offer "get a
  new code". The Unity and Unreal SDKs poll by the same rules.
- `cancel_splattervault_sign_in()` answers the call at once, also while a poll is on its way: that poll's answer is
  not used (an approval it brings is ended on the server).
- What the game gets: a player of your studio (the same one each time that account signs in to a game of your
  studio), its identities (`splattervault`, with no account id) and, if the player ticked it, its display name.
  Never the email or the website sign-in.
- It is renewable like an email sign-in: the refresh token is stored with its player and renewed by the SDK, and
  `restore()` brings the player back after a restart. While the studio has Sign in with SplatterVault switched off for
  the game, renewals answer 403 `sign_in_paused`: not final (the refresh token is kept, nobody is signed out, the
  current token works until it runs out, then requests and `restore()` answer `sign_in_paused`; the same refresh token
  renews once it is back on). The player disconnects the game on the SplatterVault website
  (account settings); the next renewal then ends with `sign_in_required` (`reason` `refresh_invalid`, `method`
  `splattervault`): show the code again. A player token already issued (about an hour) is not recalled.
- The player signed in now (a guest, for example) stays signed in, and renewed, while the code shows; the new sign-in
  replaces them only once approved. Another sign-in, a sign-out, an erase or a second call meanwhile ends the waiting
  call with `superseded` (a sign-in the API ends meanwhile does not). If the answer to the approving poll is lost (no connection at that moment), the code is
  spent: the call keeps polling, gets `expired_token`, and the player starts again.
- The device code that polls is a secret: the SDK keeps it in memory only (never logged, stored or handed to the
  game).
- `unlink("splattervault")` removes the link from inside the game (refused with `last_identity` when it is the
  player's only way in): the API ends every SplatterVault sign-in of the player, and the account's next sign-in makes a
  new player. When this device is signed in with it, its refresh token is deleted at once; the player token lasts
  until it runs out. `remove_email()` likewise ends every refresh-token sign-in of the player, SplatterVault ones
  too.
- On a Meta Quest, opening a browser leaves the game: show the code and a QR code of `verification_uri_complete`
  for the player's phone (`OS.shell_open(info.verification_uri_complete)` opens it on desktop platforms).

### Meta Quest

Use the Meta Platform SDK through [Godot Meta Toolkit](https://godot-sdk-integrations.github.io/godot-meta-toolkit/)
(with the Godot OpenXR Vendors plugin for the headset). Ask for the logged-in user and a **user proof**, then pass the
user's id and the proof's nonce:

```gdscript
# After MetaPlatformSDK.initialize_platform_async(your_meta_app_id) and the entitlement check:
var user_message = await MetaPlatformSDK.user_get_logged_in_user_async().completed
var proof_message = await MetaPlatformSDK.user_get_user_proof_async().completed
if user_message.is_error() or proof_message.is_error():
	return
var user = user_message.data    # MetaPlatformSDK_User: id (int)
var proof = proof_message.data  # MetaPlatformSDK_UserProof: nonce (String)
var r = await SplatterVault.auth.sign_in_with_meta(user.id, proof.nonce)
```

`user_id` may be the int id (ids above 2^63, which Godot shows as negative ints, are converted for you) or its digits
as a String. A nonce works once: get a new one for every sign-in, also after `provider_unavailable`. Pass `app_id`
only when the game has several Meta apps. Method names above are those of the toolkit's API reference
(`user_get_logged_in_user_async`, `user_get_user_proof_async`, `MetaPlatformSDK_UserProof.nonce`); check them against
the toolkit version you use. Meta purchases: `SplatterVault.store.sync_meta_purchases()` after a purchase and at start.

### Steam

With [GodotSteam](https://godotsteam.com/), ask Steam for a **Web API ticket** for the identity `splattervault`, then
send its bytes as hex:

```gdscript
Steam.get_ticket_for_web_api.connect(_on_web_api_ticket)
Steam.getAuthTicketForWebApi("splattervault")

func _on_web_api_ticket(auth_ticket: int, result: int, ticket_size: int, ticket_buffer) -> void:
	if result != 1:  # k_EResultOK
		return
	var r = await SplatterVault.auth.sign_in_with_steam(ticket_buffer, "", ticket_size)
	Steam.cancelAuthTicket(auth_ticket)  # a ticket works once
```

`sign_in_with_steam(ticket, app_id = "", length = -1)` and `link_steam(ticket, app_id = "", length = -1)` both take the
ticket as bytes (a PackedByteArray, or an Array of byte values as some GodotSteam versions answer, cut to `length`) or
as a hex String; `ticket_to_hex(bytes, length)` converts if you need the hex yourself. The callback's name and
arguments differ between GodotSteam versions: check yours (the ticket is the one of `GetAuthTicketForWebApi`, not a
session ticket).

### Xsolla, PlayFab, Supabase

```gdscript
await SplatterVault.auth.sign_in_with_xsolla(xsolla_login_token)
await SplatterVault.auth.sign_in_with_playfab(playfab_session_ticket)
await SplatterVault.auth.sign_in_with_supabase(supabase_access_token)
```

### Your own backend (studio token)

Your server calls `POST /rest/player-auth/studio` with its organization API key and hands the player token to the
game. The game uses it with:

```gdscript
var r = await SplatterVault.auth.sign_in_with_studio_token(player_token)
```

The token is checked with the API first (a refused one changes nothing). It cannot be renewed by the SDK: when it
runs out, `sign_in_required` is emitted and your backend issues a new one.

## Staying signed in

- **Renewal:** an email or SplatterVault sign-in renews itself with its refresh token (it stays the same method), a
  guest with its device secret, a little before
  the token runs out (`renew_before_expiry`, 120 s) and after a `token_expired`. Many requests at once share one
  renewal.
- **Platform sign-ins** (Meta, Steam, Xsolla, PlayFab, Supabase, studio) need a fresh proof. Set
  `SplatterVault.auth.reauthenticate` to a function (it may `await`) that signs the player in again and returns true:
  the waiting request is then sent once more. Requests made while it runs wait for it, so it must return.

```gdscript
SplatterVault.auth.reauthenticate = func(info):
	var ticket = await get_steam_ticket_hex()  # your code
	var r = await SplatterVault.auth.sign_in_with_steam(ticket)
	return r.ok
```

- **Signals:** `signed_in(result)`, `signed_out()`, `sign_in_required(info)` (`info.reason`: `token_expired`,
  `token_invalid`, `player_deleted`, `refresh_invalid`, `device_secret_rejected`; `info.method`; `info.error_code`),
  and `storage_failed(info)` (`item`, `operation`; never a value).
- **Restore at start-up:** `restore()` signs the last player back in without asking them (email, SplatterVault or
  guest only; it answers false after a platform sign-in: `get_last_sign_in_method()` says which platform to use).
  Offline is an error, never "signed out".
- **Sign out:** `sign_out()` ends the email or SplatterVault sign-in and forgets the token; the guest secret stays
  unless `sign_out(true)` (the guest's only way back in).
- **Races:** every sign-in, sign-out and erase starts a new session count; a game sign-in starts it before it sends.
  A renewal or restore that answers after one of them is dropped (its new refresh token is ended on the server), a
  request that comes back 401 after a sign-out never renews or calls `reauthenticate`, erase forgets only the erased
  player's records, and a password or email change keeps its new refresh token only while that player is still signed
  in. Of two sign-ins started at once, the last one started wins (the other answers `superseded`). A request never
  goes out as a player who signed in while it waited (`player_changed`). `sign_in_with_splattervault()` starts its
  count only when the player approved (not when the code shows), so the current player's renewals during those
  minutes are kept.

## The player's account

```gdscript
var me = await SplatterVault.auth.get_me()                       # { player, game, identities }
await SplatterVault.auth.link_steam(ticket_bytes, "", size)      # or a hex String; also link_meta, link_xsolla, ...
await SplatterVault.auth.unlink("steam")                         # "device", "splattervault" too; never the
                                                                 # player's last way in
await SplatterVault.auth.request_link_email_code("ada@example.com")
await SplatterVault.auth.add_email("ada@example.com", code, "optional password")
await SplatterVault.auth.change_email("new@example.com", code, current_password)  # or old_code
await SplatterVault.auth.request_email_removal_code()            # accounts without a password
await SplatterVault.auth.remove_email(current_password)          # or remove_email("", old_code)
await SplatterVault.auth.change_password(current_password, new_password)
await SplatterVault.auth.erase_me()                              # erases the player everywhere: cannot be undone
```

Changing the email or the password signs the player out on their other devices; this device stays signed in.

## Player data

The player's `player` store (they write it) and `readonly` store (your backend writes it), and the game's public
data. Every value is an entry `{ value, version, updatedAt }`.

```gdscript
var r = await SplatterVault.player_data.get_mine(["settings", "progress"])
var player = r.data.player
var version = SplatterVault.player_data.version_of(player, "settings")  # 0 when the key does not exist

var ops = SplatterVault.player_data.ops() \
	.set_key("settings", {"fov": 90}, version) \
	.inc("matches", 1) \
	.delete_key("tutorial")
var w = await SplatterVault.player_data.write(ops)  # all or nothing, at most 25 ops
if not w.ok:
	if w.error.outcome_unknown:
		# Maybe applied, maybe not: read again before deciding (never just write again).
		var again = await SplatterVault.player_data.get_mine(["settings"])
		# If settings' version moved and its value is what you wrote, the write applied.
	elif w.error.code == "version_conflict":
		print("Changed elsewhere: ", w.error.details)  # [{ store, key, version }]: read, merge, then write
```

- `if_version` (the last argument): write only if the key is still at that version (0: must not exist yet).
- **Unknown outcome:** data writes have no Idempotency-Key. When no answer came (network error, timeout), or the API
  answered 500, 502 or 504, the write may or may not have been applied: `error.outcome_unknown` is true, and the SDK
  does not send it again. The same holds for a `version_conflict` after the SDK sent the write more than once (an
  earlier send may have applied it). Read the keys again: if a key's version moved and its value is yours, it applied.
  A write whose every op has `if_version` is sent again by the SDK only after 408, 429 or 503 (answers that prove
  nothing was applied) or an expired token it renewed.
- `inc(key, by, options)` adds to a whole number; `options` is any subset of `{"field": "gold", "min": 0, "max": 999,
  "if_version": 3}` (the positional form `inc(key, by, field, min_value, max_value, if_version)` works too).
- Keys: 1 to 128 letters, digits and `_ . : -`; `sv.` and `__proto__` are reserved.
- `get_game_data(keys)` (signed in) and `get_public(game, keys)` (no sign-in needed) read the game's public data.
  The SDK keeps the last answer and its ETag: unchanged data comes back as a 304 with `not_modified` true.

## Store

```gdscript
var catalog = await SplatterVault.store.get_catalog()   # ETag-cached; data.items[].prices, purchasable, consumable
var mine = await SplatterVault.store.get_mine()         # balances and items
var r = await SplatterVault.store.purchase("potion_small", "COINS", 20, 2)  # expected unit price, quantity
await SplatterVault.store.consume_sku("potion_small", 1)
await SplatterVault.store.consume_instance(instance_id)
var page = await SplatterVault.store.get_history()      # 50 a page; get_history(page.data.next) for older ones
```

- **Expected price:** the price the player saw. A different current price is refused (`price_changed`): refresh the
  catalog.
- **Idempotency:** every purchase and consume gets an Idempotency-Key (32 random hex characters, or pass your own as
  the last argument). Every resend uses the same key and the byte-identical body, so the API applies the change once;
  a repeat answers `replayed: true` (a success). The key is on the result and on its error:
  `r.idempotency_key` / `r.error.idempotency_key`.
- **A "Retry" button after no answer** (`network_error`, `timeout`) or any transient error must finish the SAME change:
  call `resume_pending()`, or `purchase(sku, currency, price, quantity, r.error.idempotency_key)` with the key of the
  failed call. **Never call `purchase()` again without the key**: that is a second purchase, and the first one may
  already have gone through.

`error.pending` says whether the change is still kept (no answer, 408, 429, 5xx, a token problem, another player
signed in): while it is true, show "Finish purchase", not "Buy".

```gdscript
func buy_potion() -> void:
	var pending = await SplatterVault.store.get_pending()
	if pending.ok and pending.data.size() > 0:
		show_finish_button()  # an earlier purchase is not finished: never buy again
		return
	var r = await SplatterVault.store.purchase("potion_small", "COINS", 20)
	if not r.ok and r.error.pending:
		show_finish_button()

func _on_finish_pressed() -> void:
	var r = await SplatterVault.store.resume_pending()  # each kept change once, with its own key
```

- **Pending changes:** the key and the exact request are kept in `user://` until the API answers. If the game quits
  or the connection drops first, `resume_pending()` sends them again after sign-in. The SDK never resumes by itself:
  call it when the player expects it (at start-up, or on a "finish your purchase" prompt). `get_pending()` lists
  them, `discard_pending(key)` / `discard_all_pending()` forget them. A change that was already sent once and is
  answered `idempotency_conflict` (the API is still applying the earlier send) stays pending too.
- **One send per change.** A second call for the same change (same player, key and request: a double tap, or a
  Retry while `resume_pending()` sends it) waits for that send and gets its answer; it is never sent twice at once. A
  different change with a key that is in flight or kept unanswered is refused locally (`change_in_progress`, nothing
  sent) and never overwrites the kept change.
- **Resume never waits for another send:** changes being sent right now are skipped (that send decides them), and a
  `resume_pending()` made while another one runs returns at once with no results, so calling it from inside
  `reauthenticate` is safe.
- **Pending changes belong to one player.** `resume_pending()` sends only the signed-in player's changes, each with
  that player's token: right before each send it checks that this player is still signed in (another sign-in stops it
  with `player_changed`, and the rest stays pending) and that the change is still kept (a concurrent call may have
  finished it).
- **Known-unapplied changes may still be pending.** Some answers prove the API applied nothing (a sign-in problem, a
  rate limit, a busy or failing server) and the change stays pending so that it can still be finished; the next
  `resume_pending()` applies it then, possibly much later. Resume when the player expects the purchase to happen, or
  `discard_pending(key)` it.
- **Catalog caching** uses the ETag the API happens to send (it is not part of the API description); without one the
  catalog is simply fetched again in full.

## Retries

The SDK sends a request again by itself only when that is safe: reads (GET), purchases and consumes (same
Idempotency-Key), player-data writes whose every op has `if_version`, and a refresh (only within the API's 30-second
resend window). Sign-ins, email codes, new guests, account changes, sign-out, the Meta purchase check and data writes
without `if_version` are never repeated.

Only transient failures are repeated: no answer (network error, timeout) and 408, 429, 500, 502, 503, 504; at most 3
sends, waiting 0.5 s then 1 s (doubling, at most 4 s, jittered), or exactly the answer's `Retry-After`. A
`Retry-After` longer than 10 s is not waited out: the error carries `retry_after` for you to schedule. Other answers
are never repeated. Data writes with `if_version` are repeated only after 408, 429 or 503 (see
[Player data](#player-data)). Change the numbers with a `SplatterVaultRetryPolicy` (`max_attempts = 1` turns retries
off); `configure()` refuses a policy with NaN, infinite or negative numbers.

**Redirects are never followed** (`HTTPRequest.max_redirects = 0`): a 3xx answer is the error `redirect_refused`
(never repeated), so the player token never travels to another origin.

## Storage and security

- **No API keys in the game.** The add-on never sends an `X-API-Key` (it strips one if you try) and calls only player
  and public routes. Organization keys belong on your servers only.
- **Never logged:** tokens, refresh tokens, guest secrets, passwords, proofs and the device code of a Sign in with
  SplatterVault never appear in the SDK's log lines (the device code is not stored either).
  `get_player_token()` is for your own game server: keep it in memory.
- **Storage is obfuscation, not a hardware keystore.** Godot has no keychain API. The SDK keeps refresh tokens, the
  guest secret, the last sign-in and pending store changes in `user://splattervault/`, one file per value, written with
  `FileAccess.open_encrypted_with_pass`. The password comes from `OS.get_unique_id()` and a random salt made on first
  use and stored next to the files, so **anything that can read the game's `user://` folder on that device can
  decrypt them**. It keeps secrets out of plain-text saves and makes copied files useless on another device, nothing
  more. On Android the files are in the app's private storage. A real keystore (Android Keystore, iOS Keychain) needs a
  native plugin: pass one as the `storage` option (extend `SplatterVaultStorage`); an Android Keystore plugin is
  future work.
- **Writes are atomic where the OS allows:** each value is written to a temporary file of its own (a unique name per
  write, so two game processes never share one) that is then renamed over the old one (atomic on Linux, Android and macOS; on Windows Godot deletes the old file, then moves). A write cut short
  is finished from its temporary file at the next read; an unfinished temporary file is dropped. Sign-out and erase
  delete the files of what they forget, temporary files included.
- **When the device id changes** (an OS reinstall, some hardware changes), or files are restored from another device,
  stored values read as `storage_unreadable`, never as "nothing stored": the SDK will not make a second guest by
  mistake. `create_guest(name, true)` starts over.
- **Android backups:** Android Auto Backup copies the app's files, `user://` included, to a new phone, where they no
  longer decrypt (`storage_unreadable`). Exclude `splattervault/` from backups in your Android build's backup rules
  (or turn backups off), or expect players restored from a backup to sign in again.
- **Web exports:** `OS.get_unique_id()` does not exist on the Web, so the salt alone protects the files, which live in
  the browser's storage for the site. Treat Web storage as readable by anyone with access to that browser profile.

## Configuration

`SplatterVault.configure(game_id, game_key = "", options = {})` returns `OK` or `ERR_INVALID_PARAMETER`. Name the game
with exactly one of `game_id` (preferred: it never changes) or `game_key` (pass 0 as the id).

| Option | Default | Meaning |
|---|---|---|
| `base_url` | `https://splattervault.com/rest` | The API, `/rest` included. `http://` only for a loopback host (localhost, 127.0.0.1, ::1). |
| `allow_insecure_http_dev_only` | false | Also allow `http://` to another host: a development server only (tokens would travel in clear text). Never ship it on. |
| `request_timeout` | 30.0 | Seconds one request may take (more than 0, at most 2147483). |
| `refresh_timeout` | 8.0 | Seconds one refresh send may take (more than 0, at most 10). |
| `renew_before_expiry` | 120.0 | Renew a renewable sign-in this long before it runs out (0 to 3600). |
| `retry_policy` | `SplatterVaultRetryPolicy.new()` | See [Retries](#retries). |
| `storage` | `SplatterVaultFileStorage` | Where secrets and pending changes are kept. |
| `storage_directory` | `user://splattervault` | Folder of the default storage. |
| `storage_namespace` | the API's origin and the game | Keeps a guest when you switch from game key to game id or move the API. |
| `transport`, `clock` | HTTPRequest, system clocks | Replace for tests (`SplatterVaultTransport`, `SplatterVaultClock`). |
| `logger` | `push_warning` / `push_error` | `func(level: String, message: String)`. |
| `debug_logging` | false | Also print debug lines (retries). |

Bad values (a NaN, infinite or out-of-range number, an unknown option, a wrong type) are refused by `configure()`
itself. Calling `configure()` again with the same game, base URL and storage keeps the signed-in player and only
changes the other settings; another game or API forgets the signed-in player in memory (what is stored stays).

## API reference

Every public function has a `##` doc comment, shown by the editor's **Search Help** (F1) once the plugin is enabled.
To generate the XML reference for a release:

```sh
godot --headless --path . --doctool docs/api --gdscript-docs res://addons/splattervault
```

Public surface: autoload `SplatterVault` (`SplatterVaultClient`: `configure`, `auth`, `player_data`, `store`,
`VERSION`), `SplatterVaultAuth`, `SplatterVaultPlayerData`, `SplatterVaultDataOps`, `SplatterVaultStore`,
`SplatterVaultResult`, `SplatterVaultError`, `SplatterVaultRetryPolicy`, `SplatterVaultStorage`,
`SplatterVaultFileStorage`, `SplatterVaultTransport`, `SplatterVaultHttpTransport`, `SplatterVaultClock`.

## Testing

```sh
node test/lint.mjs                    # structural lint (no Godot needed)
GODOT_BIN=/path/to/godot test/run.sh --unit
```

The unit tests use a fake API and a fake clock (no network, no waiting). The integration tests run against the
SplatterVault API mock in [`tools/sdk-mock`](tools/sdk-mock/README.md) (Node 18+, no dependencies, fake test
credentials; it never calls SplatterVault), which you start yourself before `test/run.sh` (the script starts nothing
but Godot):

```sh
node tools/sdk-mock/server.mjs --port 8787 --host 127.0.0.1 &
SV_MOCK_URL=http://127.0.0.1:8787 SV_MOCK_PRIVATE=1 GODOT_BIN=/path/to/godot test/run.sh
node tools/sdk-mock/selftest.mjs      # the mock's own check against the API description it ships with
```

`SV_MOCK_URL` is the mock's root (the API is `<root>/rest`). CI (`.github/workflows/ci.yml`) runs the same on the
oldest supported Godot (4.2) and the latest 4.x.

The integration runs twice (`--integration`, then `--restart` in a new process) to check that the session comes back
after a restart: an email sign-in and a Sign in with SplatterVault (approved, declined, expired and cancelled
through the mock's `/__mock/activation/*` controls, which stand in for the website). Without `SV_MOCK_URL` it uses a shared mock at `http://127.0.0.1:8787`, where it never resets or
expires anything global and skips the exact checks of faults another client may have taken.
