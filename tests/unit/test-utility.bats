#!/usr/bin/env bats
# tests/unit/test-utility.bats — Tests for patch/utility.sh functions

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
}

teardown() {
  teardown_sandbox
}

# ── replace() tests ───────────────────────────────────────────

@test "replace: normal placeholder substitution" {
  echo "Hello PLACEHOLDER world" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "PLACEHOLDER" "beautiful"
  assert_file_contains "$SANDBOX/test.txt" "Hello beautiful world"
}

@test "replace: multiple occurrences replaced" {
  echo "AAA and AAA and AAA" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "AAA" "BBB"
  assert_file_contains "$SANDBOX/test.txt" "BBB and BBB and BBB"
}

@test "replace: placeholder not found — file unchanged (silent)" {
  echo "no placeholder here" > "$SANDBOX/test.txt"
  local before
  before="$(cat "$SANDBOX/test.txt")"
  replace "$SANDBOX/test.txt" "NONEXISTENT" "value"
  local after
  after="$(cat "$SANDBOX/test.txt")"
  assert_equal "$before" "$after"
}

@test "replace: special characters in old string (slashes)" {
  echo "path is /old/path/here" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "/old/path/here" "/new/path/here"
  assert_file_contains "$SANDBOX/test.txt" "path is /new/path/here"
}

@test "replace: special characters in new string (URLs)" {
  echo "UPSTREAM_URL" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "UPSTREAM_URL" "https://host:8443/path"
  assert_file_contains "$SANDBOX/test.txt" "https://host:8443/path"
}

@test "replace: empty new string effectively deletes placeholder" {
  echo "before PLACEHOLDER after" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "PLACEHOLDER " ""
  assert_file_contains "$SANDBOX/test.txt" "before after"
}

@test "replace: preserves file content when old equals new" {
  echo "unchanged content" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "unchanged" "unchanged"
  assert_file_contains "$SANDBOX/test.txt" "unchanged content"
}

@test "replace: handles dollar signs in replacement" {
  echo "PRICE" > "$SANDBOX/test.txt"
  replace "$SANDBOX/test.txt" "PRICE" '$100'
  assert_file_contains "$SANDBOX/test.txt" '$100'
}

# ── export_settings() tests ───────────────────────────────────

@test "export_settings: saves ZBR variables to settings.env" {
  export ZBR_TEST_VAR="test_value_123"
  export ZBR_ANOTHER="another_value"
  mkdir -p "$SANDBOX/backup"
  export_settings
  assert_file_contains "$SANDBOX/backup/settings.env" "ZBR_TEST_VAR"
  assert_file_contains "$SANDBOX/backup/settings.env" "ZBR_ANOTHER"
  unset ZBR_TEST_VAR ZBR_ANOTHER
}

@test "export_settings: only saves ZBR-prefixed variables" {
  export ZBR_INCLUDED="yes"
  export NOT_ZBR_EXCLUDED="no"
  mkdir -p "$SANDBOX/backup"
  export_settings
  assert_file_contains "$SANDBOX/backup/settings.env" "ZBR_INCLUDED"
  assert_file_not_contains "$SANDBOX/backup/settings.env" "NOT_ZBR_EXCLUDED"
  unset ZBR_INCLUDED NOT_ZBR_EXCLUDED
}

# ── random_string() tests ─────────────────────────────────────

@test "random_string: produces 48-character output" {
  local result
  result="$(random_string)"
  local len=${#result}
  assert_equal "48" "$len"
}

@test "random_string: produces alphanumeric only" {
  local result
  result="$(random_string)"
  if [[ "$result" =~ [^a-zA-Z0-9] ]]; then
    echo "ASSERTION FAILED: random_string produced non-alphanumeric: $result" >&2
    return 1
  fi
}

@test "random_string: two calls produce different results" {
  local r1 r2
  r1="$(random_string)"
  r2="$(random_string)"
  assert_not_equal "$r1" "$r2"
}

# ── echo_warning() tests ──────────────────────────────────────

@test "echo_warning: outputs WARNING prefix" {
  run echo_warning "test message"
  assert_output_contains "WARNING"
  assert_output_contains "test message"
}
