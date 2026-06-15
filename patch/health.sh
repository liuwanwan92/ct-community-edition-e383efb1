#!/bin/bash
#
# Zebrunner Health Check Engine
# Provides post-deployment verification with three-state polling:
#   HEALTHY  - service is ready
#   STARTING - service is still initializing (retry)
#   FAILED   - definitive failure
#

  # ─────────────────────────── Color Codes ───────────────────────────
  HC_GREEN='\033[0;32m'
  HC_YELLOW='\033[1;33m'
  HC_RED='\033[0;31m'
  HC_DIM='\033[0;90m'
  HC_BOLD='\033[1m'
  HC_RESET='\033[0m'

  # ───────────────────── Profile Timeouts (seconds) ──────────────────
  hc_timeout_for_profile() {
    local profile="$1"
    case "$profile" in
      fresh_install) echo 300 ;;
      post_upgrade)  echo 240 ;;
      restart)       echo 120 ;;
      on_demand)     echo 30  ;;
      *)             echo 120 ;;
    esac
  }

  # ──────────────────── Service Registry ─────────────────────────────
  # Parallel arrays defining each monitored service.
  # Indices 0..11 correspond to specific services.

  HC_SVC_NAME=()
  HC_SVC_CONTAINER=()
  HC_SVC_CHECK=()        # container | http | db | redis | rabbitmq | sonarqube_api | http_external
  HC_SVC_ENDPOINT=()     # URL or check args (interpretation depends on HC_SVC_CHECK type)
  HC_SVC_EXPECT_CODE=()  # expected HTTP status code (0 = any response is OK)
  HC_SVC_EXPECT_BODY=()  # substring expected in response body (empty = no body check)
  HC_SVC_LAYER=()        # layer directory name for .disabled check (empty = always enabled)
  HC_SVC_CRITICAL=()     # 1 = critical (failure blocks dependents), 0 = non-critical
  HC_SVC_PHASE=()        # 1 = infra, 2 = app, 3 = edge

  hc_register_services() {
    HC_SVC_NAME=()
    HC_SVC_CONTAINER=()
    HC_SVC_CHECK=()
    HC_SVC_ENDPOINT=()
    HC_SVC_EXPECT_CODE=()
    HC_SVC_EXPECT_BODY=()
    HC_SVC_LAYER=()
    HC_SVC_CRITICAL=()
    HC_SVC_PHASE=()

    # Phase 1: Infrastructure
    hc_register "PostgreSQL"        "postgres"           "db"        ""                                          ""   ""                    "reporting"  1  1
    hc_register "RabbitMQ"          "rabbitmq"           "rabbitmq"  ""                                          ""   ""                    "reporting"  1  1
    hc_register "Redis"             "redis"              "redis"     ""                                          ""   ""                    "reporting"  1  1
    hc_register "MinIO"             "minio"              "http"      "http://minio:9000/minio/health/live"        "200" ""                   "reporting"  0  1

    # Phase 2: Applications
    hc_register "Reporting Service" "reporting-service"  "http"      "http://reporting-service:8080/actuator/health" "200" "UP"            "reporting"  1  2
    hc_register "Zebrunner Proxy"   "zebrunner-proxy"    "container" ""                                          ""   ""                    "reporting"  1  2
    hc_register "Jenkins"           "jenkins-master"     "http"      "http://jenkins-master:8080/login"           "200" ""                    "jenkins"    0  2
    hc_register "SonarQube"         "sonarqube"          "sonarqube_api" "http://sonarqube:9000/api/system/status" ""   ""                    "sonarqube"  0  2
    hc_register "Selenoid"          "selenoid"           "http"      "http://selenoid:4444/status"                "200" ""                    "selenoid"   0  2
    hc_register "MCloud Grid"       "mcloud-grid"        "container" ""                                          ""   ""                    "mcloud"     0  2
    hc_register "STF Proxy"         "stf-proxy"          "container" ""                                          ""   ""                    "mcloud"     0  2

    # Phase 3: Edge
    hc_register "Nginx"             "nginx"              "http_external" "http://localhost:${ZBR_PORT:-80}/"      "0"  ""                    ""           1  3
  }

  hc_register() {
    HC_SVC_NAME+=("$1")
    HC_SVC_CONTAINER+=("$2")
    HC_SVC_CHECK+=("$3")
    HC_SVC_ENDPOINT+=("$4")
    HC_SVC_EXPECT_CODE+=("$5")
    HC_SVC_EXPECT_BODY+=("$6")
    HC_SVC_LAYER+=("$7")
    HC_SVC_CRITICAL+=("$8")
    HC_SVC_PHASE+=("$9")
  }

  # ──────────────────── Layer Enabled Check ──────────────────────────
  is_layer_enabled() {
    local layer="$1"
    [[ -z "$layer" ]] && return 0  # no layer = always enabled
    [[ ! -f "${layer}/.disabled" ]]
  }

  # ──────────────── Low-Level Check Functions ────────────────────────

  # Check if a Docker container is running.
  # Prints: HEALTHY | STARTING | FAILED
  container_is_running() {
    local name="$1"

    local exists
    exists=$(docker ps -a --filter "name=^/${name}$" --format "{{.ID}}" 2>/dev/null)
    if [[ -z "$exists" ]]; then
      echo "FAILED"
      return
    fi

    local status
    status=$(docker ps --filter "name=^/${name}$" --filter "status=running" \
             --format "{{.Status}}" 2>/dev/null)
    if [[ -n "$status" ]]; then
      echo "HEALTHY"
      return
    fi

    local state restart_count
    state=$(docker inspect --format '{{.State.Status}}' "$name" 2>/dev/null)
    restart_count=$(docker inspect --format '{{.RestartCount}}' "$name" 2>/dev/null)

    case "$state" in
      restarting)
        echo "STARTING"
        ;;
      created)
        echo "STARTING"
        ;;
      exited)
        if [[ "${restart_count:-0}" -gt 3 ]]; then
          echo "FAILED"
        else
          echo "STARTING"
        fi
        ;;
      *)
        echo "FAILED"
        ;;
    esac
  }

  # Probe an HTTP endpoint via docker exec on the nginx container.
  # Args: url expected_code [expected_body]
  # Prints: HEALTHY | STARTING | FAILED
  http_probe() {
    local url="$1"
    local expected_code="$2"
    local expected_body="$3"

    local response body
    response=$(docker exec nginx \
      curl -s -o /tmp/hc_probe_body -w "%{http_code}" \
      --max-time 5 "$url" 2>/dev/null)
    local curl_exit=$?

    body=""
    if [[ $curl_exit -eq 0 ]]; then
      body=$(docker exec nginx cat /tmp/hc_probe_body 2>/dev/null)
    fi

    # curl failure = service not reachable yet
    if [[ $curl_exit -ne 0 ]]; then
      echo "STARTING"
      return
    fi

    # expected_code "0" means any response is acceptable
    if [[ "$expected_code" == "0" ]]; then
      echo "HEALTHY"
      return
    fi

    if [[ "$response" == "$expected_code" ]]; then
      if [[ -n "$expected_body" ]]; then
        if echo "$body" | grep -q "$expected_body"; then
          echo "HEALTHY"
        else
          echo "STARTING"
        fi
      else
        echo "HEALTHY"
      fi
      return
    fi

    # Classify non-matching HTTP codes
    case "$response" in
      502|503|504)
        echo "STARTING"
        ;;
      *)
        echo "FAILED"
        ;;
    esac
  }

  # Check if PostgreSQL is accepting connections.
  # Prints: HEALTHY | STARTING | FAILED
  db_is_ready() {
    local name="$1"

    local exists
    exists=$(docker ps -a --filter "name=^/${name}$" --format "{{.ID}}" 2>/dev/null)
    if [[ -z "$exists" ]]; then
      echo "FAILED"
      return
    fi

    local output
    output=$(docker exec "$name" pg_isready -U postgres 2>/dev/null)
    local rc=$?

    if [[ $rc -eq 0 ]]; then
      echo "HEALTHY"
    elif [[ $rc -eq 1 ]]; then
      # rejecting connections - still starting
      echo "STARTING"
    elif [[ $rc -eq 2 ]]; then
      # no response - might still be starting
      echo "STARTING"
    else
      echo "FAILED"
    fi
  }

  # Check if Redis is responding to PING.
  # Prints: HEALTHY | STARTING | FAILED
  redis_is_ready() {
    local name="$1"

    local exists
    exists=$(docker ps -a --filter "name=^/${name}$" --format "{{.ID}}" 2>/dev/null)
    if [[ -z "$exists" ]]; then
      echo "FAILED"
      return
    fi

    local output
    output=$(docker exec "$name" redis-cli ping 2>/dev/null)
    local rc=$?

    if [[ $rc -eq 0 ]] && echo "$output" | grep -qi "PONG"; then
      echo "HEALTHY"
    elif [[ $rc -ne 0 ]]; then
      echo "STARTING"
    else
      echo "STARTING"
    fi
  }

  # Check if RabbitMQ is operational.
  # Prints: HEALTHY | STARTING | FAILED
  rabbitmq_is_ready() {
    local name="$1"

    local exists
    exists=$(docker ps -a --filter "name=^/${name}$" --format "{{.ID}}" 2>/dev/null)
    if [[ -z "$exists" ]]; then
      echo "FAILED"
      return
    fi

    local output
    output=$(docker exec "$name" rabbitmqctl status 2>/dev/null)
    local rc=$?

    if [[ $rc -eq 0 ]]; then
      echo "HEALTHY"
    else
      echo "STARTING"
    fi
  }

  # Check SonarQube API status (special JSON parsing without jq).
  # Prints: HEALTHY | STARTING | FAILED
  check_sonarqube_api() {
    local url="$1"

    local body
    body=$(docker exec nginx curl -s --max-time 5 "$url" 2>/dev/null)
    local rc=$?

    if [[ $rc -ne 0 ]] || [[ -z "$body" ]]; then
      echo "STARTING"
      return
    fi

    if echo "$body" | grep -q '"status"[[:space:]]*:[[:space:]]*"UP"'; then
      echo "HEALTHY"
    elif echo "$body" | grep -qE '"status"[[:space:]]*:[[:space:]]*"(STARTING|DB_MIGRATION_RUNNING|DB_MIGRATION_NEEDED)"'; then
      echo "STARTING"
    elif echo "$body" | grep -q '"status"[[:space:]]*:[[:space:]]*"DOWN"'; then
      echo "FAILED"
    else
      echo "STARTING"
    fi
  }

  # Check nginx externally (from host, not via docker exec).
  # Prints: HEALTHY | STARTING | FAILED
  http_probe_external() {
    local url="$1"

    local response
    response=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "$url" 2>/dev/null)
    local curl_exit=$?

    if [[ $curl_exit -ne 0 ]]; then
      echo "STARTING"
      return
    fi

    # Any HTTP response from nginx means it's alive
    if [[ "$response" != "000" ]]; then
      echo "HEALTHY"
    else
      echo "STARTING"
    fi
  }

  # ─────────── Dispatch a single service check by type ──────────────
  # Args: index
  # Prints: HEALTHY | STARTING | FAILED | SKIPPED
  # Also sets HC_LAST_DETAIL with a short description
  hc_check_service() {
    local idx="$1"
    local layer="${HC_SVC_LAYER[$idx]}"
    local container="${HC_SVC_CONTAINER[$idx]}"
    local check_type="${HC_SVC_CHECK[$idx]}"
    local endpoint="${HC_SVC_ENDPOINT[$idx]}"
    local expect_code="${HC_SVC_EXPECT_CODE[$idx]}"
    local expect_body="${HC_SVC_EXPECT_BODY[$idx]}"

    HC_LAST_DETAIL=""

    # Check if layer is disabled
    if [[ -n "$layer" ]] && ! is_layer_enabled "$layer"; then
      HC_LAST_DETAIL="layer disabled"
      echo "SKIPPED"
      return
    fi

    local result=""
    case "$check_type" in
      container)
        result=$(container_is_running "$container")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="running"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="container starting"
        else
          HC_LAST_DETAIL="container not found or crashed"
        fi
        ;;
      http)
        result=$(http_probe "$endpoint" "$expect_code" "$expect_body")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="HTTP ${expect_code:-any} OK"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="waiting for HTTP response"
        else
          HC_LAST_DETAIL="HTTP error"
        fi
        ;;
      http_external)
        result=$(http_probe_external "$endpoint")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="HTTP responding"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="waiting for HTTP response"
        else
          HC_LAST_DETAIL="HTTP not responding"
        fi
        ;;
      db)
        result=$(db_is_ready "$container")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="accepting connections"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="starting up"
        else
          HC_LAST_DETAIL="not available"
        fi
        ;;
      redis)
        result=$(redis_is_ready "$container")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="PONG"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="starting up"
        else
          HC_LAST_DETAIL="not available"
        fi
        ;;
      rabbitmq)
        result=$(rabbitmq_is_ready "$container")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="operational"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="starting up"
        else
          HC_LAST_DETAIL="not available"
        fi
        ;;
      sonarqube_api)
        result=$(check_sonarqube_api "$endpoint")
        if [[ "$result" == "HEALTHY" ]]; then
          HC_LAST_DETAIL="status UP"
        elif [[ "$result" == "STARTING" ]]; then
          HC_LAST_DETAIL="initializing or migrating"
        else
          HC_LAST_DETAIL="status DOWN"
        fi
        ;;
      *)
        HC_LAST_DETAIL="unknown check type"
        echo "FAILED"
        return
        ;;
    esac

    echo "$result"
  }

  # ──────────────── Polling Engine ───────────────────────────────────
  # Polls a service check function until HEALTHY, FAILED, or timeout.
  # Args: service_index timeout_seconds
  # Returns: 0 = healthy, 1 = failed, 2 = still starting (soft timeout)
  poll_until_ready() {
    local idx="$1"
    local timeout="$2"
    local svc_name="${HC_SVC_NAME[$idx]}"

    local elapsed=0
    local interval=2
    local max_interval=30
    local last_state="STARTING"

    HC_POLL_LAST_STATE=""
    HC_POLL_ELAPSED=0

    while [[ $elapsed -lt $timeout ]]; do
      local result
      result=$(hc_check_service "$idx")

      case "$result" in
        HEALTHY)
          HC_POLL_LAST_STATE="HEALTHY"
          HC_POLL_ELAPSED=$elapsed
          return 0
          ;;
        FAILED)
          HC_POLL_LAST_STATE="FAILED"
          HC_POLL_ELAPSED=$elapsed
          return 1
          ;;
        SKIPPED)
          HC_POLL_LAST_STATE="SKIPPED"
          HC_POLL_ELAPSED=0
          return 0
          ;;
        STARTING)
          last_state="STARTING"
          ;;
      esac

      # Calculate sleep with jitter (0-25% of interval)
      local jitter=$(( RANDOM % (interval / 4 + 1) ))
      local sleep_time=$(( interval + jitter ))

      # Don't sleep past the timeout
      if [[ $(( elapsed + sleep_time )) -gt $timeout ]]; then
        sleep_time=$(( timeout - elapsed ))
      fi

      if [[ $sleep_time -gt 0 ]]; then
        sleep "$sleep_time"
      fi

      elapsed=$(( elapsed + sleep_time ))

      # Exponential backoff
      interval=$(( interval * 2 ))
      if [[ $interval -gt $max_interval ]]; then
        interval=$max_interval
      fi
    done

    # Timeout reached
    HC_POLL_LAST_STATE="$last_state"
    HC_POLL_ELAPSED=$elapsed

    if [[ "$last_state" == "STARTING" ]]; then
      return 2  # soft timeout - still starting
    else
      return 1  # hard failure
    fi
  }

  # ──────────────── Output Formatting ────────────────────────────────

  hc_print_header() {
    local profile="$1"
    echo ""
    echo "======================================================================"
    echo -e "                    ${HC_BOLD}Zebrunner Health Check${HC_RESET}"
    echo -e "                    Profile: ${profile}"
    echo "======================================================================"
    printf " %-20s %-12s %6s  %s\n" "Service" "Status" "Time" "Details"
    echo "----------------------------------------------------------------------"
  }

  hc_print_row() {
    local name="$1"
    local state="$2"    # HEALTHY | STARTING | FAILED | SKIPPED
    local elapsed="$3"
    local detail="$4"

    local status_str time_str color

    case "$state" in
      HEALTHY)
        color="${HC_GREEN}"
        status_str="[OK] healthy"
        time_str="${elapsed}s"
        ;;
      STARTING)
        color="${HC_YELLOW}"
        status_str="[..] starting"
        time_str="${elapsed}s"
        ;;
      FAILED)
        color="${HC_RED}"
        status_str="[!!] failed"
        time_str="${elapsed}s"
        ;;
      SKIPPED)
        color="${HC_DIM}"
        status_str="[--] skipped"
        time_str="-"
        ;;
      *)
        color="${HC_RED}"
        status_str="[??] unknown"
        time_str="-"
        ;;
    esac

    printf " ${color}%-20s %-12s${HC_RESET} %6s  %s\n" "$name" "$status_str" "$time_str" "$detail"
  }

  hc_print_summary() {
    local healthy="$1"
    local starting="$2"
    local failed="$3"
    local skipped="$4"

    echo "======================================================================"
    echo -e " Summary:"
    echo -e "   ${HC_GREEN}[OK] Healthy: ${healthy}${HC_RESET}" \
            " ${HC_YELLOW}[..] Starting: ${starting}${HC_RESET}" \
            " ${HC_RED}[!!] Failed: ${failed}${HC_RESET}" \
            " ${HC_DIM}[--] Skipped: ${skipped}${HC_RESET}"
    echo "======================================================================"
    echo ""
  }

  hc_print_progress() {
    local elapsed="$1"
    local healthy="$2"
    local starting="$3"
    local failed="$4"
    local total="$5"
    printf "\r  [%3ds] healthy: %d  starting: %d  failed: %d  (of %d services)" \
      "$elapsed" "$healthy" "$starting" "$failed" "$total"
  }

  # ──────────────── Phase Orchestration ──────────────────────────────

  # Run health checks for all services in a given phase.
  # Args: phase_number timeout profile_label
  # Returns: 0 = all OK, 1 = at least one critical failed
  hc_run_phase() {
    local phase="$1"
    local timeout="$2"
    local total_services=${#HC_SVC_NAME[@]}

    local phase_failed=0
    local phase_critical_failed=0

    for (( i=0; i<total_services; i++ )); do
      if [[ "${HC_SVC_PHASE[$i]}" != "$phase" ]]; then
        continue
      fi

      poll_until_ready "$i" "$timeout"
      local rc=$?
      local state detail

      case $rc in
        0)
          if [[ "${HC_POLL_LAST_STATE}" == "SKIPPED" ]]; then
            state="SKIPPED"
          else
            state="HEALTHY"
          fi
          ;;
        1)
          state="FAILED"
          phase_failed=$(( phase_failed + 1 ))
          if [[ "${HC_SVC_CRITICAL[$i]}" == "1" ]]; then
            phase_critical_failed=$(( phase_critical_failed + 1 ))
          fi
          ;;
        2)
          state="STARTING"
          ;;
      esac

      detail="${HC_LAST_DETAIL}"
      HC_RESULTS_STATE[$i]="$state"
      HC_RESULTS_ELAPSED[$i]="${HC_POLL_ELAPSED}"
      HC_RESULTS_DETAIL[$i]="$detail"

      # Phase 1 blocking: if a critical infra service fails, skip remaining phase 1 services
      if [[ "$phase" == "1" ]] && [[ $phase_critical_failed -gt 0 ]]; then
        # Mark remaining phase 1 services as SKIPPED due to dependency failure
        for (( j=i+1; j<total_services; j++ )); do
          if [[ "${HC_SVC_PHASE[$j]}" == "1" ]]; then
            HC_RESULTS_STATE[$j]="SKIPPED"
            HC_RESULTS_ELAPSED[$j]=0
            HC_RESULTS_DETAIL[$j]="dependency failed"
          fi
        done
        break
      fi
    done

    return $phase_critical_failed
  }

  # ──────────────── Main Orchestration ───────────────────────────────

  # Run full health check across all phases.
  # Args: profile (fresh_install | restart | post_upgrade | on_demand)
  # Returns: 0 = all critical healthy, 1 = at least one critical failed
  health_check_all() {
    local profile="${1:-on_demand}"
    local timeout
    timeout=$(hc_timeout_for_profile "$profile")

    # Load ZBR_PORT if available
    if [[ -f .env ]]; then
      source .env 2>/dev/null
    fi

    # Register services
    hc_register_services

    local total=${#HC_SVC_NAME[@]}

    # Initialize results arrays
    HC_RESULTS_STATE=()
    HC_RESULTS_ELAPSED=()
    HC_RESULTS_DETAIL=()
    for (( i=0; i<total; i++ )); do
      HC_RESULTS_STATE+=("PENDING")
      HC_RESULTS_ELAPSED+=(0)
      HC_RESULTS_DETAIL+=("")
    done

    hc_print_header "$profile"

    # Phase 1: Infrastructure
    hc_run_phase 1 "$timeout"
    local infra_rc=$?

    # Phase 2: Applications (skip if infra critically failed)
    if [[ $infra_rc -eq 0 ]]; then
      hc_run_phase 2 "$timeout"
    else
      # Mark all phase 2 services as SKIPPED
      for (( i=0; i<total; i++ )); do
        if [[ "${HC_SVC_PHASE[$i]}" == "2" ]]; then
          HC_RESULTS_STATE[$i]="SKIPPED"
          HC_RESULTS_ELAPSED[$i]=0
          HC_RESULTS_DETAIL[$i]="infra dependency failed"
        fi
      done
    fi

    # Phase 3: Edge (always check nginx - it's independently useful for debugging)
    hc_run_phase 3 "$timeout"

    # Print results table
    for (( i=0; i<total; i++ )); do
      hc_print_row "${HC_SVC_NAME[$i]}" "${HC_RESULTS_STATE[$i]}" \
                   "${HC_RESULTS_ELAPSED[$i]}" "${HC_RESULTS_DETAIL[$i]}"
    done

    # Count summary
    local count_healthy=0 count_starting=0 count_failed=0 count_skipped=0
    for (( i=0; i<total; i++ )); do
      case "${HC_RESULTS_STATE[$i]}" in
        HEALTHY)  count_healthy=$(( count_healthy + 1 )) ;;
        STARTING) count_starting=$(( count_starting + 1 )) ;;
        FAILED)   count_failed=$(( count_failed + 1 )) ;;
        SKIPPED)  count_skipped=$(( count_skipped + 1 )) ;;
      esac
    done

    hc_print_summary "$count_healthy" "$count_starting" "$count_failed" "$count_skipped"

    # Determine exit code
    # Fail if any critical service is failed or still starting
    local critical_issues=0
    for (( i=0; i<total; i++ )); do
      if [[ "${HC_SVC_CRITICAL[$i]}" == "1" ]]; then
        case "${HC_RESULTS_STATE[$i]}" in
          FAILED|STARTING)
            critical_issues=$(( critical_issues + 1 ))
            ;;
        esac
      fi
    done

    if [[ $critical_issues -gt 0 ]]; then
      echo -e "${HC_RED}${HC_BOLD}WARNING: ${critical_issues} critical service(s) not ready.${HC_RESET}"
      echo ""
      return 1
    fi

    if [[ $count_starting -gt 0 ]]; then
      echo -e "${HC_YELLOW}NOTE: ${count_starting} non-critical service(s) still starting.${HC_RESET}"
      echo ""
    fi

    if [[ $count_failed -gt 0 ]]; then
      echo -e "${HC_YELLOW}NOTE: ${count_failed} non-critical service(s) failed.${HC_RESET}"
      echo ""
    fi

    echo -e "${HC_GREEN}${HC_BOLD}All critical services are healthy.${HC_RESET}"
    echo ""
    return 0
  }

  # ──────────── Config Compatibility Verification ────────────────────

  # Deep verification of configuration files and environment.
  # Returns: 0 = all OK, 1 = issues found
  verify_config_compatibility() {
    local issues=0
    local warnings=0

    echo ""
    echo -e "${HC_BOLD}=== Configuration Compatibility Check ===${HC_RESET}"
    echo ""

    # 1. Check required files exist
    echo -n "  Checking required files... "
    local required_files=(
      ".env"
      "backup/settings.env"
      "nginx/conf.d/default.conf"
    )
    local files_ok=true
    for f in "${required_files[@]}"; do
      if [[ ! -f "$f" ]]; then
        echo ""
        echo -e "    ${HC_RED}[MISSING]${HC_RESET} $f"
        files_ok=false
        issues=$(( issues + 1 ))
      fi
    done
    if $files_ok; then
      echo -e "${HC_GREEN}OK${HC_RESET}"
    fi

    # 2. Check default.conf is non-empty
    if [[ -f "nginx/conf.d/default.conf" ]]; then
      local conf_size
      conf_size=$(wc -c < "nginx/conf.d/default.conf" 2>/dev/null)
      if [[ "${conf_size:-0}" -lt 10 ]]; then
        echo -e "  ${HC_RED}[ERROR]${HC_RESET} nginx/conf.d/default.conf is empty or nearly empty"
        issues=$(( issues + 1 ))
      fi
    fi

    # 3. Check required variables in settings.env
    if [[ -f "backup/settings.env" ]]; then
      echo -n "  Checking settings.env variables... "
      local required_vars=(
        "ZBR_PROTOCOL"
        "ZBR_HOSTNAME"
        "ZBR_PORT"
        "ZBR_VERSION"
      )
      # shellcheck disable=SC1091
      source backup/settings.env 2>/dev/null
      local vars_ok=true
      for v in "${required_vars[@]}"; do
        if [[ -z "${!v}" ]]; then
          echo ""
          echo -e "    ${HC_RED}[MISSING]${HC_RESET} $v"
          vars_ok=false
          issues=$(( issues + 1 ))
        fi
      done
      if $vars_ok; then
        echo -e "${HC_GREEN}OK${HC_RESET}"
      fi
    fi

    # 4. Check required variables in .env
    if [[ -f ".env" ]]; then
      echo -n "  Checking .env variables... "
      local env_required=(
        "ZBR_PORT"
        "TAG_NGINX"
      )
      local env_ok=true
      for v in "${env_required[@]}"; do
        if ! grep -q "^${v}=" .env 2>/dev/null; then
          echo ""
          echo -e "    ${HC_RED}[MISSING]${HC_RESET} $v"
          env_ok=false
          issues=$(( issues + 1 ))
        fi
      done
      if $env_ok; then
        echo -e "${HC_GREEN}OK${HC_RESET}"
      fi
    fi

    # 5. Validate nginx config syntax (if nginx container is running)
    local nginx_running
    nginx_running=$(docker ps --filter "name=^/nginx$" --filter "status=running" --format "{{.ID}}" 2>/dev/null)
    if [[ -n "$nginx_running" ]]; then
      echo -n "  Validating nginx config syntax... "
      local nginx_test
      nginx_test=$(docker exec nginx nginx -t 2>&1)
      if [[ $? -eq 0 ]]; then
        echo -e "${HC_GREEN}OK${HC_RESET}"
      else
        echo -e "${HC_RED}FAILED${HC_RESET}"
        echo "    $nginx_test"
        issues=$(( issues + 1 ))
      fi
    else
      echo -e "  ${HC_DIM}Skipping nginx syntax check (container not running)${HC_RESET}"
    fi

    # 6. Layer consistency check
    echo -n "  Checking layer consistency... "
    local layers=("reporting" "jenkins" "sonarqube" "selenoid" "mcloud")
    local consistency_ok=true
    for layer in "${layers[@]}"; do
      local var_name="ZBR_$(echo "$layer" | tr '[:lower:]' '[:upper:]')_ENABLED"
      local var_value="${!var_name}"
      local disabled_file="${layer}/.disabled"

      if [[ -n "$var_value" ]]; then
        if [[ "$var_value" == "1" ]] && [[ -f "$disabled_file" ]]; then
          echo ""
          echo -e "    ${HC_YELLOW}[WARN]${HC_RESET} $layer: enabled in settings but .disabled file exists"
          consistency_ok=false
          warnings=$(( warnings + 1 ))
        elif [[ "$var_value" == "0" ]] && [[ ! -f "$disabled_file" ]]; then
          echo ""
          echo -e "    ${HC_YELLOW}[WARN]${HC_RESET} $layer: disabled in settings but no .disabled file"
          consistency_ok=false
          warnings=$(( warnings + 1 ))
        fi
      fi
    done
    if $consistency_ok; then
      echo -e "${HC_GREEN}OK${HC_RESET}"
    fi

    # 7. Version consistency
    echo -n "  Checking version consistency... "
    local version_ok=true
    if [[ -f "backup/settings.env" ]]; then
      source backup/settings.env 2>/dev/null
      local settings_version="${ZBR_VERSION}"
      if [[ -f ".env" ]]; then
        local env_version
        env_version=$(grep "^ZBR_VERSION=" .env 2>/dev/null | cut -d= -f2)
        if [[ -n "$env_version" ]] && [[ -n "$settings_version" ]] && \
           [[ "$settings_version" != "$env_version" ]]; then
          echo -e "${HC_RED}MISMATCH${HC_RESET}"
          echo -e "    settings.env: ${settings_version}, .env: ${env_version}"
          echo -e "    ${HC_YELLOW}Run ./zebrunner.sh upgrade to synchronize${HC_RESET}"
          version_ok=false
          warnings=$(( warnings + 1 ))
        fi
      fi
    fi
    if $version_ok; then
      echo -e "${HC_GREEN}OK${HC_RESET}"
    fi

    # Summary
    echo ""
    if [[ $issues -gt 0 ]]; then
      echo -e "  ${HC_RED}${HC_BOLD}Configuration issues found: ${issues}${HC_RESET}"
      if [[ $warnings -gt 0 ]]; then
        echo -e "  ${HC_YELLOW}Warnings: ${warnings}${HC_RESET}"
      fi
      echo ""
      return 1
    elif [[ $warnings -gt 0 ]]; then
      echo -e "  ${HC_YELLOW}Configuration OK with ${warnings} warning(s)${HC_RESET}"
      echo ""
      return 0
    else
      echo -e "  ${HC_GREEN}${HC_BOLD}Configuration is valid.${HC_RESET}"
      echo ""
      return 0
    fi
  }

  # ──────────────── CLI Commands ─────────────────────────────────────

  # ./zebrunner.sh status
  status() {
    if [ ! -f .env ]; then
      echo_warning "You have to setup services in advance using: ./zebrunner.sh setup"
      echo_telegram
      exit 1
    fi

    source backup/settings.env 2>/dev/null
    health_check_all "on_demand"
    return $?
  }

  # ./zebrunner.sh verify
  verify() {
    if [ ! -f .env ]; then
      echo_warning "You have to setup services in advance using: ./zebrunner.sh setup"
      echo_telegram
      exit 1
    fi

    source backup/settings.env 2>/dev/null

    local hc_rc=0
    health_check_all "on_demand"
    hc_rc=$?

    local cfg_rc=0
    verify_config_compatibility
    cfg_rc=$?

    if [[ $hc_rc -ne 0 ]] || [[ $cfg_rc -ne 0 ]]; then
      return 1
    fi
    return 0
  }
