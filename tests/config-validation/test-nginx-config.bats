#!/usr/bin/env bats
# tests/config-validation/test-nginx-config.bats — NGINX configuration completeness
# Validates that nginx config is properly generated for all component combinations.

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

# Helper: apply the standard nginx config generation (same as setup/patches do)
generate_nginx_config() {
  local protocol="${1:-http}"
  local hostname="${2:-test.zebrunner.local}"
  local port="${3:-80}"
  local reporting="${4:-1}"
  local mcloud="${5:-1}"
  local jenkins="${6:-1}"
  local sonarqube="${7:-1}"
  local selenoid="${8:-1}"

  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name '$hostname'"

  if [[ "$protocol" == "https" ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen 80 ssl"
    replace "$SANDBOX/nginx/conf.d/default.conf" "#    ssl_" "    ssl_"
    replace "$SANDBOX/nginx/conf.d/default.conf" "http://jenkins-master:8080;" "https://jenkins-master:8443;"
    replace "$SANDBOX/nginx/conf.d/default.conf" "upstream_sonar http://127.0.0.1:80;" "upstream_sonar https://127.0.0.1:80;"
    replace "$SANDBOX/nginx/conf.d/default.conf" "upstream_mcloud http://127.0.0.1:80;" "upstream_mcloud https://127.0.0.1:80;"
    replace "$SANDBOX/nginx/conf.d/default.conf" "upstream_stf http://stf-proxy:80;" "upstream_stf https://stf-proxy:80;"
  fi

  # Default proxy based on enabled components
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
  else
    replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "root   /usr/share/nginx/html;"
  fi
}

# ── No unresolved placeholders ───────────────────────────────

@test "nginx config: no unresolved placeholders after full generation" {
  generate_nginx_config "http" "myhost.example.com" "80" 1 1 1 1 1
  assert_nginx_no_unresolved_placeholders
}

@test "nginx config: server_name is set (not localhost)" {
  generate_nginx_config "http" "myhost.example.com" "80" 1 1 1 1 1
  assert_nginx_server_name_set "myhost.example.com"
}

# ── Default route by component combination ────────────────────

@test "nginx config: Reporting enabled → default routes to zebrunner-proxy" {
  generate_nginx_config "http" "host" "80" 1 0 0 0 0
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy:80"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "zebrunner-proxy"
}

@test "nginx config: MCloud only (Reporting disabled) → default routes to stf-proxy" {
  generate_nginx_config "http" "host" "80" 0 1 0 0 0
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "stf-proxy:80"
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "stf-proxy"
}

@test "nginx config: Jenkins only → rewrite to /jenkins" {
  generate_nginx_config "http" "host" "80" 0 0 1 0 0
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rewrite / /jenkins;"
}

@test "nginx config: SonarQube only → rewrite to /sonarqube" {
  generate_nginx_config "http" "host" "80" 0 0 0 1 0
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "rewrite / /sonarqube;"
}

@test "nginx config: all disabled → static file root" {
  generate_nginx_config "http" "host" "80" 0 0 0 0 0
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "root   /usr/share/nginx/html;"
}

# ── SSL mode ──────────────────────────────────────────────────

@test "nginx config: HTTPS mode enables SSL" {
  generate_nginx_config "https" "host" "443" 1 1 1 1 1
  assert_nginx_ssl_enabled
}

@test "nginx config: HTTPS mode uses HTTPS for Jenkins upstream" {
  generate_nginx_config "https" "host" "443" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "https://jenkins-master:8443"
}

@test "nginx config: HTTPS mode uses HTTPS for SonarQube upstream" {
  generate_nginx_config "https" "host" "443" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "upstream_sonar https://127.0.0.1:80"
}

@test "nginx config: HTTPS mode uses HTTPS for MCloud upstream" {
  generate_nginx_config "https" "host" "443" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "upstream_mcloud https://127.0.0.1:80"
}

@test "nginx config: HTTPS mode uses HTTPS for STF upstream" {
  generate_nginx_config "https" "host" "443" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "upstream_stf https://stf-proxy:80"
}

@test "nginx config: HTTP mode does NOT enable SSL" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_ssl_disabled
}

# ── Service location blocks ──────────────────────────────────

@test "nginx config: SonarQube location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/sonarqube"
}

@test "nginx config: Jenkins location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/jenkins"
}

@test "nginx config: Selenoid location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/selenoid"
}

@test "nginx config: VNC WebSocket location present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/ws/vnc"
}

@test "nginx config: STF location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  # STF uses a regex location: location ~ /(stf|auth/mock|...)
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "stf"
}

@test "nginx config: MCloud location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/mcloud"
}

@test "nginx config: Grid static files location present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/grid"
}

@test "nginx config: Video location block present" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_nginx_has_location "/video/"
}

# ── Upstream targets ─────────────────────────────────────────

@test "nginx config: Selenoid routes to selenoid:4444" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "selenoid:4444"
}

@test "nginx config: STF routes to stf-proxy:80" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "stf-proxy:80"
}

@test "nginx config: Jenkins routes to jenkins-master:8080" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "jenkins-master:8080"
}

# ── WebSocket support ────────────────────────────────────────

@test "nginx config: VNC WebSocket has upgrade headers" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  # The /ws/vnc block should have proxy_set_header Upgrade
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" 'Upgrade $http_upgrade'
}

@test "nginx config: default location has websocket headers" {
  generate_nginx_config "http" "host" "80" 1 0 0 0 0
  # Default location should have Upgrade/Connection headers
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" 'proxy_set_header Upgrade'
}

# ── Docker resolver ──────────────────────────────────────────

@test "nginx config: uses Docker DNS resolver" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "resolver 127.0.0.11"
}

# ── Client max body size ─────────────────────────────────────

@test "nginx config: client_max_body_size is 1024M" {
  generate_nginx_config "http" "host" "80" 1 1 1 1 1
  assert_file_contains "$SANDBOX/nginx/conf.d/default.conf" "client_max_body_size 1024M"
}
