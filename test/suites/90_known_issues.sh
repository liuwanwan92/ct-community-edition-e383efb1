#!/usr/bin/env bash
# Suite 90 — known latent product bugs, pinned as xfail regression stubs.
#
# These tests assert the CORRECT behaviour. They fail on the current code (reported as XFAIL, so the
# suite stays green) and document a real, unfixed bug. When a bug is fixed, its test starts passing
# and the runner reports XPASS — your cue to rename xfail_* -> test_* and make it a hard guard.
# See the plan / test/README.md for details on each.

# Bug #1: patch/1.4.sh:97 substitutes an *undefined* ${url}, blanking mcloud's STF_URL. patch/2.0.sh:85
# later re-defines ${url} and repairs it, so a COMPLETE upgrade ends up correct. The real hazard is a
# partial upgrade interrupted between 1.4 and 2.0 (a component stop/start or a failed migration
# mid-chain) — it leaves STF_URL blank and the mobile farm broken. Correct behaviour: STF_URL holds a
# real URL right after 1.4. xfail today (it is blank). This is exactly the "stopped mid-upgrade =>
# entrypoint unusable" class the suite targets.
xfail_partial_upgrade_through_1_4_blanks_mcloud_stf_url() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"
  # simulate an upgrade that halts after patch 1.4 (before 2.0 would repair the URL)
  run_cmd bash -c 'yes "" | { for p in 1.1 1.2 1.3 1.4; do patch/$p.sh; done; }'
  assert_file_contains "$SANDBOX/backup/settings.env" 'ZBR_VERSION="1.4"'   # sanity: we reached 1.4
  assert_file_contains "$SANDBOX/mcloud/variables.env" "STF_URL=http"        # fails: STF_URL was blanked
}

# Bug #2: patches 2.0-2.5 call `*/zebrunner.sh setup` without checking $?, so a failing sub-installer
# is swallowed and the version marker is still written. Correct behaviour: the upgrade aborts.
xfail_subinstaller_failure_aborts_upgrade() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"
  export ZBR_SUBMODULE_FAIL_RE='reporting setup'
  run_cmd bash -c 'printf "y\nn\n" | ./zebrunner.sh upgrade'
  assert_status 255
}

# Bug #3: the patch version guard uses a lexicographic string compare (`[[ TARGET > SOURCE ]]`), which
# breaks once minor versions reach two digits. Correct behaviour: 1.10 is newer than 1.9.
xfail_version_compare_is_numeric() {
  if [[ "1.10" > "1.9" ]]; then return 0; fi
  echo "ASSERT FAIL: lexicographic version gate treats '1.10' as NOT newer than '1.9'" >&2
  return 1
}

# Bug #4: upgrade()'s restart decision keys off a single hard-coded p2_5 variable (zebrunner.sh:538);
# appending a new patch without bumping it silently misfires the restart gate. Demonstrating this
# requires adding a patch beyond 2.5, so it is documented here as a skip rather than executed.
test_p2_5_restart_gate_is_a_single_point_of_failure() {
  skip "restart gate keys off the single p2_5 var (zebrunner.sh:538); needs an appended patch to demonstrate — see plan bug #4 / README"
}
