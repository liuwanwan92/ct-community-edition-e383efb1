#!/usr/bin/env bats
# tests/config-validation/test-env-template.bats — .env template replacement validation

load ../test_helper

setup() {
  setup_sandbox
  load ../lib/assertions
  load ../lib/fixture-manager
}

teardown() {
  teardown_sandbox
}

# ── .env generation ───────────────────────────────────────────

@test ".env: generated from template with ZBR_PORT substituted" {
  export ZBR_PORT="8080"
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=${ZBR_PORT}"

  assert_file_contains "$SANDBOX/.env" "ZBR_PORT=8080"
  assert_file_not_contains "$SANDBOX/.env" "ZBR_PORT=80$"
}

@test ".env: TAG_NGINX preserved from original" {
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  assert_file_contains "$SANDBOX/.env" "TAG_NGINX="
}

@test ".env: ZBR_PORT default is 80" {
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  assert_file_contains "$SANDBOX/.env" "ZBR_PORT=80"
}

@test ".env: idempotent generation produces same result" {
  export ZBR_PORT="9090"

  # First generation
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=${ZBR_PORT}"
  local first
  first="$(cat "$SANDBOX/.env")"

  # Second generation
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=${ZBR_PORT}"
  local second
  second="$(cat "$SANDBOX/.env")"

  assert_equal "$first" "$second"
}

# ── .env template structure ───────────────────────────────────

@test ".env.original: contains required variables" {
  assert_file_contains "$SANDBOX/.env.original" "ZBR_PORT"
  assert_file_contains "$SANDBOX/.env.original" "TAG_NGINX"
}

@test ".env: does not contain unresolved template markers" {
  cp "$SANDBOX/.env.original" "$SANDBOX/.env"
  replace "$SANDBOX/.env" "ZBR_PORT=80" "ZBR_PORT=8080"

  # Should not have any unresolved placeholders
  assert_file_not_contains "$SANDBOX/.env" "PLACEHOLDER"
  assert_file_not_contains "$SANDBOX/.env" "TODO"
}

# ── Docker Compose integration ───────────────────────────────

@test "docker-compose.yml: references ZBR_PORT from .env" {
  assert_file_contains "$SANDBOX/docker-compose.yml" 'ZBR_PORT'
}

@test "docker-compose.yml: uses infra network" {
  assert_file_contains "$SANDBOX/docker-compose.yml" "infra"
}

@test "docker-compose.yml: nginx container has restart policy" {
  assert_file_contains "$SANDBOX/docker-compose.yml" "restart: always"
}

@test "docker-compose.yml: mounts nginx config read-only" {
  assert_file_contains "$SANDBOX/docker-compose.yml" "nginx.conf:/etc/nginx/nginx.conf:ro"
  assert_file_contains "$SANDBOX/docker-compose.yml" "conf.d:/etc/nginx/conf.d:ro"
}
