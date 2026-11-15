class_name SplatterVaultHttpTransport
extends "transport.gd"
## The default transport: one [HTTPRequest] node per request, added under [member host] (the SplatterVault node)
## and freed when it answers. [HTTPRequest] needs the node in the scene tree; the SplatterVault autoload is.

## The node the [HTTPRequest] nodes are added under. Set by [code]configure()[/code].
var host: Node = null
## [member HTTPRequest.use_threads] for every request.
var use_threads: bool = false
## [member HTTPRequest.max_redirects] for every request: 0, never follow a redirect (the Authorization header must
## not travel to another origin). Not meant to be changed.
var max_redirects: int = 0


func send(request: Dictionary) -> Dictionary:
	if host == null or not is_instance_valid(host) or not host.is_inside_tree():
		push_warning("SplatterVault: the SplatterVault node is not in the scene tree; nothing was sent.")
		return _failure("network")
	var http := HTTPRequest.new()
	http.timeout = float(request.get("timeout", 30.0))
	http.use_threads = use_threads
	# Never follow a redirect: the Authorization header must not travel to another origin.
	http.max_redirects = max_redirects
	host.add_child(http)
	var headers := PackedStringArray()
	var source: Dictionary = request.get("headers", {})
	for name in source:
		headers.append("%s: %s" % [str(name), str(source[name])])
	var started := http.request(str(request.get("url", "")), headers, _method(str(request.get("method", "GET"))), str(request.get("body", "")))
	if started != OK:
		http.queue_free()
		return _failure("network")
	var answer: Array = await http.request_completed
	http.queue_free()
	return response_from(int(answer[0]), int(answer[1]), answer[2], answer[3])


## The response Dictionary for what [signal HTTPRequest.request_completed] answered. A redirect HTTPRequest stopped
## at (max_redirects 0) is failure "redirect" with its 3xx status: never followed, never retried.
static func response_from(result: int, code: int, raw_headers: PackedStringArray, body: PackedByteArray) -> Dictionary:
	if result == HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED:
		return {"status": code if code >= 300 and code < 400 else 0, "headers": {}, "body": "", "failure": "redirect"}
	if result != HTTPRequest.RESULT_SUCCESS:
		return _failure("timeout" if result == HTTPRequest.RESULT_TIMEOUT else "network")
	return {
		"status": code,
		"headers": parse_headers(raw_headers),
		"body": body.get_string_from_utf8(),
		"failure": "",
	}


## "Name: value" lines as a Dictionary with lower-case names (repeated names joined with ", ").
static func parse_headers(lines: PackedStringArray) -> Dictionary:
	var out := {}
	for line in lines:
		var colon: int = line.find(":")
		if colon <= 0:
			continue
		var name: String = line.left(colon).strip_edges().to_lower()
		var value: String = line.substr(colon + 1).strip_edges()
		if out.has(name):
			out[name] = str(out[name]) + ", " + value
		else:
			out[name] = value
	return out


static func _method(name: String) -> HTTPClient.Method:
	match name.to_upper():
		"POST":
			return HTTPClient.METHOD_POST
		"PUT":
			return HTTPClient.METHOD_PUT
		"PATCH":
			return HTTPClient.METHOD_PATCH
		"DELETE":
			return HTTPClient.METHOD_DELETE
		"HEAD":
			return HTTPClient.METHOD_HEAD
	return HTTPClient.METHOD_GET


static func _failure(kind: String) -> Dictionary:
	return {"status": 0, "headers": {}, "body": "", "failure": kind}
