#!/bin/bash

# Test suite for diagnostics.sh
# Uses mock docker/curl/openssl to test all check categories without real infrastructure.
# Exit 0 = all tests pass; Exit 1 = at least one test fails.

set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# --------------- test framework ---------------
TESTS_RUN=0
TESTS_PASSED=0
TESTS_FAILED=0
CURRENT_TEST=""

GREEN='\033[0;32m'
RED='\033[0;31m'
BOLD='\033[1m'
NC='\033[0m'

begin_test() {
  CURRENT_TEST="$1"
  TESTS_RUN=$((TESTS_RUN + 1))
  echo -e "  ${BOLD}TEST: $CURRENT_TEST${NC}"
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="$3"
  if [[ "$expected" == "$actual" ]]; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "    ${GREEN}OK${NC}: $label"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    echo -e "    ${RED}FAIL${NC}: $label (expected='$expected', actual='$actual')"
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if echo "$haystack" | grep -qF "$needle"; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "    ${GREEN}OK${NC}: $label"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    echo -e "    ${RED}FAIL${NC}: $label (output missing '$needle')"
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if ! echo "$haystack" | grep -qF "$needle"; then
    TESTS_PASSED=$((TESTS_PASSED + 1))
    echo -e "    ${GREEN}OK${NC}: $label"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    echo -e "    ${RED}FAIL${NC}: $label (output unexpectedly contains '$needle')"
  fi
}

# --------------- mock infrastructure ---------------
MOCK_DIR=""

setup_mock_env() {
  MOCK_DIR=$(mktemp -d)
  mkdir -p "$MOCK_DIR/bin"

  # Create mock docker
  cat > "$MOCK_DIR/bin/docker" << 'MOCKDOCKER'
#!/bin/bash
# Mock docker: behavior controlled by MOCK_* environment variables

cmd="$1"
shift

case "$cmd" in
  inspect)
    # Parse container name (last argument)
    container=""
    for arg in "$@"; do
      if [[ "$arg" != --* ]]; then
        container="$arg"
      fi
    done
    # Check if container should exist
    var_name="MOCK_CONTAINER_$(echo "$container" | tr '-' '_' | tr '[:lower:]' '[:upper:]')"
    status_var="${var_name}_STATUS"
    health_var="${var_name}_HEALTH"
    status="${!status_var:-}"
    health="${!health_var:-}"
    if [[ -z "$status" ]]; then
      # Check MOCK_ALL_CONTAINERS for default behavior
      if [[ "${MOCK_ALL_CONTAINERS:-}" == "running" ]]; then
        status="running"
      else
        exit 1  # container not found
      fi
    fi
    # Check format string
    for arg in "$@"; do
      if [[ "$arg" == *Health* ]]; then
        echo "$health"
        exit 0
      fi
    done
    echo "$status"
    ;;
  network)
    subcmd="$1"
    shift
    if [[ "$subcmd" == "inspect" ]]; then
      if [[ "${MOCK_NETWORK_INFRA:-1}" == "1" ]]; then
        exit 0
      else
        exit 1
      fi
    fi
    ;;
  exec)
    container="$1"
    shift
    # Handle psql commands
    if [[ "$*" == *"SELECT 1"* ]]; then
      if [[ "${MOCK_PG_REACHABLE:-1}" == "1" ]]; then
        echo "1"
      else
        exit 1
      fi
    elif [[ "$*" == *"databasechangelog"* ]]; then
      echo "${MOCK_LATEST_CHANGESET-reporting-1.26-widget-templates}"
    elif [[ "$*" == *"curl"* ]]; then
      # Proxy route check from inside nginx
      path=""
      for arg in "$@"; do
        if [[ "$arg" == http://localhost/* ]]; then
          path="${arg#http://localhost}"
          break
        fi
      done
      # Lookup mock status code
      route_var="MOCK_PROXY_$(echo "$path" | tr '/' '_' | tr '-' '_' | tr '[:lower:]' '[:upper:]')"
      code="${!route_var:-${MOCK_PROXY_DEFAULT:-200}}"
      echo "$code"
    fi
    ;;
  *)
    exit 0
    ;;
esac
MOCKDOCKER
  chmod +x "$MOCK_DIR/bin/docker"

  # Create mock curl
  cat > "$MOCK_DIR/bin/curl" << 'MOCKCURL'
#!/bin/bash
# Mock curl: returns status codes based on MOCK_ENDPOINT_* env vars
url=""
for arg in "$@"; do
  if [[ "$arg" == http://* || "$arg" == https://* ]]; then
    url="$arg"
    break
  fi
done

# Extract path from URL
path="${url#*://*/}"
path="/${path}"

route_var="MOCK_ENDPOINT_$(echo "$path" | tr '/' '_' | tr '-' '_' | tr '[:lower:]' '[:upper:]')"
code="${!route_var:-${MOCK_ENDPOINT_DEFAULT:-200}}"
echo "$code"
MOCKCURL
  chmod +x "$MOCK_DIR/bin/curl"

  # Create mock openssl
  cat > "$MOCK_DIR/bin/openssl" << 'MOCKOPENSSL'
#!/bin/bash
# Mock openssl: behavior controlled by MOCK_SSL_* env vars
case "$1" in
  x509)
    if [[ "$*" == *"-enddate"* ]]; then
      echo "notAfter=${MOCK_SSL_ENDDATE:-Dec 31 23:59:59 2030 GMT}"
    elif [[ "$*" == *"-modulus"* ]]; then
      echo "Modulus=${MOCK_SSL_CERT_MODULUS:-ABCDEF1234567890}"
    fi
    ;;
  rsa)
    if [[ "$*" == *"-modulus"* ]]; then
      echo "Modulus=${MOCK_SSL_KEY_MODULUS:-ABCDEF1234567890}"
    fi
    ;;
esac
MOCKOPENSSL
  chmod +x "$MOCK_DIR/bin/openssl"

  # Create mock md5sum that works on the modulus output
  # (real md5sum is used in diagnostics.sh - we just let it pass through)

  # Prepend mock bin to PATH
  export PATH="$MOCK_DIR/bin:$PATH"
  export DOCKER_CMD="$MOCK_DIR/bin/docker"
  export CURL_CMD="$MOCK_DIR/bin/curl"
  export OPENSSL_CMD="$MOCK_DIR/bin/openssl"
}

teardown_mock_env() {
  rm -rf "$MOCK_DIR"
  # Clean up env
  unset DOCKER_CMD CURL_CMD OPENSSL_CMD
  # Clean up MOCK_ variables
  for var in $(env | grep '^MOCK_' | cut -d= -f1); do
    unset "$var"
  done
}

# --------------- test workspace ---------------
WORKSPACE=""

setup_workspace() {
  WORKSPACE=$(mktemp -d)

  # Copy project files needed
  mkdir -p "$WORKSPACE/backup" "$WORKSPACE/nginx/ssl" "$WORKSPACE/nginx/conf.d" "$WORKSPACE/patch"
  cp "$PROJECT_DIR/patch/utility.sh" "$WORKSPACE/patch/"
  cp "$PROJECT_DIR/diagnostics.sh" "$WORKSPACE/"

  # Speed up tests: no retry delays
  export CONTAINER_RETRY=1
  export CONTAINER_RETRY_DELAY=0
  export HTTP_TIMEOUT=2

  cd "$WORKSPACE" || exit 1
}

teardown_workspace() {
  cd "$PROJECT_DIR" || exit 1
  rm -rf "$WORKSPACE"
}

# Helper to set all containers running and all endpoints OK
set_all_healthy() {
  export MOCK_ALL_CONTAINERS="running"
  export MOCK_NETWORK_INFRA=1
  export MOCK_PG_REACHABLE=1
  export MOCK_LATEST_CHANGESET="reporting-1.26-widget-templates"
  export MOCK_PROXY_DEFAULT="200"
  export MOCK_ENDPOINT_DEFAULT="200"
}

# Helper to write config files
write_full_config() {
  cat > .env << 'EOF'
ZBR_PORT=80
TAG_NGINX=1.25.3
ZBR_VERSION=2.5
EOF

  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="http"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="80"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="1"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="1"
declare -x ZBR_SELENOID_ENABLED="1"
declare -x ZBR_MINIO_ENABLED="1"
EOF

  touch nginx/conf.d/default.conf
  touch nginx/ssl/ssl.crt
  touch nginx/ssl/ssl.key
}

# Run diagnostics and capture output
run_diagnostics() {
  # Source and run, suppress color codes for easier assertion
  # Use timeout to prevent hangs in test environment
  local output
  output=$(timeout 120 bash "$WORKSPACE/diagnostics.sh" 2>&1)
  local exit_code=$?
  # Strip ANSI color codes
  output=$(echo "$output" | sed 's/\x1b\[[0-9;]*m//g')
  echo "$output"
  # timeout returns 124 on timeout; map to 1 for consistency
  if [[ $exit_code -eq 124 ]]; then
    return 1
  fi
  return $exit_code
}

# --------------- tests ---------------

test_first_install_all_healthy() {
  begin_test "First install - all components enabled and healthy"

  set_all_healthy
  write_full_config

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "0" "$exit_code" "exit code should be 0 (all pass)"
  assert_contains "$output" "[PASS] Container: nginx" "nginx running"
  assert_contains "$output" "[PASS] Container: postgres" "postgres running"
  assert_contains "$output" "[PASS] Container: jenkins-master" "jenkins running"
  assert_contains "$output" "[PASS] Container: sonarqube" "sonarqube running"
  assert_contains "$output" "[PASS] Container: selenoid" "selenoid running"
  assert_contains "$output" "[PASS] Container: stf-proxy" "stf-proxy running"
  assert_contains "$output" "[PASS] Container: mcloud-grid" "mcloud-grid running"
  assert_contains "$output" "[PASS] Proxy: /jenkins" "jenkins proxy ok"
  assert_contains "$output" "[PASS] Proxy: /sonarqube" "sonarqube proxy ok"
  assert_contains "$output" "[PASS] Database: postgres reachable" "db reachable"
  assert_contains "$output" "FAIL: 0" "no failures"
  assert_not_contains "$output" "[FAIL]" "no FAIL lines"
}

test_post_patch_partial_failure() {
  begin_test "Post-patch - jenkins container exited, proxy 502"

  set_all_healthy
  write_full_config

  # Override jenkins to be exited
  export MOCK_CONTAINER_JENKINS_MASTER_STATUS="exited"
  export MOCK_PROXY__JENKINS_LOGIN="502"
  export MOCK_ENDPOINT__JENKINS_LOGIN="502"

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code should be 1 (has failures)"
  assert_contains "$output" "[FAIL] Container: jenkins-master" "jenkins container fail"
  assert_contains "$output" "status=exited" "shows exited status"
  assert_contains "$output" "[FAIL] Proxy: /jenkins -> 502" "jenkins proxy fail"
  assert_contains "$output" "[FAIL] Endpoint:" "endpoint fail"
  assert_contains "$output" "FAILED CHECKS:" "summary lists failures"
  # Other services should still pass
  assert_contains "$output" "[PASS] Container: postgres" "postgres still ok"
  assert_contains "$output" "[PASS] Container: sonarqube" "sonarqube still ok"
}

test_idempotent_repeated_run() {
  begin_test "Idempotent - repeated runs produce same output"

  set_all_healthy
  write_full_config

  local output1
  output1=$(run_diagnostics)
  local exit1=$?

  local output2
  output2=$(run_diagnostics)
  local exit2=$?

  assert_eq "$exit1" "$exit2" "exit codes match"

  # Compare lines excluding timestamp line
  local lines1 lines2
  lines1=$(echo "$output1" | grep -v "Timestamp:")
  lines2=$(echo "$output2" | grep -v "Timestamp:")
  assert_eq "$lines1" "$lines2" "output identical (excluding timestamp)"
}

test_component_disabled() {
  begin_test "Component disabled - sonarqube and mcloud disabled"

  set_all_healthy

  cat > .env << 'EOF'
ZBR_PORT=80
TAG_NGINX=1.25.3
ZBR_VERSION=2.5
EOF

  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="http"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="80"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="0"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="0"
declare -x ZBR_SELENOID_ENABLED="1"
declare -x ZBR_MINIO_ENABLED="1"
EOF

  touch nginx/conf.d/default.conf
  touch nginx/ssl/ssl.crt
  touch nginx/ssl/ssl.key

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "0" "$exit_code" "exit code 0 (disabled = skip, not fail)"
  assert_contains "$output" "[SKIP] Container: sonarqube" "sonarqube skipped"
  assert_contains "$output" "[SKIP] Container: stf-proxy" "stf-proxy skipped"
  assert_contains "$output" "[SKIP] Container: mcloud-grid" "mcloud-grid skipped"
  assert_contains "$output" "[SKIP] Proxy: /sonarqube" "sonarqube proxy skipped"
  assert_contains "$output" "[SKIP] Proxy: /stf" "stf proxy skipped"
  assert_contains "$output" "[SKIP] Proxy: /mcloud" "mcloud proxy skipped"
  assert_not_contains "$output" "[FAIL]" "no failures for disabled components"
  # Enabled components still checked
  assert_contains "$output" "[PASS] Container: jenkins-master" "jenkins still checked"
}

test_container_still_starting() {
  begin_test "Container still starting - created status after retries"

  set_all_healthy
  write_full_config

  # Override rabbitmq to be in "created" status (still starting)
  export MOCK_CONTAINER_RABBITMQ_STATUS="created"
  # Use 2 retries to verify retry logic (global default is 1 for speed)
  export CONTAINER_RETRY=2

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1 (container not ready)"
  assert_contains "$output" "[FAIL] Container: rabbitmq" "rabbitmq marked fail"
  assert_contains "$output" "still starting" "message indicates still starting"
}

test_ssl_checks_https_enabled() {
  begin_test "SSL - HTTPS enabled with valid cert"

  set_all_healthy

  cat > .env << 'EOF'
ZBR_PORT=443
TAG_NGINX=1.25.3
ZBR_VERSION=2.5
EOF

  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="https"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="443"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="1"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="1"
declare -x ZBR_SELENOID_ENABLED="1"
declare -x ZBR_MINIO_ENABLED="1"
EOF

  touch nginx/conf.d/default.conf
  touch nginx/ssl/ssl.crt
  touch nginx/ssl/ssl.key

  export MOCK_SSL_ENDDATE="Dec 31 23:59:59 2030 GMT"
  export MOCK_SSL_CERT_MODULUS="AAAA1111"
  export MOCK_SSL_KEY_MODULUS="AAAA1111"

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_contains "$output" "[PASS] SSL: certificate file exists" "cert exists"
  assert_contains "$output" "[PASS] SSL: key file exists" "key exists"
  assert_contains "$output" "[PASS] SSL: certificate valid until" "cert valid"
  assert_contains "$output" "[PASS] SSL: certificate and key match" "cert+key match"
}

test_ssl_expired_cert() {
  begin_test "SSL - expired certificate"

  set_all_healthy

  cat > .env << 'EOF'
ZBR_PORT=443
TAG_NGINX=1.25.3
ZBR_VERSION=2.5
EOF

  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="https"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="443"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="1"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="1"
declare -x ZBR_SELENOID_ENABLED="1"
declare -x ZBR_MINIO_ENABLED="1"
EOF

  touch nginx/conf.d/default.conf
  touch nginx/ssl/ssl.crt
  touch nginx/ssl/ssl.key

  export MOCK_SSL_ENDDATE="Jan  1 00:00:00 2020 GMT"
  export MOCK_SSL_CERT_MODULUS="AAAA1111"
  export MOCK_SSL_KEY_MODULUS="AAAA1111"

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1 (expired cert)"
  assert_contains "$output" "[FAIL] SSL: certificate EXPIRED" "expired cert detected"
}

test_ssl_mismatched_key() {
  begin_test "SSL - certificate and key mismatch"

  set_all_healthy

  cat > .env << 'EOF'
ZBR_PORT=443
TAG_NGINX=1.25.3
ZBR_VERSION=2.5
EOF

  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="https"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="443"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="1"
declare -x ZBR_JENKINS_ENABLED="1"
declare -x ZBR_MCLOUD_ENABLED="1"
declare -x ZBR_SELENOID_ENABLED="1"
declare -x ZBR_MINIO_ENABLED="1"
EOF

  touch nginx/conf.d/default.conf
  touch nginx/ssl/ssl.crt
  touch nginx/ssl/ssl.key

  export MOCK_SSL_ENDDATE="Dec 31 23:59:59 2030 GMT"
  export MOCK_SSL_CERT_MODULUS="AAAA1111"
  export MOCK_SSL_KEY_MODULUS="BBBB2222"

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1 (mismatched key)"
  assert_contains "$output" "[FAIL] SSL: certificate and key DO NOT match" "key mismatch detected"
}

test_missing_config() {
  begin_test "Missing config - no .env file"

  set_all_healthy

  # Remove config files to simulate incomplete setup
  rm -f .env
  rm -f nginx/conf.d/default.conf
  rm -f nginx/ssl/ssl.crt
  rm -f nginx/ssl/ssl.key

  # Only create minimal backup/settings.env
  cat > backup/settings.env << 'EOF'
declare -x ZBR_PROTOCOL="http"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="80"
declare -x ZBR_REPORTING_ENABLED="1"
declare -x ZBR_SONARQUBE_ENABLED="0"
declare -x ZBR_JENKINS_ENABLED="0"
declare -x ZBR_MCLOUD_ENABLED="0"
declare -x ZBR_SELENOID_ENABLED="0"
declare -x ZBR_MINIO_ENABLED="0"
EOF

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1 (config missing)"
  assert_contains "$output" "[FAIL] Config: .env missing" ".env missing detected"
  assert_contains "$output" "run './zebrunner.sh setup'" "helpful hint shown"
  assert_contains "$output" "[FAIL] Config: nginx/conf.d/default.conf missing" "default.conf missing"
}

test_database_unreachable() {
  begin_test "Database - postgres not reachable"

  set_all_healthy
  write_full_config

  export MOCK_PG_REACHABLE=0

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1"
  assert_contains "$output" "[FAIL] Database: postgres unreachable" "db unreachable detected"
}

test_no_migration_entries() {
  begin_test "Database - no migration entries in databasechangelog"

  set_all_healthy
  write_full_config

  export MOCK_LATEST_CHANGESET=""

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1"
  assert_contains "$output" "[FAIL] DB Migration: no entries" "no migrations detected"
}

test_infra_network_missing() {
  begin_test "Config - Docker infra network missing"

  set_all_healthy
  write_full_config

  export MOCK_NETWORK_INFRA=0

  local output
  output=$(run_diagnostics)
  local exit_code=$?

  assert_eq "1" "$exit_code" "exit code 1"
  assert_contains "$output" "[FAIL] Config: Docker network 'infra' missing" "infra network missing"
}

# Reset all MOCK_ variables to defaults (faster than teardown+setup)
reset_mocks() {
  for var in $(env | grep '^MOCK_' | cut -d= -f1); do
    unset "$var"
  done
  export CONTAINER_RETRY=1
  export CONTAINER_RETRY_DELAY=0
  export HTTP_TIMEOUT=2
}

# --------------- runner ---------------
main() {
  echo -e "${BOLD}===== Diagnostics Test Suite =====${NC}"
  echo

  setup_mock_env
  setup_workspace

  # Run all tests
  test_first_install_all_healthy
  echo

  reset_mocks
  test_post_patch_partial_failure
  echo

  reset_mocks
  test_idempotent_repeated_run
  echo

  reset_mocks
  test_component_disabled
  echo

  reset_mocks
  test_container_still_starting
  echo

  reset_mocks
  test_ssl_checks_https_enabled
  echo

  reset_mocks
  test_ssl_expired_cert
  echo

  reset_mocks
  test_ssl_mismatched_key
  echo

  reset_mocks
  test_missing_config
  echo

  reset_mocks
  test_database_unreachable
  echo

  reset_mocks
  test_no_migration_entries
  echo

  reset_mocks
  test_infra_network_missing
  echo

  # Cleanup
  teardown_mock_env
  teardown_workspace

  # Summary
  echo
  echo -e "${BOLD}===== Test Results =====${NC}"
  echo -e "Tests: $TESTS_RUN | Assertions passed: ${GREEN}$TESTS_PASSED${NC} | Assertions failed: ${RED}$TESTS_FAILED${NC}"
  echo

  if [[ $TESTS_FAILED -gt 0 ]]; then
    echo -e "${RED}${BOLD}SOME TESTS FAILED${NC}"
    exit 1
  else
    echo -e "${GREEN}${BOLD}ALL TESTS PASSED${NC}"
    exit 0
  fi
}

main "$@"
