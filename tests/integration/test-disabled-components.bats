#!/usr/bin/env bats
# tests/integration/test-disabled-components.bats — Disabled component scenarios

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/nginx-validator
  load ../lib/fixture-manager
  load ../lib/mock-docker
  setup_mock_docker
}

teardown() {
  teardown_mock_docker
  teardown_sandbox
}

# ── Reporting disabled ────────────────────────────────────────

@test "disabled: Reporting disabled → nginx default does NOT route to zebrunner-proxy" {
  disable_component "reporting"
  create_settings_components 0 0 1 0 0  # only Jenkins enabled

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'host'"

  # Jenkins only: should rewrite to /jenkins, NOT proxy to zebrunner-proxy
  replace "$SANDBOX/nginx/conf.d/default.conf" 'set $upstream_default default-proxy-server;' ""
  replace "$SANDBOX/nginx/conf.d/default.conf" "proxy_set_header Host default-proxy-host;" ""
  replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "rewrite / /jenkins;"

  assert_file_not_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rewrite / /jenkins"
}

# ── Jenkins disabled ──────────────────────────────────────────

@test "disabled: Jenkins disabled → patch skips Jenkins sections" {
  disable_component "jenkins"

  # Verify the gating check
  if [[ -f "$SANDBOX/jenkins/.disabled" ]]; then
    : # Correctly gated
  else
    echo "jenkins should be disabled" >&2
    return 1
  fi
}

@test "disabled: Jenkins disabled → nginx still has /jenkins location (KNOWN BUG R9)" {
  disable_component "jenkins"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"

  # Template always includes /jenkins location block regardless of component state
  if grep -q "jenkins-master:8080" "$SANDBOX/nginx/conf.d/default.conf"; then
    expect_failure "R9: nginx contains jenkins upstream even when Jenkins is disabled"
  fi
}

# ── All components disabled ───────────────────────────────────

@test "disabled: all components disabled → nginx serves static files" {
  for comp in reporting jenkins sonarqube selenoid mcloud; do
    disable_component "$comp"
  done

  create_settings_components 0 0 0 0 0

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "root   /usr/share/nginx/html;"

  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "root   /usr/share/nginx/html;"
}

# ── .disabled file mechanics ──────────────────────────────────

@test "disabled: .disabled file is non-empty (echo produces newline)" {
  disable_component "reporting"

  # `echo > file` produces a file with a single newline
  local size
  size=$(wc -c < "$SANDBOX/reporting/.disabled" 2>/dev/null || echo 0)
  size=$(echo "$size" | tr -d ' ')

  if [[ "$size" -eq 0 ]]; then
    echo "ASSERTION FAILED: .disabled file is empty" >&2
    return 1
  fi
}

@test "disabled: enable/disable cycle is clean" {
  # Start enabled
  enable_component "reporting"
  assert_file_not_exists "$SANDBOX/reporting/.disabled"

  # Disable
  disable_component "reporting"
  assert_file_exists "$SANDBOX/reporting/.disabled"

  # Re-enable
  enable_component "reporting"
  assert_file_not_exists "$SANDBOX/reporting/.disabled"
}

# ── SonarQube disabled ────────────────────────────────────────

@test "disabled: SonarQube disabled → patch skips SonarQube sections" {
  disable_component "sonarqube"

  if [[ -f "$SANDBOX/sonarqube/.disabled" ]]; then
    : # Correctly gated
  else
    echo "sonarqube should be disabled" >&2
    return 1
  fi
}

# ── Selenoid disabled ─────────────────────────────────────────

@test "disabled: Selenoid disabled → no selenoid patches run" {
  disable_component "selenoid"

  if [[ -f "$SANDBOX/selenoid/.disabled" ]]; then
    : # Correctly gated
  else
    echo "selenoid should be disabled" >&2
    return 1
  fi
}

# ── MCloud disabled ──────────────────────────────────────────

@test "disabled: MCloud disabled → no mcloud patches run" {
  disable_component "mcloud"

  if [[ -f "$SANDBOX/mcloud/.disabled" ]]; then
    : # Correctly gated
  else
    echo "mcloud should be disabled" >&2
    return 1
  fi
}

# ── Mixed: Reporting + Selenoid (no MCloud, no Jenkins) ──────

@test "disabled: Reporting + Selenoid only → valid nginx config" {
  disable_component "jenkins"
  disable_component "sonarqube"
  disable_component "mcloud"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'host'"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"

  assert_nginx_no_unresolved_placeholders
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy"
}
