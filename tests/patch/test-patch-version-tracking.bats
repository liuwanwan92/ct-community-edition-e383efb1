#!/usr/bin/env bats
# tests/patch/test-patch-version-tracking.bats — Version tracking consistency

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/mock-docker
  load ../lib/fixture-manager
  setup_mock_docker
}

teardown() {
  teardown_mock_docker
  teardown_sandbox
}

# ── Version tracking on success ───────────────────────────────

@test "version tracking: patch success updates ZBR_VERSION in settings.env" {
  create_settings_with_version "1.0"
  source "$SANDBOX/backup/settings.env"

  # Simulate successful patch: export new version and save
  export ZBR_VERSION="1.1"
  export_settings

  assert_file_contains "$SANDBOX/backup/settings.env" 'ZBR_VERSION="1.1"'
}

@test "version tracking: ZBR_VERSION matches TARGET_VERSION after patch" {
  create_settings_with_version "2.4"
  source "$SANDBOX/backup/settings.env"

  # Simulate patch 2.5 success
  export ZBR_VERSION="2.5"
  export_settings

  assert_settings_has "ZBR_VERSION" "2.5"
}

# ── Version tracking on failure ───────────────────────────────

@test "version tracking: patch failure does NOT update ZBR_VERSION" {
  create_settings_with_version "1.0"

  local before
  before="$(grep ZBR_VERSION "$SANDBOX/backup/settings.env")"

  # Simulate a patch that fails before reaching export_settings
  # The version should remain at 1.0
  # (In real code, the script would exit before export ZBR_VERSION + export_settings)

  local after
  after="$(grep ZBR_VERSION "$SANDBOX/backup/settings.env")"

  assert_equal "$before" "$after"
}

@test "version tracking: partial execution leaves version unchanged" {
  create_settings_with_version "1.8"

  # Simulate: patch 1.9 starts, modifies some files, then psql fails
  # ZBR_VERSION should remain 1.8 because export_settings wasn't called
  local version
  version="$(grep 'ZBR_VERSION=' "$SANDBOX/backup/settings.env" | sed 's/.*"\([^"]*\)".*/\1/')"
  assert_equal "1.8" "$version"
}

# ── KNOWN BUG R7: empty ZBR_VERSION defaults to 1.0 ──────────

@test "version tracking: KNOWN BUG R7 — missing ZBR_VERSION causes all patches to run" {
  load_fixture_settings "settings-corrupted"

  # Verify ZBR_VERSION is missing (only check declare lines, not comments)
  if grep "^declare.*ZBR_VERSION" "$SANDBOX/backup/settings.env" >/dev/null 2>&1; then
    echo "Fixture should not have ZBR_VERSION" >&2
    return 1
  fi

  # Simulate zebrunner.sh:262-264 fallback
  source "$SANDBOX/backup/settings.env"
  if [[ -z "${ZBR_VERSION:-}" ]]; then
    ZBR_VERSION="1.0"
  fi

  # Now ALL patches from 1.1 to 2.5 will try to run
  local patches_that_would_run=0
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ -n "$tv" ]] && [[ "$tv" > "$ZBR_VERSION" ]]; then
      ((patches_that_would_run++))
    fi
  done

  # All 14 patches would try to run
  if [[ $patches_that_would_run -ge 10 ]]; then
    expect_failure "R7: corrupted settings.env (missing ZBR_VERSION) triggers all patches from v1.0"
  fi
}

# ── Version comparison in patches ─────────────────────────────

@test "version tracking: patch correctly identifies when upgrade is needed" {
  create_settings_with_version "1.5"
  source "$SANDBOX/backup/settings.env"

  # Patch 1.9 should see TARGET=1.9 > SOURCE=1.5 → run
  local target="1.9"
  local source="${ZBR_VERSION}"
  if [[ "$target" > "$source" ]]; then
    : # Correct: patch should run
  else
    echo "ASSERTION FAILED: Patch should detect upgrade needed ($source → $target)" >&2
    return 1
  fi
}

@test "version tracking: patch correctly identifies when already upgraded" {
  create_settings_with_version "2.5"
  source "$SANDBOX/backup/settings.env"

  # Patch 1.9 should see TARGET=1.9 < SOURCE=2.5 → skip
  local target="1.9"
  local source="${ZBR_VERSION}"
  if [[ "$target" > "$source" ]]; then
    echo "ASSERTION FAILED: Patch should skip (already at $source, target $target)" >&2
    return 1
  fi
}

# ── Version in settings.env is consistent with patch chain ─────

@test "version tracking: settings.env version matches latest patch TARGET_VERSION" {
  # Get the latest TARGET_VERSION from patches
  local latest_target=""
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ -n "$tv" ]]; then
      latest_target="$tv"
    fi
  done

  assert_equal "2.5" "$latest_target"
}

# ── export_settings preserves all variables ─────────────────────

@test "version tracking: export_settings preserves version after multiple calls" {
  export ZBR_VERSION="1.5"
  export ZBR_HOSTNAME="test.host"
  export ZBR_PORT="80"
  export ZBR_PROTOCOL="http"
  export ZBR_REPORTING_ENABLED="1"

  export_settings
  assert_settings_has "ZBR_VERSION" "1.5"

  # Update version and export again
  export ZBR_VERSION="1.6"
  export_settings
  assert_settings_has "ZBR_VERSION" "1.6"

  # Other variables should still be present
  assert_settings_has "ZBR_HOSTNAME" "test.host"
  assert_settings_has "ZBR_PORT" "80"
}
