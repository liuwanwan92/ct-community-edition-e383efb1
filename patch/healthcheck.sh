#!/bin/bash
#
# Zebrunner health check / diagnostics.
#
# Read-only, repeatable verification of the running stack: reverse proxy,
# TLS certificates, reporting DB/migration readiness, key containers and the
# public entry-point links. Every check reports an explicit status so there is
# never an ambiguous "partial success", and the result is stable while services
# are still starting or a component is disabled (unknown/booting is never
# treated as success).
#
# Usage (also wired as `./zebrunner.sh health`):
#   patch/healthcheck.sh [--static] [--wait[=N]] [--quiet]
#
#   --static      only file-level checks (settings, nginx conf, certs); no docker
#   --wait[=N]    re-run up to N times (default 30) while NOT READY, stop early
#                 on HEALTHY/UNHEALTHY (poll while services finish booting)
#   --quiet, -q   print only the final RESULT line
#   -h, --help    show this help
#
# Exit codes:
#   0 HEALTHY      every enabled check OK (SKIP allowed)
#   1 UNHEALTHY    at least one hard FAIL
#   2 NOT READY    no FAIL, but something STARTING/UNKNOWN (re-run later)
#   3 CANNOT RUN   prerequisites missing (no backup/settings.env)

# ---- load shared helpers once (echo_warning etc.); harmless if absent --------
if [[ -z "${_ZBR_HEALTHCHECK_SOURCED:-}" ]]; then
  _ZBR_HEALTHCHECK_SOURCED=1
  _hc_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  if [[ -f "$_hc_dir/utility.sh" ]]; then
    # shellcheck disable=SC1091
    source "$_hc_dir/utility.sh"
  fi
fi

# ---- overridable configuration (tests point these at fixtures) ---------------
: "${HC_SETTINGS_FILE:=backup/settings.env}"   # source of truth for ZBR_* vars
: "${HC_NGINX_CONF:=nginx/conf.d/default.conf}" # generated reverse-proxy config
: "${HC_SSL_DIR:=nginx/ssl}"                     # TLS cert/key location
: "${HC_LAYER_DIR:=.}"                            # where <layer>/.disabled live
: "${HC_REPORTING_PG:=postgres}"                  # reporting Postgres container
: "${HC_HTTP_TIMEOUT:=5}"                          # per-endpoint curl timeout (s)
: "${HC_WAIT_INTERVAL:=10}"                         # seconds between --wait retries

# ---- external-command wrappers (overridden in tests, zero real deps) ---------
zbr_docker_available() { command -v docker >/dev/null 2>&1; }

zbr_docker() { docker "$@"; }

zbr_http_code() {
  # echo the HTTP status code for $1, or 000 if unreachable
  local url="$1" insecure=() code
  [[ "${ZBR_PROTOCOL:-http}" == "https" ]] && insecure=(-k)
  code=$(curl -sS "${insecure[@]}" -o /dev/null -w '%{http_code}' \
           --max-time "$HC_HTTP_TIMEOUT" "$url" 2>/dev/null)
  printf '%s' "${code:-000}"
}

zbr_pg_isready() { zbr_docker exec "$1" pg_isready -q >/dev/null 2>&1; }

zbr_openssl() { openssl "$@"; }

# ---- result state ------------------------------------------------------------
HC_LAST_STATUS=""

hc_reset() {
  HC_N_OK=0; HC_N_FAIL=0; HC_N_STARTING=0; HC_N_SKIP=0; HC_N_UNKNOWN=0
  HC_LAST_STATUS=""
}

_hc_print() {
  local name="$1" st="$2" detail="$3" marker color="" reset=""
  case "$st" in
    OK)       marker="[ OK ]"; color=$'\e[32m' ;;
    STARTING) marker="[WARN]"; color=$'\e[33m' ;;
    FAIL)     marker="[FAIL]"; color=$'\e[31m' ;;
    SKIP)     marker="[SKIP]"; color=$'\e[90m' ;;
    UNKNOWN)  marker="[ ?? ]"; color=$'\e[33m' ;;
    *)        marker="[????]" ;;
  esac
  if [[ -t 1 && -z "${HC_NO_COLOR:-}" ]]; then reset=$'\e[0m'; else color=""; reset=""; fi
  printf '%s%s%s  %-26s %s\n' "$color" "$marker" "$reset" "$name" "$detail"
}

hc_record() {
  # hc_record <name> <status> <detail>
  local st="$2"
  HC_LAST_STATUS="$st"
  case "$st" in
    OK)       HC_N_OK=$((HC_N_OK+1)) ;;
    FAIL)     HC_N_FAIL=$((HC_N_FAIL+1)) ;;
    STARTING) HC_N_STARTING=$((HC_N_STARTING+1)) ;;
    SKIP)     HC_N_SKIP=$((HC_N_SKIP+1)) ;;
    UNKNOWN)  HC_N_UNKNOWN=$((HC_N_UNKNOWN+1)) ;;
  esac
  [[ -n "${HC_QUIET:-}" ]] || _hc_print "$1" "$st" "$3"
}

hc_verdict_code() {
  if   [[ "${HC_N_FAIL:-0}" -gt 0 ]]; then echo 1
  elif [[ "${HC_N_STARTING:-0}" -gt 0 || "${HC_N_UNKNOWN:-0}" -gt 0 ]]; then echo 2
  else echo 0
  fi
}

hc_print_verdict() {
  local code="$1" label hint=""
  case "$code" in
    0) label="HEALTHY" ;;
    1) label="UNHEALTHY" ;;
    2) label="NOT READY";  hint="  (re-run after services finish starting)" ;;
    3) label="CANNOT RUN"; hint="  (run ./zebrunner.sh setup first)" ;;
  esac
  echo
  printf 'RESULT: %s - %d ok, %d failed, %d starting, %d skipped' \
    "$label" "${HC_N_OK:-0}" "${HC_N_FAIL:-0}" "${HC_N_STARTING:-0}" "${HC_N_SKIP:-0}"
  [[ "${HC_N_UNKNOWN:-0}" -gt 0 ]] && printf ', %d unknown' "${HC_N_UNKNOWN}"
  printf '%s\n' "$hint"
}

hc_usage() {
  cat <<'EOF'
Zebrunner health check - read-only, repeatable stack diagnostics.

Usage: ./zebrunner.sh health [--static] [--wait[=N]] [--quiet]
  --static      file-level checks only (settings, nginx conf, certs); no docker
  --wait[=N]    re-run up to N times (default 30) while NOT READY, stop early
                on HEALTHY/UNHEALTHY
  --quiet, -q   print only the final RESULT line
  -h, --help    show this help

Exit codes: 0 HEALTHY  1 UNHEALTHY  2 NOT READY (retry)  3 CANNOT RUN (run setup)
EOF
}

# ---- pure classifiers (directly unit-tested) ---------------------------------
hc_classify_http() {
  case "$1" in
    000|502|503|504) echo STARTING ;;
    401|403)         echo OK ;;
    2??|3??)         echo OK ;;
    *)               echo FAIL ;;
  esac
}

hc_classify_container() {
  # $1 = .State.Status   $2 = health (healthy|unhealthy|starting|none|"")
  case "$1" in
    running)
      case "$2" in
        healthy|none|"") echo OK ;;
        starting)        echo STARTING ;;
        unhealthy)       echo FAIL ;;
        *)               echo OK ;;
      esac ;;
    restarting|created) echo STARTING ;;
    exited|dead|paused) echo FAIL ;;
    "")                 echo FAIL ;;
    *)                  echo UNKNOWN ;;
  esac
}

# ---- configuration -----------------------------------------------------------
hc_load_config() {
  local f="$HC_SETTINGS_FILE"
  if [[ ! -f "$f" ]]; then
    hc_record "configuration" UNKNOWN "no $f found - run ./zebrunner.sh setup first"
    return 3
  fi
  # Parse ZBR_* assignments WITHOUT sourcing: `source` inside a function turns
  # `declare -x FOO=...` into a function-local, and sourcing arbitrary files is
  # unsafe. printf -v assigns to the (global) variable named by $key instead.
  local line key val
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"      # ltrim
    line="${line#declare -x }"
    line="${line#export }"
    case "$line" in
      ZBR_*=*) ;;
      *) continue ;;
    esac
    key="${line%%=*}"
    val="${line#*=}"
    val="${val%\"}"; val="${val#\"}"             # strip surrounding double quotes
    val="${val%\'}"; val="${val#\'}"             # ... or single quotes
    case "$key" in ZBR_*) printf -v "$key" '%s' "$val" ;; esac
  done < "$f"

  : "${ZBR_PROTOCOL:=http}"
  : "${ZBR_HOSTNAME:=localhost}"
  : "${ZBR_PORT:=80}"
  HC_BASE_URL="${ZBR_PROTOCOL}://${ZBR_HOSTNAME}:${ZBR_PORT}"
  return 0
}

hc_enabled() {
  # return 0 if component $1 is expected to run, non-zero if disabled
  local c="$1" var val
  case "$c" in
    reporting) var="ZBR_REPORTING_ENABLED" ;;
    jenkins)   var="ZBR_JENKINS_ENABLED" ;;
    sonarqube) var="ZBR_SONARQUBE_ENABLED" ;;
    selenoid)  var="ZBR_SELENOID_ENABLED" ;;
    mcloud)    var="ZBR_MCLOUD_ENABLED" ;;
    *)         return 0 ;;
  esac
  # an explicit .disabled marker (what enableLayer/disableLayer toggle) wins
  [[ -f "$HC_LAYER_DIR/$c/.disabled" ]] && return 1
  val="${!var:-0}"
  [[ "$val" == "1" ]]
}

# ---- individual checks (never mutate files) ----------------------------------
hc_check_reverse_proxy() {
  local conf="$HC_NGINX_CONF"
  if [[ ! -f "$conf" ]]; then
    hc_record "reverse-proxy config" FAIL "$conf missing - setup not completed"
    return
  fi
  if grep -q 'default-proxy-server' "$conf" 2>/dev/null; then
    hc_record "reverse-proxy config" FAIL "unresolved 'default-proxy-server' placeholder - setup incomplete"
    return
  fi
  hc_record "reverse-proxy config" OK "default.conf generated"
}

hc_check_nginx() {
  if ! zbr_docker_available; then
    hc_record "nginx" UNKNOWN "docker unavailable - cannot verify nginx container"
    return
  fi
  local out status health
  out=$(zbr_docker inspect \
    --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
    nginx 2>/dev/null)
  if [[ -z "$out" ]]; then
    hc_record "nginx" FAIL "container 'nginx' not found"
    return
  fi
  status="${out%%|*}"; health="${out##*|}"
  local st; st=$(hc_classify_container "$status" "$health")
  case "$st" in
    OK)       hc_record "nginx" OK "container running" ;;
    STARTING) hc_record "nginx" STARTING "container $status${health:+ (health=$health)}" ;;
    FAIL)     hc_record "nginx" FAIL "container $status${health:+ (health=$health)}" ;;
    *)        hc_record "nginx" UNKNOWN "container status=$status" ;;
  esac
  # if the front door is up, validate the config syntax inside the container
  if [[ "$HC_LAST_STATUS" == "OK" ]]; then
    if zbr_docker exec nginx nginx -t >/dev/null 2>&1; then
      hc_record "nginx config" OK "nginx -t passed"
    else
      hc_record "nginx config" FAIL "'nginx -t' failed inside container"
    fi
  fi
}

hc_check_certs() {
  if [[ "${ZBR_PROTOCOL:-http}" != "https" ]]; then
    hc_record "TLS cert" SKIP "protocol is ${ZBR_PROTOCOL:-http}"
    return
  fi
  local crt="$HC_SSL_DIR/ssl.crt" key="$HC_SSL_DIR/ssl.key"
  if [[ ! -s "$crt" || ! -s "$key" ]]; then
    hc_record "TLS cert" FAIL "missing or empty $crt / $key"
    return
  fi
  if ! zbr_openssl x509 -in "$crt" -noout >/dev/null 2>&1; then
    hc_record "TLS cert" FAIL "$crt is not a valid certificate"
    return
  fi
  if ! zbr_openssl x509 -in "$crt" -noout -checkend 0 >/dev/null 2>&1; then
    local na; na=$(zbr_openssl x509 -in "$crt" -noout -enddate 2>/dev/null | sed 's/notAfter=//')
    hc_record "TLS cert" FAIL "certificate expired (${na:-unknown})"
    return
  fi
  local cm km
  cm=$(zbr_openssl x509 -in "$crt" -noout -modulus 2>/dev/null | zbr_openssl md5 2>/dev/null)
  km=$(zbr_openssl rsa  -in "$key" -noout -modulus 2>/dev/null | zbr_openssl md5 2>/dev/null)
  if [[ -z "$cm" || "$cm" != "$km" ]]; then
    hc_record "TLS cert" FAIL "certificate and private key do not match"
    return
  fi
  if ! zbr_openssl x509 -in "$crt" -noout -checkend 604800 >/dev/null 2>&1; then
    hc_record "TLS cert" OK "valid, key matches (expires within 7 days)"
    return
  fi
  hc_record "TLS cert" OK "valid, key matches"
}

hc_check_db() {
  local pg="$HC_REPORTING_PG"
  if ! zbr_docker_available; then
    hc_record "reporting DB" UNKNOWN "docker unavailable - cannot verify '$pg'"
    return
  fi
  local status
  status=$(zbr_docker inspect --format '{{.State.Status}}' "$pg" 2>/dev/null)
  if [[ -z "$status" ]]; then
    hc_record "reporting DB" FAIL "postgres container '$pg' not found"
    return
  fi
  if [[ "$status" != "running" ]]; then
    hc_record "reporting DB" FAIL "postgres container '$pg' is $status"
    return
  fi
  if ! zbr_pg_isready "$pg"; then
    hc_record "reporting DB" STARTING "postgres '$pg' not accepting connections yet"
    return
  fi
  # best-effort migration history (Liquibase / Flyway)
  local t cnt failed
  for t in databasechangelog flyway_schema_history; do
    cnt=$(zbr_docker exec "$pg" psql -U postgres -tAc "select count(*) from $t" 2>/dev/null | tr -d '[:space:]')
    if [[ "$cnt" =~ ^[0-9]+$ ]]; then
      if [[ "$t" == "flyway_schema_history" ]]; then
        failed=$(zbr_docker exec "$pg" psql -U postgres -tAc "select count(*) from $t where success=false" 2>/dev/null | tr -d '[:space:]')
        if [[ "$failed" =~ ^[1-9][0-9]*$ ]]; then
          hc_record "reporting DB" FAIL "$failed failed Flyway migration(s)"
          return
        fi
      fi
      hc_record "reporting DB" OK "ready, $cnt migrations applied ($t)"
      return
    fi
  done
  # ready but no known migration table yet -> still initializing (not success)
  hc_record "reporting DB" STARTING "postgres ready but migration history not found yet (initializing)"
}

hc_check_container() {
  # hc_check_container <container-name> <display-name>
  local name="$1" disp="${2:-$1}" out status health st
  if ! zbr_docker_available; then
    hc_record "$disp" UNKNOWN "docker unavailable - cannot verify container '$name'"
    return
  fi
  out=$(zbr_docker inspect \
    --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
    "$name" 2>/dev/null)
  if [[ -z "$out" ]]; then
    hc_record "$disp" FAIL "container '$name' not found"
    return
  fi
  status="${out%%|*}"; health="${out##*|}"
  st=$(hc_classify_container "$status" "$health")
  case "$st" in
    OK)       hc_record "$disp" OK "container running" ;;
    STARTING) hc_record "$disp" STARTING "container $status${health:+ (health=$health)}" ;;
    FAIL)     hc_record "$disp" FAIL "container $status${health:+ (health=$health)}" ;;
    *)        hc_record "$disp" UNKNOWN "container status=$status" ;;
  esac
}

hc_check_endpoint() {
  # hc_check_endpoint <display-name> <path>
  local disp="$1" path="$2" code st
  code=$(zbr_http_code "${HC_BASE_URL}${path}")
  st=$(hc_classify_http "$code")
  case "$st" in
    OK)       hc_record "$disp" OK "HTTP $code via gateway ($path)" ;;
    STARTING) hc_record "$disp" STARTING "HTTP $code - still starting ($path)" ;;
    *)        hc_record "$disp" FAIL "HTTP $code - route/upstream problem ($path)" ;;
  esac
}

# ---- orchestration -----------------------------------------------------------
_hc_run_once() {
  hc_reset
  if ! hc_load_config; then
    hc_print_verdict 3
    return 3
  fi

  hc_check_reverse_proxy
  [[ -z "${HC_STATIC:-}" ]] && hc_check_nginx
  hc_check_certs

  if hc_enabled reporting; then
    if [[ -z "${HC_STATIC:-}" ]]; then
      hc_check_container "zebrunner-proxy" "reporting (zebrunner-proxy)"
      hc_check_db
      hc_check_endpoint "reporting (/)" "/"
    fi
  else
    hc_record "reporting" SKIP "disabled by config"
  fi

  if hc_enabled jenkins; then
    if [[ -z "${HC_STATIC:-}" ]]; then
      hc_check_container "jenkins-master" "jenkins"
      hc_check_endpoint "jenkins" "/jenkins"
    fi
  else
    hc_record "jenkins" SKIP "disabled by config"
  fi

  if hc_enabled sonarqube; then
    [[ -z "${HC_STATIC:-}" ]] && hc_check_endpoint "sonarqube" "/sonarqube"
  else
    hc_record "sonarqube" SKIP "disabled by config"
  fi

  if hc_enabled selenoid; then
    if [[ -z "${HC_STATIC:-}" ]]; then
      hc_check_container "selenoid" "selenoid"
      hc_check_endpoint "selenoid" "/selenoid/status"
    fi
  else
    hc_record "selenoid" SKIP "disabled by config"
  fi

  if hc_enabled mcloud; then
    if [[ -z "${HC_STATIC:-}" ]]; then
      hc_check_container "stf-proxy" "mcloud (stf-proxy)"
      hc_check_endpoint "mcloud" "/mcloud"
      hc_check_endpoint "stf" "/stf"
    fi
  else
    hc_record "mcloud" SKIP "disabled by config"
  fi

  local code; code=$(hc_verdict_code)
  hc_print_verdict "$code"
  return "$code"
}

zbr_health() {
  HC_STATIC=""; HC_QUIET=""
  local wait_n=0 i code=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --static)   HC_STATIC=1 ;;
      --quiet|-q) HC_QUIET=1 ;;
      --wait)     wait_n=30 ;;
      --wait=*)   wait_n="${1#--wait=}" ;;
      -h|--help)  hc_usage; return 0 ;;
      *) echo "unknown option: $1" >&2; hc_usage; return 64 ;;
    esac
    shift
  done

  if [[ "$wait_n" =~ ^[0-9]+$ && "$wait_n" -gt 0 ]]; then
    for ((i=1; i<=wait_n; i++)); do
      _hc_run_once; code=$?
      [[ "$code" != "2" ]] && return "$code"
      [[ "$i" -lt "$wait_n" ]] && sleep "$HC_WAIT_INTERVAL"
    done
    return "$code"
  fi

  _hc_run_once
}

# run only when executed directly (not when sourced by zebrunner.sh or tests)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  zbr_health "$@"
  exit $?
fi
