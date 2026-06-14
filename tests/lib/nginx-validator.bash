#!/usr/bin/env bash
# tests/lib/nginx-validator.bash — NGINX configuration validation helpers

# Check that the generated nginx config has no unresolved template placeholders
assert_nginx_no_unresolved_placeholders() {
  local conf="${1:-$SANDBOX/nginx/conf.d/default.conf}"

  if [[ ! -f "$conf" ]]; then
    echo "ASSERTION FAILED: nginx config does not exist: $conf" >&2
    return 1
  fi

  local placeholders=(
    "default-proxy-server"
    "default-proxy-host"
  )

  local found=0
  for ph in "${placeholders[@]}"; do
    if grep -q "$ph" "$conf"; then
      echo "ASSERTION FAILED: Unresolved placeholder '$ph' found in $conf" >&2
      grep -n "$ph" "$conf" | sed 's/^/    /' >&2
      found=1
    fi
  done

  return $found
}

# Check that server_name is not 'localhost' (template default)
assert_nginx_server_name_set() {
  local conf="${1:-$SANDBOX/nginx/conf.d/default.conf}"
  local expected="${2:-}"

  if grep -q "server_name localhost" "$conf"; then
    echo "ASSERTION FAILED: server_name is still 'localhost' (template default)" >&2
    return 1
  fi

  if [[ -n "$expected" ]]; then
    if ! grep -q "server_name.*${expected}" "$conf"; then
      echo "ASSERTION FAILED: server_name does not contain '$expected'" >&2
      return 1
    fi
  fi
}

# Check that a location block routes to the expected upstream
assert_nginx_location_routes_to() {
  local location="$1"
  local expected_upstream="$2"
  local conf="${3:-$SANDBOX/nginx/conf.d/default.conf}"

  if [[ ! -f "$conf" ]]; then
    echo "ASSERTION FAILED: nginx config does not exist: $conf" >&2
    return 1
  fi

  # Simple check: the location block should contain a proxy_pass or rewrite with the expected upstream
  # This is a heuristic check, not a full nginx config parser
  local in_location=0
  local found=0
  local brace_depth=0

  while IFS= read -r line; do
    if [[ "$line" =~ location.*$location ]]; then
      in_location=1
      brace_depth=0
    fi

    if [[ $in_location -eq 1 ]]; then
      if [[ "$line" == *"{"* ]]; then
        ((brace_depth++))
      fi
      if [[ "$line" == *"}"* ]]; then
        ((brace_depth--))
        if [[ $brace_depth -le 0 ]]; then
          in_location=0
        fi
      fi
      if echo "$line" | grep -q "$expected_upstream"; then
        found=1
      fi
    fi
  done < "$conf"

  if [[ $found -eq 0 ]]; then
    echo "ASSERTION FAILED: location '$location' does not route to '$expected_upstream'" >&2
    return 1
  fi
}

# Check listen directive
assert_nginx_listen() {
  local expected="$1"
  local conf="${2:-$SANDBOX/nginx/conf.d/default.conf}"

  if ! grep -q "listen.*${expected}" "$conf"; then
    echo "ASSERTION FAILED: No 'listen' directive matching '$expected' found" >&2
    grep "listen" "$conf" | sed 's/^/    /' >&2
    return 1
  fi
}

# Check SSL state
assert_nginx_ssl_enabled() {
  local conf="${1:-$SANDBOX/nginx/conf.d/default.conf}"

  if ! grep -q "listen.*ssl" "$conf"; then
    echo "ASSERTION FAILED: SSL not enabled in listen directive" >&2
    return 1
  fi

  if grep -q "^#.*ssl_certificate " "$conf"; then
    echo "ASSERTION FAILED: ssl_certificate is still commented out" >&2
    return 1
  fi
}

assert_nginx_ssl_disabled() {
  local conf="${1:-$SANDBOX/nginx/conf.d/default.conf}"

  if grep -q "listen.*ssl" "$conf"; then
    echo "ASSERTION FAILED: SSL should not be enabled" >&2
    return 1
  fi
}

# Check that all expected location blocks are present
assert_nginx_has_location() {
  local location="$1"
  local conf="${2:-$SANDBOX/nginx/conf.d/default.conf}"

  if ! grep -q "location.*${location}" "$conf"; then
    echo "ASSERTION FAILED: Missing location block: $location" >&2
    return 1
  fi
}

# Check that a location block does NOT exist
assert_nginx_no_location() {
  local location="$1"
  local conf="${2:-$SANDBOX/nginx/conf.d/default.conf}"

  if grep -q "location.*${location}" "$conf"; then
    echo "ASSERTION FAILED: Location block should not exist: $location" >&2
    return 1
  fi
}

# Check that the default location (/) proxies to the expected target
assert_nginx_default_proxy() {
  local expected="$1"
  local conf="${2:-$SANDBOX/nginx/conf.d/default.conf}"

  # The default location is "location /" (exact match, not "/something")
  # We need to find the location / { ... } block and check proxy_pass
  local in_default=0
  local found=0
  local brace_depth=0

  while IFS= read -r line; do
    # Match "location /" but not "location /something"
    if [[ "$line" =~ location[[:space:]]+/[[:space:]]*\{ ]] || [[ "$line" =~ location[[:space:]]+/[[:space:]]*$ ]]; then
      in_default=1
      brace_depth=0
    fi

    if [[ $in_default -eq 1 ]]; then
      if [[ "$line" == *"{"* ]]; then
        ((brace_depth++))
      fi
      if [[ "$line" == *"}"* ]]; then
        ((brace_depth--))
        if [[ $brace_depth -le 0 ]]; then
          in_default=0
        fi
      fi
      if echo "$line" | grep -q "$expected"; then
        found=1
      fi
    fi
  done < "$conf"

  if [[ $found -eq 0 ]]; then
    echo "ASSERTION FAILED: Default location '/' does not proxy to '$expected'" >&2
    return 1
  fi
}
