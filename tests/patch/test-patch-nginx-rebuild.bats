#!/usr/bin/env bats
# tests/patch/test-patch-nginx-rebuild.bats — Nginx config after patches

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

# Helper: simulate the nginx rebuild that each patch does
rebuild_nginx() {
  local protocol="${1:-http}"
  local hostname="${2:-test.zebrunner.local}"
  local reporting="${3:-1}"
  local mcloud="${4:-1}"
  local jenkins="${5:-1}"
  local sonarqube="${6:-1}"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name '$hostname'"

  if [[ "$protocol" == "https" ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen 80 ssl"
    replace "$SANDBOX/nginx/conf.d/default.conf" "#    ssl_" "    ssl_"
    replace "$SANDBOX/nginx/conf.d/default.conf" "http://jenkins-master:8080;" "https://jenkins-master:8443;"
    replace "$SANDBOX/nginx/conf.d/default.conf" "upstream_sonar http://127.0.0.1:80;" "upstream_sonar https://127.0.0.1:80;"
    replace "$SANDBOX/nginx/conf.d/default.conf" "upstream_mcloud http://127.0.0.1:80;" "upstream_mcloud https://127.0.0.1:80;"
  fi

  if [[ "$reporting" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"
  elif [[ "$mcloud" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "stf-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "stf-proxy"
  elif [[ "$jenkins" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" 'set $upstream_default default-proxy-server;' ""
    replace "$SANDBOX/nginx/conf.d/default.conf" "proxy_set_header Host default-proxy-host;" ""
    replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "rewrite / /jenkins;"
  elif [[ "$sonarqube" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" 'set $upstream_default default-proxy-server;' ""
    replace "$SANDBOX/nginx/conf.d/default.conf" "proxy_set_header Host default-proxy-host;" ""
    replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "rewrite / /sonarqube;"
  fi
}

# ── Nginx after patch rebuild is valid ────────────────────────

@test "nginx rebuild: after rebuild, no unresolved placeholders" {
  rebuild_nginx "http" "myhost.com" 1 1 1 1
  assert_nginx_no_unresolved_placeholders
}

@test "nginx rebuild: server_name properly set after rebuild" {
  rebuild_nginx "http" "custom.host.com" 1 1 1 1
  assert_nginx_server_name_set "custom.host.com"
}

# ── SSL configuration ─────────────────────────────────────────

@test "nginx rebuild: HTTPS mode enables SSL and all upstream use HTTPS" {
  rebuild_nginx "https" "host" 1 1 1 1
  assert_nginx_ssl_enabled
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "https://jenkins-master:8443"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "upstream_sonar https://127.0.0.1:80"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "upstream_mcloud https://127.0.0.1:80"
}

# ── KNOWN BUG R8: listen port inconsistency ───────────────────

@test "nginx rebuild: KNOWN BUG R8 — patch 1.1 uses ZBR_PORT but 1.9+ use 80" {
  export ZBR_PORT="9090"

  # Simulate patch 1.1 behavior (from patch/1.1.sh:42)
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen '${ZBR_PORT}'"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "listen '9090'"

  # Simulate patch 1.9+ behavior (from patch/1.9.sh:25-26)
  # They rebuild from original and DON'T change listen port
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'test.host'"
  # Note: NO listen port replacement in 1.9+

  # Port reverted to 80
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "listen 80"

  expect_failure "R8: port 9090 set by patch 1.1 is lost when patch 1.9+ rebuilds from original"
}

# ── All component combos produce valid nginx ──────────────────

@test "nginx rebuild: Reporting only → valid config" {
  rebuild_nginx "http" "host" 1 0 0 0
  assert_nginx_no_unresolved_placeholders
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy"
}

@test "nginx rebuild: MCloud + Selenoid (no Reporting) → valid config" {
  rebuild_nginx "http" "host" 0 1 0 0
  assert_nginx_no_unresolved_placeholders
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "stf-proxy"
}

@test "nginx rebuild: Jenkins + SonarQube only → valid config" {
  rebuild_nginx "http" "host" 0 0 1 1
  assert_nginx_no_unresolved_placeholders
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rewrite / /jenkins"
}

@test "nginx rebuild: SonarQube only → valid config" {
  rebuild_nginx "http" "host" 0 0 0 1
  assert_nginx_no_unresolved_placeholders
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rewrite / /sonarqube"
}

# ── Nginx rebuild preserves essential structure ───────────────

@test "nginx rebuild: essential location blocks preserved" {
  rebuild_nginx "http" "host" 1 1 1 1

  local required_locations=(
    "/sonarqube"
    "/jenkins"
    "/selenoid"
    "/ws/vnc"
    "/stf"
    "/mcloud"
    "/grid"
    "/video/"
  )

  for loc in "${required_locations[@]}"; do
    assert_nginx_has_location "$loc"
  done
}

@test "nginx rebuild: Docker DNS resolver preserved" {
  rebuild_nginx "http" "host" 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "resolver 127.0.0.11"
}

@test "nginx rebuild: client_max_body_size preserved" {
  rebuild_nginx "http" "host" 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "client_max_body_size 1024M"
}

# ── KNOWN BUG R2: rebuild discards custom changes ─────────────

@test "nginx rebuild: KNOWN BUG R2 — rebuild from .original loses custom additions" {
  # Simulate: a previous process added a custom location block
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  echo "" >> "$SANDBOX/nginx/conf.d/default.conf"
  echo "    # Custom: API rate limiting" >> "$SANDBOX/nginx/conf.d/default.conf"
  echo "    location /api/v1/rate-limited {" >> "$SANDBOX/nginx/conf.d/default.conf"
  echo "        limit_req zone=api burst=20;" >> "$SANDBOX/nginx/conf.d/default.conf"
  echo "    }" >> "$SANDBOX/nginx/conf.d/default.conf"

  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rate-limited"

  # A patch rebuilds from .original — custom block is lost
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name 'host'"

  if grep -q "rate-limited" "$SANDBOX/nginx/conf.d/default.conf"; then
    return 0  # Custom block survived — bug fixed
  else
    expect_failure "R2: custom nginx additions lost after patch rebuilds from .original"
  fi
}
