#!/bin/bash
# Inbound event bridge: the runtime bridge ships in the wp-coding-agents-integration
# plugin; this retires the self-hosted mu-plugin copy and installs the external connector.

inbound_event_bridge_retire() {
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] && return 0
  local file
  [ -n "${SITE_PATH:-}" ] || return 0
  file="$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-inbound-events.php"
  [ -f "$file" ] || return 0
  # Keep the mu-plugin until the installed plugin carries the bridge.
  [ -f "$SITE_PATH/wp-content/plugins/wp-coding-agents-integration/src/RuntimeBridge.php" ] || return 0
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would remove retired inbound event bridge mu-plugin at $file"
    return 0
  fi
  rm -f "$file"
  log "  Removed retired inbound event bridge mu-plugin: $file"
  [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed retired inbound event bridge mu-plugin")
}

inbound_event_connector_install() {
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] || return 0
  [ "${DRY_RUN:-false}" = true ] && return 0
  local root file
  root="$(runtime_project_root)/.wp-coding-agents/bin"
  file="$root/inbound-event-connector"
  mkdir -p "$root"
  cp "$SCRIPT_DIR/scripts/inbound-event-connector.py" "$file"
  chmod 0755 "$file"
}
