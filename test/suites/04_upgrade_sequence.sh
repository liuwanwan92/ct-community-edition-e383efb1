#!/usr/bin/env bash
# Suite 04 — upgrade migration ordering.
#
# Runs the REAL `./zebrunner.sh upgrade` from a fresh 1.0 install and asserts that the DB migrations
# are applied in the exact, hard-coded order the patch sequence implies. If a patch is reordered,
# dropped, or a migration is silently skipped (e.g. reporting disabled when it shouldn't be), the
# captured trace diverges and this fails — directly guarding "migration-order problems silently
# swallowed".

test_migrations_run_in_exact_order() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"

  run_cmd bash -c 'printf "y\nn\n" | ./zebrunner.sh upgrade'
  assert_status 0

  assert_trace_eq "reporting-1.12-db-migration.sql 347.sql reporting-1.20-db-migration.sql reporting-1.22-db-migration.sql reporting-1.24-db-migration.sql reporting-1.26-db-migration.sql"

  # the upgrade chain must have advanced the persisted version marker to the latest
  assert_file_contains "$SANDBOX/backup/settings.env" 'ZBR_VERSION="2.5"'
}
