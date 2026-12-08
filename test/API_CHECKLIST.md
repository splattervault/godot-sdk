# Engine API checklist (Godot 4.2)

Every engine class, method, property, signal and constant the add-on, the demo and the tests use, checked by hand
against the official **Godot 4.2** class reference on 2026-11-15 (no Godot binary was available to run anything).
`node test/lint.mjs` fails when code calls an engine method that is not listed here.

Legend: **ok** = present in the 4.2 reference with the signature shown; notes say how the SDK relies on it.

## Networking

| Symbol | Used in | Reference | Status / note |
|---|---|---|---|
| `HTTPRequest.new()`, `timeout: float`, `use_threads: bool` | core/http_transport.gd | [HTTPRequest](https://docs.godotengine.org/en/4.2/classes/class_httprequest.html) | ok. `timeout` 0 disables; the SDK always sets it (30 s, 8 s for a refresh). |
| `HTTPRequest.max_redirects: int` (default 8), `HTTPRequest.RESULT_REDIRECT_LIMIT_REACHED` (12) | core/http_transport.gd | same | ok: "Maximum number of allowed redirects"; RESULT_REDIRECT_LIMIT_REACHED: "Request reached its maximum redirect limit". The SDK sets 0 so no redirect is ever followed. **Unverified** (the page does not say): that 0 means "follow none" and that `request_completed` then reports the 3xx `response_code`; the SDK maps that result to the non-retried `redirect_refused` either way (status 0 when no 3xx code is reported), and a 3xx HTTPRequest does not follow (303, 307, 308 in some versions) arrives as a normal answer that the pipeline refuses the same way. |
| `HTTPRequest.request(url: String, custom_headers: PackedStringArray, method: HTTPClient.Method, request_data: String) -> Error` | core/http_transport.gd | same | ok. Returns `ERR_UNCONFIGURED` outside the tree and `ERR_BUSY` while busy: the SDK makes one node per request, under the SplatterVault node. |
| signal `HTTPRequest.request_completed(result: int, response_code: int, headers: PackedStringArray, body: PackedByteArray)` | core/http_transport.gd | same | ok. Awaited: a signal with several arguments answers them as an Array. |
| `HTTPRequest.RESULT_SUCCESS` (0), `RESULT_TIMEOUT` (13) | core/http_transport.gd | same | ok. Every other result maps to `network_error`. |
| `HTTPClient.METHOD_GET` (0), `METHOD_HEAD` (1), `METHOD_POST` (2), `METHOD_PUT` (3), `METHOD_DELETE` (4), `METHOD_PATCH` (8); type `HTTPClient.Method` | core/http_transport.gd | [HTTPClient](https://docs.godotengine.org/en/4.2/classes/class_httpclient.html) | ok |

## Files and storage

| Symbol | Used in | Reference | Status / note |
|---|---|---|---|
| `FileAccess.open(path, flags) -> FileAccess` (static), `FileAccess.READ` (1), `FileAccess.WRITE` (2) | core/file_storage.gd, tests | [FileAccess](https://docs.godotengine.org/en/4.2/classes/class_fileaccess.html) | ok. Returns null on failure. |
| `FileAccess.open_encrypted_with_pass(path, mode_flags, pass: String) -> FileAccess` (static) | core/file_storage.gd | same | ok. "Returns null if opening the file failed". The page does not say what a wrong password does or name the cipher: the SDK treats null for an existing file as unreadable (never "nothing stored"). Engine source (not the reference) uses AES-256 with an MD5 check; not relied upon. |
| `FileAccess.file_exists(path) -> bool`, `get_file_as_bytes(path) -> PackedByteArray`, `get_file_as_string(path) -> String` (static) | core/file_storage.gd, tests | same | ok |
| `FileAccess.store_string(string) -> void`, `get_as_text(skip_cr = false) -> String`, `close() -> void` | core/file_storage.gd, tests | same | ok. `store_string` returns void in 4.2 (bool from 4.4): its result is not used. |
| `DirAccess.open(path) -> DirAccess` (static), `get_files() -> PackedStringArray`, `remove(path) -> Error` | core/file_storage.gd, run_tests.gd, tests | [DirAccess](https://docs.godotengine.org/en/4.2/classes/class_diraccess.html) | ok |
| `DirAccess.rename_absolute(from, to) -> Error`, `remove_absolute(path) -> Error`, `make_dir_recursive_absolute(path) -> Error`, `dir_exists_absolute(path) -> bool` (static) | core/file_storage.gd, tests | same | ok. `rename`: "If the destination file ... exists ... it will be overwritten" (the SDK writes a temp file, then renames it over the old one). Not on the page, from the engine source as I remember it (**unverified**): POSIX platforms use `rename()` (atomic); Windows removes the destination, then `_wrename` (not atomic, and no MoveFileEx WRITE_THROUGH from GDScript). `FileStorage.read()` therefore finishes a write from a complete leftover temp file and drops an unfinished one. |
| `OS.get_unique_id() -> String` | core/file_storage.gd | [OS](https://docs.godotengine.org/en/4.2/classes/class_os.html) | ok. "Returns an empty string and prints an error on Web": the SDK does not call it on Web (`OS.has_feature("web")`). The page warns it may change with an OS reinstall: stored secrets then read as unreadable (documented). |
| `OS.has_feature(tag) -> bool`, `OS.get_cmdline_user_args() -> PackedStringArray`, `OS.get_environment(variable) -> String` | file_storage.gd, run_tests.gd, integration | same | ok. User args follow `--` on the command line. |
| `Crypto.new()`, `Crypto.generate_random_bytes(size: int) -> PackedByteArray` | core/util.gd | [Crypto](https://docs.godotengine.org/en/4.2/classes/class_crypto.html) | ok (RefCounted). Idempotency keys and the install salt. |
| `Resource.resource_path: String` (via `Script`) | plugin.gd | [Resource](https://docs.godotengine.org/en/4.2/classes/class_resource.html) | ok |

## Data, text and time

| Symbol | Used in | Reference | Status / note |
|---|---|---|---|
| `JSON.new()`, `JSON.parse(json_text, keep_text = false) -> Error`, `JSON.data` | core/util.gd | [JSON](https://docs.godotengine.org/en/4.2/classes/class_json.html) | ok. "Numbers are parsed using String.to_float": every JSON number arrives as a float; `Util.normalize_numbers` turns whole numbers (within 2^53) into int. |
| `JSON.stringify(data, indent = "", sort_keys = true, full_precision = false) -> String` (static), `JSON.parse_string(json_string) -> Variant` (static) | core/util.gd, tests | same | ok. Sorted keys keep a resent change's body byte-identical. |
| `Marshalls.base64_to_raw(base64_str) -> PackedByteArray`, `Marshalls.utf8_to_base64(utf8_str) -> String` | core/util.gd, tests | [Marshalls](https://docs.godotengine.org/en/4.2/classes/class_marshalls.html) | ok. The page says nothing about padding: the SDK pads base64url itself. |
| `RegEx.new()`, `RegEx.compile(pattern) -> Error`, `RegEx.search(subject, offset = 0, end = -1) -> RegExMatch` | core/util.gd | [RegEx](https://docs.godotengine.org/en/4.2/classes/class_regex.html) | ok. Patterns are escaped twice (GDScript string, then regex) as the page says. |
| `RegExMatch.get_string(name: Variant = 0) -> String` | core/util.gd | [RegExMatch](https://docs.godotengine.org/en/4.2/classes/class_regexmatch.html) | ok. Relied on: an optional group that did not match answers "" (not stated on the page: **unverified**, covered by test_errors.gd). |
| `Time.get_unix_time_from_system() -> float`, `get_ticks_msec() -> int`, `get_ticks_usec() -> int` | core/clock.gd, runner, tests | [Time](https://docs.godotengine.org/en/4.2/classes/class_time.html) | ok |
| `Time.get_unix_time_from_datetime_dict(datetime) -> int`, `get_datetime_string_from_unix_time(unix_time_val, use_space = false) -> String`, `get_datetime_dict_from_unix_time(unix_time_val) -> Dictionary` | core/util.gd, tests | same | ok. No time zone conversion (the SDK parses offsets itself); dict keys year, month, day, weekday (Sunday = 0), hour, minute, second. |
| String: `to_utf8_buffer`, `begins_with`, `ends_with`, `contains`, `find`, `rfind`, `left`, `right`, `substr`, `split`, `strip_edges`, `replace`, `to_lower`, `to_upper`, `to_int`, `to_float`, `is_valid_int`, `is_empty`, `length`, `unicode_at`, `sha256_text`, `uri_encode`, `path_join`, `get_base_dir`, `get_file`, `repeat`, `join`, `%` formatting | everywhere | [String](https://docs.godotengine.org/en/4.2/classes/class_string.html) | ok (all listed in 4.2). `uri_encode`: the page only says "URL-friendly format"; the tests expect `:` to become `%3A` (**unverified** until run). |
| PackedStringArray: `append`, `size`, `is_empty`, `has`; joined with `String.join` | util, player_data, tests | [PackedStringArray](https://docs.godotengine.org/en/4.2/classes/class_packedstringarray.html) | ok |
| PackedByteArray: `hex_encode()`, `get_string_from_utf8()`, `get_string_from_ascii()`, `is_empty()`, `size()`, `append(byte)`, `slice(begin, end)`, `PackedByteArray(from: Array)` | util, http_transport, auth, tests | [PackedByteArray](https://docs.godotengine.org/en/4.2/classes/class_packedbytearray.html) | ok. `hex_encode` is lower case (Steam tickets are case-insensitive hex). |
| Array: `append`, `append_array`, `duplicate(deep)`, `has`, `is_empty`, `pop_front`, `remove_at`, `size`, `sort`, `find` | everywhere | [Array](https://docs.godotengine.org/en/4.2/classes/class_array.html) | ok |
| Dictionary: `has`, `get(key, default)`, `erase -> bool`, `keys`, `duplicate(deep)`, `merge(dictionary, overwrite)`, `is_empty`, `size`, `clear` | everywhere | [Dictionary](https://docs.godotengine.org/en/4.2/classes/class_dictionary.html) | ok |
| `RandomNumberGenerator.new()`, `randf() -> float`, `randomize()`, `seed: int` | core/retry_policy.gd, tests | [RandomNumberGenerator](https://docs.godotengine.org/en/4.2/classes/class_randomnumbergenerator.html) | ok |

## Objects, signals, the tree

| Symbol | Used in | Reference | Status / note |
|---|---|---|---|
| `Callable(object, method: StringName)`, `Callable()`, `call(...)`, `bind(...)`, `is_valid()` | everywhere | [Callable](https://docs.godotengine.org/en/4.2/classes/class_callable.html) | ok. Method references (`_renew_quiet_core.bind(...)`) are script methods, which the page allows (only built-in type methods such as `Dictionary.clear` do not work). Bound arguments come after call arguments. |
| `Signal.connect(callable, flags = 0)`, `Signal.emit(...)`; `await signal` | everywhere | [Signal](https://docs.godotengine.org/en/4.2/classes/class_signal.html), [GDScript basics](https://docs.godotengine.org/en/4.2/tutorials/scripting/gdscript/gdscript_basics.html) | ok. Relied on: `await` of a one-argument signal answers that argument (the single-flight helpers): standard GDScript 2.0 behaviour, **not stated on the reference pages**. |
| `Object.get_method_list() -> Array[Dictionary]` (key `name`), `has_method(method)`, `call(method, ...)`, `get_script()`, `set(property, value)` | run_tests.gd, player_data.gd, plugin.gd | [Object](https://docs.godotengine.org/en/4.2/classes/class_object.html) | ok. Method references are written `obj.method` only where `obj` has a static type (a script method: standard GDScript 2.0, as on the Callable page). On an untyped value the SDK builds `Callable(object, "name")` instead, because the Object page does not promise that `get()` answers a Callable for a method name. |
| `Script.can_instantiate() -> bool` | run_tests.gd | [Script](https://docs.godotengine.org/en/4.2/classes/class_script.html) | ok |
| `Node.add_child(node, force_readable_name = false, internal = 0)`, `queue_free()`, `is_inside_tree()`, `process_mode`, `Node.PROCESS_MODE_ALWAYS` (3) | http_transport, splattervault.gd, tests, demo | [Node](https://docs.godotengine.org/en/4.2/classes/class_node.html) | ok. The SplatterVault node is PROCESS_MODE_ALWAYS so requests and retry waits go on while the game is paused. |
| `SceneTree.create_timer(time_sec, process_always = true, process_in_physics = false, ignore_time_scale = false) -> SceneTreeTimer`, `quit(exit_code = 0)`, `root`, signal `process_frame` | core/clock.gd, run_tests.gd, tests | [SceneTree](https://docs.godotengine.org/en/4.2/classes/class_scenetree.html) | ok. The clock passes `ignore_time_scale = true` (a slow-motion game does not stretch Retry-After). Exit codes 0 to 125. |
| `SceneTreeTimer` signal `timeout()` | core/clock.gd, run_tests.gd | [SceneTreeTimer](https://docs.godotengine.org/en/4.2/classes/class_scenetreetimer.html) | ok |
| `MainLoop._initialize()` (virtual), running `extends SceneTree` with `--script` | run_tests.gd | [MainLoop](https://docs.godotengine.org/en/4.2/classes/class_mainloop.html), [command line](https://docs.godotengine.org/en/4.2/tutorials/editor/command_line_tutorial.html) | ok. "The script must inherit from SceneTree or MainLoop". Relied on: the root enters the tree after `_initialize()` returns, so the runner awaits one `process_frame` first (engine behaviour, not on the page). |
| `Engine.get_main_loop() -> MainLoop`, `Engine.get_version_info() -> Dictionary` (key `string`) | core/clock.gd, tests, runner | [Engine](https://docs.godotengine.org/en/4.2/classes/class_engine.html) | ok |
| `EditorPlugin.add_autoload_singleton(name, path)`, `remove_autoload_singleton(name)`, virtual `_enable_plugin()`, `_disable_plugin()`; `@tool` | plugin.gd | [EditorPlugin](https://docs.godotengine.org/en/4.2/classes/class_editorplugin.html) | ok. `@tool` placed before `extends`, as the @GDScript page requires. |
| `VBoxContainer.new()`, `Button.new()`, `Button.text`, signal `BaseButton.pressed()`, `RichTextLabel.text`, `RichTextLabel.scroll_following` | demo/demo.gd | [Button](https://docs.godotengine.org/en/4.2/classes/class_button.html), [BaseButton](https://docs.godotengine.org/en/4.2/classes/class_basebutton.html), [RichTextLabel](https://docs.godotengine.org/en/4.2/classes/class_richtextlabel.html) | ok |
| `Control.set_anchors_and_offsets_preset(preset, resize_mode = 0, margin = 0)`, `Control.PRESET_FULL_RECT` (15), `size_flags_vertical`, `Control.SIZE_EXPAND_FILL` (3) | demo/demo.gd | [Control](https://docs.godotengine.org/en/4.2/classes/class_control.html) | ok |

## Global scope and GDScript

| Symbol | Used in | Reference | Status / note |
|---|---|---|---|
| `NAN`, `INF` (GDScript constants), `absf`, `clampf`, `floorf`, `is_finite`, `maxf`, `minf`, `maxi`, `mini`, `pow`, `randi`, `randi_range`, `typeof`, `str`, `is_instance_valid`, `print`, `push_error`, `push_warning` | everywhere | [@GlobalScope](https://docs.godotengine.org/en/4.2/classes/class_@globalscope.html) | ok (all in 4.2) |
| `OK` (0), `ERR_INVALID_PARAMETER` (31); `TYPE_NIL` 0, `TYPE_BOOL` 1, `TYPE_INT` 2, `TYPE_FLOAT` 3, `TYPE_STRING` 4, `TYPE_STRING_NAME` 21, `TYPE_OBJECT` 24, `TYPE_CALLABLE` 25, `TYPE_DICTIONARY` 27, `TYPE_ARRAY` 28, `TYPE_PACKED_INT32_ARRAY` 30, `TYPE_PACKED_INT64_ARRAY` 31, `TYPE_PACKED_FLOAT32_ARRAY` 32, `TYPE_PACKED_FLOAT64_ARRAY` 33, `TYPE_PACKED_STRING_ARRAY` 34 | everywhere | same | ok |
| `int()`, `float()`, `bool()` conversions of a Variant | everywhere | [GDScript basics](https://docs.godotengine.org/en/4.2/tutorials/scripting/gdscript/gdscript_basics.html) | built-in constructors; conversion of an untyped value is checked at run time (**unverified** until run). |
| `preload(path)` (relative or res:// paths), `load(path)`, `range(...)`, `@export`, `@tool` | everywhere | [@GDScript](https://docs.godotengine.org/en/4.2/classes/class_@gdscript.html), [GDScript basics](https://docs.godotengine.org/en/4.2/tutorials/scripting/gdscript/gdscript_basics.html) | ok. "using either a relative or an absolute path"; `load()` is not relative to the script, so the runner uses res:// paths. |
| `extends "file.gd"` (relative), `class_name`, inner `class`, `static func`, `super.method()`, lambdas (`func(): ...`, captured locals copied, captured Arrays shared), `await` of signals and coroutines, calling a coroutine without `await` | everywhere | [GDScript basics](https://docs.godotengine.org/en/4.2/tutorials/scripting/gdscript/gdscript_basics.html) | ok. "Local variables are passed by value, so they won't be updated in the lambda": tests collect results in captured Arrays. Preloaded constants used as type hints: "Constant names if they contain a script resource". |

## Command line (test/run.sh)

| Option | Reference | Status / note |
|---|---|---|
| `--headless`, `--path <dir>`, `--script <file>` (`-s`), `--check-only`, `--` user arguments | [Command line tutorial](https://docs.godotengine.org/en/4.2/tutorials/editor/command_line_tutorial.html) | ok. `--check-only`: "Only parse for errors and quit (use with --script)". Relied on: it parses scripts that do not extend SceneTree (engine behaviour, **unverified**). `demo/demo.gd` is left out of that check: autoload singletons are not registered under `--check-only` (a Godot 4.2.2 forum report: "Identifier not found: SplatterVault"), and `plugin.gd` needs the editor. `--import` does not exist in 4.2: nothing needs importing (the scripts use preloads, not the editor's class cache). |
| Runtime errors under `--script` | engine behaviour | A runtime error prints `SCRIPT ERROR`, stops that function and the run carries on: `test/run.sh` fails a run whose output has a `SCRIPT ERROR` line, and the runner fails a test that does not reach its final `done()`. |

## Language rules the code follows (from the 4.2 GDScript reference and known 4.2 behaviour)

- `:=` is never used with an untyped right-hand side (Godot 4.2 rejects inferring from a Variant): `node test/lint.mjs` checks it.
- No identifier is `namespace`, `trait` or `yield` (reserved) or `when` (a keyword from 4.3).
- Comparisons never mix unrelated types (`==` between an int and a String errors at run time in Godot 4): values from the API are checked with `typeof()` first.
- No typed Dictionaries (4.4+), no `is not` (4.3+), no typed `for` variables, no `@export_custom` or other post-4.2 syntax.
- A lambda never calls a `static func` of its script unless it also uses the instance (a member, a non-static
  method): Godot 4.2.2 runs such a lambda with no `self` and fails with "Nonexistent function '...' in base 'Nil'"
  (seen while adding the Sign in with SplatterVault tests, 2026-12-07; 4.7.2 is fine). Test helpers called from
  lambdas are therefore instance methods.
- Inner classes may extend a script by path (`class FrameClock extends "res://test/support/fake_clock.gd":`, a test
  clock whose waits take process frames): standard GDScript 2.0 syntax, run on 4.2.2 and 4.7.2.
- `sign_in_with_splattervault()` waits between polls in steps of at most 0.25 s (`clock.delay()` each time) instead
  of one long wait, so a cancel is noticed within a step without leaving a coroutine waiting on a freed object.
