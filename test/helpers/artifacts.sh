#!/usr/bin/env bash
# Failure-artifact dumper. Invoked by run.sh when a test fails (or when KEEP_ARTIFACTS=1).
# Leaves behind exactly what you need to triage a "script succeeded but env is unusable" failure:
# container state, the rendered reverse-proxy config, nginx validation, and the migration trace.
#
# Uses (from run.sh scope): TEST_DIR, MODE, SANDBOX_BASE.

dump_artifacts() {
  local sandbox=$1 suite=$2 test=$3
  local out="$TEST_DIR/artifacts/$(basename "$suite" .sh)/$test"
  local trace="$SANDBOX_BASE/.trace"
  mkdir -p "$out"

  # 1) Container state
  if [[ "${MODE:-dockerless}" == "live" ]] && command -v docker >/dev/null 2>&1; then
    {
      echo "== docker ps -a =="
      docker ps -a 2>&1
      echo
      echo "== health/inspect =="
      docker ps -aq 2>/dev/null | while read -r id; do
        docker inspect --format '{{.Name}} state={{.State.Status}} health={{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}}' "$id" 2>&1
      done
    } > "$out/containers.txt" 2>&1
  else
    if [[ -f "$trace/docker.log" ]]; then
      cp "$trace/docker.log" "$out/containers.txt"
    else
      echo "(no docker calls recorded)" > "$out/containers.txt"
    fi
  fi

  # 2) Rendered reverse-proxy config (the thing that decides report/stf/selenoid/mcloud routing)
  cp "$sandbox/nginx/conf.d/default.conf" "$out/default.conf" 2>/dev/null || \
    echo "(nginx/conf.d/default.conf not generated)" > "$out/default.conf"

  # 3) nginx validation / structural lint of what was rendered
  {
    if [[ "${MODE:-dockerless}" == "live" ]] && command -v docker >/dev/null 2>&1; then
      docker run --rm \
        -v "$sandbox/nginx/nginx.conf:/etc/nginx/nginx.conf:ro" \
        -v "$sandbox/nginx/conf.d:/etc/nginx/conf.d:ro" \
        "nginx:${TAG_NGINX:-1.25.3}" nginx -t 2>&1 || true
    else
      echo "== structural lint (dockerless) =="
      if [[ -f "$out/default.conf" ]]; then
        echo "unresolved 'default-proxy' placeholders:"
        grep -nF "default-proxy" "$out/default.conf" 2>/dev/null || echo "  none"
        echo "open braces : $(grep -o '{' "$out/default.conf" | wc -l | tr -d ' ')"
        echo "close braces: $(grep -o '}' "$out/default.conf" | wc -l | tr -d ' ')"
      fi
    fi
  } > "$out/nginx-t.txt" 2>&1

  # 4) Migration trace + version marker + settings diff vs seed
  {
    echo "== migrations applied (in execution order) =="
    if [[ -s "$trace/migrations.log" ]]; then cat "$trace/migrations.log"; else echo "(none)"; fi
    echo
    echo "== final ZBR_VERSION =="
    grep "ZBR_VERSION" "$sandbox/backup/settings.env" 2>/dev/null || echo "(settings.env not present)"
    echo
    echo "== submodule script invocations =="
    if [[ -s "$trace/submodules.log" ]]; then cat "$trace/submodules.log"; else echo "(none)"; fi
    echo
    echo "== backup/settings.env diff vs seed (fixtures/settings/settings.env.v1_0) =="
    diff "$TEST_DIR/fixtures/settings/settings.env.v1_0" "$sandbox/backup/settings.env" 2>&1 || true
  } > "$out/migration-trace.txt"

  # 5) Raw snapshots + pointer to the preserved sandbox
  cp "$sandbox/backup/settings.env" "$out/settings.env" 2>/dev/null || true
  cp "$sandbox/.env" "$out/env" 2>/dev/null || true
  echo "$sandbox" > "$out/sandbox-path.txt"

  echo "    artifacts: $out" >&2
}
