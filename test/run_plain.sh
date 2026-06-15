#!/bin/bash
#
# Zero-dependency runner for the health-check logic.
#
# Mirrors the core scenarios in healthcheck.bats but runs in a single bash
# process (no per-test subprocess orchestration), so it works in environments
# where bats' heavy forking is unreliable (e.g. MSYS2/Cygwin on Windows, where
# fork() intermittently fails with 0xC000012D). The bats suite remains the
# richer/CI runner; this is the always-runnable local equivalent.
#
# Usage:  bash test/run_plain.sh        (exit 0 = all assertions passed)

set -u

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$DIR/.." && pwd)"

FIX="$(mktemp -d "${TMPDIR:-/tmp}/hc-plain.XXXXXX")"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/backup" "$FIX/nginx/conf.d" "$FIX/nginx/ssl"

export HC_SETTINGS_FILE="$FIX/backup/settings.env"
export HC_NGINX_CONF="$FIX/nginx/conf.d/default.conf"
export HC_SSL_DIR="$FIX/nginx/ssl"
export HC_LAYER_DIR="$FIX"
export HC_NO_COLOR=1
export HC_WAIT_INTERVAL=0

write_settings() {
  # write_settings [protocol] [reporting] [jenkins] [sonar] [selenoid] [mcloud]
  cat > "$HC_SETTINGS_FILE" <<EOF
declare -x ZBR_PROTOCOL="${1:-http}"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="80"
declare -x ZBR_REPORTING_ENABLED="${2:-1}"
declare -x ZBR_JENKINS_ENABLED="${3:-1}"
declare -x ZBR_SONARQUBE_ENABLED="${4:-1}"
declare -x ZBR_SELENOID_ENABLED="${5:-1}"
declare -x ZBR_MCLOUD_ENABLED="${6:-1}"
EOF
}

# default mocks: everything healthy (kept identical to healthcheck.bats setup)
reset_mocks() {
  rm -rf "$FIX/selenoid" "$FIX/mcloud" "$FIX/jenkins"
  write_settings http 1 1 1 1 1
  echo 'proxy_pass http://zebrunner-proxy:80;' > "$HC_NGINX_CONF"
  zbr_docker_available() { return 0; }
  zbr_docker() {
    case "$*" in
      *inspect*Health*)               echo "running|healthy" ;;
      *inspect*)                      echo "running" ;;
      *"nginx -t"*)                   return 0 ;;
      *"from databasechangelog"*)     echo 5 ;;
      *"from flyway_schema_history"*) echo 0 ;;
      *) return 0 ;;
    esac
  }
  zbr_pg_isready() { return 0; }
  zbr_http_code()  { echo 200; }
}

# shellcheck disable=SC1091
source "$REPO/patch/healthcheck.sh"

# ---- tiny assertion harness --------------------------------------------------
N=0; FAILED=0
_ok()   { N=$((N+1)); printf 'ok %d - %s\n' "$N" "$1"; }
_nok()  { N=$((N+1)); FAILED=$((FAILED+1)); printf 'not ok %d - %s\n' "$N" "$1"; }
assert_eq()           { if [ "$1" = "$2" ]; then _ok "$3"; else _nok "$3"; printf '#   expected [%s] got [%s]\n' "$1" "$2"; fi; }
assert_contains()     { case "$1" in *"$2"*) _ok "$3";; *) _nok "$3"; printf '#   missing [%s]\n' "$2";; esac; }
assert_not_contains() { case "$1" in *"$2"*) _nok "$3"; printf '#   should not contain [%s]\n' "$2";; *) _ok "$3";; esac; }

# run zbr_health in a subshell; capture merged output + exit (mirrors bats `run`)
run_health() { RH_OUT="$(zbr_health "$@" 2>&1)"; RH_ST=$?; }

# ---- scenarios ---------------------------------------------------------------

# first install: all components healthy
reset_mocks
run_health
assert_eq 0 "$RH_ST" "first install: exit 0"
assert_contains "$RH_OUT" "RESULT: HEALTHY" "first install: HEALTHY verdict"
assert_contains "$RH_OUT" "[ OK ]" "first install: has OK lines"
assert_not_contains "$RH_OUT" "[FAIL]" "first install: no FAIL lines"

# first install: services still starting
reset_mocks
zbr_docker() { case "$*" in *inspect*Health*) echo "running|starting";; *inspect*) echo "running";; *) return 0;; esac; }
zbr_pg_isready() { return 1; }
zbr_http_code()  { echo 502; }
run_health
assert_eq 2 "$RH_ST" "still starting: exit 2"
assert_contains "$RH_OUT" "RESULT: NOT READY" "still starting: NOT READY verdict"
assert_contains "$RH_OUT" "[WARN]" "still starting: has WARN lines"
assert_not_contains "$RH_OUT" "[FAIL]" "still starting: no FAIL lines"

# post-patch: component disabled via settings
reset_mocks
write_settings http 1 1 1 1 0   # mcloud disabled
run_health
assert_eq 0 "$RH_ST" "disabled-by-settings: exit 0"
assert_contains "$RH_OUT" "[SKIP]" "disabled-by-settings: has SKIP"
assert_contains "$RH_OUT" "disabled by config" "disabled-by-settings: reason shown"

# post-patch: component disabled via .disabled marker
reset_mocks
mkdir -p "$HC_LAYER_DIR/selenoid"; : > "$HC_LAYER_DIR/selenoid/.disabled"
run_health
assert_contains "$RH_OUT" "selenoid" "disabled-by-marker: selenoid listed"
assert_contains "$RH_OUT" "disabled by config" "disabled-by-marker: SKIP reason"

# post-patch: a container exited
reset_mocks
zbr_docker() {
  case "$*" in
    *jenkins-master*) echo "exited|none" ;;
    *inspect*Health*) echo "running|healthy" ;;
    *inspect*)        echo "running" ;;
    *) return 0 ;;
  esac
}
run_health
assert_eq 1 "$RH_ST" "container exited: exit 1"
assert_contains "$RH_OUT" "RESULT: UNHEALTHY" "container exited: UNHEALTHY verdict"
assert_contains "$RH_OUT" "jenkins" "container exited: names jenkins"
assert_contains "$RH_OUT" "exited" "container exited: shows 'exited'"
assert_contains "$RH_OUT" "reporting" "container exited: other components still reported"

# post-patch: a route returns 404
reset_mocks
zbr_http_code() { case "$1" in */sonarqube) echo 404 ;; *) echo 200 ;; esac; }
run_health
assert_eq 1 "$RH_ST" "route 404: exit 1"
assert_contains "$RH_OUT" "sonarqube" "route 404: names sonarqube"
assert_contains "$RH_OUT" "HTTP 404" "route 404: shows HTTP 404"

# repeated execution: identical output + exit, no file mutation
reset_mocks
before_settings="$(<"$HC_SETTINGS_FILE")"; before_conf="$(<"$HC_NGINX_CONF")"
run_health; out1="$RH_OUT"; st1="$RH_ST"
run_health; out2="$RH_OUT"; st2="$RH_ST"
assert_eq "$st1" "$st2" "repeat: identical exit code"
assert_eq "$out1" "$out2" "repeat: identical output"
assert_eq "$before_settings" "$(<"$HC_SETTINGS_FILE")" "repeat: settings.env unchanged"
assert_eq "$before_conf" "$(<"$HC_NGINX_CONF")" "repeat: default.conf unchanged"

# not configured: missing settings.env
reset_mocks
rm -f "$HC_SETTINGS_FILE"
run_health
assert_eq 3 "$RH_ST" "not configured: exit 3"
assert_contains "$RH_OUT" "CANNOT RUN" "not configured: CANNOT RUN verdict"
assert_contains "$RH_OUT" "setup" "not configured: points to setup"

# docker absent: runtime checks UNKNOWN, never OK
reset_mocks
zbr_docker_available() { return 1; }
run_health
assert_eq 1 "$([ "$RH_ST" -ne 0 ] && echo 1 || echo 0)" "docker absent: exit != 0"
assert_contains "$RH_OUT" "docker unavailable" "docker absent: says docker unavailable"
assert_not_contains "$RH_OUT" "container running" "docker absent: no container reported OK"

# https: valid self-signed cert (real openssl on the committed fixture)
reset_mocks
if [ -s "$REPO/nginx/ssl/ssl.crt" ] && [ -s "$REPO/nginx/ssl/ssl.key" ]; then
  write_settings https 1 1 1 1 1
  cp "$REPO/nginx/ssl/ssl.crt" "$HC_SSL_DIR/ssl.crt"
  cp "$REPO/nginx/ssl/ssl.key" "$HC_SSL_DIR/ssl.key"
  run_health --static
  assert_eq 0 "$RH_ST" "https valid cert: exit 0"
  assert_contains "$RH_OUT" "TLS cert" "https valid cert: TLS cert checked"
  assert_contains "$RH_OUT" "valid" "https valid cert: reported valid"
else
  N=$((N+1)); printf 'ok %d - https valid cert: SKIP (no committed fixture)\n' "$N"
fi

# pure classifiers
assert_eq OK       "$(hc_classify_http 200)" "classify_http 200 -> OK"
assert_eq OK       "$(hc_classify_http 401)" "classify_http 401 -> OK"
assert_eq STARTING "$(hc_classify_http 502)" "classify_http 502 -> STARTING"
assert_eq FAIL     "$(hc_classify_http 404)" "classify_http 404 -> FAIL"
assert_eq OK       "$(hc_classify_container running healthy)" "classify_container running/healthy -> OK"
assert_eq STARTING "$(hc_classify_container running starting)" "classify_container running/starting -> STARTING"
assert_eq FAIL     "$(hc_classify_container exited none)" "classify_container exited -> FAIL"
assert_eq FAIL     "$(hc_classify_container '' '')" "classify_container empty -> FAIL"

# --help
reset_mocks
run_health --help
assert_eq 0 "$RH_ST" "--help: exit 0"
assert_contains "$RH_OUT" "Exit codes" "--help: shows exit codes"

# ---- summary -----------------------------------------------------------------
echo
if [ "$FAILED" -eq 0 ]; then
  printf 'PASS - %d assertions, 0 failures\n' "$N"
  exit 0
else
  printf 'FAIL - %d assertions, %d failures\n' "$N" "$FAILED"
  exit 1
fi
