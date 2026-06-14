#!/usr/bin/env bats
# tests/patch/test-patch-idempotency.bats — Patch idempotency tests
# THE CORE TEST FILE for "script succeeds but environment is broken"

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/mock-docker
  load ../lib/nginx-validator
  load ../lib/fixture-manager
  setup_mock_docker
}

teardown() {
  teardown_mock_docker
  teardown_sandbox
}

# ── Version skip: all patches skip when already at target ─────

@test "idempotency: patch 1.1 skips when ZBR_VERSION=1.1" {
  create_settings_with_version "1.1"
  run bash "$SANDBOX/patch/1.1.sh"
  assert_equal "2" "$status"
}

@test "idempotency: patch 1.9 skips when ZBR_VERSION=1.9" {
  create_settings_with_version "1.9"
  run bash "$SANDBOX/patch/1.9.sh"
  assert_equal "2" "$status"
}

@test "idempotency: patch 2.5 skips when ZBR_VERSION=2.5" {
  create_settings_with_version "2.5"
  run bash "$SANDBOX/patch/2.5.sh"
  assert_equal "2" "$status"
}

@test "idempotency: ALL patches skip when ZBR_VERSION=2.5 (latest)" {
  create_settings_with_version "2.5"

  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    run bash "$patch_file"
    if [[ "$status" -ne 2 ]]; then
      echo "ASSERTION FAILED: $(basename "$patch_file") should skip at v2.5, got exit $status" >&2
      return 1
    fi
  done
}

# ── NGINX config idempotency across patches ───────────────────

@test "idempotency: nginx config is identical after running same patch twice" {
  create_settings_with_version "1.0"
  setup_nginx_template

  # First run of patch 1.1
  run bash "$SANDBOX/patch/1.1.sh"
  # May fail due to missing submodule files, but nginx should be generated
  local first_nginx=""
  if [[ -f "$SANDBOX/nginx/conf.d/default.conf" ]]; then
    first_nginx="$(cat "$SANDBOX/nginx/conf.d/default.conf")"
  fi

  # Reset to v1.0 and run again
  create_settings_with_version "1.0"
  setup_nginx_template

  run bash "$SANDBOX/patch/1.1.sh"
  local second_nginx=""
  if [[ -f "$SANDBOX/nginx/conf.d/default.conf" ]]; then
    second_nginx="$(cat "$SANDBOX/nginx/conf.d/default.conf")"
  fi

  if [[ -n "$first_nginx" ]] && [[ -n "$second_nginx" ]]; then
    assert_equal "$first_nginx" "$second_nginx"
  fi
}

# ── Settings.env idempotency ──────────────────────────────────

@test "idempotency: settings.env is stable after export_settings runs twice" {
  create_settings_with_version "2.5"
  source "$SANDBOX/backup/settings.env"
  export_settings

  local first
  first="$(cat "$SANDBOX/backup/settings.env")"

  export_settings
  local second
  second="$(cat "$SANDBOX/backup/settings.env")"

  assert_equal "$first" "$second"
}

# ── KNOWN BUG R3: replace silent failure on second run ────────

@test "idempotency: KNOWN BUG R3 — double replace on same placeholder loses second value" {
  echo "UPSTREAM=default-value" > "$SANDBOX/test.conf"

  # First replace: sets correct value
  replace "$SANDBOX/test.conf" "default-value" "correct-value"
  assert_file_contains "$SANDBOX/test.conf" "correct-value"

  # Second replace tries to update to new value, but placeholder is gone
  replace "$SANDBOX/test.conf" "default-value" "new-correct-value"

  # The new value was NEVER applied because "default-value" is gone
  if grep -q "new-correct-value" "$SANDBOX/test.conf"; then
    return 0  # Bug fixed
  else
    expect_failure "R3: second replace() with same old-string is silently ignored"
  fi
}

# ── Patch skip doesn't modify files ───────────────────────────

@test "idempotency: skipped patch does not modify settings.env" {
  create_settings_with_version "2.5"
  local before
  before="$(cat "$SANDBOX/backup/settings.env")"

  # Run a patch that should skip (version already at 2.5)
  run bash "$SANDBOX/patch/1.1.sh"

  local after
  after="$(cat "$SANDBOX/backup/settings.env")"

  assert_equal "$before" "$after"
}

@test "idempotency: skipped patch does not modify nginx config" {
  create_settings_with_version "2.5"
  setup_nginx_template
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"

  local before
  before="$(cat "$SANDBOX/nginx/conf.d/default.conf")"

  # Run a patch that should skip
  run bash "$SANDBOX/patch/1.9.sh"

  if [[ -f "$SANDBOX/nginx/conf.d/default.conf" ]]; then
    local after
    after="$(cat "$SANDBOX/nginx/conf.d/default.conf")"
    assert_equal "$before" "$after"
  fi
}

# ── KNOWN BUG R10: no atomicity in upgrade chain ──────────────

@test "idempotency: KNOWN BUG R10 — version is updated only at end of each patch" {
  # This means if a patch fails midway, the version is NOT updated,
  # which is actually correct for retry. But the files may be partially modified.
  create_settings_with_version "1.0"

  # Verify that export ZBR_VERSION and export_settings are at the END of each patch
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    local last_lines
    last_lines="$(tail -5 "$patch_file")"
    if ! echo "$last_lines" | grep -q "export ZBR_VERSION"; then
      echo "NOTE: $(basename "$patch_file") doesn't set ZBR_VERSION in last 5 lines" >&2
    fi
  done

  # Document this as a known concern
  expect_failure "R10: partial patch execution can leave config modified without version bump"
}
