#!/usr/bin/env bash
# Suite 03 — setup idempotency.
#
# Re-running the installer (a common real-world action: re-run after a tweak, or a config-management
# loop) must converge: the rendered reverse-proxy config and the persisted settings must be
# byte-identical on the second run, and component enable/disable markers must be consistent. Drift
# between runs is how "re-running the same flow" silently changes the environment.

test_setup_is_idempotent() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"

  run_cmd bash -c 'yes "" | ./zebrunner.sh setup'
  assert_status 0
  cp "$SANDBOX/nginx/conf.d/default.conf" "$SANDBOX_BASE/conf1"
  cp "$SANDBOX/backup/settings.env"       "$SANDBOX_BASE/env1"

  run_cmd bash -c 'yes "" | ./zebrunner.sh setup'
  assert_status 0
  cp "$SANDBOX/nginx/conf.d/default.conf" "$SANDBOX_BASE/conf2"
  cp "$SANDBOX/backup/settings.env"       "$SANDBOX_BASE/env2"

  assert_files_identical "$SANDBOX_BASE/conf1" "$SANDBOX_BASE/conf2"
  assert_files_identical "$SANDBOX_BASE/env1"  "$SANDBOX_BASE/env2"

  # all layers enabled in the seed -> no .disabled markers left behind
  assert_file_absent "$SANDBOX/reporting/.disabled"
  assert_file_absent "$SANDBOX/mcloud/.disabled"
}
