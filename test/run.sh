#!/usr/bin/env bash
# Zebrunner CE install/upgrade regression harness — zero-dependency, pure-bash runner.
#
# Runs the REAL ./zebrunner.sh setup/upgrade + patch/*.sh inside a throwaway sandbox, with docker and
# the 5 submodules stubbed (MODE=dockerless, the default) so it is deterministic and needs no Docker
# daemon. MODE=live uses real Docker + checked-out submodules.
#
# Usage:
#   bash test/run.sh                 # run every suite
#   bash test/run.sh 04 05           # run suites whose filename contains 04 or 05
#   FILTER=upgrade bash test/run.sh  # run suites whose filename contains "upgrade"
#   MODE=live bash test/run.sh       # use real Docker + submodules (host must have both)
#   KEEP_SANDBOX=1 bash test/run.sh  # never delete sandboxes (even on pass)
#
# Test discovery: each file in test/suites/*.sh defines functions named test_* (normal) or xfail_*
# (expected to fail because they pin correct behavior of a known, unfixed product bug). A failing
# xfail_ is reported XFAIL (green); if it ever passes it is reported XPASS (flip it to a real test).
# A test may call `skip "reason"` to be skipped.

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TEST_DIR/.." && pwd)"
MODE="${MODE:-dockerless}"
export TEST_DIR REPO_ROOT MODE

# In dockerless mode, put the stubs first on PATH so the product resolves our fake docker/curl.
if [[ "$MODE" == "dockerless" ]]; then
  export PATH="$TEST_DIR/stubs:$PATH"
fi
chmod +x "$TEST_DIR"/stubs/* 2>/dev/null || true

# shellcheck disable=SC1090,SC1091
source "$TEST_DIR/helpers/assert.sh"
source "$TEST_DIR/helpers/common.sh"
source "$TEST_DIR/helpers/artifacts.sh"

TOTAL=0; PASS=0; FAIL=0; XFAIL=0; XPASS=0; SKIP=0
FAILED_NAMES=()

run_test() {
  local fn=$1 suite=$2
  local is_xfail=0
  [[ "$fn" == xfail_* ]] && is_xfail=1
  TOTAL=$((TOTAL + 1))

  local tb logf rc
  tb="$(mktemp -d "${TMPDIR:-/tmp}/zbr-test.XXXXXX")"
  SANDBOX_BASE="$tb"; export SANDBOX_BASE
  logf="$tb/test.log"

  ( set -Eeo pipefail; "$fn" ) > "$logf" 2>&1
  rc=$?

  if grep -q '^__SKIP__:' "$logf" 2>/dev/null; then
    local reason; reason="$(sed -n 's/^__SKIP__://p' "$logf" | head -1)"
    SKIP=$((SKIP + 1))
    echo "ok ${TOTAL} - ${fn} # SKIP ${reason}"
    [[ "${KEEP_SANDBOX:-0}" == 1 ]] || rm -rf "$tb"
    return
  fi

  if [[ $is_xfail -eq 1 ]]; then
    if [[ $rc -ne 0 ]]; then
      XFAIL=$((XFAIL + 1))
      echo "ok ${TOTAL} - ${fn} # XFAIL (known bug; expected to fail)"
    else
      XPASS=$((XPASS + 1))
      echo "ok ${TOTAL} - ${fn} # XPASS (known bug looks fixed -> promote to a real test)"
    fi
    [[ "${KEEP_SANDBOX:-0}" == 1 ]] || rm -rf "$tb"
    return
  fi

  if [[ $rc -eq 0 ]]; then
    PASS=$((PASS + 1))
    echo "ok ${TOTAL} - ${fn}"
    [[ "${KEEP_SANDBOX:-0}" == 1 ]] || rm -rf "$tb"
  else
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("${fn}")
    echo "not ok ${TOTAL} - ${fn}"
    tail -n 30 "$logf" | sed 's/^/    /'
    dump_artifacts "$tb/repo" "$suite" "$fn"
    echo "    sandbox kept: $tb/repo"
  fi
}

run_suite() {
  local suite=$1
  echo "# suite: ${suite#"$REPO_ROOT"/}"
  local before after new fn
  before="$(declare -F | awk '{print $NF}' | sort)"
  # shellcheck disable=SC1090
  source "$suite"
  after="$(declare -F | awk '{print $NF}' | sort)"
  new="$(comm -13 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep -E '^(test|xfail)_' || true)"

  while IFS= read -r fn; do
    [[ -z "$fn" ]] && continue
    run_test "$fn" "$suite"
  done <<< "$new"

  # Avoid leaking a suite's functions into the next suite.
  while IFS= read -r fn; do
    [[ -z "$fn" ]] && continue
    unset -f "$fn" 2>/dev/null || true
  done <<< "$new"
}

# Resolve which suites to run.
all_suites=( "$TEST_DIR"/suites/*.sh )
suites=()
if [[ $# -gt 0 ]]; then
  for s in "${all_suites[@]}"; do
    for a in "$@"; do
      case "$(basename "$s")" in *"$a"*) suites+=("$s"); break ;; esac
    done
  done
elif [[ -n "${FILTER:-}" ]]; then
  for s in "${all_suites[@]}"; do
    case "$(basename "$s")" in *"$FILTER"*) suites+=("$s") ;; esac
  done
else
  suites=( "${all_suites[@]}" )
fi

if [[ ${#suites[@]} -eq 0 ]]; then
  echo "no suites matched" >&2
  exit 2
fi

echo "# mode: ${MODE}   suites: ${#suites[@]}"
for s in "${suites[@]}"; do
  run_suite "$s"
done

echo
echo "# ---- summary ----"
echo "# total=${TOTAL} pass=${PASS} fail=${FAIL} xfail=${XFAIL} xpass=${XPASS} skip=${SKIP}"
if [[ $FAIL -gt 0 ]]; then
  echo "# FAILED: ${FAILED_NAMES[*]}"
  exit 1
fi
echo "# OK"
exit 0
