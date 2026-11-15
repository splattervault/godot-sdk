extends "res://test/support/test_case.gd"
## What goes on the wire: URLs, methods, headers, bodies and game fields; configure() checks. Never an API key.


func test_build_request_headers_and_body() -> void:
	var p := Pipeline.new()
	p.base_url = "https://api.test/rest"
	p.timeout = 30.0
	var get_req := p.build_request({"method": "GET", "path": "/store/me", "headers": {"x-api-key": "sv_org_nope", "X-Api-Key": "again"}}, "tok")
	check_eq(get_req["url"], "https://api.test/rest/store/me", "url")
	check_eq(get_req["method"], "GET", "method")
	check_eq(get_req["body"], "", "no body")
	var headers: Dictionary = get_req["headers"]
	check_eq(headers.get("Accept"), "application/json", "Accept")
	check(not headers.has("Content-Type"), "no Content-Type without a body")
	check(headers.get("Authorization") == "Bearer tok", "the bearer")
	for k in headers:
		check(str(k).to_lower() != "x-api-key", "never an X-API-Key")
	check_eq(get_req["timeout"], 30.0, "default timeout")
	var post := p.build_request({"method": "POST", "path": "/x", "body": {"b": 2, "a": 1}, "timeout": 8.0}, "")
	check_eq(post["body"], "{\"a\":1,\"b\":2}", "JSON body, keys sorted")
	var post_headers: Dictionary = post["headers"]
	check_eq(post_headers.get("Content-Type"), "application/json", "Content-Type with a body")
	check(not post_headers.has("Authorization"), "no Authorization without a token")
	check_eq(post["timeout"], 8.0, "the call's timeout")
	var exact := p.build_request({"method": "POST", "path": "/x", "body_text": "{\"z\":1,  \"a\":2}"}, "")
	check_eq(exact["body"], "{\"z\":1,  \"a\":2}", "body_text is sent exactly")
	done()


func test_guest_and_device_bodies_name_the_game() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock, "p-1")
	var created: Array = t.sent("POST /player-auth/device/new")
	check_eq(created.size(), 1, "one guest made")
	if created.size() == 1:
		check_eq(created[0]["json"].get("gameId"), 42, "gameId")
		check(not created[0]["json"].has("gameKey"), "no gameKey")
		check_eq(FakeTransport.header(created[0], "Authorization"), "", "no credential on a sign-in")
	var again: SVResult = await c.auth.sign_in_with_device()
	check_ok(again, "device sign-in")
	var device: Array = t.sent("POST /player-auth/device")
	check_eq(device.size(), 1, "device sign-in sent")
	if device.size() == 1:
		check(device[0]["json"].get("deviceSecret") == "svpd1_guest-secret", "the stored secret is sent")
	done()


func test_game_key_is_sent_when_configured() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f, 0, "org_Game_1")
	await sign_in_guest(c, t, clock, "p-1")
	var created: Array = t.sent("POST /player-auth/device/new")
	if check_eq(created.size(), 1, "guest made"):
		check_eq(created[0]["json"].get("gameKey"), "org_Game_1", "gameKey")
		check(not created[0]["json"].has("gameId"), "no gameId")
	done()


func test_platform_proofs() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on("POST /player-auth/meta", 200, sign_in_body("p-meta", clock, "meta"))
	var r: SVResult = await c.auth.sign_in_with_meta("1234567890", "nonce-1", "app-9")
	check_ok(r, "meta sign-in")
	var meta: Array = t.sent("POST /player-auth/meta")
	if check_eq(meta.size(), 1, "meta sent"):
		var body: Dictionary = meta[0]["json"]
		check_eq(body.get("userId"), "1234567890", "userId as a string")
		check_eq(body.get("appId"), "app-9", "appId")
		check_eq(body.get("gameId"), 42, "gameId")
		check(body.get("nonce") == "nonce-1", "nonce")
	check_eq(c.auth.get_method(), "meta", "method")
	t.clear()
	r = await c.auth.sign_in_with_meta("12ab", "nonce")
	check_error(r, SVError.INVALID_ARGUMENT, 0, "a Meta id is digits")
	r = await c.auth.sign_in_with_meta("123", "")
	check_error(r, SVError.INVALID_ARGUMENT, 0, "a nonce is required")
	r = await c.auth.sign_in_with_steam("xyz")
	check_error(r, SVError.INVALID_ARGUMENT, 0, "a Steam ticket is hex")
	check_eq(t.requests.size(), 0, "nothing sent for bad proofs")
	t.on("POST /player-auth/steam", 200, sign_in_body("p-steam", clock, "steam"))
	r = await c.auth.sign_in_with_steam(c.auth.ticket_to_hex(PackedByteArray([0x14, 0x00, 0xab])))
	check_ok(r, "steam sign-in")
	var steam: Array = t.sent("POST /player-auth/steam")
	if check_eq(steam.size(), 1, "steam sent"):
		check(steam[0]["json"].get("ticket") == "1400ab", "the hex ticket")
	check_eq(c.auth.meta_user_id(1234567890123456), "1234567890123456", "a Meta id")
	check_eq(c.auth.meta_user_id(-1), "18446744073709551615", "a Meta id above 2^63 (negative in Godot)")
	check_eq(c.auth.ticket_to_hex([20, 0, 171, 255], 3), "1400ab", "ticket bytes from an Array, cut to its size")
	t.on("POST /player-auth/meta", 200, sign_in_body("p-meta", clock, "meta"))
	r = await c.auth.sign_in_with_meta(1234567890123456, "nonce-2")
	check_ok(r, "meta sign-in with the int id")
	var meta_int: Array = t.sent("POST /player-auth/meta")
	if check_eq(meta_int.size(), 1, "sent"):
		check_eq(meta_int[0]["json"].get("userId"), "1234567890123456", "the int id is sent as digits")
	for provider in ["xsolla", "playfab", "supabase"]:
		t.on("POST /player-auth/" + provider, 200, sign_in_body("p-" + provider, clock, provider))
	r = await c.auth.sign_in_with_xsolla("x-token")
	check_ok(r, "xsolla")
	r = await c.auth.sign_in_with_playfab("ticket")
	check_ok(r, "playfab")
	r = await c.auth.sign_in_with_supabase("access")
	check_ok(r, "supabase")
	var playfab: Array = t.sent("POST /player-auth/playfab")
	if check_eq(playfab.size(), 1, "playfab sent"):
		check(playfab[0]["json"].has("sessionTicket"), "playfab sends sessionTicket")
	done()


func test_purchase_and_consume_bodies() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	var txn := {"txn": {"id": "t"}, "changes": [], "balances": [], "items": [], "shortfall": [], "replayed": false}
	t.on("POST /store/me/purchases", 201, txn)
	t.on("POST /store/me/consume", 201, txn)
	var r: SVResult = await c.store.purchase("sword_basic", "COINS", 250, 1, "my-key-1")
	check_ok(r, "purchase")
	var sent: Array = t.sent("POST /store/me/purchases")
	if check_eq(sent.size(), 1, "purchase sent"):
		check_eq(sent[0]["json"], {"sku": "sword_basic", "currency": "COINS", "quantity": 1.0, "expectedPrice": 250.0}, "purchase body")
		check_eq(FakeTransport.header(sent[0], "Idempotency-Key"), "my-key-1", "the caller's key")
		check(FakeTransport.header(sent[0], "Authorization").begins_with("Bearer "), "the player token")
	r = await c.store.consume_instance("0b7a5c1e-0000-4000-8000-000000000001")
	check_ok(r, "consume instance")
	r = await c.store.consume_sku("potion_small", 2)
	check_ok(r, "consume sku")
	var consumes: Array = t.sent("POST /store/me/consume")
	if check_eq(consumes.size(), 2, "two consumes"):
		check_eq(consumes[0]["json"], {"instanceId": "0b7a5c1e-0000-4000-8000-000000000001"}, "instance body")
		check_eq(consumes[1]["json"], {"sku": "potion_small", "quantity": 2.0}, "sku body")
		check(FakeTransport.header(consumes[0], "Idempotency-Key") != FakeTransport.header(consumes[1], "Idempotency-Key"), "a new key per change")
	r = await c.store.purchase("sword_basic", "COINS", 250, 0)
	check_error(r, SVError.INVALID_ARGUMENT, 0, "quantity 0")
	r = await c.store.purchase("sword_basic", "COINS", -1)
	check_error(r, SVError.INVALID_ARGUMENT, 0, "negative price")
	r = await c.store.purchase("sword_basic", "COINS", 250, 1, "bad key with spaces")
	check_error(r, SVError.INVALID_ARGUMENT, 0, "an Idempotency-Key is visible ASCII")
	done()


func test_player_data_queries() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	t.on("GET /player-data/me", 200, {"data": {"player": {}}})
	var r: SVResult = await c.player_data.get_mine(["settings", "a:b", "settings"], true, ["player"])
	check_ok(r, "get_mine")
	var sent: Array = t.sent("GET /player-data/me")
	if check_eq(sent.size(), 1, "sent"):
		check_eq(sent[0]["path"], "/player-data/me?stores=player&keys=settings,a%3Ab&keysOnly=true", "query")
	r = await c.player_data.get_mine(["bad key"])
	check_error(r, SVError.INVALID_ARGUMENT, 0, "a bad key is refused")
	r = await c.player_data.get_mine([], false, ["public"])
	check_error(r, SVError.INVALID_ARGUMENT, 0, "players read only player and readonly")
	t.on("GET /player-data/games/42/public", 200, {"data": {}})
	r = await c.player_data.get_public()
	check_ok(r, "get_public")
	var pub: Array = t.sent("GET /player-data/games/42/public")
	if check_eq(pub.size(), 1, "public sent"):
		check_eq(FakeTransport.header(pub[0], "Authorization"), "", "public data needs no credential")
	t.on("PATCH /player-data/me", 200, {"results": []})
	r = await c.player_data.write(c.player_data.ops().set_key("settings", {"fov": 90}, 3).delete_key("tmp").inc("coins", 5, "", 0, 100))
	check_ok(r, "write")
	var patch: Array = t.sent("PATCH /player-data/me")
	if check_eq(patch.size(), 1, "patch sent"):
		var ops: Array = patch[0]["json"]["ops"]
		check_eq(ops.size(), 3, "three ops")
		if ops.size() == 3:
			check_eq(ops[0], {"op": "set", "store": "player", "key": "settings", "value": {"fov": 90.0}, "ifVersion": 3.0}, "set op")
			check_eq(ops[1], {"op": "delete", "store": "player", "key": "tmp"}, "delete op")
			check_eq(ops[2], {"op": "inc", "store": "player", "key": "coins", "by": 5.0, "min": 0.0, "max": 100.0}, "inc op")
	done()


func test_no_request_ever_carries_an_api_key() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_guest(c, t, clock)
	t.on("GET /player-auth/me", 200, profile_body("p-guest"))
	t.on("GET /store/catalog", 200, {"settings": {}, "currencies": [], "items": []})
	await c.auth.get_me()
	await c.store.get_catalog()
	await c.player_data.get_public()
	for request in t.requests:
		var headers: Dictionary = request["headers"]
		for k in headers:
			check(str(k).to_lower() != "x-api-key", "no X-API-Key on " + str(request["route"]))
		check(not str(request["route"]).contains("/studio"), "never a studio (server) route")
	done()


func test_configure_checks() -> void:
	var c: Client = Client.new()
	tree.root.add_child(c)
	_clients.append(c)
	check_eq(c.configure(0, ""), ERR_INVALID_PARAMETER, "no game")
	check_eq(c.configure(42, "org_x"), ERR_INVALID_PARAMETER, "both id and key")
	check_eq(c.configure(-1, ""), ERR_INVALID_PARAMETER, "negative id")
	check_eq(c.configure(42, "", {"base_url": "http://example.com/rest"}), ERR_INVALID_PARAMETER, "plain http off localhost")
	check_eq(c.configure(42, "", {"base_url": "ftp://example.com"}), ERR_INVALID_PARAMETER, "not http(s)")
	check(not c.is_configured(), "still not configured")
	check_eq(c.configure(42, "", {"base_url": "http://127.0.0.1:8787/rest/", "storage": MemoryStorage.new()}), OK, "localhost http")
	check_eq(c.get_base_url(), "http://127.0.0.1:8787/rest", "trailing slash trimmed")
	check_eq(c.configure(42, "", {"base_url": "http://example.com/rest", "allow_insecure_http": true, "storage": MemoryStorage.new()}), ERR_INVALID_PARAMETER, "the old option name is refused")
	check_eq(c.configure(42, "", {"base_url": "http://example.com/rest", "allow_insecure_http_dev_only": true, "storage": MemoryStorage.new()}), OK, "plain http elsewhere only with the dev-only opt-in")
	check_eq(c.configure(42, "", {"base_url": "http://[::1]:8787/rest", "storage": MemoryStorage.new()}), OK, "::1 is loopback")
	check_eq(c.configure(42, "", {"base_url": "http://localhost:8787/rest", "storage": MemoryStorage.new()}), OK, "localhost is loopback")
	check_eq(c.configure(42, "", {"base_url": "http://127.0.0.1.example.com/rest", "storage": MemoryStorage.new()}), ERR_INVALID_PARAMETER, "a name that only starts like an address is not loopback")
	check_eq(Client.default_storage_namespace("https://SplatterVault.com:443/rest/", 42, ""), "https://splattervault.com|id:42", "namespace drops the default port and path")
	check_eq(Client.default_storage_namespace("http://127.0.0.1:8787/rest", 0, "org_k"), "http://127.0.0.1:8787|key:org_k", "namespace keeps other ports")
	done()


func test_configure_refuses_bad_numbers_and_options() -> void:
	var c: Client = Client.new()
	tree.root.add_child(c)
	_clients.append(c)
	var base := {"storage": MemoryStorage.new()}
	var bad := [
		{"request_timeout": NAN}, {"request_timeout": INF}, {"request_timeout": 0}, {"request_timeout": -1.0},
		{"request_timeout": 3000000.0}, {"request_timeout": "30"},
		{"refresh_timeout": 0.0}, {"refresh_timeout": 11.0}, {"refresh_timeout": NAN},
		{"renew_before_expiry": -1.0}, {"renew_before_expiry": 3601.0}, {"renew_before_expiry": INF},
		{"logger": "print"}, {"storage": "user://x"}, {"base_url": 42}, {"no_such_option": true},
		{"allow_insecure_http_dev_only": "yes"},
	]
	for options in bad:
		var o: Dictionary = base.duplicate()
		o.merge(options, true)
		check_eq(c.configure(42, "", o), ERR_INVALID_PARAMETER, "refused: %s" % str(options))
	var policy := RetryPolicy.new()
	for change in [["max_attempts", 0], ["base_delay", NAN], ["max_backoff", -1.0], ["max_retry_after", INF], ["jitter", 1.5]]:
		var p := RetryPolicy.new()
		p.set(str(change[0]), change[1])
		var o: Dictionary = base.duplicate()
		o["retry_policy"] = p
		check_eq(c.configure(42, "", o), ERR_INVALID_PARAMETER, "refused retry_policy.%s = %s" % [str(change[0]), str(change[1])])
	var good: Dictionary = base.duplicate()
	good.merge({"request_timeout": 15, "refresh_timeout": 10.0, "renew_before_expiry": 0, "retry_policy": policy}, true)
	check_eq(c.configure(42, "", good), OK, "in range")
	check(policy.validate().is_empty(), "the default policy is valid")
	done()


func test_configure_again_with_the_same_setup_keeps_the_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	await sign_in_email(c, t, clock, "p-e", 3600.0, "svpr1_first")
	# A refresh in flight while the game calls configure() again with the same game, API and storage.
	t.frames = 3
	t.on("POST /player-auth/refresh", 200, sign_in_body("p-e", clock, "email", 3600.0, {"refreshToken": "svpr1_second", "refreshExpiresAt": "2027-01-01T00:00:00Z"}))
	t.on("GET /player-auth/me", 200, profile_body("p-e", ["email"]))
	clock.advance(4000.0)
	var results := []
	var me := func(): results.append(await c.auth.get_me())
	me.call()
	var options: Dictionary = f.duplicate()
	options["request_timeout"] = 20.0
	check_eq(c.configure(GAME_ID, "", options), OK, "configure again")
	check(await wait_until(func(): return results.size() == 1), "answered")
	if results.size() == 1:
		check_ok(results[0], "the refresh answer was used, not dropped")
	check(c.auth.is_signed_in(), "still signed in")
	check(f["storage"].value_ending("refresh_token").contains("svpr1_second"), "the new refresh token is kept")
	check_eq(t.count("POST /player-auth/sign-out"), 0, "nothing was signed out")
	# Another game is a new setup: the player is forgotten in memory.
	var other: Dictionary = f.duplicate()
	check_eq(c.configure(43, "", other), OK, "another game")
	check(not c.auth.is_signed_in(), "signed out in memory")
	done()


func test_steam_tickets_as_bytes_or_hex_for_sign_in_and_link() -> void:
	var f := fakes()
	var t = f["transport"]
	var clock = f["clock"]
	var c = make_client(f)
	t.on("POST /player-auth/steam", 200, sign_in_body("p-s", clock, "steam"))
	var bytes := PackedByteArray([0x14, 0x00, 0xab, 0xcd, 0x99])
	var r: SVResult = await c.auth.sign_in_with_steam(bytes, "", 3)
	check_ok(r, "sign in with the ticket bytes, cut to the ticket size")
	r = await c.auth.sign_in_with_steam([20, 0, 171])
	check_ok(r, "sign in with an Array of byte values")
	r = await c.auth.sign_in_with_steam("1400AB", "480")
	check_ok(r, "sign in with hex and an app id")
	var sent: Array = t.sent("POST /player-auth/steam")
	if check_eq(sent.size(), 3, "three sign-ins"):
		check_eq(sent[0]["json"].get("ticket"), "1400ab", "bytes as hex")
		check_eq(sent[1]["json"].get("ticket"), "1400ab", "Array as hex")
		check_eq(sent[2]["json"].get("ticket"), "1400AB", "hex as given")
		check_eq(sent[2]["json"].get("appId"), "480", "app id")
	t.on("POST /player-auth/link/steam", 200, profile_body("p-s", ["steam", "device"]))
	r = await c.auth.link_steam(bytes, "", 3)
	check_ok(r, "link with the ticket bytes")
	r = await c.auth.link_steam("1400ab")
	check_ok(r, "link with hex")
	var links: Array = t.sent("POST /player-auth/link/steam")
	if check_eq(links.size(), 2, "two links"):
		check_eq(links[0]["json"].get("ticket"), "1400ab", "link: bytes as hex")
		check_eq(links[1]["json"].get("ticket"), "1400ab", "link: hex")
	var before: int = t.requests.size()
	for bad in ["", "not hex", PackedByteArray(), 42]:
		r = await c.auth.sign_in_with_steam(bad)
		check_error(r, SVError.INVALID_ARGUMENT, 0, "sign-in refuses %s" % str(bad))
		r = await c.auth.link_steam(bad)
		check_error(r, SVError.INVALID_ARGUMENT, 0, "link refuses %s" % str(bad))
	check_eq(t.requests.size(), before, "nothing sent for bad tickets")
	done()
