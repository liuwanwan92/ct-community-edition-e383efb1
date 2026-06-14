#!/usr/bin/env bash
# Assertion + command-runner helpers for the Zebrunner CE install/upgrade test harness.
#
# Contract:
#   - Every assert_* prints "ASSERT FAIL: ..." to stderr and `return 1` on failure, 0 on success.
#   - Test bodies run under `set -Eeo pipefail` (see run.sh), so a failing assertion aborts the test.
#   - All internal conditionals use `if`/`case` so the helpers themselves are set -e safe.
#   - run_cmd captures stdout+stderr into $output and the exit code into $status (bats-style),
#     and always returns 0 so an expected non-zero exit does not abort the test prematurely.

# run_cmd <command> [args...] : run, capturing $output and $status; never aborts the caller.
run_cmd() {
  local _rc
  set +e
  output="$("$@" 2>&1)"
  _rc=$?
  set -e
  status=$_rc
  return 0
}

assert_eq() {
  local actual=$1 expected=$2 msg=${3:-}
  if [[ "$actual" == "$expected" ]]; then return 0; fi
  echo "ASSERT FAIL: ${msg:-values differ}" >&2
  echo "  expected: [$expected]" >&2
  echo "  actual  : [$actual]" >&2
  return 1
}

assert_status() {
  local expected=$1
  if [[ "${status:-<unset>}" == "$expected" ]]; then return 0; fi
  echo "ASSERT FAIL: expected exit status $expected, got ${status:-<unset>}" >&2
  if [[ -n "${output:-}" ]]; then
    echo "  ---- captured output ----" >&2
    printf '%s\n' "$output" | sed 's/^/  | /' >&2
    echo "  -------------------------" >&2
  fi
  return 1
}

assert_success() { assert_status 0; }

assert_contains() {
  local haystack=$1 needle=$2
  case "$haystack" in
    *"$needle"*) return 0 ;;
  esac
  echo "ASSERT FAIL: output does not contain: $needle" >&2
  printf '%s\n' "$haystack" | sed 's/^/  | /' >&2
  return 1
}

assert_not_contains() {
  local haystack=$1 needle=$2
  case "$haystack" in
    *"$needle"*)
      echo "ASSERT FAIL: output unexpectedly contains: $needle" >&2
      return 1 ;;
  esac
  return 0
}

assert_file_exists() {
  local f=$1
  if [[ -f "$f" ]]; then return 0; fi
  echo "ASSERT FAIL: expected file to exist: $f" >&2
  return 1
}

assert_file_absent() {
  local f=$1
  if [[ ! -e "$f" ]]; then return 0; fi
  echo "ASSERT FAIL: expected file/marker to be absent: $f" >&2
  return 1
}

assert_file_contains() {
  local f=$1 needle=$2
  if [[ ! -f "$f" ]]; then
    echo "ASSERT FAIL: file missing (cannot check content): $f" >&2
    return 1
  fi
  if grep -Fq -- "$needle" "$f"; then return 0; fi
  echo "ASSERT FAIL: $f does not contain: $needle" >&2
  return 1
}

# The headline guard for "script succeeded but the reverse proxy is misconfigured":
# a leftover placeholder / unresolved upstream means an nginx location proxies nowhere.
assert_file_not_contains() {
  local f=$1 needle=$2
  if [[ ! -f "$f" ]]; then
    echo "ASSERT FAIL: file missing (cannot check content): $f" >&2
    return 1
  fi
  if grep -Fq -- "$needle" "$f"; then
    echo "ASSERT FAIL: $f unexpectedly still contains: $needle" >&2
    echo "  offending line(s):" >&2
    grep -nF -- "$needle" "$f" | sed 's/^/  | /' >&2
    return 1
  fi
  return 0
}

assert_files_identical() {
  local a=$1 b=$2
  if cmp -s "$a" "$b"; then return 0; fi
  echo "ASSERT FAIL: files differ (non-idempotent): $a vs $b" >&2
  echo "  ---- diff ----" >&2
  diff "$a" "$b" 2>&1 | sed 's/^/  | /' >&2 || true
  echo "  --------------" >&2
  return 1
}

# assert_trace_eq "<space separated migration basenames in expected order>"
# Reads the ordered migration trace captured by the fake docker stub.
assert_trace_eq() {
  local expected=$1 actual
  actual="$(tr '\n' ' ' < "${ZBR_MIGRATION_TRACE:-/dev/null}" | sed 's/  */ /g; s/^ *//; s/ *$//')"
  if [[ "$actual" == "$expected" ]]; then return 0; fi
  echo "ASSERT FAIL: migration trace mismatch" >&2
  echo "  expected: $expected" >&2
  echo "  actual  : $actual" >&2
  return 1
}

# skip "<reason>" : mark the current test as skipped and stop it (used inside the test subshell).
skip() {
  echo "__SKIP__:${1:-no reason given}"
  exit 0
}
