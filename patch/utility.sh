#!/bin/bash

export_settings() {
  export -p | grep "ZBR" > backup/settings.env
}

random_string() {
    cat /dev/urandom | env LC_CTYPE=C tr -dc a-zA-Z0-9 | head -c 48; echo
}

echo_warning() {
    echo "
      WARNING! $1"
}

echo_telegram() {
    echo "
      For more help join telegram channel: https://t.me/zebrunner
      "
}

replace() {
    #TODO: https://github.com/zebrunner/zebrunner/issues/328 organize debug logging for setup/replace
    file=$1
    #echo "file: $file"
    content=$(<"$file") # read the file's content into
    #echo "content: $content"

    old=$2
    #echo "old: $old"

    new=$3
    #echo "new: $new"
    content=${content//"$old"/$new}

    #echo "content: $content"

    printf '%s' "$content" >"$file"    # write new content to disk
}

confirm() {
    local message=$1
    local question=$2
    local isEnabled=$3

    if [[ "$isEnabled" == "1" ]]; then
      isEnabled="y"
    fi
    if [[ "$isEnabled" == "0" ]]; then
      isEnabled="n"
    fi

    while true; do
      if [[ ! -z $message ]]; then
        echo "$message"
      fi

      read -r -p "$question y/n [$isEnabled]:" response
      if [[ -z $response ]]; then
        if [[ "$isEnabled" == "y" ]]; then
          return 1
        fi
        if [[ "$isEnabled" == "n" ]]; then
          return 0
        fi
      fi

      if [[ "$response" == "y" || "$response" == "Y" ]]; then
        return 1
      fi

      if [[ "$response" == "n" ||  "$response" == "N" ]]; then
        return 0
      fi

      echo "Please answer y (yes) or n (no)."
      echo
    done
}

# ------------------------------------------------------------------------------
# Post-deployment readiness verification helpers.
#
# These power the `verify` workflow (zebrunner.sh) and the DB-migration waits in
# patches. They replace blind `sleep` calls so that:
#   * a service that is still legitimately starting is NOT reported as failed
#     (bounded retry + timeout), and
#   * a half-initialized component is NOT reported as ready (deep probes).
#
# Tunables (override in the environment before running):
#   ZBR_VERIFY_TIMEOUT  - max seconds to wait per probe before failing (def 180)
#   ZBR_VERIFY_INTERVAL - seconds between polls (def 5)
#   ZBR_VERIFY_RESTART_ON_FAIL - 1 = restart a lagging container once and re-probe
# ------------------------------------------------------------------------------

: "${ZBR_VERIFY_TIMEOUT:=180}"
: "${ZBR_VERIFY_INTERVAL:=5}"
: "${ZBR_VERIFY_RESTART_ON_FAIL:=1}"

# Generic poll loop: run <cmd...> repeatedly until it succeeds or <timeout>
# elapses. Usage: retry_until "<description>" <timeout> <interval> <cmd...>
retry_until() {
    local description=$1
    local timeout=$2
    local interval=$3
    shift 3

    local elapsed=0
    while true; do
        if "$@" >/dev/null 2>&1; then
            return 0
        fi
        if [[ $elapsed -ge $timeout ]]; then
            echo "      TIMEOUT after ${timeout}s waiting for ${description}"
            return 1
        fi
        echo "      waiting for ${description} ... (${elapsed}/${timeout}s)"
        sleep "$interval"
        elapsed=$((elapsed + interval))
    done
}

# --- single-shot predicates used by the waiters ------------------------------

_is_container_running() {
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" == "true" ]]
}

_is_container_stopped() {
    # "not running" covers exited containers and the post-`docker stop` state
    [[ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" != "true" ]]
}

_is_container_healthy() {
    # When the image declares no HEALTHCHECK the value is empty -> treat as
    # healthy so a missing healthcheck is never a false failure.
    local status
    status=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$1" 2>/dev/null)
    [[ -z "$status" || "$status" == "healthy" ]]
}

_is_postgres_ready() {
    docker exec -i postgres pg_isready -U postgres >/dev/null 2>&1 \
        && docker exec -i postgres /usr/bin/psql -U postgres -c 'select 1' >/dev/null 2>&1
}

_is_http_ok() {
    # $1 = url, $2 = expected status (a number, or "lt500" for any non-5xx)
    local url=$1
    local expected=${2:-200}
    local code
    code=$(curl -sS -k -m 10 -o /dev/null -w '%{http_code}' "$url" 2>/dev/null) || return 1
    if [[ "$expected" == "lt500" ]]; then
        [[ "$code" =~ ^[1-4][0-9][0-9]$ ]]
    else
        [[ "$code" == "$expected" ]]
    fi
}

# --- public waiters (each returns 0 once ready, 1 on timeout) ----------------

wait_for_container_running() {
    retry_until "container '$1' to be running" "${2:-$ZBR_VERIFY_TIMEOUT}" "$ZBR_VERIFY_INTERVAL" _is_container_running "$1"
}

wait_for_container_stopped() {
    retry_until "container '$1' to stop" "${2:-$ZBR_VERIFY_TIMEOUT}" "$ZBR_VERIFY_INTERVAL" _is_container_stopped "$1"
}

wait_for_container_healthy() {
    retry_until "container '$1' to become healthy" "${2:-$ZBR_VERIFY_TIMEOUT}" "$ZBR_VERIFY_INTERVAL" _is_container_healthy "$1"
}

wait_for_postgres() {
    retry_until "postgres to accept connections" "${1:-$ZBR_VERIFY_TIMEOUT}" "$ZBR_VERIFY_INTERVAL" _is_postgres_ready
}

wait_for_http() {
    # $1 = url, $2 = timeout (optional), $3 = expected status (optional)
    retry_until "HTTP ${1} (expect ${3:-200})" "${2:-$ZBR_VERIFY_TIMEOUT}" "$ZBR_VERIFY_INTERVAL" _is_http_ok "$1" "${3:-200}"
}

# --- diagnostics & one-shot recovery -----------------------------------------

dump_container_logs() {
    local name=$1
    local lines=${2:-80}
    echo "      ---- last ${lines} log line(s) for '${name}' ----"
    docker logs --tail "$lines" "$name" 2>&1 | sed 's/^/      /'
    echo "      ---- end of logs for '${name}' ----"
}

restart_container() {
    echo "      restarting container '$1' (one-shot recovery) ..."
    docker restart "$1" >/dev/null 2>&1
}

