#!/usr/bin/env bats
# tests/patch/test-patch-chain.bats — Patch chain order and completeness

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

# ── Static analysis of patch chain ────────────────────────────

@test "patch chain: all expected patches exist (1.1 through 2.5)" {
  local expected_patches=(1.1 1.2 1.3 1.4 1.5 1.6 1.7 1.8 1.9 2.0 2.1 2.3 2.4 2.5)

  for ver in "${expected_patches[@]}"; do
    if [[ ! -f "$SANDBOX/patch/${ver}.sh" ]]; then
      echo "ASSERTION FAILED: Missing patch: patch/${ver}.sh" >&2
      return 1
    fi
  done
}

@test "patch chain: TARGET_VERSION is strictly increasing across all patches" {
  local prev=""
  local all_ok=1

  for patch_file in "$SANDBOX/patch"/1.1.sh "$SANDBOX/patch"/1.2.sh "$SANDBOX/patch"/1.3.sh \
                    "$SANDBOX/patch"/1.4.sh "$SANDBOX/patch"/1.5.sh "$SANDBOX/patch"/1.6.sh \
                    "$SANDBOX/patch"/1.7.sh "$SANDBOX/patch"/1.8.sh "$SANDBOX/patch"/1.9.sh \
                    "$SANDBOX/patch"/2.0.sh "$SANDBOX/patch"/2.1.sh "$SANDBOX/patch"/2.3.sh \
                    "$SANDBOX/patch"/2.4.sh "$SANDBOX/patch"/2.5.sh; do
    [[ -f "$patch_file" ]] || continue
    local tv
    tv="$(grep "^TARGET_VERSION=" "$patch_file" | head -1 | cut -d= -f2)"
    if [[ -z "$tv" ]]; then
      echo "WARNING: No TARGET_VERSION in $(basename "$patch_file")" >&2
      continue
    fi
    if [[ -n "$prev" ]]; then
      if ! [[ "$tv" > "$prev" ]]; then
        echo "FAIL: $prev → $tv not increasing in $(basename "$patch_file")" >&2
        all_ok=0
      fi
    fi
    prev="$tv"
  done

  assert_equal "1" "$all_ok"
}

@test "patch chain: every patch sources backup/settings.env" {
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    if ! grep -q "source backup/settings.env" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does not source backup/settings.env" >&2
      return 1
    fi
  done
}

@test "patch chain: every patch exports ZBR_VERSION on success" {
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    if ! grep -q "export ZBR_VERSION" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does not export ZBR_VERSION" >&2
      return 1
    fi
  done
}

@test "patch chain: every patch calls export_settings" {
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    if ! grep -q "export_settings" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does not call export_settings" >&2
      return 1
    fi
  done
}

@test "patch chain: every patch has version skip check (exit 2)" {
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    if ! grep -q "exit 2" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does not have exit 2 skip" >&2
      return 1
    fi
  done
}

# ── DB migration SQL files ────────────────────────────────────

@test "patch chain: SQL migration files referenced by patches exist" {
  # Check patches that reference SQL files
  local sql_refs
  sql_refs="$(grep -rh "reporting-.*-db-migration.sql" "$SANDBOX/patch/"*.sh 2>/dev/null | \
              grep -o 'reporting-[0-9.]*-db-migration.sql' | sort -u)"

  for sql_file in $sql_refs; do
    if [[ ! -f "$SANDBOX/patch/sql/$sql_file" ]]; then
      echo "ASSERTION FAILED: Referenced SQL missing: patch/sql/$sql_file" >&2
      return 1
    fi
  done
}

@test "patch chain: DB migration patches stop reporting-service before migration" {
  # Patches that do DB migration should stop reporting-service first
  local db_patches
  db_patches="$(grep -rl "reporting-.*-db-migration.sql" "$SANDBOX/patch/"*.sh 2>/dev/null)"

  for patch_file in $db_patches; do
    if ! grep -q "docker stop reporting-service" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does DB migration but doesn't stop reporting-service" >&2
      return 1
    fi
  done
}

# ── KNOWN BUG R1: patches don't restart reporting-service ─────

@test "KNOWN BUG R1: DB migration patches stop but never restart reporting-service" {
  local db_patches
  db_patches="$(grep -rl "docker stop reporting-service" "$SANDBOX/patch/"*.sh 2>/dev/null)"

  local has_bug=0
  for patch_file in $db_patches; do
    if grep -q "docker stop reporting-service" "$patch_file"; then
      if ! grep -q "docker start reporting-service" "$patch_file"; then
        has_bug=1
      fi
    fi
  done

  if [[ $has_bug -eq 1 ]]; then
    expect_failure "R1: patches stop reporting-service for DB migration but never restart it"
  fi
}

# ── KNOWN BUG R4: patch 2.3 destroys SonarQube data ──────────

@test "KNOWN BUG R4: patch 2.3 force-removes SonarQube container and volumes" {
  if [[ -f "$SANDBOX/patch/2.3.sh" ]]; then
    if grep -q "docker rm -f sonarqube" "$SANDBOX/patch/2.3.sh" && \
       grep -q "docker volume rm" "$SANDBOX/patch/2.3.sh"; then
      expect_failure "R4: patch 2.3 force-removes sonarqube container AND volumes (data loss risk)"
    fi
  fi
}

# ── Patch sources utility.sh ──────────────────────────────────

@test "patch chain: every patch sources patch/utility.sh" {
  for patch_file in "$SANDBOX/patch"/[0-9]*.sh; do
    [[ -f "$patch_file" ]] || continue
    if ! grep -q "source patch/utility.sh" "$patch_file"; then
      echo "ASSERTION FAILED: $(basename "$patch_file") does not source utility.sh" >&2
      return 1
    fi
  done
}
