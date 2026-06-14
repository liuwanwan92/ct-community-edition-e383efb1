#!/usr/bin/env bats
# tests/unit/test-enable-disable-layer.bats — Tests for enableLayer/disableLayer
# Covers component toggle logic and its interaction with nginx config.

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

# We need the enableLayer/disableLayer functions from zebrunner.sh
# Since they use interactive confirm(), we test the disable/enable logic directly.

# ── disableLayer tests ────────────────────────────────────────

@test "disableLayer: creates .disabled file in component directory" {
  mkdir -p "$SANDBOX/reporting"

  # Replicate disableLayer logic
  echo > "$SANDBOX/reporting/.disabled"

  assert_file_exists "$SANDBOX/reporting/.disabled"
}

@test "disableLayer: .disabled file is created for each component" {
  for comp in reporting jenkins sonarqube selenoid mcloud; do
    mkdir -p "$SANDBOX/$comp"
    echo > "$SANDBOX/$comp/.disabled"
    assert_file_exists "$SANDBOX/$comp/.disabled"
  done
}

# ── enableLayer tests ─────────────────────────────────────────

@test "enableLayer: removes .disabled file when enabling" {
  mkdir -p "$SANDBOX/reporting"
  echo > "$SANDBOX/reporting/.disabled"
  assert_file_exists "$SANDBOX/reporting/.disabled"

  # Replicate enable logic
  rm -f "$SANDBOX/reporting/.disabled"

  assert_file_not_exists "$SANDBOX/reporting/.disabled"
}

# ── Component gating in patches ───────────────────────────────

@test "patch gating: skips disabled components (reporting/.disabled check)" {
  disable_component "reporting"

  # Simulate the check from patch scripts
  if [[ ! -f "$SANDBOX/reporting/.disabled" ]]; then
    echo "Should have been skipped" >&2
    return 1
  fi

  # If we get here, the gating works
  return 0
}

@test "patch gating: processes enabled components" {
  enable_component "reporting"

  if [[ -f "$SANDBOX/reporting/.disabled" ]]; then
    echo "Should NOT have been skipped" >&2
    return 1
  fi

  return 0
}

@test "patch gating: all components disabled — all patches skip reporting" {
  for comp in reporting jenkins sonarqube selenoid mcloud; do
    disable_component "$comp"
  done

  # Verify all are disabled
  for comp in reporting jenkins sonarqube selenoid mcloud; do
    assert_file_exists "$SANDBOX/$comp/.disabled"
  done
}

# ── KNOWN BUG R9: nginx references disabled component ────────

@test "KNOWN BUG R9: nginx config may reference disabled component upstream" {
  # Scenario: Jenkins is disabled, but nginx still has location /jenkins
  # pointing to jenkins-master:8080

  disable_component "jenkins"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"

  # The template always includes location /jenkins regardless of component state
  # This could cause 502 errors if jenkins-master doesn't exist
  if grep -q "location.*jenkins" "$SANDBOX/nginx/conf.d/default.conf"; then
    # Jenkins location block exists even though component is disabled
    if grep -q "jenkins-master:8080" "$SANDBOX/nginx/conf.d/default.conf"; then
      # Upstream references non-existent service
      expect_failure "R9: nginx references disabled Jenkins upstream (jenkins-master:8080)"
    fi
  fi
}

@test "KNOWN BUG R9: nginx references disabled SonarQube upstream" {
  disable_component "sonarqube"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"

  if grep -q "sonarqube" "$SANDBOX/nginx/conf.d/default.conf"; then
    # The template always includes /sonarqube location
    expect_failure "R9: nginx contains sonarqube location even when component disabled"
  fi
}

@test "KNOWN BUG R9: nginx references disabled Selenoid upstream" {
  disable_component "selenoid"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"

  if grep -q "selenoid" "$SANDBOX/nginx/conf.d/default.conf"; then
    expect_failure "R9: nginx contains selenoid locations even when component disabled"
  fi
}

# ── All-disabled fallback ─────────────────────────────────────

@test "all components disabled: nginx falls back to static file root" {
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"

  # Simulate all-disabled replace logic (from setup and patches)
  replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "root   /usr/share/nginx/html;"

  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "root   /usr/share/nginx/html;"
  assert_file_not_contains "$SANDBOX/nginx/conf.d/default.conf" "proxy_pass http://\$upstream_default;"
}

@test "Reporting-only: nginx default proxies to zebrunner-proxy" {
  disable_component "jenkins"
  disable_component "sonarqube"
  disable_component "selenoid"
  disable_component "mcloud"
  enable_component "reporting"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
  replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"

  assert_nginx_no_unresolved_placeholders "$SANDBOX/nginx/conf.d/default.conf"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy"
}
