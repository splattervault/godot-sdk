extends RefCounted
## Internal: sends calls (headers, body, timeout, error answers and the retry rules). Holds no credential: the
## caller passes the player token per call. Not part of the public API.
##
## A call is a Dictionary: [code]method[/code], [code]path[/code] (below the base URL, query included),
## [code]body[/code] (a value sent as JSON) or [code]body_text[/code] (exact JSON text, for resends),
## [code]safe[/code] (the SDK may repeat it), [code]proven_only[/code] (repeat it only after 408, 429 or 503: answers
## that prove nothing was applied), [code]retry_window[/code] (seconds since the first send after which it is not
## repeated), [code]allow_304[/code], [code]headers[/code], [code]timeout[/code] (seconds) and
## [code]expected_player[/code] (read by auth: the player the call was made for).

const SVError = preload("error.gd")
const SVResult = preload("result.gd")
const Util = preload("util.gd")

## The API, /rest included, no trailing slash.
var base_url: String = ""
## Sends requests (see SplatterVaultTransport).
var transport = null
## SplatterVaultRetryPolicy.
var retry = null
## SplatterVaultClock.
var clock = null
## Seconds one send may take unless the call says otherwise.
var timeout: float = 30.0
## Callable(level: String, message: String), or an empty Callable.
var log_line: Callable = Callable()


## Sends [param spec] with [param bearer] (a player token, or "" for none), repeating it under the retry rules.
## Answers a result: ok for a 2xx (or a 304 when allowed), else the error.
func send(spec: Dictionary, bearer: String) -> SVResult:
	var request := build_request(spec, bearer)
	var safe := bool(spec.get("safe", false))
	var proven_only := bool(spec.get("proven_only", false))
	var window := float(spec.get("retry_window", -1.0))
	var started: float = clock.mono()
	var attempt := 0
	while true:
		attempt += 1
		var response: Dictionary = await transport.send(request)
		var failure: SVError = null
		var failed: String = str(response.get("failure", ""))
		var status: int = int(response.get("status", 0))
		if failed.is_empty() and status > 0:
			var headers: Dictionary = response.get("headers", {})
			var body: String = str(response.get("body", ""))
			if (status >= 200 and status < 300) or (status == 304 and bool(spec.get("allow_304", false))):
				var ok_result := _success(status, headers, body)
				ok_result.attempts = attempt
				return ok_result
			failure = error_from_response(status, headers, body, clock.now())
			if status >= 300 and status < 400:
				# Never followed: the player token must not travel to another origin.
				failure.code = SVError.REDIRECT_REFUSED
				failure.message = SVError.default_message(status, SVError.REDIRECT_REFUSED)
		elif failed == "redirect":
			failure = SVError.new(status, SVError.REDIRECT_REFUSED, "")
		else:
			failure = SVError.new(0, SVError.TIMEOUT if failed == "timeout" else SVError.NETWORK_ERROR, "")
		var failed_result: SVResult = SVResult.new(false, null, failure)
		failed_result.attempts = attempt
		if not safe:
			return failed_result
		if proven_only and not SVError.is_proven_unapplied_status(failure.status):
			return failed_result
		var wait: float = retry.retry_delay(failure, attempt)
		if wait < 0.0:
			return failed_result
		if window > 0.0 and (clock.mono() - started) + wait >= window:
			return failed_result
		_log("debug", "%s %s failed (%s); sending it again in %.1f s" % [str(spec.get("method", "")), Util.path_only(str(spec.get("path", ""))), failure.code if not failure.code.is_empty() else str(failure.status), wait])
		await clock.delay(wait)
	return SVResult.new(false, null, SVError.new(0, SVError.NETWORK_ERROR, ""))


## The transport request for [param spec]: JSON body, Accept/Content-Type, the bearer, the call's headers. Never an
## X-API-Key, whatever the call's headers hold: a game client must never send one.
func build_request(spec: Dictionary, bearer: String) -> Dictionary:
	var headers := {"Accept": "application/json"}
	var body := ""
	var has_body := false
	if spec.has("body_text"):
		body = str(spec["body_text"])
		has_body = true
	elif spec.get("body") != null:
		body = Util.to_json(spec["body"])
		has_body = true
	if has_body:
		# The API refuses any body that is not application/json.
		headers["Content-Type"] = "application/json"
	if not bearer.is_empty():
		headers["Authorization"] = "Bearer " + bearer
	var extra = spec.get("headers")
	if typeof(extra) == TYPE_DICTIONARY:
		var extra_headers: Dictionary = extra
		for name in extra_headers:
			headers[str(name)] = str(extra_headers[name])
	for name in headers.keys():
		if str(name).to_lower() == "x-api-key":
			headers.erase(name)
	var t := float(spec.get("timeout", -1.0))
	return {
		"method": str(spec.get("method", "GET")),
		"url": base_url + str(spec.get("path", "")),
		"headers": headers,
		"body": body,
		"timeout": t if t > 0.0 else timeout,
	}


## The error for a non-2xx answer: reads both answer shapes and Retry-After. Never quotes a body that is not JSON.
static func error_from_response(status: int, headers: Dictionary, body: String, now_unix: float) -> SVError:
	var retry_after := parse_retry_after(str(headers.get("retry-after", "")), now_unix)
	var code := ""
	var message := ""
	var details = null
	var error_name := ""
	var errors = null
	var interval := -1.0
	if not body.strip_edges().is_empty():
		var parsed := Util.parse_json(body)
		if parsed[0] and typeof(parsed[1]) == TYPE_DICTIONARY:
			var o: Dictionary = parsed[1]
			code = Util.str_of(o, "error")
			message = Util.str_of(o, "message")
			details = o.get("details")
			# slow_down names the poll interval next to error and message (or, from an older API, in details).
			interval = Util.num_of(o, "interval", -1.0)
			if interval <= 0.0:
				interval = Util.num_of(details, "interval", -1.0)
			if not is_finite(interval) or interval <= 0.0:
				interval = -1.0
			if code.is_empty():
				error_name = Util.str_of(o, "name")
				errors = o.get("errors")
	var e: SVError = SVError.new(status, code, message, retry_after, details)
	e.error_name = error_name
	e.errors = errors
	e.interval = interval
	return e


## Retry-After as seconds to wait (whole seconds, or an HTTP date); -1.0 when absent or unreadable.
static func parse_retry_after(header: String, now_unix: float) -> float:
	var text := header.strip_edges()
	if text.is_empty():
		return -1.0
	if text.is_valid_int():
		var seconds := text.to_int()
		if seconds < 0:
			return -1.0
		return minf(float(seconds), 86400.0)
	var at := Util.parse_http_date(text)
	if at < 0.0:
		return -1.0
	return maxf(0.0, at - now_unix)


## A failed result when a 2xx answer is not the JSON object the SDK expected (its own status kept).
static func require_object(r: SVResult) -> SVResult:
	if not r.ok or typeof(r.data) == TYPE_DICTIONARY:
		return r
	var e: SVError = SVError.new(r.status, SVError.INVALID_RESPONSE, "The answer could not be read.")
	var out: SVResult = SVResult.new(false, null, e, r.status)
	out.headers = r.headers
	return out


func _success(status: int, headers: Dictionary, body: String) -> SVResult:
	var data = null
	if status != 204 and status != 304 and not body.strip_edges().is_empty():
		var parsed := Util.parse_json(body)
		if not parsed[0]:
			# Only the fact: a JSON reader's message could quote the answer (a token).
			var e: SVError = SVError.new(status, SVError.INVALID_RESPONSE, "The answer could not be read.")
			var bad: SVResult = SVResult.new(false, null, e, status)
			bad.headers = headers
			return bad
		data = parsed[1]
	var r: SVResult = SVResult.new(true, data, null, status)
	r.headers = headers
	r.etag = str(headers.get("etag", ""))
	r.not_modified = status == 304
	return r


func _log(level: String, message: String) -> void:
	if log_line.is_valid():
		log_line.call(level, message)
