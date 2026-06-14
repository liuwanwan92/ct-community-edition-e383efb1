#!/usr/bin/env bash
# tests/lib/assertions.bash — Additional custom assertions

# Assert that running a command produces exit code 0
assert_success() {
  if [[ "${status:-}" -ne 0 ]]; then
    echo "ASSERTION FAILED: Command exited with status $status (expected 0)" >&2
    if [[ -n "${output:-}" ]]; then
      echo "  Output:" >&2
      echo "$output" | sed 's/^/    /' >&2
    fi
    return 1
  fi
}

# Assert that running a command produces non-zero exit code
assert_failure() {
  if [[ "${status:-0}" -eq 0 ]]; then
    echo "ASSERTION FAILED: Command exited with status 0 (expected failure)" >&2
    return 1
  fi
}

# Assert a specific exit code
assert_status() {
  local expected="$1"
  if [[ "${status:-}" -ne "$expected" ]]; then
    echo "ASSERTION FAILED: Expected status $expected, got ${status:-}" >&2
    if [[ -n "${output:-}" ]]; then
      echo "  Output:" >&2
      echo "$output" | sed 's/^/    /' >&2
    fi
    return 1
  fi
}

# Assert that two files have identical content
assert_files_equal() {
  local file1="$1"
  local file2="$2"
  if ! diff -q "$file1" "$file2" >/dev/null 2>&1; then
    echo "ASSERTION FAILED: Files differ: $file1 vs $file2" >&2
    diff "$file1" "$file2" | head -20 | sed 's/^/    /' >&2
    return 1
  fi
}

# Assert file contains exact number of occurrences of pattern
assert_file_contains_n() {
  local file="$1"
  local pattern="$2"
  local expected_count="$3"
  local actual_count
  actual_count=$(grep -c "$pattern" "$file" 2>/dev/null || echo 0)

  if [[ "$actual_count" -ne "$expected_count" ]]; then
    echo "ASSERTION FAILED: Expected $expected_count occurrences of '$pattern' in $file, found $actual_count" >&2
    return 1
  fi
}

# Assert that a variable is set and non-empty
assert_var_set() {
  local var_name="$1"
  local var_value="${!var_name:-}"
  if [[ -z "$var_value" ]]; then
    echo "ASSERTION FAILED: Variable '$var_name' is not set or empty" >&2
    return 1
  fi
}

# Assert line count in file
assert_line_count() {
  local file="$1"
  local expected="$2"
  local actual
  actual=$(wc -l < "$file" 2>/dev/null || echo 0)
  actual=$(echo "$actual" | tr -d ' ')

  if [[ "$actual" -ne "$expected" ]]; then
    echo "ASSERTION FAILED: Expected $expected lines in $file, found $actual" >&2
    return 1
  fi
}

# Assert that a settings.env file contains a specific variable with value
assert_settings_has() {
  local var_name="$1"
  local expected_value="${2:-}"
  local settings_file="${3:-$SANDBOX/backup/settings.env}"

  if ! grep -q "declare.*${var_name}=" "$settings_file"; then
    echo "ASSERTION FAILED: settings.env does not contain $var_name" >&2
    return 1
  fi

  if [[ -n "$expected_value" ]]; then
    if ! grep -q "${var_name}=\"${expected_value}\"" "$settings_file"; then
      echo "ASSERTION FAILED: settings.env $var_name is not '$expected_value'" >&2
      grep "$var_name" "$settings_file" | sed 's/^/    /' >&2
      return 1
    fi
  fi
}

# Assert that settings.env does NOT contain a variable
assert_settings_not_has() {
  local var_name="$1"
  local settings_file="${2:-$SANDBOX/backup/settings.env}"

  if grep -q "declare.*${var_name}=" "$settings_file"; then
    echo "ASSERTION FAILED: settings.env should NOT contain $var_name" >&2
    return 1
  fi
}

# Mark test as expected failure (for known bugs)
# Usage: expect_failure "R5: version string comparison bug"
expect_failure() {
  local reason="${1:-known bug}"
  echo "  NOTE: This test documents a known issue: $reason" >&2
  # In Bats, we return 0 to indicate the test passed
  # (the expected failure IS the expected behavior for now)
  return 0
}
