#!/usr/bin/env bash
# Runs the SplatterVault Godot SDK tests with a Godot 4.2+ binary. It starts nothing but Godot.
#
#   GODOT_BIN=/path/to/godot test/run.sh            # parse check + unit tests + integration (two runs)
#   GODOT_BIN=/path/to/godot test/run.sh --unit     # parse check + unit tests only (no network)
#
# The integration tests need the SplatterVault API mock (tools/sdk-mock, Node 18+, fake test credentials) running
# BEFORE you start this script (it is never started here). Start your own copy so injected faults and token expiry do
# not disturb anyone else:
#
#   node tools/sdk-mock/server.mjs --port 8787 --host 127.0.0.1 &
#   SV_MOCK_URL=http://127.0.0.1:8787 SV_MOCK_PRIVATE=1 GODOT_BIN=/path/to/godot test/run.sh
#
# SV_MOCK_URL is the mock's root (the API is <root>/rest). Without SV_MOCK_PRIVATE=1 the tests treat the mock as
# shared with other clients: they skip the exact checks of injected faults another client may have used, and never
# reset or expire anything global. Without SV_MOCK_URL they use http://127.0.0.1:8787 that way.
# Exit code: 0 when everything passed. Any "SCRIPT ERROR" line in a run fails it: Godot prints runtime errors and
# carries on, so the exit code alone would miss them (every test also ends with done(), so a test that a script error
# stopped midway is counted as failed by the runner itself).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/.." && pwd)"
godot="${GODOT_BIN:-}"
if [ -z "$godot" ]; then
  echo "Set GODOT_BIN to a Godot 4.2+ binary (the standard build, not the .NET one)." >&2
  exit 2
fi

failed=0

echo "== parse check (every script compiles) =="
while IFS= read -r file; do
  res="res://${file#"$repo"/}"
  case "$res" in
    res://addons/splattervault/plugin.gd) continue ;;  # an EditorPlugin: compiled by the editor
    res://demo/demo.gd) continue ;;  # uses the SplatterVault autoload, which --check-only does not register
  esac
  log="$("$godot" --headless --path "$repo" --check-only --script "$res" 2>&1)"
  status=$?
  if [ $status -ne 0 ] || printf '%s' "$log" | grep -qE 'Parse Error|SCRIPT ERROR|Failed to load script|Can.t load script'; then
    echo "PARSE ERROR in $res (exit $status)"
    printf '%s\n' "$log"
    failed=1
  fi
done < <(find "$repo/addons" "$repo/test" "$repo/demo" -name '*.gd' | sort)

# Runs the test runner with $1 (--unit, --integration, --restart); fails on a non-zero exit or any script error.
run_suite() {
  local out status
  out="$(mktemp)"
  "$godot" --headless --path "$repo" --script res://test/run_tests.gd -- "$1" 2>&1 | tee "$out"
  status=${PIPESTATUS[0]}
  if [ "$status" -ne 0 ]; then
    failed=1
  fi
  if grep -qE 'SCRIPT ERROR|Parse Error|Failed to load script' "$out"; then
    echo "FAIL  $1: Godot reported script errors (see SCRIPT ERROR above)"
    failed=1
  fi
  unlink "$out"
}

echo "== harness self-test (a test stopped by a script error must fail) =="
self_out="$(mktemp)"
"$godot" --headless --path "$repo" --script res://test/run_tests.gd -- --selftest > "$self_out" 2>&1
self_status=$?
if [ "$self_status" -ne 1 ] || ! grep -q "stopped before its end" "$self_out" || ! grep -q "SCRIPT ERROR" "$self_out" \
  || ! grep -q "^ok    test_harness.gd:test_a_passing_test" "$self_out"; then
  echo "FAIL  the harness does not catch a test stopped by a script error (exit $self_status):"
  cat "$self_out"
  failed=1
else
  echo "ok    the harness fails a test stopped by a script error"
fi
unlink "$self_out"

echo "== unit tests =="
run_suite --unit

if [ "${1:-}" != "--unit" ]; then
  echo "== integration (first run) against ${SV_MOCK_URL:-http://127.0.0.1:8787} =="
  run_suite --integration
  echo "== integration (second run: restore after a restart) =="
  run_suite --restart
fi

exit $failed
