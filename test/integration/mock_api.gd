extends RefCounted
## The integration tests' settings (environment variables) and the mock's test controls (/__mock/*).
##   SV_MOCK_URL      the mock's root, default http://127.0.0.1:8787 (the API is <root>/rest)
##   SV_MOCK_GAME_ID  default 4242; SV_MOCK_EMAIL_CODE default 12345678
##   SV_MOCK_PRIVATE  1 when nobody else uses this mock: the run resets it and checks exact counts of injected faults

const HttpTransport = preload("res://addons/splattervault/core/http_transport.gd")

var root_url: String = "http://127.0.0.1:8787"
var base_url: String = "http://127.0.0.1:8787/rest"
var game_id: int = 4242
var email_code: String = "12345678"
var private_mock: bool = false

var _transport = null


func _init(host: Node) -> void:
	var url := OS.get_environment("SV_MOCK_URL").strip_edges()
	if not url.is_empty():
		while url.ends_with("/"):
			url = url.left(url.length() - 1)
		root_url = url
	base_url = root_url + "/rest"
	if OS.get_environment("SV_MOCK_GAME_ID").is_valid_int():
		game_id = OS.get_environment("SV_MOCK_GAME_ID").to_int()
	if not OS.get_environment("SV_MOCK_EMAIL_CODE").is_empty():
		email_code = OS.get_environment("SV_MOCK_EMAIL_CODE")
	private_mock = OS.get_environment("SV_MOCK_PRIVATE") == "1"
	_transport = HttpTransport.new()
	_transport.host = host


## Calls a control; answers { status, json } (json null when the body is not JSON).
func control(method: String, path: String, body: Variant = null) -> Dictionary:
	var request := {
		"method": method,
		"url": root_url + path,
		"headers": {"Accept": "application/json", "Content-Type": "application/json"},
		"body": JSON.stringify(body) if body != null else "",
		"timeout": 10.0,
	}
	var response: Dictionary = await _transport.send(request)
	var text := str(response.get("body", ""))
	return {"status": int(response.get("status", 0)), "json": JSON.parse_string(text) if not text.is_empty() else null}


## True when the mock answers its health check.
func healthy() -> bool:
	var r: Dictionary = await control("GET", "/__mock/health")
	return int(r["status"]) == 200 and typeof(r["json"]) == TYPE_DICTIONARY and r["json"].get("ok") == true


## Adds a fault (see the mock's README): { match, method?, status?, error?, retryAfter?, drop?, after?, tokenExpired?,
## times? }. Answers its id, or -1.
func fault(spec: Dictionary) -> int:
	var r: Dictionary = await control("POST", "/__mock/fault", spec)
	if int(r["status"]) != 200 or typeof(r["json"]) != TYPE_DICTIONARY:
		return -1
	return int(r["json"]["fault"]["id"])


## True while the fault [param id] is still waiting to be used.
func fault_pending(id: int) -> bool:
	var r: Dictionary = await control("GET", "/__mock/faults")
	if typeof(r["json"]) != TYPE_DICTIONARY:
		return false
	for f in r["json"].get("faults", []):
		if int(f.get("id", -1)) == id:
			return true
	return false


## Removes the fault [param id] if it is still there (other faults stay).
func clear_fault(id: int) -> void:
	if await fault_pending(id) and private_mock:
		await control("DELETE", "/__mock/faults")
