#!/usr/bin/env bats
# tests/unit/test-replace-idempotency.bats — Tests for replace() idempotency
# This is the CORE test file for the "script succeeds but environment is broken" problem.

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/nginx-validator
  load ../lib/fixture-manager
}

teardown() {
  teardown_sandbox
}

# ── Basic idempotency ─────────────────────────────────────────

@test "replace idempotency: same input produces same output on re-run" {
  local template="server_name localhost"
  echo "$template" > "$SANDBOX/test.conf"

  # First run
  replace "$SANDBOX/test.conf" "localhost" "myhost.example.com"
  local first_result
  first_result="$(cat "$SANDBOX/test.conf")"

  # Second run (placeholder already replaced)
  replace "$SANDBOX/test.conf" "localhost" "myhost.example.com"
  local second_result
  second_result="$(cat "$SANDBOX/test.conf")"

  assert_equal "$first_result" "$second_result"
}

@test "replace idempotency: replacing already-replaced value is a no-op" {
  echo "proxy_pass http://zebrunner-proxy:80;" > "$SANDBOX/test.conf"
  replace "$SANDBOX/test.conf" "default-proxy-server" "zebrunner-proxy:80"
  assert_file_contains "$SANDBOX/test.conf" "zebrunner-proxy:80"
}

# ── NGINX template rebuild idempotency ────────────────────────
# This tests the pattern in patches 1.1/1.9/2.0/2.3 where they
# cp from .original and then apply replace() calls.

@test "nginx rebuild idempotency: rebuild + replace gives same result twice" {
  # Simulate what patches do: copy template then replace
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"

  if [[ $ZBR_REPORTING_ENABLED -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"
  fi

  local first_result
  first_result="$(cat "$SANDBOX/nginx/conf.d/default.conf")"

  # Second run: rebuild from .original and apply same replaces
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"

  if [[ $ZBR_REPORTING_ENABLED -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"
  fi

  local second_result
  second_result="$(cat "$SANDBOX/nginx/conf.d/default.conf")"

  assert_equal "$first_result" "$second_result"
}

@test "KNOWN BUG R2: rebuild from .original discards previous custom changes" {
  # Simulate a scenario where a previous patch added a custom nginx rule
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  echo "# Custom rule added by some process" >> "$SANDBOX/nginx/conf.d/default.conf"

  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "Custom rule"

  # Now a patch rebuilds from .original — the custom rule is LOST
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"

  # The custom rule should be gone — this is the bug
  if grep -q "Custom rule" "$SANDBOX/nginx/conf.d/default.conf"; then
    return 0  # Custom rule survived — bug is fixed
  else
    expect_failure "R2: rebuild from .original discards custom modifications"
  fi
}

# ── Known bug R3: replace() silent failure ────────────────────

@test "KNOWN BUG R3: replace silently does nothing when placeholder already replaced" {
  echo "proxy_pass http://zebrunner-proxy:80;" > "$SANDBOX/test.conf"

  # First replace: works fine
  replace "$SANDBOX/test.conf" "default-proxy-server" "zebrunner-proxy:80"

  # Second replace with a DIFFERENT value — should this update? No!
  # Because the placeholder "default-proxy-server" is already gone,
  # the replace silently does nothing. The new value is never applied.
  local before
  before="$(cat "$SANDBOX/test.conf")"

  replace "$SANDBOX/test.conf" "default-proxy-server" "new-upstream:9090"

  local after
  after="$(cat "$SANDBOX/test.conf")"

  # The file is unchanged — the new upstream was never set
  if [[ "$before" == "$after" ]]; then
    # File unchanged = replace was silently a no-op
    # This is the expected (buggy) behavior
    expect_failure "R3: replace() silently fails when placeholder already replaced, new value ignored"
  else
    # If file changed, the bug is somehow fixed
    assert_file_contains "$SANDBOX/test.conf" "new-upstream:9090"
  fi
}

# ── KNOWN BUG R8: listen port inconsistency ───────────────────

@test "KNOWN BUG R8: patch 1.1 changes listen to ZBR_PORT but later patches keep listen 80" {
  # Patch 1.1 does: replace "listen 80" "listen '$ZBR_PORT'"
  # But patches 1.9, 2.0, 2.3 do: replace "listen 80" "listen 80 ssl" (keeps 80)
  # This means after patch 1.1 the port is ZBR_PORT, but after 1.9+ it's 80 again

  export ZBR_PORT="8080"

  # Simulate patch 1.1 behavior
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen '$ZBR_PORT'"

  # After 1.1: listen should be 8080
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "listen '8080'"

  # Now simulate patch 1.9: rebuilds from original and replaces
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"
  # 1.9 does NOT change the listen port from 80

  # After 1.9: listen is back to 80 (the 8080 from 1.1 was lost)
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "listen 80"

  # This is inconsistent — port was 8080 after 1.1, but 80 after 1.9
  expect_failure "R8: patch 1.1 sets listen to ZBR_PORT but 1.9+ reverts to listen 80"
}

# ── SSL replace idempotency ───────────────────────────────────

@test "SSL replace idempotency: running SSL enables twice gives same result" {
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"

  # Enable SSL (same logic as setup() and patches)
  replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen 80 ssl"
  replace "$SANDBOX/nginx/conf.d/default.conf" "#    ssl_" "    ssl_"

  local first
  first="$(cat "$SANDBOX/nginx/conf.d/default.conf")"

  # Run again from template
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen 80 ssl"
  replace "$SANDBOX/nginx/conf.d/default.conf" "#    ssl_" "    ssl_"

  local second
  second="$(cat "$SANDBOX/nginx/conf.d/default.conf")"

  assert_equal "$first" "$second"
}

# ── Default proxy replace idempotency ─────────────────────────

@test "default proxy: all component combinations produce valid config" {
  # Test with Reporting enabled
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"
  assert_nginx_no_unresolved_placeholders "$SANDBOX/nginx/conf.d/default.conf"
}

@test "default proxy: MCloud-only (Reporting disabled)" {
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "stf-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "stf-proxy"
  assert_nginx_no_unresolved_placeholders "$SANDBOX/nginx/conf.d/default.conf"
}
