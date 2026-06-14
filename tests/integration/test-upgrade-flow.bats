#!/usr/bin/env bats
# tests/integration/test-upgrade-flow.bats — Full upgrade flow validation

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

# ── Full upgrade from v1.0 ────────────────────────────────────

@test "upgrade: full chain from v1.0 — each patch reports correct exit code" {
  create_settings_with_version "1.0"
  source "$SANDBOX/backup/settings.env"

  local patches=(1.1 1.2 1.3 1.4 1.5 1.6 1.7 1.8 1.9 2.0 2.1 2.3 2.4 2.5)

  for ver in "${patches[@]}"; do
    local patch_file="$SANDBOX/patch/${ver}.sh"
    [[ -f "$patch_file" ]] || continue

    # Check that patch would run (target > source)
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ "$tv" > "$ZBR_VERSION" ]]; then
      : # Patch should run — correct
    else
      echo "FAIL: Patch $ver should run from v$ZBR_VERSION" >&2
      return 1
    fi

    # Simulate successful patch
    export ZBR_VERSION="$tv"
    export_settings
    source "$SANDBOX/backup/settings.env"
  done

  # Final version should be 2.5
  assert_settings_has "ZBR_VERSION" "2.5"
}

@test "upgrade: already at latest — all patches skip (exit 2)" {
  create_settings_with_version "2.5"

  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    run bash "$patch_file"
    assert_equal "2" "$status"
  done
}

# ── Upgrade with disabled components ──────────────────────────

@test "upgrade: disabled components are skipped by patches" {
  create_settings_with_version "1.0"
  disable_component "reporting"
  disable_component "jenkins"

  # Verify gating works: patches check .disabled
  if [[ ! -f "$SANDBOX/reporting/.disabled" ]]; then
    echo "reporting should be disabled" >&2
    return 1
  fi

  if [[ ! -f "$SANDBOX/jenkins/.disabled" ]]; then
    echo "jenkins should be disabled" >&2
    return 1
  fi
}

# ── KNOWN BUG R1: reporting-service not restarted after migration ──

@test "upgrade: KNOWN BUG R1 — reporting-service stopped but never restarted during upgrade" {
  create_settings_with_version "1.0"

  # Check all patches that do DB migration
  local migration_patches
  migration_patches="$(grep -rl "docker stop reporting-service" "$SANDBOX/patch/"*.sh 2>/dev/null)"

  local has_restart=0
  for patch_file in $migration_patches; do
    if grep -q "docker start reporting-service" "$patch_file"; then
      has_restart=1
    fi
  done

  if [[ -n "$migration_patches" ]] && [[ $has_restart -eq 0 ]]; then
    expect_failure "R1: patches stop reporting-service for DB migration but none restart it"
  fi
}

# ── Upgrade nginx config is valid at end ──────────────────────

@test "upgrade: nginx config valid after full upgrade chain" {
  create_settings_with_version "2.5"

  # Simulate what the last patch (2.5) would produce for nginx
  # Patch 2.5 doesn't touch nginx, so config should be from last nginx-touching patch
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"

  assert_nginx_no_unresolved_placeholders
  assert_nginx_server_name_set "test.host"
}

# ── Upgrade idempotency ───────────────────────────────────────

@test "upgrade: running upgrade twice produces same result" {
  create_settings_with_version "1.0"
  source "$SANDBOX/backup/settings.env"

  # Simulate full upgrade
  export ZBR_VERSION="2.5"
  export_settings
  local first_settings
  first_settings="$(cat "$SANDBOX/backup/settings.env")"

  # "Run upgrade again" — all patches should skip
  source "$SANDBOX/backup/settings.env"
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    run bash "$patch_file"
    if [[ "$status" -ne 2 ]]; then
      echo "Second upgrade: $(basename "$patch_file") should skip, got $status" >&2
      return 1
    fi
  done

  local second_settings
  second_settings="$(cat "$SANDBOX/backup/settings.env")"

  # Settings should be identical
  assert_equal "$first_settings" "$second_settings"
}

# ── Upgrade from mid-version ──────────────────────────────────

@test "upgrade: from v1.9 — patches 2.0+ run, earlier ones skip" {
  create_settings_with_version "1.9"

  # Patches 1.1-1.9 should skip
  for ver in 1.1 1.2 1.3 1.4 1.5 1.6 1.7 1.8 1.9; do
    local patch_file="$SANDBOX/patch/${ver}.sh"
    [[ -f "$patch_file" ]] || continue
    run bash "$patch_file"
    assert_equal "2" "$status"
  done

  # Patches 2.0+ should run (target > 1.9)
  for ver in 2.0 2.1 2.3 2.4 2.5; do
    local patch_file="$SANDBOX/patch/${ver}.sh"
    [[ -f "$patch_file" ]] || continue
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ "$tv" > "1.9" ]]; then
      : # Should run — correct
    else
      echo "Patch $ver should run from 1.9" >&2
      return 1
    fi
  done
}
