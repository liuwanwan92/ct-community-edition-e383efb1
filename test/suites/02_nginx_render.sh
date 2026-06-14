#!/usr/bin/env bash
# Suite 02 — reverse-proxy render (the core "homepage works but report/proxy/mobile entries 502" guard).
#
# Runs the REAL `./zebrunner.sh setup` and asserts the generated nginx/conf.d/default.conf has NO
# unresolved placeholders, has the host/listen substituted, routes the default location to a real
# upstream for the active layer combo, and still exposes the mobile (stf/mcloud) and web (selenoid)
# and sonarqube entrypoints. Every prompt has a default, so blank input (yes '') drives setup
# deterministically without brittle prompt-counting.

test_reporting_enabled_resolves_default_upstream() {
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"
  run_cmd bash -c 'yes "" | ./zebrunner.sh setup'
  assert_status 0

  local conf="$SANDBOX/nginx/conf.d/default.conf"
  assert_file_exists "$conf"
  # placeholders fully resolved -> location / proxies to a real host
  assert_file_not_contains "$conf" "default-proxy-server"
  assert_file_not_contains "$conf" "default-proxy-host"
  assert_file_contains "$conf" "zebrunner-proxy:80"
  assert_file_contains "$conf" "server_name 'test.local'"
  # mobile + web + sonar entrypoints present and pointing at real upstreams
  assert_file_contains "$conf" 'set $upstream_stf http://stf-proxy:80;'
  assert_file_contains "$conf" 'set $upstream_selenoid http://selenoid:4444;'
  assert_file_contains "$conf" "location /mcloud"
  assert_file_contains "$conf" "location /sonarqube"
  nginx_validate "$conf"
}

test_reporting_disabled_falls_back_to_stf_proxy() {
  # When reporting is off but the mobile farm is on, the default upstream must resolve to stf-proxy
  # (the decision tree in zebrunner.sh:106-122). A missed replace here would leave a placeholder.
  make_sandbox settings.env.v1_0 >/dev/null
  cd "$SANDBOX"
  run_cmd bash -c 'export REPORTING_DISABLED=1; yes "" | ./zebrunner.sh setup'
  assert_status 0

  local conf="$SANDBOX/nginx/conf.d/default.conf"
  assert_file_not_contains "$conf" "default-proxy-server"
  assert_file_not_contains "$conf" "default-proxy-host"
  assert_file_contains "$conf" "stf-proxy:80"
  nginx_validate "$conf"
}
