#!/usr/bin/env bash
# tests/test_helper.bash — Common test helper sourced by all .bats files
# Provides sandbox management, assertions, and mock setup.

# ── Paths ──────────────────────────────────────────────────────
TESTS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$TESTS_ROOT/.." && pwd)"

export TESTS_ROOT PROJECT_ROOT

# Source library modules
load() {
  local helper="$1"
  # Try relative to current file, then tests/lib/, then tests/
  for candidate in \
    "${BATS_TEST_DIRNAME}/${helper}" \
    "${BATS_TEST_DIRNAME}/${helper}.bash" \
    "${TESTS_ROOT}/lib/${helper}" \
    "${TESTS_ROOT}/lib/${helper}.bash" \
    "${TESTS_ROOT}/${helper}" \
    "${TESTS_ROOT}/${helper}.bash" \
    "${helper}" \
    "${helper}.bash"; do
    if [[ -f "$candidate" ]]; then
      source "$candidate"
      return 0
    fi
  done
  echo "test_helper: cannot find helper: $helper" >&2
  return 1
}

# ── Sandbox management ────────────────────────────────────────
# Creates an isolated temp directory mirroring the project structure
# so tests can modify files without touching the real repo.

SANDBOX=""

setup_sandbox() {
  SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/zebrunner-test-XXXXXX")"
  export SANDBOX

  # Copy essential project files into sandbox
  mkdir -p "$SANDBOX/backup"
  mkdir -p "$SANDBOX/nginx/conf.d"
  mkdir -p "$SANDBOX/nginx/ssl"
  mkdir -p "$SANDBOX/patch/sql"
  mkdir -p "$SANDBOX/patch/hotfixes"

  # Core files
  cp "$PROJECT_ROOT/.env.original" "$SANDBOX/.env.original" 2>/dev/null || true
  cp "$PROJECT_ROOT/docker-compose.yml" "$SANDBOX/docker-compose.yml" 2>/dev/null || true
  cp "$PROJECT_ROOT/backup/settings.env.original" "$SANDBOX/backup/settings.env.original" 2>/dev/null || true

  # NGINX configs
  cp "$PROJECT_ROOT/nginx/nginx.conf" "$SANDBOX/nginx/nginx.conf" 2>/dev/null || true
  if [[ -f "$PROJECT_ROOT/nginx/conf.d/default.conf.original" ]]; then
    cp "$PROJECT_ROOT/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf.original"
  fi
  cp "$PROJECT_ROOT/nginx/conf.d/mcloud.conf" "$SANDBOX/nginx/conf.d/mcloud.conf" 2>/dev/null || true
  cp "$PROJECT_ROOT/nginx/conf.d/sonarqube.conf" "$SANDBOX/nginx/conf.d/sonarqube.conf" 2>/dev/null || true

  # Patch scripts and SQL
  cp "$PROJECT_ROOT/patch/utility.sh" "$SANDBOX/patch/utility.sh" 2>/dev/null || true
  for f in "$PROJECT_ROOT"/patch/*.sh; do
    [[ -f "$f" ]] && cp "$f" "$SANDBOX/patch/" 2>/dev/null || true
  done
  for f in "$PROJECT_ROOT"/patch/sql/*.sql; do
    [[ -f "$f" ]] && cp "$f" "$SANDBOX/patch/sql/" 2>/dev/null || true
  done
  if [[ -d "$PROJECT_ROOT/patch/hotfixes" ]]; then
    cp "$PROJECT_ROOT/patch/hotfixes"/* "$SANDBOX/patch/hotfixes/" 2>/dev/null || true
  fi

  # Create submodule directories (mock)
  for mod in reporting jenkins sonarqube selenoid mcloud; do
    mkdir -p "$SANDBOX/$mod"
  done

  # Source utility functions in sandbox context
  if [[ -f "$SANDBOX/patch/utility.sh" ]]; then
    source "$SANDBOX/patch/utility.sh"
  fi

  cd "$SANDBOX"
}

teardown_sandbox() {
  if [[ -n "${SANDBOX:-}" ]] && [[ -d "$SANDBOX" ]]; then
    # Collect diagnostics on failure
    if [[ "${BATS_TEST_STATUS:-}" == "fail" ]] || [[ "${BATS_TEST_COMPLETED:-0}" -ne 1 ]]; then
      collect_sandbox_diagnostics
    fi
    rm -rf "$SANDBOX"
  fi
}

# ── Mock settings.env creation ────────────────────────────────
create_mock_settings() {
  local version="${1:-2.5}"
  local target="${2:-$SANDBOX/backup/settings.env}"

  cat > "$target" <<EOF
declare -x ZBR_VERSION="${version}"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_TOKEN_SIGNING_SECRET="test-signing-secret-48chars-long-string-here-xxx"
declare -x ZBR_CRYPTO_SALT="test-crypto-salt"
declare -x ZBR_PROTOCOL="http"
declare -x ZBR_HOSTNAME="test.zebrunner.local"
declare -x ZBR_PORT="80"
declare -x ZBR_IAM_POSTGRES_PASSWORD="test-iam-password"
declare -x ZBR_POSTGRES_PASSWORD="test-reporting-password"
declare -x ZBR_RABBITMQ_USER="admin"
declare -x ZBR_RABBITMQ_PASSWORD="test-rabbitmq-password"
declare -x ZBR_REDIS_PASSWORD="test-redis-password"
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
declare -x ZBR_HOSTNAME="test.zebrunner.local"
EOF
}

# ── Assertions ────────────────────────────────────────────────

assert_file_exists() {
  local file="$1"
  if [[ ! -f "$file" ]]; then
    echo "ASSERTION FAILED: File does not exist: $file" >&2
    return 1
  fi
}

assert_file_not_exists() {
  local file="$1"
  if [[ -f "$file" ]]; then
    echo "ASSERTION FAILED: File should not exist: $file" >&2
    return 1
  fi
}

assert_file_contains() {
  local file="$1"
  local pattern="$2"
  if [[ ! -f "$file" ]]; then
    echo "ASSERTION FAILED: File does not exist: $file" >&2
    return 1
  fi
  if ! grep -q "$pattern" "$file"; then
    echo "ASSERTION FAILED: File '$file' does not contain pattern: $pattern" >&2
    echo "  File contents:" >&2
    head -20 "$file" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_file_not_contains() {
  local file="$1"
  local pattern="$2"
  if [[ ! -f "$file" ]]; then
    return 0  # File doesn't exist, pattern certainly not present
  fi
  if grep -q "$pattern" "$file"; then
    echo "ASSERTION FAILED: File '$file' should NOT contain pattern: $pattern" >&2
    return 1
  fi
}

assert_exit_code() {
  local expected="$1"
  local actual="$2"
  if [[ "$actual" -ne "$expected" ]]; then
    echo "ASSERTION FAILED: Expected exit code $expected, got $actual" >&2
    return 1
  fi
}

assert_equal() {
  local expected="$1"
  local actual="$2"
  if [[ "$expected" != "$actual" ]]; then
    echo "ASSERTION FAILED: Expected '$expected', got '$actual'" >&2
    return 1
  fi
}

assert_not_equal() {
  local unexpected="$1"
  local actual="$2"
  if [[ "$unexpected" == "$actual" ]]; then
    echo "ASSERTION FAILED: Should not be '$unexpected', but it is" >&2
    return 1
  fi
}

assert_output_contains() {
  local pattern="$1"
  if ! echo "$output" | grep -q "$pattern"; then
    echo "ASSERTION FAILED: Output does not contain: $pattern" >&2
    echo "  Actual output:" >&2
    echo "$output" | sed 's/^/    /' >&2
    return 1
  fi
}

assert_output_not_contains() {
  local pattern="$1"
  if echo "$output" | grep -q "$pattern"; then
    echo "ASSERTION FAILED: Output should NOT contain: $pattern" >&2
    return 1
  fi
}

# ── Diagnostic collection on failure ─────────────────────────
collect_sandbox_diagnostics() {
  local diag_dir="${TESTS_ROOT}/diagnostic-output/$(basename "${BATS_TEST_NAME:-unknown}" | tr ' /' '__')-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'nodate')"
  mkdir -p "$diag_dir"

  # Sandbox file listing
  find "$SANDBOX" -type f 2>/dev/null | sort > "$diag_dir/sandbox-files.txt" || true

  # NGINX config
  if [[ -f "$SANDBOX/nginx/conf.d/default.conf" ]]; then
    cp "$SANDBOX/nginx/conf.d/default.conf" "$diag_dir/nginx-default.conf"
    # Scan for unresolved placeholders
    grep -n 'default-proxy-server\|default-proxy-host\|localhost' \
      "$SANDBOX/nginx/conf.d/default.conf" > "$diag_dir/nginx-unresolved.txt" 2>/dev/null || true
  fi

  # Settings snapshot
  if [[ -f "$SANDBOX/backup/settings.env" ]]; then
    cp "$SANDBOX/backup/settings.env" "$diag_dir/settings.env"
  fi

  # Environment diff
  if [[ -f "$SANDBOX/.env" ]] && [[ -f "$SANDBOX/.env.original" ]]; then
    diff "$SANDBOX/.env.original" "$SANDBOX/.env" > "$diag_dir/env-diff.txt" 2>/dev/null || true
  fi

  # Component status
  for mod in reporting jenkins sonarqube selenoid mcloud; do
    if [[ -f "$SANDBOX/$mod/.disabled" ]]; then
      echo "$mod: DISABLED"
    else
      echo "$mod: ENABLED"
    fi
  done > "$diag_dir/component-status.txt" 2>/dev/null || true

  # Version info
  if [[ -f "$SANDBOX/backup/settings.env" ]]; then
    grep ZBR_VERSION "$SANDBOX/backup/settings.env" > "$diag_dir/version.txt" 2>/dev/null || true
  fi

  # Modified files (compared to project root)
  (
    cd "$SANDBOX"
    find . -type f -newer "$SANDBOX/.env.original" 2>/dev/null | sort
  ) > "$diag_dir/modified-files.txt" 2>/dev/null || true

  # NGINX diff against original
  if [[ -f "$SANDBOX/nginx/conf.d/default.conf" ]] && [[ -f "$SANDBOX/nginx/conf.d/default.conf.original" ]]; then
    diff "$SANDBOX/nginx/conf.d/default.conf.original" "$SANDBOX/nginx/conf.d/default.conf" \
      > "$diag_dir/nginx-diff.txt" 2>/dev/null || true
  fi

  echo "  Diagnostics collected in: $diag_dir" >&2
}
