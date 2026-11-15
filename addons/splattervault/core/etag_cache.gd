extends RefCounted
## Internal: the last answer and ETag of a read, sent back as If-None-Match; a 304 answers the kept copy.

const SVError = preload("error.gd")
const SVResult = preload("result.gd")
const Util = preload("util.gd")

var _entries: Dictionary = {}


## Sends a GET of [param path] through [param sender] (Callable(spec) -> SVResult, awaited) with the kept ETag.
## [param cache_key] names the entry (path plus player for player routes). [param unwrap] is the answer's field
## handed out ("" for the whole answer).
func fetch(cache_key: String, path: String, sender: Callable, unwrap: String) -> SVResult:
	var cached = _entries.get(cache_key)
	var spec := {"method": "GET", "path": path, "safe": true, "allow_304": cached != null}
	if cached != null and not str(cached["etag"]).is_empty():
		spec["headers"] = {"If-None-Match": str(cached["etag"])}
	var r: SVResult = await sender.call(spec)
	if not r.ok:
		return r
	if r.status == 304 and cached != null:
		var kept: SVResult = SVResult.new(true, Util.normalize_numbers(cached["data"]), null, 304)
		kept.headers = r.headers
		kept.etag = str(cached["etag"])
		kept.not_modified = true
		return kept
	if typeof(r.data) != TYPE_DICTIONARY:
		return SVResult.new(false, null, SVError.new(r.status, SVError.INVALID_RESPONSE, "The answer could not be read."), r.status)
	var answer: Dictionary = r.data
	var data: Variant = answer
	if not unwrap.is_empty():
		data = Util.dict_of(answer, unwrap)
	var etag: String = str(r.headers.get("etag", ""))
	if etag.is_empty():
		_entries.erase(cache_key)
	else:
		_entries[cache_key] = {"etag": etag, "data": Util.normalize_numbers(data)}
	var out: SVResult = SVResult.new(true, data, null, r.status)
	out.headers = r.headers
	out.etag = etag
	return out


## Forgets every kept answer.
func clear() -> void:
	_entries.clear()
