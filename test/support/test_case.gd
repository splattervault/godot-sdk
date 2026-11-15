extends RefCounted
## Base of every test script. Test functions are named test_* and may be coroutines. Checks record a failure and
## carry on (GDScript has no exceptions); use [code]if not check(...): return[/code] where a test cannot go on.

const Client = preload("res://addons/splattervault/splattervault.gd")
const SVError = preload("res://addons/splattervault/core/error.gd")
const SVResult = preload("res://addons/splattervault/core/result.gd")
const RetryPolicy = preload("res://addons/splattervault/core/retry_policy.gd")
const MemoryStorage = preload("res://addons/splattervault/core/storage.gd")
const FileStorage = preload("res://addons/splattervault/core/file_storage.gd")
const Pipeline = preload("res://addons/splattervault/core/pipeline.gd")
const HttpTransport = preload("res://addons/splattervault/core/http_transport.gd")
const Util = preload("res://addons/splattervault/core/util.gd")
const FakeTransport = preload("fake_transport.gd")
const FakeClock = preload("fake_clock.gd")
const FakeStorage = preload("fake_storage.gd")
const Jwt = preload("jwt.gd")

const GAME_ID := 42

## Set by the runner.
var tree: SceneTree
## Failures of the running test.
var failures: Array = []
## Set by done(), the last line of every test: a test that a script error stopped midway never reaches it, and the
## runner counts it as failed.
var finished: bool = false

var _clients: Array = []


## Runs before every test (override; may await).
func before_each() -> void:
	pass


## Runs after every test (override; may await). The base frees the clients made with make_client().
func after_each() -> void:
	for c in _clients:
		if is_instance_valid(c):
			c.queue_free()
	_clients.clear()


## A SplatterVault node in the tree, configured for game 42 with [param options] (transport, clock, storage, ...).
func make_client(options: Dictionary = {}, game_id: int = GAME_ID, game_key: String = ""):
	var c: Client = Client.new()
	tree.root.add_child(c)
	_clients.append(c)
	var err: int = c.configure(game_id, game_key, options)
	check(err == OK, "configure() answered %d" % err)
	return c


## A fake API, clock, memory storage and no-jitter retry policy, ready for make_client().
func fakes() -> Dictionary:
	var policy := RetryPolicy.new()
	policy.jitter = 0.0
	var transport := FakeTransport.new()
	return {
		"base_url": FakeTransport.BASE,
		"transport": transport,
		"clock": FakeClock.new(),
		"storage": FakeStorage.new(),
		"retry_policy": policy,
		"logger": Callable(self, "_quiet_log"),
	}


## A sign-in answer as the API sends it (token issued now on [param clock], lasting [param ttl] seconds).
func sign_in_body(player_id: String, clock, method: String, ttl: float = 3600.0, extra: Dictionary = {}) -> Dictionary:
	var iat: float = clock.now()
	var body := {
		"token": Jwt.player_token(player_id, iat, ttl, method),
		"expiresAt": Util.iso8601(iat + ttl),
		"player": {"id": player_id, "displayName": null, "createdAt": "2026-11-15T00:00:00.000Z", "newPlayer": false},
		"identities": [{"provider": method, "linkedAt": "2026-11-15T00:00:00.000Z"}],
	}
	body.merge(extra, true)
	return body


## A profile answer (GET /player-auth/me).
func profile_body(player_id: String, providers: Array = ["device"]) -> Dictionary:
	var identities := []
	for p in providers:
		identities.append({"provider": p, "linkedAt": "2026-11-15T00:00:00.000Z"})
	return {
		"player": {"id": player_id, "displayName": "P", "createdAt": "2026-11-15T00:00:00.000Z", "lastSignedInAt": null},
		"game": {"gameKey": "gk"},
		"identities": identities,
	}


## Signs a new guest in on [param c] against the fake API (POST /player-auth/device/new).
func sign_in_guest(c, transport, clock, player_id: String = "p-guest", ttl: float = 3600.0, secret: String = "svpd1_guest-secret"):
	transport.on("POST /player-auth/device/new", 200, sign_in_body(player_id, clock, "device", ttl, {"deviceSecret": secret}))
	transport.on("POST /player-auth/device", 200, sign_in_body(player_id, clock, "device", ttl))
	var r: SVResult = await c.auth.sign_in_as_guest()
	check_ok(r, "guest sign-in")
	return r


## Signs an email player in on [param c] (POST /player-auth/email/password), with a refresh token.
func sign_in_email(c, transport, clock, player_id: String = "p-email", ttl: float = 3600.0, refresh_token: String = "svpr1_refresh-1"):
	var extra := {"refreshToken": refresh_token, "refreshExpiresAt": Util.iso8601(float(clock.now()) + 2592000.0)}
	transport.on("POST /player-auth/email/password", 200, sign_in_body(player_id, clock, "email", ttl, extra))
	var r: SVResult = await c.auth.sign_in_with_password("a@example.com", "correct horse")
	check_ok(r, "email sign-in")
	return r


## Waits until [param done] (Callable -> bool) is true, at most [param frames] process frames.
func wait_until(done: Callable, frames: int = 600) -> bool:
	for _i in frames:
		if done.call():
			return true
		await tree.process_frame
	return bool(done.call())


## The end-of-test marker: the last statement of every test_* function (test/lint.mjs checks it).
func done() -> void:
	finished = true


## The size of a successful result's Array or Dictionary data; -1 (and a recorded failure) when the call failed,
## so a failed call never reads its null data.
func data_size(r, what: String = "result") -> int:
	if r == null or not r.ok:
		failures.append("%s: the call failed (%s)" % [what, str(r.error) if r != null else "no result"])
		return -1
	if typeof(r.data) != TYPE_ARRAY and typeof(r.data) != TYPE_DICTIONARY:
		failures.append("%s: data is not a list" % what)
		return -1
	return r.data.size()


func check(condition: bool, what: String) -> bool:
	if not condition:
		failures.append(what)
	return condition


func check_eq(actual: Variant, expected: Variant, what: String) -> bool:
	var same := false
	var ta := typeof(actual)
	var te := typeof(expected)
	var numbers := (ta == TYPE_INT or ta == TYPE_FLOAT) and (te == TYPE_INT or te == TYPE_FLOAT)
	var strings := (ta == TYPE_STRING or ta == TYPE_STRING_NAME) and (te == TYPE_STRING or te == TYPE_STRING_NAME)
	if numbers:
		same = float(actual) == float(expected)
	elif strings:
		same = str(actual) == str(expected)
	elif ta == te:
		same = actual == expected
	if not same:
		failures.append("%s: expected %s, got %s" % [what, _show(expected), _show(actual)])
	return same


## The result is ok (else records its error).
func check_ok(r: SVResult, what: String) -> bool:
	if r == null:
		failures.append(what + ": no result")
		return false
	if not r.ok:
		failures.append("%s: failed with %s" % [what, str(r.error)])
	return r.ok


## The result failed with [param code] (and [param status] when >= 0).
func check_error(r: SVResult, code: String, status: int, what: String) -> bool:
	if r == null or r.ok:
		failures.append("%s: expected error %s, got success" % [what, code])
		return false
	var ok := r.error.code == code and (status < 0 or r.error.status == status)
	if not ok:
		failures.append("%s: expected %s (%d), got %s (%d) %s" % [what, code, status, r.error.code, r.error.status, r.error.message])
	return ok


static func _show(v: Variant) -> String:
	if typeof(v) == TYPE_STRING:
		return "\"" + str(v) + "\""
	return str(v)


func _quiet_log(_level: String, _message: String) -> void:
	pass
