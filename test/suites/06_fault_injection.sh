#!/usr/bin/env bash
# Suite 06 — fault injection: prove the harness actually CATCHES the silent-failure class.
#
# A test suite for "script succeeds but env is broken" is only credible if it goes red when the env
# is actually broken. These two tests inject realistic faults and assert they are detected.

# Fault 1: template drift makes a placeholder-resolving replace() silently no-op. setup still exits 0
# (the footgun), but the rendered reverse-proxy config is left with an unresolved upstream -> the
# default location would 502. We assert both: setup "succeeded" AND the breakage is visible.
test_silent_proxy_breakage_is_detected() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"

  # drift the placeholder the reporting branch expects, so its replace() finds nothing
  drift_template "$SANDBOX/nginx/conf.d/default.conf.original" "default-proxy-server" "drifted-proxy-server"

  run_cmd bash -c 'yes "" | ./zebrunner.sh setup'
  assert_status 0   # script reports success...

  local conf="$SANDBOX/nginx/conf.d/default.conf"
  # ...but the upstream was never resolved: an unresolved placeholder leaked into the live config.
  assert_file_contains "$conf" "drifted-proxy-server"
}

# Fault 2: a real DB migration fails (postgres unavailable). The 1.x exit-code contract must surface
# it: the patch returns 1 and the parent aborts the upgrade with a clear message — NOT a silent
# success. (Contrast suite 90, where the 2.x patches DO swallow sub-installer failures.)
test_migration_failure_aborts_upgrade() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"
  export ZBR_DOCKER_FAIL_RE='psql.*reporting-1.12'

  run_cmd bash -c 'printf "y\nn\n" | ./zebrunner.sh upgrade'
  assert_status 255
  assert_contains "$output" "1.1 patchset was not applied correctly"

  # the failure must NOT have advanced the version marker
  assert_file_contains "$SANDBOX/backup/settings.env" 'ZBR_VERSION="1.0"'
}
