extends "res://test/support/test_case.gd"
## The store: catalog ETag cache, purchase answers (new, replayed, price changed), history paging.


func test_catalog_etag_cache() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	var catalog := {"settings": {"playerPurchases": true, "playerConsume": true}, "currencies": [{"code": "COINS", "name": "Coins", "cap": 1000000}], "items": [{"sku": "potion_small", "prices": [{"currency": "COINS", "amount": 20}], "purchasable": true}]}
	t.on("GET /store/catalog", 200, catalog, {"ETag": "W/\"1a-abc\""})
	t.on("GET /store/catalog", 304)
	var r: SVResult = await c.store.get_catalog()
	if not check_ok(r, "catalog"):
		return
	check_eq(r.data["items"][0]["prices"][0]["amount"], 20, "prices are ints")
	r = await c.store.get_catalog()
	if not check(r.ok and r.not_modified, "304: the kept copy"):
		return
	check_eq(r.data["items"][0]["sku"], "potion_small", "kept data")
	var sent: Array = t.sent("GET /store/catalog")
	if check_eq(sent.size(), 2, "two requests"):
		check_eq(FakeTransport.header(sent[1], "If-None-Match"), "W/\"1a-abc\"", "If-None-Match")
	done()


func test_catalog_cache_is_per_player() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"], "p-1")
	t.on("GET /store/catalog", 200, {"settings": {}, "currencies": [], "items": []}, {"ETag": "W/\"p1\""})
	await c.store.get_catalog()
	# Another player signs in WITHOUT a sign-out (signed_out would clear the whole cache and hide the per-player key).
	await sign_in_email(c, t, f["clock"], "p-2")
	check_eq(c.auth.get_player_id(), "p-2", "p-2 signed in over p-1")
	await c.store.get_catalog()
	# Back to p-1 (a guest sign-in again): p-1's kept ETag is still there and is sent.
	var again: SVResult = await c.auth.sign_in_with_device()
	check_ok(again, "p-1 again")
	await c.store.get_catalog()
	var sent: Array = t.sent("GET /store/catalog")
	if check_eq(sent.size(), 3, "three requests"):
		check_eq(FakeTransport.header(sent[1], "If-None-Match"), "", "another player's ETag is not sent")
		check_eq(FakeTransport.header(sent[2], "If-None-Match"), "W/\"p1\"", "the player's own ETag is")
	done()


func test_purchase_answers() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	var txn := {"txn": {"id": "t-1", "kind": "purchase", "createdAt": "2026-11-15T00:00:00.000Z"}, "changes": [{"currency": "COINS", "delta": -40, "after": 960}], "balances": [{"currency": "COINS", "amount": 960}], "items": [], "shortfall": [], "replayed": false}
	t.on("POST /store/me/purchases", 201, txn)
	var r: SVResult = await c.store.purchase("potion_small", "COINS", 20, 2, "key-1")
	if not check_ok(r, "new purchase"):
		return
	check_eq(r.status, 201, "201 for a new change")
	check(r.data["replayed"] == false, "not replayed")
	check_eq(r.data["balances"][0]["amount"], 960, "balance after")
	t.clear()
	var replay := txn.duplicate(true)
	replay["replayed"] = true
	t.on("POST /store/me/purchases", 200, replay)
	r = await c.store.purchase("potion_small", "COINS", 20, 2, "key-1")
	if not check_ok(r, "a replay is a success"):
		return
	check_eq(r.status, 200, "200 for a replay")
	check(r.data["replayed"] == true, "replayed")
	t.clear()
	t.on("POST /store/me/purchases", 409, {"error": "price_changed", "message": "The price changed. Refresh the catalog and try again."})
	r = await c.store.purchase("sword_basic", "COINS", 1)
	check_error(r, "price_changed", 409, "price mismatch")
	check_eq(t.count("POST /store/me/purchases"), 1, "not repeated")
	var pending: SVResult = await c.store.get_pending()
	check_eq(data_size(pending), 0, "nothing pending")
	done()


func test_history_pages() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	t.on("GET /store/me/history", 200, {"txns": [{"id": "t-2"}], "next": "0b7a5c1e-0000-4000-8000-000000000002"})
	t.on("GET /store/me/history", 200, {"txns": [{"id": "t-1"}], "next": null})
	var r: SVResult = await c.store.get_history()
	if not check_ok(r, "first page"):
		return
	var next_page: String = str(r.data["next"])
	r = await c.store.get_history(next_page)
	if not check_ok(r, "second page"):
		return
	check(r.data["next"] == null, "the end")
	var sent: Array = t.sent("GET /store/me/history")
	if check_eq(sent.size(), 2, "two pages"):
		check_eq(sent[0]["path"], "/store/me/history", "no cursor first")
		check_eq(sent[1]["path"], "/store/me/history?before=0b7a5c1e-0000-4000-8000-000000000002", "the cursor")
	done()


func test_catalog_works_without_an_etag() -> void:
	var f := fakes()
	var t = f["transport"]
	var c = make_client(f)
	await sign_in_guest(c, t, f["clock"])
	# The catalog's ETag is the API framework's, not part of the API description: without one, plain 200s.
	t.on("GET /store/catalog", 200, {"settings": {}, "currencies": [], "items": [{"sku": "a"}]})
	var r: SVResult = await c.store.get_catalog()
	check(r.ok and not r.not_modified and r.etag.is_empty(), "first read")
	r = await c.store.get_catalog()
	check(r.ok and not r.not_modified, "second read is a full answer")
	var sent: Array = t.sent("GET /store/catalog")
	if check_eq(sent.size(), 2, "two requests"):
		check_eq(FakeTransport.header(sent[1], "If-None-Match"), "", "no If-None-Match without an ETag")
	done()
