extends "res://addons/splattervault/core/transport.gd"
## The real HTTP transport, recording what the SDK sent and what came back (never a token: only a short hash of the
## Authorization header, to tell tokens apart).

const HttpTransport = preload("res://addons/splattervault/core/http_transport.gd")

## Every exchange: { route ("METHOD /path" below the base URL, no query), path, status, failure, idempotency_key,
## if_none_match, auth_hash, ms }.
var sent: Array = []

var _inner = null
var _base: String = ""


func _init(host: Node, base_url: String) -> void:
	_inner = HttpTransport.new()
	_inner.host = host
	_base = base_url


func send(request: Dictionary) -> Dictionary:
	var started := Time.get_ticks_msec()
	var response: Dictionary = await _inner.send(request)
	var url := str(request.get("url", ""))
	var path := url.substr(_base.length()) if url.begins_with(_base) else url
	var q := path.find("?")
	var headers: Dictionary = request.get("headers", {})
	var auth := str(headers.get("Authorization", ""))
	sent.append({
		"route": str(request.get("method", "")) + " " + (path if q < 0 else path.left(q)),
		"path": path,
		"status": int(response.get("status", 0)),
		"failure": str(response.get("failure", "")),
		"idempotency_key": str(headers.get("Idempotency-Key", "")),
		"if_none_match": str(headers.get("If-None-Match", "")),
		"auth_hash": auth.sha256_text().left(12) if not auth.is_empty() else "",
		"ms": Time.get_ticks_msec() - started,
	})
	return response


## A position in [member sent] (to look only at what came after).
func mark() -> int:
	return sent.size()


## The exchanges after [param from] (a mark), of [param route] when given.
func since(from: int, route: String = "") -> Array:
	var out := []
	for i in range(from, sent.size()):
		var e: Dictionary = sent[i]
		if route.is_empty() or str(e["route"]) == route:
			out.append(e)
	return out


## The routes after [param from], in order (for messages).
func routes_since(from: int) -> String:
	var parts := PackedStringArray()
	for e in since(from):
		parts.append("%s %d" % [str(e["route"]), int(e["status"])])
	return ", ".join(parts)
