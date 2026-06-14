#!/usr/bin/env bash
# tests/lib/mock-docker.bash — Docker command mock framework
# Injects a fake `docker` into PATH that records all calls and returns
# preset exit codes.

MOCK_DOCKER_LOG=""
MOCK_DOCKER_DIR=""

setup_mock_docker() {
  MOCK_DOCKER_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mock-docker-XXXXXX")"
  MOCK_DOCKER_LOG="$MOCK_DOCKER_DIR/docker-calls.log"
  export MOCK_DOCKER_DIR MOCK_DOCKER_LOG

  # Create preset file (pattern -> exit_code)
  : > "$MOCK_DOCKER_DIR/presets.txt"
  # Create default behaviors
  : > "$MOCK_DOCKER_DIR/defaults.txt"

  # Write the mock docker script
  cat > "$MOCK_DOCKER_DIR/docker" <<'MOCKSCRIPT'
#!/usr/bin/env bash
# Mock docker command — records calls and returns preset exit codes
MOCK_DIR="$(dirname "$0")"
LOG="$MOCK_DIR/docker-calls.log"

# Record the call
echo "docker $*" >> "$LOG"

# Build a string to match against presets
call_args="$*"

# Check presets (exact match first, then pattern)
if [[ -f "$MOCK_DIR/presets.txt" ]]; then
  while IFS='|' read -r pattern exit_code; do
    if [[ -n "$pattern" ]] && [[ "$call_args" == *"$pattern"* ]]; then
      exit "${exit_code:-0}"
    fi
  done < "$MOCK_DIR/presets.txt"
fi

# Default behaviors for common commands
case "$1" in
  network)
    case "$2" in
      inspect) exit 0 ;;  # network exists
      create) exit 0 ;;
    esac
    ;;
  stop) exit 0 ;;
  start) exit 0 ;;
  rm) exit 0 ;;
  cp)
    # Simulate docker cp by creating the target file
    if [[ "$#" -ge 3 ]]; then
      exit 0
    fi
    exit 0
    ;;
  exec)
    # For psql calls, just exit 0
    exit 0
    ;;
  compose)
    case "$2" in
      up|down|stop|start) exit 0 ;;
    esac
    exit 0
    ;;
  run) exit 0 ;;
  volume)
    case "$2" in
      rm) exit 0 ;;
    esac
    exit 0
    ;;
  ps)
    echo "CONTAINER ID   IMAGE   COMMAND   CREATED   STATUS   PORTS   NAMES"
    exit 0
    ;;
  inspect)
    echo "{}"
    exit 0
    ;;
  logs)
    echo "(mock docker logs)"
    exit 0
    ;;
  pull) exit 0 ;;
  *) exit 0 ;;
esac
MOCKSCRIPT

  chmod +x "$MOCK_DOCKER_DIR/docker"

  # Prepend mock dir to PATH so our docker is found first
  export PATH="$MOCK_DOCKER_DIR:$PATH"
}

teardown_mock_docker() {
  if [[ -n "${MOCK_DOCKER_DIR:-}" ]]; then
    # Remove mock dir from PATH
    export PATH="${PATH#"$MOCK_DOCKER_DIR:"}"
    rm -rf "$MOCK_DOCKER_DIR"
  fi
}

# ── Preset API ────────────────────────────────────────────────

# Set a docker command to return a specific exit code
mock_docker_expect() {
  local pattern="$1"
  local exit_code="${2:-0}"
  echo "${pattern}|${exit_code}" >> "$MOCK_DOCKER_DIR/presets.txt"
}

# Set docker cp to fail
mock_docker_fail_cp() {
  mock_docker_expect "cp" 1
}

# Set docker exec (psql) to fail
mock_docker_fail_exec() {
  mock_docker_expect "exec" 1
}

# ── Assertion API ─────────────────────────────────────────────

# Assert that a docker command was called
assert_docker_called() {
  local pattern="$1"
  if ! grep -q "$pattern" "$MOCK_DOCKER_LOG" 2>/dev/null; then
    echo "ASSERTION FAILED: docker command matching '$pattern' was NOT called" >&2
    echo "  Recorded calls:" >&2
    cat "$MOCK_DOCKER_LOG" 2>/dev/null | sed 's/^/    /' >&2
    return 1
  fi
}

# Assert that a docker command was NOT called
assert_docker_not_called() {
  local pattern="$1"
  if grep -q "$pattern" "$MOCK_DOCKER_LOG" 2>/dev/null; then
    echo "ASSERTION FAILED: docker command matching '$pattern' WAS called (should not be)" >&2
    echo "  Recorded calls:" >&2
    cat "$MOCK_DOCKER_LOG" 2>/dev/null | sed 's/^/    /' >&2
    return 1
  fi
}

# Get the count of docker calls matching a pattern
docker_call_count() {
  local pattern="$1"
  grep -c "$pattern" "$MOCK_DOCKER_LOG" 2>/dev/null || echo 0
}

# Get all recorded docker calls
get_docker_calls() {
  cat "$MOCK_DOCKER_LOG" 2>/dev/null || true
}

# Clear the call log
clear_docker_log() {
  : > "$MOCK_DOCKER_LOG"
}
