class_name SplatterVaultResult
extends RefCounted
## What every SplatterVault call answers (await it).
##
## [codeblock]
## var r = await SplatterVault.store.get_catalog()
## if r.ok:
##     for item in r.data.items:
##         print(item.sku)
## else:
##     print(r.error.code, ": ", r.error.message)
## [/codeblock]
## [member data] holds the API's JSON answer as Dictionaries and Arrays (whole numbers as [int]); each function's
## documentation says which part. [member error] (a [SplatterVaultError]) is null when [member ok] is true.

const SVError = preload("error.gd")

## The call succeeded.
var ok: bool = false
## The answer (see each function), or null.
var data: Variant = null
## Why the call failed, or null.
var error: SVError = null
## The HTTP status of the answer (0 when nothing was answered).
var status: int = 0
## The answer's headers, names in lower case.
var headers: Dictionary = {}
## The answer's [code]ETag[/code] (cached reads), or empty.
var etag: String = ""
## True when the API answered 304 and [member data] is the copy the SDK kept.
var not_modified: bool = false
## Store changes: the Idempotency-Key the change was sent with, or empty.
var idempotency_key: String = ""
## How many times the request was sent (retries included); 0 when nothing was sent.
var attempts: int = 0


func _init(p_ok: bool = false, p_data: Variant = null, p_error: SVError = null, p_status: int = 0) -> void:
	ok = p_ok
	data = p_data
	error = p_error
	status = p_status
	if p_error != null and p_status == 0:
		status = p_error.status


## The error's code, or empty when the call succeeded.
func error_code() -> String:
	return error.code if error != null else ""


func _to_string() -> String:
	if ok:
		return "SplatterVaultResult(ok, status %d)" % status
	return "SplatterVaultResult(failed: %s)" % str(error)
