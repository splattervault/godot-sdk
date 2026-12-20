# SplatterVault for Godot

SplatterVault's studio services for Godot game clients, as a pure GDScript add-on (Godot 4.2 or newer, no
GDExtension, no C#): player sign-in and accounts, player data, and an in-game store with virtual currencies.

> **0.1.0 preview.** Unit and integration tests pass on Godot 4.2.2 and 4.7.2 against the API mock. Real Meta Quest
> and Steam sign-ins and exported builds are not tested yet.

## What it does

- **Player sign-in:** guests on the device, email (code or password), Sign in with SplatterVault (the player approves
  the game on the SplatterVault website with a short code), Meta Quest, Steam, Xsolla, PlayFab, Supabase and tokens
  from your own backend. Sessions are restored at start-up and renewed automatically.
- **The player's account:** link and unlink sign-in methods, add or change an email and password, erase the player.
- **Player data:** per-player key/value data with version checks and atomic multi-key writes, and the game's public
  data.
- **Store:** catalog, balances and items, purchases at the price the player saw, consumables, purchase history, and
  changes cut off by a crash or lost connection finished safely after a restart.

## What you need

- A game on SplatterVault: the **game id** is on the Sign-in tab of your game in the SplatterVault game console.
- **No API key.** The add-on only calls player and public routes and never sends an organization API key (it strips
  one if you try). Keep organization keys on your servers.
- Secrets are kept in `user://splattervault/`, encrypted with a per-device password: this is obfuscation, not a
  hardware keystore.

## Install and use

Put this folder at `res://addons/splattervault/`, then enable it in **Project > Project Settings > Plugins**. That
adds the `SplatterVault` autoload.

```gdscript
func _ready() -> void:
	SplatterVault.configure(42)  # your game id
	var r = await SplatterVault.auth.restore()
	if r.ok and not r.data:
		r = await SplatterVault.auth.sign_in_as_guest()
	if r.ok:
		await SplatterVault.store.resume_pending()
		print("Hello, ", SplatterVault.auth.get_player_id())
```

Every public function has a `##` doc comment, shown by the editor's **Search Help** (F1).

## Links

- Documentation: https://splattervault.com/developers/sdks
- Source, full guide, demo scene and tests: https://github.com/splattervault/godot-sdk
- License: MIT (see `LICENSE` in this folder)
