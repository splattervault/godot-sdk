extends RefCounted
## Unsigned JWT-shaped tokens for tests (the SDK reads iat/exp/sub/amr without checking signatures).


static func make(claims: Dictionary) -> String:
	var header := _url(Marshalls.utf8_to_base64(JSON.stringify({"alg": "EdDSA", "typ": "JWT"})))
	var payload := _url(Marshalls.utf8_to_base64(JSON.stringify(claims)))
	return header + "." + payload + ".c2ln"


## A token issued at [param iat] (Unix seconds) that lasts [param ttl] seconds.
static func player_token(sub: String, iat: float, ttl: float, method: String = "device", jti: String = "") -> String:
	return make({"sub": sub, "iat": int(iat), "exp": int(iat + ttl), "amr": [method], "jti": jti if not jti.is_empty() else str(randi())})


static func _url(b64: String) -> String:
	return b64.replace("+", "-").replace("/", "_").replace("=", "")
