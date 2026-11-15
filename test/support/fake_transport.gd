extends "res://addons/splattervault/core/transport.gd"
## A scripted API for unit tests. Queue answers per route ("METHOD /path", the path below the base URL without its
## query); each request takes the next queued answer, and the last one keeps answering. Every request is recorded.
## An answer is [status, body (Dictionary/Array/String or null), headers], a transport failure ("network",
## "timeout"), or a Callable(request: Dictionary) -> answer.

const BASE := "https://api.test/rest"

## Every request sent: the transport request plus "route", "path" (below the base, query included) and "json"
## (the parsed body, or null).
var requests: Array = []
## When > 0, every answer waits this many process frames (so concurrent calls really overlap).
var frames: int = 0
## Frames to wait per route ("METHOD /path"), instead of [member frames].
var route_frames: Dictionary = {}

var _routes: Dictionary = {}


## Queues an answer for [param route].
func on(route: String, status: int, body: Variant = null, headers: Dictionary = {}) -> void:
	_queue(route, [status, body, headers])


## Queues a transport failure ("network" or "timeout") for [param route].
func fail(route: String, kind: String = "network") -> void:
	_queue(route, kind)


## Queues a Callable(request) -> answer for [param route].
func handle(route: String, handler: Callable) -> void:
	_queue(route, handler)


## Forgets queued answers and recorded requests.
func clear() -> void:
	_routes.clear()
	requests.clear()


## The recorded requests of [param route] ("METHOD /path").
func sent(route: String) -> Array:
	var out := []
	for r in requests:
		if str(r["route"]) == route:
			out.append(r)
	return out


## How many requests [param route] got.
func count(route: String) -> int:
	return sent(route).size()


## The header [param name] of a recorded request (any case), or "".
static func header(request: Dictionary, name: String) -> String:
	var headers: Dictionary = request.get("headers", {})
	for k in headers:
		if str(k).to_lower() == name.to_lower():
			return str(headers[k])
	return ""


func send(request: Dictionary) -> Dictionary:
	var url := str(request.get("url", ""))
	var path := url.substr(BASE.length()) if url.begins_with(BASE) else url
	var q := path.find("?")
	var route := str(request.get("method", "GET")) + " " + (path if q < 0 else path.left(q))
	var record := request.duplicate(true)
	record["route"] = route
	record["path"] = path
	var body_text := str(request.get("body", ""))
	record["json"] = JSON.parse_string(body_text) if not body_text.is_empty() else null
	requests.append(record)
	var wait_frames: int = int(route_frames.get(route, frames))
	for _i in wait_frames:
		await (Engine.get_main_loop() as SceneTree).process_frame
	var answer = _next(route)
	if typeof(answer) == TYPE_CALLABLE:
		var handler: Callable = answer
		answer = handler.call(record)
	if typeof(answer) == TYPE_STRING:
		return {"status": 0, "headers": {}, "body": "", "failure": str(answer)}
	if answer == null:
		return {"status": 404, "headers": {}, "body": JSON.stringify({"error": "not_found", "message": "No fake for " + route}), "failure": ""}
	var parts: Array = answer
	var out_headers := {}
	if parts.size() > 2:
		var given: Dictionary = parts[2]
		for k in given:
			out_headers[str(k).to_lower()] = str(given[k])
	var body = parts[1] if parts.size() > 1 else null
	var text := ""
	if typeof(body) == TYPE_STRING:
		text = str(body)
	elif body != null:
		text = JSON.stringify(body)
	return {"status": int(parts[0]), "headers": out_headers, "body": text, "failure": ""}


func _queue(route: String, answer: Variant) -> void:
	if not _routes.has(route):
		_routes[route] = []
	var queue: Array = _routes[route]
	queue.append(answer)


func _next(route: String) -> Variant:
	var queue: Array = _routes.get(route, [])
	if queue.is_empty():
		return null
	if queue.size() > 1:
		return queue.pop_front()
	return queue[0]
