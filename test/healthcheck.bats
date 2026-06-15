#!/usr/bin/env bats
#
# Tests for patch/healthcheck.sh. External commands (docker/curl/openssl/
# pg_isready) are mocked by overriding the zbr_* wrapper functions, so the
# suite runs with no docker and no network. Fixtures live in $BATS_TEST_TMPDIR
# so the real repo files are never touched.

write_settings() {
  # write_settings [protocol] [reporting] [jenkins] [sonar] [selenoid] [mcloud]
  local proto="${1:-http}"
  cat > "$HC_SETTINGS_FILE" <<EOF
declare -x ZBR_PROTOCOL="$proto"
declare -x ZBR_HOSTNAME="localhost"
declare -x ZBR_PORT="80"
declare -x ZBR_REPORTING_ENABLED="${2:-1}"
declare -x ZBR_JENKINS_ENABLED="${3:-1}"
declare -x ZBR_SONARQUBE_ENABLED="${4:-1}"
declare -x ZBR_SELENOID_ENABLED="${5:-1}"
declare -x ZBR_MCLOUD_ENABLED="${6:-1}"
EOF
}

setup() {
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  FIX="$BATS_TEST_TMPDIR/fix"
  mkdir -p "$FIX/backup" "$FIX/nginx/conf.d" "$FIX/nginx/ssl"

  export HC_SETTINGS_FILE="$FIX/backup/settings.env"
  export HC_NGINX_CONF="$FIX/nginx/conf.d/default.conf"
  export HC_SSL_DIR="$FIX/nginx/ssl"
  export HC_LAYER_DIR="$FIX"
  export HC_NO_COLOR=1
  export HC_WAIT_INTERVAL=0

  write_settings http 1 1 1 1 1
  # a fully resolved reverse-proxy config (placeholder already replaced)
  echo 'proxy_pass http://zebrunner-proxy:80;' > "$HC_NGINX_CONF"

  # shellcheck disable=SC1090
  source "$REPO/patch/healthcheck.sh"

  # default mocks: everything healthy
  zbr_docker_available() { return 0; }
  zbr_docker() {
    case "$*" in
      *inspect*Health*)               echo "running|healthy" ;;  # container check
      *inspect*)                      echo "running" ;;          # db status-only
      *"nginx -t"*)                   return 0 ;;
      *"from databasechangelog"*)     echo 5 ;;
      *"from flyway_schema_history"*) echo 0 ;;
      *) return 0 ;;
    esac
  }
  zbr_pg_isready() { return 0; }
  zbr_http_code()  { echo 200; }
}

# --- first install -----------------------------------------------------------

@test "first install: all components healthy -> exit 0 HEALTHY" {
  run zbr_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"RESULT: HEALTHY"* ]]
  [[ "$output" == *"[ OK ]"* ]]
  [[ "$output" != *"[FAIL]"* ]]
}

@test "first install: services still starting -> exit 2, STARTING not FAIL" {
  zbr_docker() { case "$*" in *inspect*Health*) echo "running|starting";; *inspect*) echo "running";; *) return 0;; esac; }
  zbr_pg_isready() { return 1; }
  zbr_http_code()  { echo 502; }
  run zbr_health
  [ "$status" -eq 2 ]
  [[ "$output" == *"RESULT: NOT READY"* ]]
  [[ "$output" == *"[WARN]"* ]]
  [[ "$output" != *"[FAIL]"* ]]
}

# --- post-patch re-check ------------------------------------------------------

@test "post-patch: component disabled via settings -> SKIP, exit 0" {
  write_settings http 1 1 1 1 0   # mcloud disabled
  run zbr_health
  [ "$status" -eq 0 ]
  [[ "$output" == *"mcloud"*"disabled by config"* ]]
  [[ "$output" == *"[SKIP]"* ]]
}

@test "post-patch: component disabled via .disabled marker -> SKIP" {
  mkdir -p "$HC_LAYER_DIR/selenoid"
  : > "$HC_LAYER_DIR/selenoid/.disabled"
  run zbr_health
  [[ "$output" == *"selenoid"*"disabled by config"* ]]
}

@test "post-patch: container exited -> exit 1 and names the failing component" {
  zbr_docker() {
    case "$*" in
      *jenkins-master*) echo "exited|none" ;;
      *inspect*Health*) echo "running|healthy" ;;
      *inspect*)        echo "running" ;;
      *) return 0 ;;
    esac
  }
  run zbr_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"RESULT: UNHEALTHY"* ]]
  [[ "$output" == *"jenkins"*"exited"* ]]
  [[ "$output" == *"reporting"* ]]   # other components still reported
}

@test "post-patch: a route returns 404 -> exit 1, names the link" {
  zbr_http_code() { case "$1" in */sonarqube) echo 404 ;; *) echo 200 ;; esac; }
  run zbr_health
  [ "$status" -eq 1 ]
  [[ "$output" == *"sonarqube"*"HTTP 404"* ]]
}

# --- repeated execution / idempotency ----------------------------------------

@test "repeated execution: identical output + exit, and no file mutation" {
  local before_settings before_conf
  before_settings="$(<"$HC_SETTINGS_FILE")"
  before_conf="$(<"$HC_NGINX_CONF")"

  run zbr_health; local out1="$output" st1="$status"
  run zbr_health; local out2="$output" st2="$status"

  [ "$st1" -eq "$st2" ]
  [ "$out1" = "$out2" ]
  [ "$(<"$HC_SETTINGS_FILE")" = "$before_settings" ]
  [ "$(<"$HC_NGINX_CONF")" = "$before_conf" ]
}

# --- prerequisites ------------------------------------------------------------

@test "not configured: missing settings.env -> exit 3 CANNOT RUN, points to setup" {
  rm -f "$HC_SETTINGS_FILE"
  run zbr_health
  [ "$status" -eq 3 ]
  [[ "$output" == *"CANNOT RUN"* ]]
  [[ "$output" == *"setup"* ]]
}

@test "docker absent: runtime checks UNKNOWN, no container reported OK, exit != 0" {
  zbr_docker_available() { return 1; }
  run zbr_health
  [ "$status" -ne 0 ]
  [[ "$output" == *"docker unavailable"* ]]
  [[ "$output" != *"container running"* ]]
}

# --- TLS certificates (https only) -------------------------------------------

@test "https: valid self-signed cert (real openssl) -> cert OK, exit 0" {
  write_settings https 1 1 1 1 1
  # Use the committed self-signed pair as the fixture so real openssl verifies a
  # real cert/key. Generating a fresh 2048-bit key at test time forks heavily and
  # is flaky under MSYS2/Cygwin; the committed pair is the deployment fixture.
  [ -s "$REPO/nginx/ssl/ssl.crt" ] && [ -s "$REPO/nginx/ssl/ssl.key" ] \
    || skip "committed nginx/ssl/ssl.{crt,key} fixture not present"
  cp "$REPO/nginx/ssl/ssl.crt" "$HC_SSL_DIR/ssl.crt"
  cp "$REPO/nginx/ssl/ssl.key" "$HC_SSL_DIR/ssl.key"
  run zbr_health --static
  [ "$status" -eq 0 ]
  [[ "$output" == *"TLS cert"* ]]
  [[ "$output" == *"[ OK ]"*"TLS cert"* || "$output" == *"TLS cert"*"valid"* ]]
}

@test "https: expired cert -> cert FAIL, exit 1" {
  write_settings https 1 1 1 1 1
  echo cert > "$HC_SSL_DIR/ssl.crt"
  echo key  > "$HC_SSL_DIR/ssl.key"
  zbr_openssl() {
    case "$*" in
      *"-checkend 0"*) return 1 ;;
      *"-enddate"*)    echo "notAfter=Jan  1 00:00:00 2000 GMT" ;;
      *"-checkend"*)   return 0 ;;
      *x509*-noout*)   return 0 ;;
      *) return 0 ;;
    esac
  }
  run zbr_health --static
  [ "$status" -eq 1 ]
  [[ "$output" == *"expired"* ]]
}

@test "https: certificate/key mismatch -> cert FAIL, exit 1" {
  write_settings https 1 1 1 1 1
  echo cert > "$HC_SSL_DIR/ssl.crt"
  echo key  > "$HC_SSL_DIR/ssl.key"
  zbr_openssl() {
    case "$*" in
      *"-checkend"*)   return 0 ;;
      *x509*-modulus*) echo "MODA" ;;
      *rsa*-modulus*)  echo "MODB" ;;
      *md5*)           cat ;;
      *x509*-noout*)   return 0 ;;
      *) return 0 ;;
    esac
  }
  run zbr_health --static
  [ "$status" -eq 1 ]
  [[ "$output" == *"do not match"* ]]
}

# --- reverse proxy ------------------------------------------------------------

@test "reverse-proxy: unresolved placeholder -> FAIL, exit 1" {
  echo 'set $upstream_default default-proxy-server;' > "$HC_NGINX_CONF"
  run zbr_health --static
  [ "$status" -eq 1 ]
  [[ "$output" == *"reverse-proxy config"* ]]
  [[ "$output" == *"setup incomplete"* ]]
}

@test "reverse-proxy: generated config missing -> FAIL" {
  rm -f "$HC_NGINX_CONF"
  run zbr_health --static
  [ "$status" -eq 1 ]
  [[ "$output" == *"setup not completed"* ]]
}

# --- pure classifiers ---------------------------------------------------------

@test "classify_http: code -> status mapping" {
  [ "$(hc_classify_http 200)" = OK ]
  [ "$(hc_classify_http 204)" = OK ]
  [ "$(hc_classify_http 301)" = OK ]
  [ "$(hc_classify_http 302)" = OK ]
  [ "$(hc_classify_http 401)" = OK ]
  [ "$(hc_classify_http 403)" = OK ]
  [ "$(hc_classify_http 000)" = STARTING ]
  [ "$(hc_classify_http 502)" = STARTING ]
  [ "$(hc_classify_http 503)" = STARTING ]
  [ "$(hc_classify_http 504)" = STARTING ]
  [ "$(hc_classify_http 404)" = FAIL ]
  [ "$(hc_classify_http 500)" = FAIL ]
}

@test "classify_container: status/health -> status mapping" {
  [ "$(hc_classify_container running healthy)" = OK ]
  [ "$(hc_classify_container running none)" = OK ]
  [ "$(hc_classify_container running starting)" = STARTING ]
  [ "$(hc_classify_container running unhealthy)" = FAIL ]
  [ "$(hc_classify_container restarting none)" = STARTING ]
  [ "$(hc_classify_container created none)" = STARTING ]
  [ "$(hc_classify_container exited none)" = FAIL ]
  [ "$(hc_classify_container dead none)" = FAIL ]
  [ "$(hc_classify_container '' '')" = FAIL ]
}

# --- flags --------------------------------------------------------------------

@test "--wait retries while NOT READY then returns 2" {
  zbr_http_code()  { echo 502; }
  zbr_pg_isready() { return 1; }
  zbr_docker() { case "$*" in *inspect*Health*) echo "running|starting";; *inspect*) echo "running";; *) return 0;; esac; }
  run zbr_health --wait=2
  [ "$status" -eq 2 ]
}

@test "--help prints usage and exits 0" {
  run zbr_health --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"health"* ]]
  [[ "$output" == *"Exit codes"* ]]
}
