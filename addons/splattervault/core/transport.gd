class_name SplatterVaultTransport
extends RefCounted
## Sends one HTTP request for the SDK. The default is [SplatterVaultHttpTransport] (an [HTTPRequest] per request);
## tests and other hosts pass their own (option [code]transport[/code] of [code]configure()[/code]) by extending this
## script and overriding [method send].[br][br]
## [b]Request[/b] (a Dictionary): [code]method[/code] ("GET", "POST", "PUT", "PATCH", "DELETE"), [code]url[/code],
## [code]headers[/code] (a Dictionary of name: value), [code]body[/code] (JSON text, or "" for none) and
## [code]timeout[/code] (seconds).[br]
## [b]Response[/b] (a Dictionary): [code]status[/code] (int), [code]headers[/code] (names in lower case),
## [code]body[/code] (text) and [code]failure[/code]: "" for any HTTP answer (a 4xx or 5xx is an answer), or
## [code]"network"[/code] / [code]"timeout"[/code] when no answer arrived (then [code]status[/code] is 0).


## Sends [param request] and answers the response (await it). This base answers "network" for every request.
func send(_request: Dictionary) -> Dictionary:
	return {"status": 0, "headers": {}, "body": "", "failure": "network"}
