#!/bin/bash

# Zebrunner CE Diagnostics / Health Check Script
# Idempotent: safe to run repeatedly, never modifies state.
# Exit 0 = all checks PASS or SKIP; Exit 1 = at least one FAIL.

set -o pipefail

# --------------- configuration ---------------
HTTP_TIMEOUT="${HTTP_TIMEOUT:-10}"          # seconds per HTTP request
CONTAINER_RETRY="${CONTAINER_RETRY:-3}"     # retries for containers still starting
CONTAINER_RETRY_DELAY="${CONTAINER_RETRY_DELAY:-5}"  # seconds between retries

# --------------- colour / formatting ---------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# --------------- accumulators ---------------
PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
FAILED_ITEMS=()

# Allow callers to override docker/curl for testability
DOCKER_CMD="${DOCKER_CMD:-docker}"
CURL_CMD="${CURL_CMD:-curl}"
OPENSSL_CMD="${OPENSSL_CMD:-openssl}"

# --------------- result recording ---------------
record_pass() {
  local msg="$1"
  PASS_COUNT=$((PASS_COUNT + 1))
  echo -e "  ${GREEN}[PASS]${NC} $msg"
}

record_fail() {
  local msg="$1"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  FAILED_ITEMS+=("$msg")
  echo -e "  ${RED}[FAIL]${NC} $msg"
}

record_skip() {
  local msg="$1"
  SKIP_COUNT=$((SKIP_COUNT + 1))
  echo -e "  ${YELLOW}[SKIP]${NC} $msg"
}

# --------------- helper: http status from inside nginx container ---------------
proxy_http_status() {
  local path="$1"
  local status
  status=$($DOCKER_CMD exec nginx curl -s -o /dev/null -w '%{http_code}' \
    --max-time "$HTTP_TIMEOUT" "http://localhost${path}" 2>/dev/null)
  echo "$status"
}

# --------------- helper: http status from host ---------------
host_http_status() {
  local url="$1"
  local status
  status=$($CURL_CMD -s -o /dev/null -w '%{http_code}' \
    --max-time "$HTTP_TIMEOUT" "$url" 2>/dev/null)
  echo "$status"
}

# --------------- check functions ---------------

# 1. Configuration consistency checks
check_config() {
  echo -e "\n${CYAN}${BOLD}[1/6] Configuration Consistency${NC}"

  # .env exists
  if [[ -f .env ]]; then
    record_pass "Config: .env exists"
  else
    record_fail "Config: .env missing — run './zebrunner.sh setup' first"
  fi

  # backup/settings.env exists
  if [[ -f backup/settings.env ]]; then
    record_pass "Config: backup/settings.env exists"
  else
    record_fail "Config: backup/settings.env missing — run './zebrunner.sh setup' first"
  fi

  # default.conf generated (not just original)
  if [[ -f nginx/conf.d/default.conf ]]; then
    record_pass "Config: nginx/conf.d/default.conf generated"
  else
    record_fail "Config: nginx/conf.d/default.conf missing — setup incomplete"
  fi

  # infra network exists
  if $DOCKER_CMD network inspect infra >/dev/null 2>&1; then
    record_pass "Config: Docker network 'infra' exists"
  else
    record_fail "Config: Docker network 'infra' missing — run './zebrunner.sh start'"
  fi
}

# 2. Container status checks
check_container() {
  local name="$1"
  local enabled_var="$2"   # optional: name of ZBR_*_ENABLED variable

  # If the component is disabled, skip
  if [[ -n "$enabled_var" ]]; then
    local enabled_val="${!enabled_var}"
    if [[ "$enabled_val" != "1" ]]; then
      record_skip "Container: $name (disabled via ${enabled_var}=${enabled_val:-0})"
      return 0
    fi
  fi

  local attempt=0
  while [[ $attempt -lt $CONTAINER_RETRY ]]; do
    local status
    status=$($DOCKER_CMD inspect --format='{{.State.Status}}' "$name" 2>/dev/null)
    local exit_code=$?

    if [[ $exit_code -ne 0 ]]; then
      # Container not found at all
      record_fail "Container: $name (not found — may not be started)"
      return 1
    fi

    if [[ "$status" == "running" ]]; then
      # Check health if available
      local health
      health=$($DOCKER_CMD inspect --format='{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$name" 2>/dev/null)
      if [[ -n "$health" ]]; then
        record_pass "Container: $name (running, health=$health)"
      else
        record_pass "Container: $name (running)"
      fi
      return 0
    fi

    # Container exists but not running — might be starting
    attempt=$((attempt + 1))
    if [[ $attempt -lt $CONTAINER_RETRY ]]; then
      sleep "$CONTAINER_RETRY_DELAY"
    fi
  done

  # After retries still not running
  record_fail "Container: $name (status=$status after ${CONTAINER_RETRY} attempts — still starting or failed)"
  return 1
}

check_containers() {
  echo -e "\n${CYAN}${BOLD}[2/6] Container Status${NC}"

  # nginx — always required
  check_container "nginx"

  # Reporting stack (gated by ZBR_REPORTING_ENABLED)
  check_container "postgres"       "ZBR_REPORTING_ENABLED"
  check_container "redis"          "ZBR_REPORTING_ENABLED"
  check_container "rabbitmq"       "ZBR_REPORTING_ENABLED"
  check_container "zebrunner-proxy" "ZBR_REPORTING_ENABLED"

  # Minio (gated by ZBR_MINIO_ENABLED within reporting)
  if [[ "${ZBR_REPORTING_ENABLED}" == "1" && "${ZBR_MINIO_ENABLED}" == "1" ]]; then
    check_container "minio"
  elif [[ "${ZBR_REPORTING_ENABLED}" == "1" && "${ZBR_MINIO_ENABLED}" != "1" ]]; then
    record_skip "Container: minio (disabled via ZBR_MINIO_ENABLED=${ZBR_MINIO_ENABLED:-0}, using external S3)"
  fi

  # Jenkins
  check_container "jenkins-master" "ZBR_JENKINS_ENABLED"

  # SonarQube
  check_container "sonarqube"      "ZBR_SONARQUBE_ENABLED"

  # Selenoid
  check_container "selenoid"       "ZBR_SELENOID_ENABLED"

  # MCloud
  check_container "stf-proxy"     "ZBR_MCLOUD_ENABLED"
  check_container "mcloud-grid"   "ZBR_MCLOUD_ENABLED"
}

# 3. Reverse proxy route checks (from inside nginx)
check_proxy_routes() {
  echo -e "\n${CYAN}${BOLD}[3/6] Reverse Proxy Routes${NC}"

  # nginx container must be running first
  local nginx_status
  nginx_status=$($DOCKER_CMD inspect --format='{{.State.Status}}' nginx 2>/dev/null)
  if [[ "$nginx_status" != "running" ]]; then
    record_fail "Proxy: nginx not running — cannot check routes"
    return 1
  fi

  # Reporting (default route /)
  if [[ "${ZBR_REPORTING_ENABLED}" == "1" ]]; then
    local code
    code=$(proxy_http_status "/api/v1")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /api/v1 -> $code"
    else
      record_fail "Proxy: /api/v1 -> ${code:-timeout}"
    fi
  else
    record_skip "Proxy: /api/v1 (reporting disabled)"
  fi

  # Jenkins
  if [[ "${ZBR_JENKINS_ENABLED}" == "1" ]]; then
    local code
    code=$(proxy_http_status "/jenkins/login")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /jenkins -> $code"
    else
      record_fail "Proxy: /jenkins -> ${code:-timeout}"
    fi
  else
    record_skip "Proxy: /jenkins (disabled)"
  fi

  # SonarQube
  if [[ "${ZBR_SONARQUBE_ENABLED}" == "1" ]]; then
    local code
    code=$(proxy_http_status "/sonarqube")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /sonarqube -> $code"
    else
      record_fail "Proxy: /sonarqube -> ${code:-timeout}"
    fi
  else
    record_skip "Proxy: /sonarqube (disabled)"
  fi

  # Selenoid
  if [[ "${ZBR_SELENOID_ENABLED}" == "1" ]]; then
    local code
    code=$(proxy_http_status "/selenoid/status")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /selenoid/status -> $code"
    else
      record_fail "Proxy: /selenoid/status -> ${code:-timeout}"
    fi
  else
    record_skip "Proxy: /selenoid (disabled)"
  fi

  # MCloud / STF
  if [[ "${ZBR_MCLOUD_ENABLED}" == "1" ]]; then
    local code
    code=$(proxy_http_status "/stf")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /stf -> $code"
    else
      record_fail "Proxy: /stf -> ${code:-timeout}"
    fi

    code=$(proxy_http_status "/mcloud")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Proxy: /mcloud -> $code"
    else
      record_fail "Proxy: /mcloud -> ${code:-timeout}"
    fi
  else
    record_skip "Proxy: /stf (mcloud disabled)"
    record_skip "Proxy: /mcloud (mcloud disabled)"
  fi
}

# 4. SSL certificate checks
check_ssl() {
  echo -e "\n${CYAN}${BOLD}[4/6] SSL Certificate${NC}"

  if [[ "${ZBR_PROTOCOL}" != "https" ]]; then
    record_skip "SSL: not enabled (ZBR_PROTOCOL=${ZBR_PROTOCOL:-http})"
    return 0
  fi

  local cert="nginx/ssl/ssl.crt"
  local key="nginx/ssl/ssl.key"

  # Certificate file exists
  if [[ ! -f "$cert" ]]; then
    record_fail "SSL: certificate file missing ($cert)"
    return 1
  fi
  record_pass "SSL: certificate file exists"

  # Key file exists
  if [[ ! -f "$key" ]]; then
    record_fail "SSL: key file missing ($key)"
    return 1
  fi
  record_pass "SSL: key file exists"

  # Certificate not expired
  local end_date
  end_date=$($OPENSSL_CMD x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2)
  if [[ -n "$end_date" ]]; then
    local end_epoch
    end_epoch=$(date -d "$end_date" +%s 2>/dev/null || date -jf "%b %d %T %Y %Z" "$end_date" +%s 2>/dev/null)
    local now_epoch
    now_epoch=$(date +%s)
    if [[ -n "$end_epoch" && "$end_epoch" -gt "$now_epoch" ]]; then
      record_pass "SSL: certificate valid until $end_date"
    else
      record_fail "SSL: certificate EXPIRED on $end_date"
    fi
  else
    record_fail "SSL: unable to parse certificate expiry date"
  fi

  # Key matches certificate
  local cert_modulus key_modulus
  cert_modulus=$($OPENSSL_CMD x509 -noout -modulus -in "$cert" 2>/dev/null | md5sum | awk '{print $1}')
  key_modulus=$($OPENSSL_CMD rsa -noout -modulus -in "$key" 2>/dev/null | md5sum | awk '{print $1}')
  if [[ -n "$cert_modulus" && "$cert_modulus" == "$key_modulus" ]]; then
    record_pass "SSL: certificate and key match"
  else
    record_fail "SSL: certificate and key DO NOT match"
  fi
}

# 5. Database migration checks
check_database() {
  echo -e "\n${CYAN}${BOLD}[5/6] Database & Migrations${NC}"

  if [[ "${ZBR_REPORTING_ENABLED}" != "1" ]]; then
    record_skip "Database: reporting disabled"
    return 0
  fi

  # Postgres reachable
  local pg_status
  pg_status=$($DOCKER_CMD inspect --format='{{.State.Status}}' postgres 2>/dev/null)
  if [[ "$pg_status" != "running" ]]; then
    record_fail "Database: postgres not running (status=${pg_status:-not found})"
    return 1
  fi

  # SELECT 1
  local ping_result
  ping_result=$($DOCKER_CMD exec postgres psql -U postgres -d reporting -tAc "SELECT 1" 2>/dev/null)
  if [[ "$ping_result" == "1" ]]; then
    record_pass "Database: postgres reachable (SELECT 1 OK)"
  else
    record_fail "Database: postgres unreachable (SELECT 1 failed)"
    return 1
  fi

  # Check databasechangelog for latest migration
  local latest_migration
  latest_migration=$($DOCKER_CMD exec postgres psql -U postgres -d reporting -tAc \
    "SELECT id FROM databasechangelog ORDER BY dateexecuted DESC LIMIT 1" 2>/dev/null)
  if [[ -n "$latest_migration" ]]; then
    record_pass "DB Migration: latest changeset '$latest_migration'"
  else
    record_fail "DB Migration: no entries in databasechangelog — migrations may not have run"
  fi
}

# 6. Endpoint reachability (from host)
check_endpoints() {
  echo -e "\n${CYAN}${BOLD}[6/6] Endpoint Reachability (host)${NC}"

  local base_url="${ZBR_PROTOCOL:-http}://${ZBR_HOSTNAME:-localhost}:${ZBR_PORT:-80}"

  # Reporting
  if [[ "${ZBR_REPORTING_ENABLED}" == "1" ]]; then
    local code
    code=$(host_http_status "${base_url}/api/v1")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Endpoint: ${base_url}/api/v1 -> $code"
    else
      record_fail "Endpoint: ${base_url}/api/v1 -> ${code:-connection refused}"
    fi
  else
    record_skip "Endpoint: reporting (disabled)"
  fi

  # Jenkins
  if [[ "${ZBR_JENKINS_ENABLED}" == "1" ]]; then
    local code
    code=$(host_http_status "${base_url}/jenkins/login")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Endpoint: ${base_url}/jenkins -> $code"
    else
      record_fail "Endpoint: ${base_url}/jenkins -> ${code:-connection refused}"
    fi
  else
    record_skip "Endpoint: jenkins (disabled)"
  fi

  # SonarQube
  if [[ "${ZBR_SONARQUBE_ENABLED}" == "1" ]]; then
    local code
    code=$(host_http_status "${base_url}/sonarqube")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Endpoint: ${base_url}/sonarqube -> $code"
    else
      record_fail "Endpoint: ${base_url}/sonarqube -> ${code:-connection refused}"
    fi
  else
    record_skip "Endpoint: sonarqube (disabled)"
  fi

  # Selenoid
  if [[ "${ZBR_SELENOID_ENABLED}" == "1" ]]; then
    local code
    code=$(host_http_status "${base_url}/selenoid/status")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Endpoint: ${base_url}/selenoid/status -> $code"
    else
      record_fail "Endpoint: ${base_url}/selenoid/status -> ${code:-connection refused}"
    fi
  else
    record_skip "Endpoint: selenoid (disabled)"
  fi

  # MCloud / STF
  if [[ "${ZBR_MCLOUD_ENABLED}" == "1" ]]; then
    local code
    code=$(host_http_status "${base_url}/stf")
    if [[ "$code" =~ ^[23] ]]; then
      record_pass "Endpoint: ${base_url}/stf -> $code"
    else
      record_fail "Endpoint: ${base_url}/stf -> ${code:-connection refused}"
    fi
  else
    record_skip "Endpoint: mcloud (disabled)"
  fi
}

# --------------- summary ---------------
print_summary() {
  local total=$((PASS_COUNT + FAIL_COUNT + SKIP_COUNT))
  echo
  echo -e "${BOLD}----- Summary -----${NC}"
  echo -e "Total: $total | ${GREEN}PASS: $PASS_COUNT${NC} | ${RED}FAIL: $FAIL_COUNT${NC} | ${YELLOW}SKIP: $SKIP_COUNT${NC}"

  if [[ $FAIL_COUNT -gt 0 ]]; then
    echo
    echo -e "${RED}${BOLD}FAILED CHECKS:${NC}"
    for item in "${FAILED_ITEMS[@]}"; do
      echo -e "  ${RED}- $item${NC}"
    done
    echo
    return 1
  else
    echo
    echo -e "${GREEN}${BOLD}All checks passed (or skipped).${NC}"
    echo
    return 0
  fi
}

# --------------- main ---------------
diagnostics_main() {
  local basedir
  basedir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  cd "$basedir" || exit 1

  echo -e "${BOLD}===== Zebrunner Diagnostics =====${NC}"
  echo -e "Timestamp: $(date '+%Y-%m-%d %H:%M:%S')"

  # Load settings if available
  if [[ -f backup/settings.env ]]; then
    # shellcheck disable=SC1091
    source backup/settings.env
  fi
  if [[ -f .env ]]; then
    # shellcheck disable=SC1091
    source .env
  fi

  # Run all check categories
  check_config
  check_containers
  check_proxy_routes
  check_ssl
  check_database
  check_endpoints

  # Print summary and set exit code
  print_summary
  return $?
}

# Only run main if not being sourced (allows test scripts to source this file)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  diagnostics_main "$@"
  exit $?
fi
