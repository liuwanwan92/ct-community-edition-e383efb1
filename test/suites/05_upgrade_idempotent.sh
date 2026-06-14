#!/usr/bin/env bash
# Suite 05 — upgrade idempotency.
#
# Running `./zebrunner.sh upgrade` again on an already-current install must be a clean no-op: every
# patch reports "nothing to do", NO migration is re-applied, the version marker is unchanged, and the
# generated configs are untouched. This is the guard against repeated upgrades silently re-running
# migrations or mutating a healthy environment.

test_second_upgrade_is_a_noop() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"

  # First upgrade: applies everything, advances to 2.5.
  run_cmd bash -c 'printf "y\nn\n" | ./zebrunner.sh upgrade'
  assert_status 0
  cp "$SANDBOX/nginx/conf.d/default.conf" "$SANDBOX_BASE/conf1"
  cp "$SANDBOX/backup/settings.env"       "$SANDBOX_BASE/env1"

  # Measure ONLY the second run's migrations.
  : > "$ZBR_MIGRATION_TRACE"

  # Second upgrade: every patch hits its version guard -> exits 2; parent prints "nothing was
  # upgraded" and exits -1 (255).
  run_cmd bash -c 'printf "y\nn\n" | ./zebrunner.sh upgrade'
  assert_status 255
  assert_contains "$output" "No need"

  # no migration re-applied on the second run
  assert_eq "$(tr -d '[:space:]' < "$ZBR_MIGRATION_TRACE")" "" "migrations re-ran on idempotent upgrade"

  # version marker + configs unchanged by the second run
  cp "$SANDBOX/backup/settings.env" "$SANDBOX_BASE/env2"
  assert_files_identical "$SANDBOX_BASE/env1" "$SANDBOX_BASE/env2"
  assert_files_identical "$SANDBOX_BASE/conf1" "$SANDBOX/nginx/conf.d/default.conf"
}
