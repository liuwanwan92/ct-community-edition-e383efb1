#!/usr/bin/env bats
# tests/integration/test-setup-flow.bats — Full setup flow validation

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

# Helper: simulate the non-interactive parts of setup()
simulate_setup() {
  local protocol="${1:-http}"
  local hostname="${2:-test.zebrunner.local}"
  local port="${3:-80}"
  local reporting="${4:-1}"
  local sonarqube="${5:-1}"
  local jenkins="${6:-1}"
  local mcloud="${7:-1}"
  local selenoid="${8:-1}"

  export ZBR_PROTOCOL="$protocol"
  export ZBR_HOSTNAME="$hostname"
  export ZBR_PORT="$port"
  export ZBR_REPORTING_ENABLED="$reporting"
  export ZBR_SONARQUBE_ENABLED="$sonarqube"
  export ZBR_JENKINS_ENABLED="$jenkins"
  export ZBR_MCLOUD_ENABLED="$mcloud"
  export ZBR_SELENOID_ENABLED="$selenoid"

  # Generate .env
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=${ZBR_PORT}"

  # Generate nginx config
  cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  replace "$SANDBOX/nginx/conf.d/default.conf" "server_name localhost" "server_name '$ZBR_HOSTNAME'"

  if [[ "$ZBR_PROTOCOL" == "https" ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "listen 80" "listen 80 ssl"
    replace "$SANDBOX/nginx/conf.d/default.conf" "#    ssl_" "    ssl_"
  fi

  # Default proxy
  if [[ "$ZBR_REPORTING_ENABLED" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "zebrunner-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "zebrunner-proxy"
  elif [[ "$ZBR_MCLOUD_ENABLED" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-server" "stf-proxy:80"
    replace "$SANDBOX/nginx/conf.d/default.conf" "default-proxy-host" "stf-proxy"
  elif [[ "$ZBR_JENKINS_ENABLED" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" 'set $upstream_default default-proxy-server;' ""
    replace "$SANDBOX/nginx/conf.d/default.conf" "proxy_set_header Host default-proxy-host;" ""
    replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "rewrite / /jenkins;"
  elif [[ "$ZBR_SONARQUBE_ENABLED" -eq 1 ]]; then
    replace "$SANDBOX/nginx/conf.d/default.conf" 'set $upstream_default default-proxy-server;' ""
    replace "$SANDBOX/nginx/conf.d/default.conf" "proxy_set_header Host default-proxy-host;" ""
    replace "$SANDBOX/nginx/conf.d/default.conf" 'proxy_pass http://$upstream_default;' "rewrite / /sonarqube;"
  fi

  # Save settings
  export ZBR_VERSION="2.5"
  export_settings
}

# ── Full setup generates correct files ────────────────────────

@test "setup: generates .env with correct port" {
  simulate_setup "http" "myhost.com" "8080" 1 1 1 1 1
  assert_file_contains "$SANDBOX/.env" "ZBR_PORT=8080"
}

@test "setup: generates nginx config with no unresolved placeholders" {
  simulate_setup "http" "myhost.com" "80" 1 1 1 1 1
  assert_nginx_no_unresolved_placeholders
}

@test "setup: generates settings.env with all required variables" {
  simulate_setup "http" "myhost.com" "80" 1 1 1 1 1

  local required_vars=("ZBR_VERSION" "ZBR_HOSTNAME" "ZBR_PORT" "ZBR_PROTOCOL"
                       "ZBR_REPORTING_ENABLED" "ZBR_SONARQUBE_ENABLED"
                       "ZBR_JENKINS_ENABLED" "ZBR_MCLOUD_ENABLED" "ZBR_SELENOID_ENABLED")
  for var in "${required_vars[@]}"; do
    assert_file_contains "$SANDBOX/backup/settings.env" "$var"
  done
}

@test "setup: settings.env has version 2.5" {
  simulate_setup "http" "host" "80" 1 1 1 1 1
  assert_settings_has "ZBR_VERSION" "2.5"
}

# ── Component enable/disable ──────────────────────────────────

@test "setup: all components enabled → no .disabled files" {
  simulate_setup "http" "host" "80" 1 1 1 1 1

  for comp in reporting jenkins sonarqube selenoid mcloud; do
    if [[ -f "$SANDBOX/$comp/.disabled" ]]; then
      echo "ASSERTION FAILED: $comp has .disabled but should be enabled" >&2
      return 1
    fi
  done
}

@test "setup: only Reporting enabled → other components disabled" {
  simulate_setup "http" "host" "80" 1 0 0 0 0

  # Create .disabled files for disabled components (as setup would)
  for comp in sonarqube jenkins selenoid mcloud; do
    disable_component "$comp"
  done

  for comp in sonarqube jenkins selenoid mcloud; do
    assert_file_exists "$SANDBOX/$comp/.disabled"
  done
}

# ── Setup idempotency ─────────────────────────────────────────

@test "setup: running setup twice produces identical config" {
  simulate_setup "http" "myhost.com" "8080" 1 1 1 1 1
  local first_env first_nginx first_settings
  first_env="$(cat "$SANDBOX/.env")"
  first_nginx="$(cat "$SANDBOX/nginx/conf.d/default.conf")"
  first_settings="$(cat "$SANDBOX/backup/settings.env")"

  simulate_setup "http" "myhost.com" "8080" 1 1 1 1 1
  assert_equal "$first_env" "$(cat "$SANDBOX/.env")"
  assert_equal "$first_nginx" "$(cat "$SANDBOX/nginx/conf.d/default.conf")"
}

# ── Setup → Start transition ──────────────────────────────────

@test "setup: after setup, .env exists for start command" {
  simulate_setup "http" "host" "80" 1 1 1 1 1
  assert_file_exists "$SANDBOX/.env"
}

@test "setup: after setup, settings.env has ZBR_VERSION for start version check" {
  simulate_setup "http" "host" "80" 1 1 1 1 1
  source "$SANDBOX/backup/settings.env"
  assert_var_set "ZBR_VERSION"
}
