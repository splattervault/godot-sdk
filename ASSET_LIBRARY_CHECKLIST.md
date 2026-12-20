# Godot Asset Library submission checklist

For the owner: what to do before submitting `splattervault/godot-sdk` to the
[Godot Asset Library](https://godotengine.org/asset-library/asset) (and, later, the new Godot Asset Store). **Do not
submit until every box is ticked.** Nothing here has been submitted.

## Before the first submission

- [x] `test/run.sh` passes on Godot 4.2 (the floor) and on the newest stable 4.x, unit and integration (both runs). (4.2.2 and 4.7.2, 2026-11-15)
- [ ] The demo scene runs in the editor against the mock (`node tools/sdk-mock/server.mjs --port 8787`; `base_url`
      `http://127.0.0.1:8787/rest`, `game_id` 4242)
      and against a real test game.
- [ ] A Quest build signs in with Meta (godot-meta-toolkit) and a Steam build with GodotSteam; the README snippets
      are corrected to what was actually run.
- [ ] Remove "not yet run in the engine" from `CHANGELOG.md` and the README once the above passed; set the release
      date.
- [x] `node test/lint.mjs` passes. (2026-12-20)
- [x] Version `0.1.0` matches in `addons/splattervault/plugin.cfg`, `SplatterVaultClient.VERSION` and `CHANGELOG.md`.
      (2026-12-20)
- [x] The public GitHub repository `github.com/splattervault/godot-sdk` exists, with this tree as its first commit,
      and a tag `v0.1.0`. (tag `v0.1.0` = `9e64b073fe3bee156fdc6dce7e7fd9cc326d9172`)

## What the Asset Library needs

- [ ] **Repository archive:** the Library downloads the GitHub archive of the commit. `.gitattributes` export-ignores
      everything but `addons/` so users install only the add-on (check with
      `git archive --format=zip HEAD | unzip -l /dev/stdin`): `addons/splattervault/` must contain the scripts,
      `plugin.cfg`, `icon.svg` and `LICENSE`.
- [ ] **Category:** Scripts (or Misc). **Godot version:** 4.2. **License:** MIT.
- [ ] **Icon URL:** a raw link to `icon.svg` (or a 128x128 PNG) on the default branch.
- [ ] **Repository URL / issues URL:** `https://github.com/splattervault/godot-sdk` and its issues page.
- [ ] **Download commit:** the full hash of the tagged commit (the Library pins a commit, not a branch).
- [ ] **Description:** what it does, that it needs a SplatterVault game (game id from the console), that it never
      holds an API key, and the storage caveat (obfuscation, not a keystore).
- [ ] **Screenshots:** the demo scene (optional but recommended).

## Review points the Library moderators check

- [ ] The add-on lives in `addons/<name>/` and does not overwrite `project.godot` or other user files.
- [ ] No compiled binaries (pure GDScript).
- [ ] No telemetry or network calls on its own: the add-on talks to the API only when the game calls it (true: the
      autoload does nothing until `configure()` and a call).
- [ ] The plugin enables and disables cleanly (adds and removes the `SplatterVault` autoload).

## What the Godot Asset Store needs (store.godotengine.org)

- [x] `addons/splattervault/` holds `LICENSE` (full MIT text, 2026 SplatterVault) and a `README.md`.
- [ ] Upload zip: only `addons/splattervault/` (`git archive --format=zip -o splattervault-godot-<version>.zip HEAD`
      gives exactly that, thanks to `.gitattributes`). Install it into an empty project and check the autoload loads.
- [ ] Listing: English name, a description, tags that do not repeat the name, a 16:9 thumbnail, screenshots, Godot
      4.2, MIT, source link, AI-usage disclosure.

## Each release after that

- [ ] Bump the version (plugin.cfg, `VERSION`, CHANGELOG), tag, and submit an **edit** of the asset with the new
      commit hash.
- [ ] Regenerate the API reference: `godot --headless --path . --doctool docs/api --gdscript-docs res://addons/splattervault`.
