#!/bin/bash
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/wp-content/mu-plugins"
export SITE_PATH="$TMP"
export DRY_RUN=false

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/cli-transport.sh"
UPDATED_ITEMS=()

log() { :; }
warn() { echo "WARN: $1" >&2; }

MU_FILE="$TMP/wp-content/mu-plugins/wp-coding-agents-cli-transport.php"
FAILED=0

assert_mode_0664() {
  local got
  got=$(file_mode "$MU_FILE")
  if [ "$got" = "664" ]; then
    echo "  ok   transport mu-plugin mode 0664"
  else
    echo "  FAIL transport mu-plugin mode got $got, want 664"
    FAILED=$((FAILED + 1))
  fi
}

assert_group() {
  local got want
  got=$(file_group "$MU_FILE")
  want=$(file_group "$(dirname "$MU_FILE")")
  if [ "$got" = "$want" ]; then
    echo "  ok   transport mu-plugin group matches parent dir ($want)"
  else
    echo "  FAIL transport mu-plugin group got $got, want $want (parent dir's group)"
    FAILED=$((FAILED + 1))
  fi
}

# An upgraded site still has the onboarding mu-plugin from before it moved into the integration plugin.
mkdir -p "${MU_FILE%/*}"
printf '<?php\n/**\n * Plugin Name: wp-coding-agents — personal onboarding\n */\n' > "${MU_FILE%/*}/wp-coding-agents-onboarding.php"

(
  umask 077
  cli_transport_install
)

if [ ! -f "$MU_FILE" ]; then
  echo "  FAIL transport mu-plugin was not written"
  FAILED=$((FAILED + 1))
else
  echo "  ok   transport mu-plugin written"
fi

if ! cmp -s "$SCRIPT_DIR/templates/wp-coding-agents-cli-transport.php" "$MU_FILE"; then
  echo "  FAIL transport mu-plugin does not match template"
  FAILED=$((FAILED + 1))
else
  echo "  ok   transport mu-plugin matches template"
fi

if [ -e "${MU_FILE%/*}/wp-coding-agents-onboarding.php" ]; then
  echo "  FAIL retired onboarding mu-plugin still installed"
  FAILED=$((FAILED + 1))
else
  echo "  ok   retired onboarding mu-plugin removed"
fi

PROBE_FILE="${MU_FILE%/*}/wp-coding-agents-host-process-probe.php"
if cmp -s "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration/src/HostProcessProbe.php" "$PROBE_FILE"; then
  echo "  ok   host process probe matches the integration plugin's copy"
else
  echo "  FAIL host process probe mu-plugin missing or different"
  FAILED=$((FAILED + 1))
fi
if [ "$(file_mode "$PROBE_FILE")" = 664 ]; then
  echo "  ok   host process probe mode 0664"
else
  echo "  FAIL host process probe mode is not 664"
  FAILED=$((FAILED + 1))
fi

# Boot the installed mu-plugins as one site of a network and dispatch.
# assert_site <label> <expected output> <plugin: none|current|older> [php args...]
assert_site() {
  local label="$1" want="$2" plugin="$3" got
  shift 3
  got=$(php -d display_errors=1 -d error_reporting=-1 "$@" "$SCRIPT_DIR/tests/fixtures/cli-transport-site.php" "${MU_FILE%/*}" "$plugin" 2>&1) || true
  if [ "$got" = "$want" ]; then
    echo "  ok   $label"
  else
    echo "  FAIL $label: got '$got', want '$want'"
    FAILED=$((FAILED + 1))
  fi
}

if command -v setsid >/dev/null 2>&1 && php -r 'exit(function_exists("posix_kill") && function_exists("proc_open") ? 0 : 1);'; then
  assert_site "site without the integration plugin dispatches" "sent plugin-hooks=no" none
  assert_site "site with the integration plugin dispatches" "sent plugin-hooks=yes" current
  assert_site "site with an older integration plugin dispatches" "sent plugin-hooks=yes" older
else
  echo "  SKIP dispatch: this host has no setsid, posix or proc_open"
fi
for disabled in proc_open posix_kill exec; do
  assert_site "host without $disabled refuses, no plugin" "no-handler plugin-hooks=no" none -d "disable_functions=$disabled"
  assert_site "host without $disabled refuses, plugin active" "no-handler plugin-hooks=yes" current -d "disable_functions=$disabled"
done
# A denial at any priority, even one registered before the transport loads, wins.
export SITE_DENY_PRIORITY=1
assert_site "site filter turns dispatch off" "no-handler plugin-hooks=no" none
unset SITE_DENY_PRIORITY

# An install from before the probe existed gets it from the next upgrade.
rm -f "$PROBE_FILE"
printf '<?php // older transport\n' > "$MU_FILE"
cli_transport_install
if [ -f "$PROBE_FILE" ] && cmp -s "$SCRIPT_DIR/templates/wp-coding-agents-cli-transport.php" "$MU_FILE"; then
  echo "  ok   upgrade adds the probe and refreshes the transport"
else
  echo "  FAIL upgrade did not add the probe and refresh the transport"
  FAILED=$((FAILED + 1))
fi

assert_mode_0664
assert_group

# Legacy-mode self-heal: content unchanged, mode drifted back to 0600.
chmod 0600 "$MU_FILE"
cli_transport_install
assert_mode_0664
assert_group

# Live-bug regression (see issue #258): content unchanged but a *different*
# writer identity left the file with mismatched ownership (observed live:
# root:www-data / pi:www-data / www-data:www-data across 4 sibling
# mu-plugins from the same installer, none group-writable). The
# content-unchanged short-circuit in cli_transport_install must still
# normalize mode/group, not just skip out early once cmp -s matches.
chmod 0644 "$MU_FILE"
cli_transport_install
assert_mode_0664
assert_group

if [ "$FAILED" -gt 0 ]; then
  echo "FAILED: $FAILED assertion(s)"
  exit 1
fi

echo "OK: CLI transport install assertions passed"
