#!/bin/bash
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/wp-content/mu-plugins"
export SITE_PATH="$TMP" DRY_RUN=false
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/inbound-event-bridge.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/external-wordpress.sh"
log() { :; }
warn() { printf '%s\n' "$1" >&2; }
MU="$TMP/wp-content/mu-plugins/wp-coding-agents-inbound-events.php"
test ! -e "$SCRIPT_DIR/templates/wp-coding-agents-inbound-events.php"
# Nothing installed: retirement writes nothing.
inbound_event_bridge_retire
test -z "$(ls -A "$TMP/wp-content/mu-plugins")"
# Dry run keeps a leftover copy and writes nothing.
printf '<?php\n' >"$MU"
DRY_RUN=true inbound_event_bridge_retire >/dev/null
test -f "$MU"
test "$(ls -A "$TMP/wp-content/mu-plugins")" = "wp-coding-agents-inbound-events.php"
# An installed plugin without the bridge keeps the mu-plugin.
inbound_event_bridge_retire
test -f "$MU"
mkdir -p "$TMP/wp-content/plugins/wp-coding-agents-integration/src"
touch "$TMP/wp-content/plugins/wp-coding-agents-integration/src/RuntimeBridge.php"
# Once the plugin carries the bridge, a real run removes the leftover mu-plugin and writes nothing else.
inbound_event_bridge_retire
test ! -e "$MU"
test -z "$(ls -A "$TMP/wp-content/mu-plugins")"
# The bridge now ships in the integration plugin.
php -l "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration/src/RuntimeBridge.php" >/dev/null
export EXTERNAL_WORDPRESS=true RUNTIME_PROJECT_ROOT="$TMP/runtime"
inbound_event_connector_install
test -x "$TMP/runtime/.wp-coding-agents/bin/inbound-event-connector"
cmp -s "$SCRIPT_DIR/scripts/inbound-event-connector.py" "$TMP/runtime/.wp-coding-agents/bin/inbound-event-connector"
echo "OK: inbound event bridge installation assertions passed"
