#!/usr/bin/env bats
# tests/unit/test-version-comparison.bats — Tests for version comparison logic
# Used by all patch/*.sh scripts to decide whether to run.

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/mock-docker
  setup_mock_docker
}

teardown() {
  teardown_mock_docker
  teardown_sandbox
}

# Helper: simulate the version comparison that each patch script does
# Returns via $status when called with run, or via return code directly
run_version_check() {
  local target_version="$1"
  local source_version="$2"

  # This is the exact logic from every patch/*.sh
  if ! [[ "${target_version}" > "${source_version}" ]]; then
    return 2  # skip — already upgraded
  fi
  return 0  # proceed with upgrade
}

# ── Normal version comparisons ────────────────────────────────

@test "version comparison: 1.0 → 1.1 should upgrade" {
  local rc=0
  run_version_check "1.1" "1.0" || rc=$?
  assert_equal "0" "$rc"
}

@test "version comparison: 1.1 → 1.1 should skip (exit 2)" {
  local rc=0
  run_version_check "1.1" "1.1" || rc=$?
  assert_equal "2" "$rc"
}

@test "version comparison: 2.4 → 2.5 should upgrade" {
  local rc=0
  run_version_check "2.5" "2.4" || rc=$?
  assert_equal "0" "$rc"
}

@test "version comparison: 2.5 → 2.5 should skip (exit 2)" {
  local rc=0
  run_version_check "2.5" "2.5" || rc=$?
  assert_equal "2" "$rc"
}

@test "version comparison: 1.0 → 2.5 should upgrade" {
  local rc=0
  run_version_check "2.5" "1.0" || rc=$?
  assert_equal "0" "$rc"
}

# ── Known bug R5: version string comparison ───────────────────
# Bash string comparison: "1.9" > "1.12" evaluates to TRUE
# because it's lexicographic: "1.9" > "1.1" (comparing "9" vs "1")
# This means patch 1.9 would run even if source is already 1.12

@test "version comparison: KNOWN BUG R5 — '1.9' > '1.12' is true (should be false)" {
  # This documents the bug: bash thinks "1.9" > "1.12"
  # Expected: "1.9" < "1.12" (1.9 should upgrade TO 1.12, not skip)
  # Actual: "1.9" > "1.12" → returns 2 (skip), which is WRONG
  local rc=0
  run_version_check "1.12" "1.9" || rc=$?
  # BUG: this returns 2 (skip) instead of 0 (upgrade)
  # The string comparison "1.12" > "1.9" is FALSE because '1' < '9' at position 2
  if [[ "$rc" -eq 0 ]]; then
    # If it returns 0, the bug is fixed
    return 0
  else
    # Bug confirmed — document it
    expect_failure "R5: bash string comparison '1.12' > '1.9' returns false due to lexicographic ordering"
  fi
}

@test "version comparison: KNOWN BUG R5 — '1.9' > '1.10' is true (should be false)" {
  local rc=0
  run_version_check "1.10" "1.9" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    return 0
  else
    expect_failure "R5: bash string comparison '1.10' > '1.9' returns false"
  fi
}

# ── Known bug R7: empty ZBR_VERSION ──────────────────────────
# When settings.env is corrupted and ZBR_VERSION is empty,
# the code defaults to 1.0, causing ALL patches to re-run.

@test "version comparison: KNOWN BUG R7 — empty version defaults to 1.0, triggers all patches" {
  local source_version=""

  # Simulate the fallback from zebrunner.sh:262-264
  if [[ -z "$source_version" ]]; then
    source_version="1.0"
  fi

  # Now EVERY patch from 1.1 to 2.5 will try to run
  local rc=0
  run_version_check "1.1" "$source_version" || rc=$?
  assert_equal "0" "$rc"  # patch 1.1 will run — this is the bug!

  rc=0
  run_version_check "2.5" "$source_version" || rc=$?
  assert_equal "0" "$rc"  # patch 2.5 will also run — re-applying everything!

  expect_failure "R7: corrupted settings.env causes all patches to re-run from v1.0"
}

# ── Edge cases ────────────────────────────────────────────────

@test "version comparison: same major, different minor" {
  local rc=0
  run_version_check "1.5" "1.3" || rc=$?
  assert_equal "0" "$rc"
}

@test "version comparison: sequential patch versions" {
  local rc=0
  run_version_check "2.3" "2.1" || rc=$?
  assert_equal "0" "$rc"
}

@test "version comparison: target equals source always skips" {
  local rc=0
  run_version_check "1.5" "1.5" || rc=$?
  assert_equal "2" "$rc"
}

@test "version comparison: target less than source skips" {
  # If somehow source is ahead of target, patch should skip
  local rc=0
  run_version_check "1.3" "1.5" || rc=$?
  assert_equal "2" "$rc"
}

# ── Full patch chain version simulation ───────────────────────

@test "patch chain: all patches have strictly increasing TARGET_VERSION" {
  local prev_version=""
  local all_increasing=1

  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ -z "$tv" ]]; then
      continue
    fi
    if [[ -n "$prev_version" ]]; then
      if ! [[ "$tv" > "$prev_version" ]]; then
        echo "Version not increasing: $prev_version → $tv in $(basename "$patch_file")" >&2
        all_increasing=0
      fi
    fi
    prev_version="$tv"
  done

  assert_equal "1" "$all_increasing"
}
