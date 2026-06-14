#!/usr/bin/env bash
# tests/lib/diagnostic-collector.bash — Failure diagnostic collection
# Called automatically by teardown_sandbox() when a test fails.

DIAGNOSTIC_OUTPUT_DIR="${TESTS_ROOT}/diagnostic-output"

collect_diagnostics() {
  local test_name="${BATS_TEST_NAME:-unknown}"
  local safe_name
  safe_name="$(echo "$test_name" | tr ' /:' '___')"

  local diag_dir="${DIAGNOSTIC_OUTPUT_DIR}/${safe_name}-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'nodate')"
  mkdir -p "$diag_dir"

  echo "  ⚠ Test failed — collecting diagnostics to: $diag_dir" >&2

  # 1. Docker call log (from mock)
  if [[ -n "${MOCK_DOCKER_LOG:-}" ]] && [[ -f "$MOCK_DOCKER_LOG" ]]; then
    cp "$MOCK_DOCKER_LOG" "$diag_dir/docker-calls.log"
  fi

  # 2. NGINX config
  if [[ -n "${SANDBOX:-}" ]]; then
    local nginx_conf="$SANDBOX/nginx/conf.d/default.conf"
    if [[ -f "$nginx_conf" ]]; then
      cp "$nginx_conf" "$diag_dir/nginx-default.conf"

      # Scan for unresolved placeholders
      grep -n 'default-proxy-server\|default-proxy-host\|localhost' \
        "$nginx_conf" > "$diag_dir/nginx-unresolved.txt" 2>/dev/null || true

      # Diff against original
      if [[ -f "$SANDBOX/nginx/conf.d/default.conf.original" ]]; then
        diff "$SANDBOX/nginx/conf.d/default.conf.original" "$nginx_conf" \
          > "$diag_dir/nginx-diff.txt" 2>/dev/null || true
      fi
    fi
  fi

  # 3. Settings snapshot
  if [[ -f "$SANDBOX/backup/settings.env" ]]; then
    cp "$SANDBOX/backup/settings.env" "$diag_dir/settings.env"
  fi

  # 4. Environment diff
  if [[ -f "$SANDBOX/.env" ]] && [[ -f "$SANDBOX/.env.original" ]]; then
    diff "$SANDBOX/.env.original" "$SANDBOX/.env" > "$diag_dir/env-diff.txt" 2>/dev/null || true
  fi

  # 5. Component status
  if [[ -n "${SANDBOX:-}" ]]; then
    for mod in reporting jenkins sonarqube selenoid mcloud; do
      if [[ -f "$SANDBOX/$mod/.disabled" ]]; then
        echo "$mod: DISABLED"
      else
        echo "$mod: ENABLED"
      fi
    done > "$diag_dir/component-status.txt" 2>/dev/null || true
  fi

  # 6. Version info
  if [[ -f "$SANDBOX/backup/settings.env" ]]; then
    grep "ZBR_VERSION" "$SANDBOX/backup/settings.env" > "$diag_dir/version.txt" 2>/dev/null || true
  fi

  # 7. Modified files list
  if [[ -n "${SANDBOX:-}" ]]; then
    (
      cd "$SANDBOX"
      find . -type f -newer ".env.original" 2>/dev/null | sort
    ) > "$diag_dir/modified-files.txt" 2>/dev/null || true
  fi

  # 8. Sandbox file tree
  if [[ -n "${SANDBOX:-}" ]]; then
    find "$SANDBOX" -type f 2>/dev/null | sed "s|$SANDBOX|.|g" | sort \
      > "$diag_dir/sandbox-tree.txt"
  fi

  echo "  ✓ Diagnostics collected (${diag_dir})" >&2
}
