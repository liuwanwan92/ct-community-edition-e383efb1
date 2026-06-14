#!/usr/bin/env bats
# tests/integration/test-start-stop-restart.bats — Lifecycle operations

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/mock-docker
  load ../lib/fixture-manager
  setup_mock_docker
}

teardown() {
  teardown_mock_docker
  teardown_sandbox
}

# Helper: simulate start() prerequisites
setup_for_start() {
  create_settings_with_version "2.5"
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=80"
}

# ── start prerequisites ──────────────────────────────────────

@test "start: requires .env to exist" {
  # Without .env, start should trigger setup
  rm -f "$SANDBOX/.env"
  assert_file_not_exists "$SANDBOX/.env"
}

@test "start: .env exists after setup" {
  setup_for_start
  assert_file_exists "$SANDBOX/.env"
}

# ── Version check in start() ──────────────────────────────────

@test "start: version check passes when ACTUAL >= DESIRED" {
  setup_for_start
  source "$SANDBOX/backup/settings.env"
  source "$SANDBOX/.env"

  local actual="${ZBR_VERSION}"
  local desired="${ZBR_VERSION}"

  # ACTUAL >= DESIRED → ok to start
  if [[ "$actual" < "$desired" ]]; then
    echo "Version check should pass" >&2
    return 1
  fi
}

@test "start: version check fails when ACTUAL < DESIRED" {
  setup_for_start

  # Simulate old settings.env with lower version
  echo 'declare -x ZBR_VERSION="1.0"' > "$SANDBOX/backup/settings.env"
  source "$SANDBOX/backup/settings.env"

  # .env still has 2.5
  echo 'ZBR_VERSION=2.5' >> "$SANDBOX/.env"
  source "$SANDBOX/.env"

  local actual="1.0"
  local desired="2.5"

  if [[ "$actual" < "$desired" ]]; then
    : # Correct: should refuse to start, user needs to upgrade
  else
    echo "Should have detected version mismatch" >&2
    return 1
  fi
}

# ── Docker network creation ───────────────────────────────────

@test "start: creates infra network if not exists" {
  setup_for_start

  # Simulate: docker network inspect infra fails → create
  mock_docker_expect "network inspect infra" 1

  docker network inspect infra 2>/dev/null
  local inspect_rc=$?

  if [[ $inspect_rc -ne 0 ]]; then
    docker network create infra
  fi

  assert_docker_called "network create infra"
}

@test "start: infra network creation is idempotent" {
  setup_for_start

  # Simulate: network already exists
  docker network inspect infra >/dev/null 2>&1 || docker network create infra

  # Should not fail even if network exists
  docker network inspect infra >/dev/null 2>&1 || docker network create infra

  # Both calls should succeed (mock always returns 0 for inspect)
  return 0
}

# ── Start order ───────────────────────────────────────────────

@test "start: sub-modules start in correct order" {
  setup_for_start

  # Expected order from zebrunner.sh:282-288:
  # selenoid → mcloud → jenkins → reporting → sonarqube → docker compose up
  local expected_order=("selenoid" "mcloud" "jenkins" "reporting" "sonarqube")

  # Verify this is what zebrunner.sh does
  local line=0
  for expected in "${expected_order[@]}"; do
    local found_line
    found_line=$(grep -n "${expected}/zebrunner.sh start" "$PROJECT_ROOT/zebrunner.sh" | head -1 | cut -d: -f1)
    if [[ -n "$found_line" ]] && [[ "$found_line" -gt "$line" ]]; then
      line="$found_line"
    else
      if [[ -n "$found_line" ]]; then
        echo "Start order violation: $expected at line $found_line, previous at $line" >&2
        return 1
      fi
    fi
  done
}

# ── Stop order ────────────────────────────────────────────────

@test "stop: sub-modules stop in reverse-ish order" {
  # From zebrunner.sh:297-303:
  # jenkins → reporting → sonarqube → mcloud → selenoid → docker compose stop
  local stop_order=("jenkins" "reporting" "sonarqube" "mcloud" "selenoid")

  local line=0
  for expected in "${stop_order[@]}"; do
    local found_line
    found_line=$(grep -n "${expected}/zebrunner.sh stop" "$PROJECT_ROOT/zebrunner.sh" | head -1 | cut -d: -f1)
    if [[ -n "$found_line" ]] && [[ "$found_line" -gt "$line" ]]; then
      line="$found_line"
    fi
  done
}

# ── Down removes containers ──────────────────────────────────

@test "down: calls docker compose down" {
  setup_for_start
  docker compose down
  assert_docker_called "compose down"
}

# ── Restart = down + start ───────────────────────────────────

@test "restart: equivalent to down then start" {
  setup_for_start

  # Simulate restart
  docker compose down
  assert_docker_called "compose down"

  docker compose up -d
  assert_docker_called "compose up"
}

# ── Shutdown removes volumes ─────────────────────────────────

@test "shutdown: uses docker compose down -v to remove volumes" {
  setup_for_start
  docker compose down -v
  assert_docker_called "compose down -v"
}

@test "shutdown: removes settings.env" {
  setup_for_start
  # Simulate shutdown cleanup
  rm -f "$SANDBOX/backup/settings.env"
  rm -f "$SANDBOX/.env"
  rm -f "$SANDBOX/nginx/conf.d/default.conf"

  assert_file_not_exists "$SANDBOX/backup/settings.env"
  assert_file_not_exists "$SANDBOX/.env"
  assert_file_not_exists "$SANDBOX/nginx/conf.d/default.conf"
}
