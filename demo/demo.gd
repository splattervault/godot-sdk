extends Control
## SplatterVault demo: sign a player in (restoring the last one), read and save player data, browse the store and buy.
## Set [member game_id] on the Demo node (your game's id from the game console's Sign-in tab). To try it against the
## local mock API instead: base_url http://127.0.0.1:8787/rest and game_id 4242.

## Your game id.
@export var game_id: int = 0
## The API, /rest included.
@export var base_url: String = "https://splattervault.com/rest"

var _log: RichTextLabel


func _ready() -> void:
	_build_ui()
	if game_id <= 0:
		_say("Set game_id on the Demo node (and base_url for the local mock), then run again.")
		return
	if SplatterVault.configure(game_id, "", {"base_url": base_url}) != OK:
		_say("configure() refused the settings: see the errors.")
		return
	SplatterVault.auth.signed_in.connect(_on_signed_in)
	SplatterVault.auth.sign_in_required.connect(_on_sign_in_required)
	_say("SplatterVault %s, %s" % [SplatterVault.VERSION, SplatterVault.get_base_url()])
	var r = await SplatterVault.auth.restore()
	if not r.ok:
		_say("Could not restore the last player (%s): try again when online." % r.error.code)
		return
	if r.data:
		_say("Welcome back.")
		var resumed = await SplatterVault.store.resume_pending()
		if resumed.ok and resumed.data.size() > 0:
			_say("Finished %d store change(s) from last time." % resumed.data.size())
	else:
		_say("Nobody signed in yet: press \"Sign in as guest\".")


func _build_ui() -> void:
	var box := VBoxContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(box)
	var actions := [
		["Sign in as guest", _on_guest],
		["Sign in with SplatterVault", _on_splattervault],
		["Cancel SplatterVault sign-in", _on_cancel_splattervault],
		["Who am I", _on_me],
		["Save a high score", _on_save],
		["Load my data", _on_load],
		["Show the store", _on_catalog],
		["Buy a potion", _on_buy],
		["Finish purchase", _on_finish],
		["My items", _on_items],
		["Sign out", _on_sign_out],
	]
	for action in actions:
		var button := Button.new()
		button.text = str(action[0])
		button.pressed.connect(action[1])
		box.add_child(button)
	_log = RichTextLabel.new()
	_log.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_log.scroll_following = true
	box.add_child(_log)


func _on_guest() -> void:
	var r = await SplatterVault.auth.sign_in_as_guest("Demo Player")
	if not r.ok:
		_fail("Guest sign-in", r)


func _on_splattervault() -> void:
	# The player enters the code on the SplatterVault website (phone or computer) and approves the game.
	var r = await SplatterVault.auth.sign_in_with_splattervault(_show_code)
	if r.ok:
		return  # _on_signed_in says who
	match r.error.code:
		"access_denied":
			_say("Sign-in declined on the website.")
		"expired_token":
			_say("The code expired: press \"Sign in with SplatterVault\" again.")
		"cancelled", "superseded":
			_say("SplatterVault sign-in stopped.")
		_:
			_fail("SplatterVault sign-in", r)


func _show_code(info: Dictionary) -> void:
	_say("Go to %s and enter %s (or open %s). The code works for %d minutes." % [info.verification_uri, info.user_code, info.verification_uri_complete, int(info.expires_in / 60)])


func _on_cancel_splattervault() -> void:
	if not SplatterVault.auth.cancel_splattervault_sign_in():
		_say("No SplatterVault sign-in is waiting.")


func _on_me() -> void:
	var r = await SplatterVault.auth.get_me()
	if r.ok:
		var providers := PackedStringArray()
		for identity in r.data.identities:
			providers.append(str(identity.provider))
		_say("Player %s, signs in with: %s" % [r.data.player.id, ", ".join(providers)])
	else:
		_fail("Me", r)


func _on_save() -> void:
	var mine = await SplatterVault.player_data.get_mine(["best"])
	if not mine.ok:
		_fail("Read", mine)
		return
	var version: int = SplatterVault.player_data.version_of(mine.data.get("player", {}), "best")
	var score := randi_range(1, 1000)
	var ops = SplatterVault.player_data.ops().set_key("best", {"score": score}, version).inc("games", 1)
	var r = await SplatterVault.player_data.write(ops)
	if r.ok:
		_say("Saved score %d." % score)
	elif r.error.outcome_unknown:
		_say("No answer: the score may or may not be saved. Press \"Load my data\" to check before saving again.")
	elif r.error.code == "version_conflict":
		_say("Someone else saved first: load and try again.")
	else:
		_fail("Save", r)


func _on_load() -> void:
	var r = await SplatterVault.player_data.get_mine()
	if r.ok:
		_say("Player data: %s" % JSON.stringify(r.data.get("player", {})))
	else:
		_fail("Load", r)


func _on_catalog() -> void:
	var r = await SplatterVault.store.get_catalog()
	if not r.ok:
		_fail("Catalog", r)
		return
	for item in r.data.items:
		var prices := PackedStringArray()
		for price in item.prices:
			prices.append("%d %s" % [int(price.amount), str(price.currency)])
		_say("%s (%s): %s" % [item.name, item.sku, " or ".join(prices)])


func _on_buy() -> void:
	# A purchase that got no answer is still kept: finish it, never buy again (that would be a second purchase).
	var pending = await SplatterVault.store.get_pending()
	if pending.ok and pending.data.size() > 0:
		_say("A purchase is not finished yet: press \"Finish purchase\" first.")
		return
	var catalog = await SplatterVault.store.get_catalog()
	if not catalog.ok:
		_fail("Catalog", catalog)
		return
	for item in catalog.data.items:
		if item.get("purchasable", false) and item.prices.size() > 0:
			var price = item.prices[0]
			var r = await SplatterVault.store.purchase(item.sku, price.currency, int(price.amount))
			if r.ok:
				_say("Bought %s%s." % [item.name, " (already done: replayed)" if r.data.replayed else ""])
			elif r.error.pending:
				_say("The purchase is not finished (%s): press \"Finish purchase\" (it is charged at most once)." % r.error.code)
			else:
				_fail("Purchase", r)
			return
	_say("Nothing to buy.")


func _on_finish() -> void:
	var refused := []
	var r = await SplatterVault.store.resume_pending(func(_change, error): refused.append(error.code))
	if not r.ok:
		_fail("Finish", r)
		return
	_say("Finished %d purchase(s)%s." % [r.data.size(), (", refused: " + ", ".join(PackedStringArray(refused))) if refused.size() > 0 else ""])
	var left = await SplatterVault.store.get_pending()
	if left.ok and left.data.size() > 0:
		_say("%d still not finished: try again later." % left.data.size())


func _on_items() -> void:
	var r = await SplatterVault.store.get_mine()
	if not r.ok:
		_fail("Items", r)
		return
	for balance in r.data.balances:
		_say("%s: %d" % [balance.currency, int(balance.amount)])
	for item in r.data.items:
		_say("%s x%d" % [item.sku, int(item.quantity)])


func _on_sign_out() -> void:
	await SplatterVault.auth.sign_out()
	_say("Signed out (the guest stays on this device).")


func _on_signed_in(result: Dictionary) -> void:
	_say("Signed in with %s as %s%s." % [result.method, result.player.id, " (new player)" if result.new_player else ""])


func _on_sign_in_required(info: Dictionary) -> void:
	_say("Please sign in again (%s)." % info.reason)


func _fail(what: String, r) -> void:
	_say("%s failed: %s (%s)" % [what, r.error.code if not r.error.code.is_empty() else str(r.error.status), r.error.message])


func _say(line: String) -> void:
	print(line)
	if _log != null:
		_log.text += line + "\n"
