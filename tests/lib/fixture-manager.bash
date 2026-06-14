#!/usr/bin/env bash
# tests/lib/fixture-manager.bash — Test fixture management
# Provides helpers to load predefined settings.env fixtures and
# set up specific test scenarios.

FIXTURES_DIR="${TESTS_ROOT}/fixtures"

# Load a named fixture as settings.env
load_fixture_settings() {
  local fixture_name="$1"
  local target="${2:-$SANDBOX/backup/settings.env}"

  local fixture_file="$FIXTURES_DIR/${fixture_name}.env"
  if [[ ! -f "$fixture_file" ]]; then
    echo "fixture-manager: fixture not found: $fixture_file" >&2
    return 1
  fi

  mkdir -p "$(dirname "$target")"
  cp "$fixture_file" "$target"
}

# Create a settings.env with a specific version
create_settings_with_version() {
  local version="$1"
  local target="${2:-$SANDBOX/backup/settings.env}"

  mkdir -p "$(dirname "$target")"
  cat > "$target" <<EOF
declare -x ZBR_VERSION="${version}"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_TOKEN_SIGNING_SECRET="test-token-secret-48-characters-long-xxxxxxxxx"
declare -x ZBR_CRYPTO_SALT="test-salt"
declare -x ZBR_PROTOCOL="http"
declare -x ZBR_HOSTNAME="test.zebrunner.local"
declare -x ZBR_PORT="80"
declare -x ZBR_IAM_POSTGRES_PASSWORD="test-iam-pass"
declare -x ZBR_POSTGRES_PASSWORD="test-pg-pass"
declare -x ZBR_RABBITMQ_USER="admin"
declare -x ZBR_RABBITMQ_PASSWORD="test-rmq-pass"
declare -x ZBR_REDIS_PASSWORD="test-redis-pass"
declare -x ZBR_SMTP_ENABLED="0"
declare -x ZBR_SMTP_HOST="smtp.gmail.com"
declare -x ZBR_SMTP_PORT="587"
declare -x ZBR_SMTP_EMAIL=""
declare -x ZBR_SMTP_USER=""
declare -x ZBR_SMTP_PASSWORD=""
declare -x ZBR_AWS_S3_ENABLED="0"
declare -x ZBR_MINIO_ENABLED="1"
declare -x ZBR_STORAGE_ENDPOINT_PROTOCOL="http"
declare -x ZBR_STORAGE_ENDPOINT_HOST="minio:9000"
declare -x ZBR_STORAGE_REGION="us-west-1"
declare -x ZBR_STORAGE_BUCKET="zebrunner"
declare -x ZBR_STORAGE_ACCESS_KEY="zebrunner"
declare -x ZBR_STORAGE_SECRET_KEY="test-storage-secret"
declare -x ZBR_STORAGE_TENANT=""
declare -x ZBR_SONARQUBE_ENABLED="1"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="1"
declare -x ZBR_SELENOID_ENABLED="1"
EOF
}

# Create settings with HTTPS enabled
create_settings_https() {
  local version="${1:-2.5}"
  create_settings_with_version "$version"
  # Override protocol to HTTPS
  sed -i 's/ZBR_PROTOCOL="http"/ZBR_PROTOCOL="https"/' "$SANDBOX/backup/settings.env"
}

# Create settings with specific components disabled
create_settings_components() {
  local reporting="${1:-1}"
  local sonarqube="${2:-1}"
  local jenkins="${3:-1}"
  local mcloud="${4:-1}"
  local selenoid="${5:-1}"

  create_settings_with_version "2.5"

  local sed_args=""
  sed_args+="s/ZBR_REPORTING_ENABLED=\"[01]\"/ZBR_REPORTING_ENABLED=\"${reporting}\"/;"
  sed_args+="s/ZBR_SONARQUBE_ENABLED=\"[01]\"/ZBR_SONARQUBE_ENABLED=\"${sonarqube}\"/;"
  sed_args+="s/ZBR_JENKINS_ENABLED=\"[01]\"/ZBR_JENKINS_ENABLED=\"${jenkins}\"/;"
  sed_args+="s/ZBR_MCLOUD_ENABLED=\"[01]\"/ZBR_MCLOUD_ENABLED=\"${mcloud}\"/;"
  sed_args+="s/ZBR_SELENOID_ENABLED=\"[01]\"/ZBR_SELENOID_ENABLED=\"${selenoid}\"/;"

  sed -i "$sed_args" "$SANDBOX/backup/settings.env"
}

# Set up the nginx template for testing
setup_nginx_template() {
  if [[ -f "$SANDBOX/nginx/conf.d/default.conf.original" ]]; then
    cp "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf"
  fi
}

# Create a corrupted settings.env (missing ZBR_VERSION)
create_settings_corrupted() {
  local target="${1:-$SANDBOX/backup/settings.env}"
  create_settings_with_version "2.5" "$target"
  # Remove ZBR_VERSION line
  sed -i '/ZBR_VERSION/d' "$target"
}

# Disable a component by creating .disabled file
disable_component() {
  local component="$1"
  mkdir -p "$SANDBOX/$component"
  echo > "$SANDBOX/$component/.disabled"
}

# Enable a component by removing .disabled file
enable_component() {
  local component="$1"
  rm -f "$SANDBOX/$component/.disabled"
}

# Check if a component is disabled
is_component_disabled() {
  local component="$1"
  [[ -f "$SANDBOX/$component/.disabled" ]]
}
