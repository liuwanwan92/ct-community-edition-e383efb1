#!/usr/bin/env bash
# Minimal stub of a Zebrunner CE submodule's zebrunner.sh, used by MODE=dockerless tests.
# Records each invocation to $ZBR_SUBMODULE_LOG and is a successful no-op by default.
# Set ZBR_SUBMODULE_FAIL_RE to an extended regex matched against "<name> <command>" to simulate a
# sub-installer failure (e.g. ZBR_SUBMODULE_FAIL_RE='reporting setup').
name="$(basename "$(cd "$(dirname "$0")" && pwd)")"
cmd="${1:-}"
printf '%s %s\n' "$name" "$cmd" >> "${ZBR_SUBMODULE_LOG:-/dev/null}"

if [[ -n "${ZBR_SUBMODULE_FAIL_RE:-}" && "$name $cmd" =~ ${ZBR_SUBMODULE_FAIL_RE} ]]; then
  echo "stub $name: forced failure on '$cmd'" >&2
  exit 1
fi

case "$cmd" in
  version) echo "      $name: stub" ;;
  *) : ;;
esac
exit 0
