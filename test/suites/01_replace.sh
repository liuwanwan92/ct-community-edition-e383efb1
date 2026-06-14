#!/usr/bin/env bash
# Suite 01 — replace() correctness (patch/utility.sh).
#
# replace() is the workhorse behind every generated config. Its silent-no-op behaviour (returns 0,
# changes nothing when the old literal is absent) is the root cause of "script succeeded but a config
# value was never actually applied". These tests pin both the correct behaviour and that footgun.

test_replace_substitutes_all_occurrences() {
  source "$REPO_ROOT/patch/utility.sh"
  local f="$SANDBOX_BASE/f"; printf 'a localhost b localhost\n' > "$f"
  replace "$f" "localhost" "host.example"
  assert_file_contains "$f" "a host.example b host.example"
  assert_file_not_contains "$f" "localhost"
}

test_replace_handles_nginx_special_chars() {
  # The reverse-proxy substitutions include literals with $ and ; — make sure replace() treats them
  # literally (it uses quoted parameter expansion, not globbing).
  source "$REPO_ROOT/patch/utility.sh"
  local f="$SANDBOX_BASE/f"; printf 'set $upstream_default default-proxy-server;\n' > "$f"
  replace "$f" 'set $upstream_default default-proxy-server;' ''
  assert_file_not_contains "$f" "default-proxy-server"
}

test_replace_silent_noop_is_the_footgun() {
  # Documents the dangerous part: a missing old-literal is NOT an error — it just does nothing.
  # This is exactly how template drift makes setup/patches "succeed" while leaving config unapplied.
  source "$REPO_ROOT/patch/utility.sh"
  local f="$SANDBOX_BASE/f"; printf 'KEY=value\n' > "$f"
  local before; before="$(cat "$f")"
  run_cmd replace "$f" "MISSING_LITERAL" "REPLACEMENT"
  assert_status 0
  assert_eq "$(cat "$f")" "$before"
}
