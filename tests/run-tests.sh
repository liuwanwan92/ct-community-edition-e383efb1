#!/usr/bin/env bash
# tests/run-tests.sh — Unified test entry point
# Usage:
#   ./tests/run-tests.sh              # Run all tests
#   ./tests/run-tests.sh unit         # Run unit tests only
#   ./tests/run-tests.sh config       # Run config validation tests
#   ./tests/run-tests.sh patch        # Run patch tests
#   ./tests/run-tests.sh integration  # Run integration tests
#   ./tests/run-tests.sh -f "pattern" # Run tests matching pattern
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BATS="$SCRIPT_DIR/bats/bin/bats"

# Colors
if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  G=$'\033[0;32m'; R=$'\033[0;31m'; Y=$'\033[0;33m'
  C=$'\033[0;36m'; N=$'\033[0m'; B=$'\033[1m'
else
  G=""; R=""; Y=""; C=""; N=""; B=""
fi

usage() {
  echo "Usage: $0 [SUITE] [OPTIONS]"
  echo ""
  echo "Suites:"
  echo "  all           Run all tests (default)"
  echo "  unit          Run unit tests only"
  echo "  config        Run config validation tests"
  echo "  patch         Run patch tests"
  echo "  integration   Run integration tests"
  echo ""
  echo "Options:"
  echo "  -f <pattern>  Filter tests by name pattern"
  echo "  -t            Use TAP output format"
  echo "  -c            Count tests without running"
  echo ""
  echo "Examples:"
  echo "  $0                     # Run all tests"
  echo "  $0 unit                # Unit tests only"
  echo "  $0 -f 'idempotency'    # Tests matching 'idempotency'"
  echo "  $0 patch -t            # Patch tests with TAP output"
}

# Parse arguments
SUITE="all"
BATS_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    all|unit|config|patch|integration) SUITE="$1"; shift ;;
    -f) BATS_ARGS+=(-f "$2"); shift 2 ;;
    -t) BATS_ARGS+=(-t); shift ;;
    -c) BATS_ARGS+=(-c); shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage; exit 1 ;;
  esac
done

# Resolve test paths
case "$SUITE" in
  unit)        TEST_PATHS=("$SCRIPT_DIR/unit") ;;
  config)      TEST_PATHS=("$SCRIPT_DIR/config-validation") ;;
  patch)       TEST_PATHS=("$SCRIPT_DIR/patch") ;;
  integration) TEST_PATHS=("$SCRIPT_DIR/integration") ;;
  all)         TEST_PATHS=("$SCRIPT_DIR/unit" "$SCRIPT_DIR/config-validation" "$SCRIPT_DIR/patch" "$SCRIPT_DIR/integration") ;;
esac

echo -e "${B}Zebrunner CE Test Suite${N}"
echo -e "Suite: ${C}${SUITE}${N}"
echo -e "Bats:  ${C}${BATS}${N}"
echo ""

# Run tests
EXIT_CODE=0
"$BATS" "${BATS_ARGS[@]}" "${TEST_PATHS[@]}" || EXIT_CODE=$?

echo ""
if [[ $EXIT_CODE -eq 0 ]]; then
  echo -e "${G}✓ All tests passed${N}"
else
  echo -e "${R}✗ Some tests failed (exit code: $EXIT_CODE)${N}"
  echo -e "  Diagnostics may be available in: ${C}${SCRIPT_DIR}/diagnostic-output/${N}"
fi

exit $EXIT_CODE
