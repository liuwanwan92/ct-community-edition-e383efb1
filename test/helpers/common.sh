#!/usr/bin/env bash
# Sandbox + environment helpers for the install/upgrade test harness.
#
# A "sandbox" is a throwaway copy of the product (zebrunner.sh + patch/ + nginx/ + backup/ + .env.original)
# into a temp dir, with the 5 git-submodule mountpoints overlaid by minimal stubs from
# test/fixtures/submodules. This lets the REAL ./zebrunner.sh setup/upgrade and patch/*.sh run their
# genuine branches while docker + the submodules are stubbed, so runs are deterministic and need no
# Docker daemon. In MODE=live nothing is stubbed and real Docker + checked-out submodules are used.
#
# Expects from run.sh (exported): REPO_ROOT, TEST_DIR, MODE, SANDBOX_BASE (a fresh mktemp dir per test).

# make_sandbox [seed-settings-filename] -> prints sandbox path, also sets global $SANDBOX.
make_sandbox() {
  local seed=${1:-}
  SANDBOX="$SANDBOX_BASE/repo"
  mkdir -p "$SANDBOX"

  # Copy tracked product files. git ls-files excludes .git automatically and the empty submodule
  # mountpoints (they are untracked here); we also drop test/ and .gitmodules.
  local f
  while IFS= read -r f; do
    mkdir -p "$SANDBOX/$(dirname "$f")"
    cp "$REPO_ROOT/$f" "$SANDBOX/$f"
  done < <(cd "$REPO_ROOT" && git ls-files | grep -Ev '^(test/|\.gitmodules$)')

  # Product scripts are invoked directly (e.g. `patch/1.1.sh`, `reporting/zebrunner.sh setup`),
  # so they must be executable inside the sandbox.
  chmod +x "$SANDBOX/zebrunner.sh" 2>/dev/null || true
  chmod +x "$SANDBOX"/patch/*.sh "$SANDBOX"/patch/hotfixes/*.sh 2>/dev/null || true

  # Overlay stub submodules into the sandbox (merges reporting/, mcloud/, jenkins/, selenoid/, sonarqube/).
  cp -r "$TEST_DIR/fixtures/submodules/." "$SANDBOX/"
  chmod +x "$SANDBOX"/{reporting,mcloud,jenkins,selenoid,sonarqube}/zebrunner.sh 2>/dev/null || true

  # Materialize an initial copy of every submodule config template, so a patch's pre-regeneration
  # backup (cp X X_<ver>, taken *before* its own cp X.original X) always has a source file present.
  local sm orig plain
  for sm in reporting mcloud jenkins selenoid sonarqube; do
    while IFS= read -r -d '' orig; do
      plain="${orig%.original}"
      [[ -e "$plain" ]] || cp "$orig" "$plain"
    done < <(find "$SANDBOX/$sm" -name '*.original' -print0 2>/dev/null)
  done

  # Trace files. Read after the run by dump_artifacts via the well-known $SANDBOX_BASE/.trace path.
  mkdir -p "$SANDBOX_BASE/.trace"
  export ZBR_DOCKER_LOG="$SANDBOX_BASE/.trace/docker.log"
  export ZBR_MIGRATION_TRACE="$SANDBOX_BASE/.trace/migrations.log"
  export ZBR_SUBMODULE_LOG="$SANDBOX_BASE/.trace/submodules.log"
  : > "$ZBR_DOCKER_LOG"; : > "$ZBR_MIGRATION_TRACE"; : > "$ZBR_SUBMODULE_LOG"

  # Optional seed: a prior install's backup/settings.env (drives upgrade source version, prefilled prompts).
  if [[ -n "$seed" ]]; then
    cp "$TEST_DIR/fixtures/settings/$seed" "$SANDBOX/backup/settings.env"
  fi

  export SANDBOX
  echo "$SANDBOX"
}

# nginx_validate <rendered default.conf> : in live mode run a real `nginx -t`; otherwise a structural
# lint (no unresolved proxy placeholders, balanced braces, a server block present).
nginx_validate() {
  local conf=$1
  if [[ "${MODE:-dockerless}" == "live" ]] && command -v docker >/dev/null 2>&1; then
    run_cmd docker run --rm \
      -v "$SANDBOX/nginx/nginx.conf:/etc/nginx/nginx.conf:ro" \
      -v "$SANDBOX/nginx/conf.d:/etc/nginx/conf.d:ro" \
      "nginx:${TAG_NGINX:-1.25.3}" nginx -t
    assert_status 0
  else
    # Dockerless stand-in for `nginx -t`. NOTE: this only flags leftover `default-proxy*` placeholders
    # and gross structural breakage — it cannot tell that an upstream is wrong-but-syntactically-valid
    # (neither can a real `nginx -t`). The authoritative guard is the per-scenario upstream assertion
    # in suite 02 (e.g. assert the default upstream equals zebrunner-proxy:80 / stf-proxy:80).
    assert_file_not_contains "$conf" "default-proxy"
    local open close
    open=$(grep -o '{' "$conf" | wc -l | tr -d ' ')
    close=$(grep -o '}' "$conf" | wc -l | tr -d ' ')
    assert_eq "$open" "$close" "nginx conf brace mismatch (render likely broken/truncated)"
    assert_file_contains "$conf" "server {"
  fi
}

# drift_template <file> <old-literal> <new-literal>
# Mutate a template using the product's own replace() so we can simulate real-world template drift
# (the kind that makes a later replace() silently no-op).
drift_template() {
  ( source "$REPO_ROOT/patch/utility.sh"; replace "$1" "$2" "$3" )
}
