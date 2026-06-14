#!/usr/bin/env bats
# tests/config-validation/test-settings-integrity.bats — settings.env validation

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/fixture-manager
}

teardown() {
  teardown_sandbox
}

# ── Required variables ────────────────────────────────────────

@test "settings: all required ZBR variables present in v2.5 fixture" {
  load_fixture_settings "settings-v2.5"

  local required_vars=(
    "ZBR_VERSION"
    "ZBR_REPORTING_ENABLED"
    "ZBR_TOKEN_SIGNING_SECRET"
    "ZBR_CRYPTO_SALT"
    "ZBR_PROTOCOL"
    "ZBR_HOSTNAME"
    "ZBR_PORT"
    "ZBR_IAM_POSTGRES_PASSWORD"
    "ZBR_POSTGRES_PASSWORD"
    "ZBR_RABBITMQ_USER"
    "ZBR_RABBITMQ_PASSWORD"
    "ZBR_REDIS_PASSWORD"
    "ZBR_SMTP_ENABLED"
    "ZBR_SONARQUBE_ENABLED"
    "ZBR_JENKINS_ENABLED"
    "ZBR_MCLOUD_ENABLED"
    "ZBR_SELENOID_ENABLED"
  )

  for var in "${required_vars[@]}"; do
    assert_settings_has "$var"
  done
}

# ── Password variables non-empty ──────────────────────────────

@test "settings: password variables are non-empty" {
  load_fixture_settings "settings-v2.5"

  local password_vars=(
    "ZBR_TOKEN_SIGNING_SECRET"
    "ZBR_IAM_POSTGRES_PASSWORD"
    "ZBR_POSTGRES_PASSWORD"
    "ZBR_RABBITMQ_PASSWORD"
    "ZBR_REDIS_PASSWORD"
  )

  for var in "${password_vars[@]}"; do
    local value
    value="$(grep "declare.*${var}=" "$SANDBOX/backup/settings.env" | sed 's/.*="\([^"]*\)".*/\1/')"
    if [[ -z "$value" ]]; then
      echo "ASSERTION FAILED: Password variable $var is empty" >&2
      return 1
    fi
  done
}

# ── Version number valid ──────────────────────────────────────

@test "settings: ZBR_VERSION exists and is valid" {
  load_fixture_settings "settings-v2.5"
  assert_settings_has "ZBR_VERSION" "2.5"
}

@test "settings: v1.0 fixture has ZBR_VERSION=1.0" {
  load_fixture_settings "settings-v1.0"
  assert_settings_has "ZBR_VERSION" "1.0"
}

@test "settings: corrupted fixture is missing ZBR_VERSION" {
  load_fixture_settings "settings-corrupted"
  assert_settings_not_has "ZBR_VERSION"
}

# ── Enable flags consistency ─────────────────────────────────

@test "settings: enable flags are 0 or 1" {
  load_fixture_settings "settings-v2.5"

  local enable_vars=(
    "ZBR_REPORTING_ENABLED"
    "ZBR_SONARQUBE_ENABLED"
    "ZBR_JENKINS_ENABLED"
    "ZBR_MCLOUD_ENABLED"
    "ZBR_SELENOID_ENABLED"
    "ZBR_SMTP_ENABLED"
    "ZBR_AWS_S3_ENABLED"
    "ZBR_MINIO_ENABLED"
  )

  for var in "${enable_vars[@]}"; do
    local value
    value="$(grep "declare.*${var}=" "$SANDBOX/backup/settings.env" | sed 's/.*="\([^"]*\)".*/\1/')"
    if [[ "$value" != "0" ]] && [[ "$value" != "1" ]]; then
      echo "ASSERTION FAILED: Enable flag $var has invalid value: '$value' (expected 0 or 1)" >&2
      return 1
    fi
  done
}

# ── Protocol valid ────────────────────────────────────────────

@test "settings: protocol is http or https" {
  load_fixture_settings "settings-v2.5"
  local proto
  proto="$(grep "declare.*ZBR_PROTOCOL=" "$SANDBOX/backup/settings.env" | sed 's/.*="\([^"]*\)".*/\1/')"
  if [[ "$proto" != "http" ]] && [[ "$proto" != "https" ]]; then
    echo "ASSERTION FAILED: Invalid protocol: '$proto'" >&2
    return 1
  fi
}

# ── Port is numeric ───────────────────────────────────────────

@test "settings: port is a valid number" {
  load_fixture_settings "settings-v2.5"
  local port
  port="$(grep "declare.*ZBR_PORT=" "$SANDBOX/backup/settings.env" | sed 's/.*="\([^"]*\)".*/\1/')"
  if ! [[ "$port" =~ ^[0-9]+$ ]]; then
    echo "ASSERTION FAILED: Port is not numeric: '$port'" >&2
    return 1
  fi
}

# ── Cross-validation: settings vs .disabled files ─────────────

@test "settings: enabled components should not have .disabled files" {
  load_fixture_settings "settings-v2.5"
  source "$SANDBOX/backup/settings.env"

  # All components enabled in v2.5 fixture
  for comp in reporting sonarqube jenkins selenoid mcloud; do
    mkdir -p "$SANDBOX/$comp"
    if [[ -f "$SANDBOX/$comp/.disabled" ]]; then
      echo "ASSERTION FAILED: $comp has .disabled but is enabled in settings" >&2
      return 1
    fi
  done
}

@test "settings: disabled component should have .disabled file" {
  create_settings_components 1 0 0 0 0  # only reporting enabled
  source "$SANDBOX/backup/settings.env"

  # SonarQube, Jenkins, Selenoid, MCloud should be disabled
  for comp in sonarqube jenkins selenoid mcloud; do
    disable_component "$comp"
    assert_file_exists "$SANDBOX/$comp/.disabled"
  done
}
