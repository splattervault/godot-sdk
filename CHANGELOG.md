# Changelog

All notable changes to the SplatterVault Godot add-on. Versions follow [Semantic Versioning](https://semver.org/);
0.x releases are previews and may change their API.

## 0.1.0 (preview) - unreleased

**Not yet run in the engine.** Written and checked without a Godot binary: `test/lint.mjs` passes and every engine
API used is checked against the Godot 4.2 class reference (`test/API_CHECKLIST.md`), but the GDScript has not been
parsed or executed by Godot, and the unit and integration suites (`test/run.sh`) have not run yet. Remove this note
once `test/run.sh` passes on Godot 4.2.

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
