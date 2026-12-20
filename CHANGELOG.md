# Changelog

All notable changes to the SplatterVault Godot add-on. Versions follow [Semantic Versioning](https://semver.org/);
0.x releases are previews and may change their API.

## 0.1.1 (preview) - 2026-12-20

- A README inside `addons/splattervault/` (what the add-on does, the game id, no API key in the game, quick start), for
  the Godot Asset Store package. No code changes.

## 0.1.0 (preview) - 2026-12-08

First tagged release. **Tested in the engine:** `test/run.sh` passes on Godot 4.2.2 (the floor) and 4.7.2 (headless,
official Linux builds): 130 unit tests (23 of them for Sign in with SplatterVault), and both integration runs against
the vendored API mock 0.3.0 (`tools/sdk-mock`), which answers as the API's code does (Sign in with SplatterVault
approved, slowed down, declined, expired, cancelled, renewed, and restored in the second run), with no script errors;
the demo project opens with the plugin and autoload enabled. Not yet run: a real Quest (Meta) or Steam sign-in,
exported builds, and Sign in with SplatterVault against the deployed API.

### Added

- `SplatterVault` autoload (registered by the editor plugin) with `configure(game_id, game_key, options)`.
- Player sign-in: guest on the device (single-flight first launch, device secret saved and read back before use),
  email code and password, Meta Quest (user id + user-proof nonce), Steam (Web API ticket hex), Xsolla, PlayFab,
  Supabase and studio-issued tokens; `restore()` at start-up; automatic single-flight renewal (refresh token or
  device secret) ahead of expiry and after `token_expired`; `reauthenticate` for platform sign-ins;
  `signed_in`, `signed_out`, `sign_in_required` and `storage_failed` signals; sign out; erase.
- The player's account: `get_me`, link and unlink providers, add, change and remove the email, change the password.
- Player data: `get_mine`, `write` with `SplatterVaultDataOps` (`set_key`, `delete_key`, `inc`, `if_version`
  conflicts with details), `get_game_data` and `get_public` with an ETag cache.
- Store: ETag-cached catalog, holdings, history paging, purchases with the expected price, consume by instance or
  SKU, Meta purchase sync; an Idempotency-Key per change reused on every resend, and a pending-change queue kept in
  `user://` and finished by `resume_pending()` after a restart.
- Typed results (`SplatterVaultResult`) and errors (`SplatterVaultError`: status, code, message, retry_after,
  details).
- Retries for safe requests only (network errors, 429, 502, 503, 504; Retry-After honoured; capped jittered
  backoff), with an injectable transport and clock.
- `user://` storage encrypted with `FileAccess.open_encrypted_with_pass` (obfuscation, not a keystore: see the README).
- Demo scene, unit tests (fake API and clock), integration tests against the SplatterVault mock (two runs: restore
  after a restart), `test/lint.mjs` and `test/API_CHECKLIST.md`.
- **Sign in with SplatterVault** (the device flow): `SplatterVault.auth.sign_in_with_splattervault(on_code)` asks the
  API for a code (`POST /player-auth/splattervault/activation`), hands `{ user_code, verification_uri,
  verification_uri_complete, expires_in, expires_at, interval }` to `on_code` for the game to show, then polls
  `POST /player-auth/splattervault/activation/poll` until the player approves on the website, declines
  (`access_denied`) or the code runs out (`expired_token`). Polling follows the rules shared with the Unity and Unreal
  SDKs: the API's interval (5 s); after `slow_down` 5 s more from then on, or the longer interval the answer names
  (`SplatterVaultError.interval`, new); after no answer, 408, 429 or 5xx a wait that doubles with each failure in a row
  (10, 20, 40, then at most 60 s, never shorter than the interval, never sooner than Retry-After); and no poll that
  would land at the code's end (it could only be answered `slow_down`): `expired_token` with status 0 then.
  `cancel_splattervault_sign_in()` answers the call `cancelled` at once, also while a request is on its way (its
  answer is not used; an approval it brings is ended on the server); another sign-in, a sign-out, an erase or a newer
  call ends it at once (`superseded`), a sign-in the API ends does not. `on_code` is checked again before it is called:
  when its object was freed meanwhile the call answers `cancelled`. The approved
  answer is taken like an email sign-in: method `splattervault`, refresh token stored with its player, renewable,
  restored by `restore()`. The session count moves when the answer is accepted, not when the code is shown, so the
  current player's renewals during the wait are kept. The device code stays in memory (never logged, stored or
  handed to the game). New constants `SplatterVaultAuth.SPLATTERVAULT`, `SplatterVaultError.CANCELLED`.

### Changed (before release)

- Refresh tokens are no longer email-only: a refresh answer keeps the method its token names (`amr`: `email` or
  `splattervault`), `restore()` restores either, and the stored refresh token's owner check with no session accepts
  either. Email and guest sign-ins behave exactly as before.
- `unlink("splattervault")` is sent like any other provider (the API refuses only the player's last way in): the API
  ends every SplatterVault sign-in of the player, and when this device is signed in with it the SDK deletes its refresh
  token at once. `remove_email()`'s documentation now says what the API does: every refresh-token sign-in of the player
  ends (SplatterVault ones too), and the token is deleted here, while that player is still the one signed in (a
  player who signed in during the request keeps theirs).
- A waiting `sign_in_with_splattervault()` is stopped after the change that stops it (a newer call is registered
  first; a sign-in, sign-out, erase or `configure()` has moved the session first), so a handler that starts the sign-in
  again when it gets `superseded` starts the one that runs, and that one can be cancelled.
- `sign_in_paused` (`SplatterVaultError.SIGN_IN_PAUSED`, 403): the API's answer to renewing a SplatterVault sign-in
  while the studio has Sign in with SplatterVault switched off. Not final: `refresh()` and `restore()` answer it and keep
  the refresh token, a request made before the token runs out still goes through with it, nobody is signed out and
  `sign_in_required` is not emitted; the same refresh token renews once it is switched back on.
- The vendored API mock (`tools/sdk-mock`, now 0.3.0, the same files as the other SDKs') serves the device flow and the authorization-code route
  (`POST /player-auth/splattervault/activation`, `/activation/poll`, `/token`) with the controls
  `/__mock/activation/approve|deny|expire`, `GET /__mock/activation`, `/__mock/authorize`,
  `/__mock/splattervault/disconnect`, `providers.splattervault` false / true in `/__mock/config` to pause and resume
  renewals (403 `sign_in_paused`, the sign-in kept), an `activationInterval` config switch and `--activation-interval` /
  `--activation-ttl`; refresh families keep their method; it answers as the API's code does (a declined code says so first, `slow_down` also for an approved code and without moving the poll clock, an approval that can no longer sign in is declined, the code exchange wants exactly the redirect URI the code was made for), and a disconnect, an unlink of `splattervault` or an erase end what the account gave the player. It also gains the
  region areas (`GET /regions/areas`) and player areas (`POST /regions/player-areas`) of the other SDKs' copies. Its
  `studio-api.json` is the API's generated description (both player areas and the Sign in with SplatterVault routes).

### Review fixes (before release)

- Transient = no answer, 408, 429, 500, 502, 503, 504 (the rule shared by every SplatterVault SDK).
- Player-data writes: sent again only after 408, 429 or 503; otherwise `error.outcome_unknown` (also for a
  `version_conflict` after a resend).
- Store changes: the Idempotency-Key is on the error too; pending changes are per player (sent only with their
  player's token, matched by key and player, re-checked before each send, resume stops when another player signs
  in); attempts count the send before a token renewal.
- Redirects are never followed (`redirect_refused`); `http://` only for loopback unless `allow_insecure_http_dev_only`.
- `configure()` refuses NaN, infinite and out-of-range numbers and unknown options, and keeps the signed-in player
  when called again with the same game, API and storage.
- Test harness: a test must reach its final `done()`, and any `SCRIPT ERROR` fails the run (with a self-test).
- One send per store change (player + key): a second call joins the send in flight; a different change with a key
  in use is refused locally (`change_in_progress`) and never overwrites the kept change.
- Storage finishes a write cut short from its complete temp file (and drops an unfinished one); every write has its
  own temp name, and the newest finished value wins.
- Session count checked after every await: the refresh loop, the guest fallback, the ask-game path (a late 401 after a
  sign-out never calls `reauthenticate`), erase cleanup (only the erased player's records) and the refresh token of a
  password or email change; game sign-ins start a new count before sending (`superseded` for the loser).
- `resume_pending()` never joins: it skips changes in flight, and returns at once while another resume runs.
- `inc(key, by, {"field", "min", "max", "if_version"})` options form (the positional form still works);
  `sign_in_with_steam` and `link_steam` both take the ticket as bytes (+ length) or hex; storage-only calls are
  documented as synchronous.
- Store-change errors carry `pending` (still kept: no answer, 408, 429, 5xx, token problems) and `outcome_unknown`;
  the demo and README offer "Finish purchase" while a change is pending.
