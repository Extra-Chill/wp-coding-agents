#!/bin/bash
# Data Machine now enables composition through memory-file registration.
# Clean up the gate written by earlier setup runs, without touching Studio or
# externally managed WordPress configuration.
remove_legacy_compose_agents_md_constant() {
  local constant=DATAMACHINE_COMPOSE_AGENTS_MD
  [ "${IS_STUDIO:-false}" != true ] && [ "${EXTERNAL_WORDPRESS:-false}" != true ] || return 0
  [ -f "$SITE_PATH/wp-config.php" ] || return 0
  grep -Fq "$constant" "$SITE_PATH/wp-config.php" || return 0

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} $(wp_cli_transport_display) config delete $constant --type=constant (if defined)"
    return 0
  fi

  if wp_cmd config has "$constant" --type=constant; then
    wp_cmd config delete "$constant" --type=constant || return $?
    log "Removed legacy $constant from wp-config.php"
  fi
}

upgrade_data_machine_plugins() {
  if [ "$INSTALL_DATA_MACHINE" != true ]; then
    log "Phase 2: Skipping Data Machine plugins (--no-data-machine)"
    return
  fi

  log "Phase 2: Updating Data Machine plugins to their locked releases..."
  local status=0
  if [ "${PLUGINS_ONLY:-false}" = true ] && [ ! -d "$SITE_PATH/wp-content/plugins/data-machine" ]; then
    log "[data-machine] terminal=skipped reason=not-installed"
  else
    plugin_update_execute data-machine update_plugin_from_release_zip data-machine || status=$PLUGIN_UPDATE_EXIT_PARTIAL
  fi
  if [ "${PLUGINS_ONLY:-false}" = true ] && [ ! -d "$SITE_PATH/wp-content/plugins/intelligence" ]; then
    log "[intelligence] terminal=skipped reason=not-installed"
  else
    plugin_update_execute intelligence update_plugin_from_release_zip intelligence || status=$PLUGIN_UPDATE_EXIT_PARTIAL
  fi

  return "$status"
}

# Derive a Data Machine agent slug from a site domain: first domain label,
# lowercased, underscores → hyphens.
derive_agent_slug() {
  echo "$1" | sed 's/\..*//' | tr '[:upper:]' '[:lower:]' | tr '_' '-'
}

setup_site_agent() {
  if [ -z "${AGENT_SLUG:-}" ]; then
    AGENT_SLUG=$(derive_agent_slug "$SITE_DOMAIN")
  fi

  local -a site_args=()
  [ "$MULTISITE" != true ] || site_args=("--url=$SITE_DOMAIN")
  local name="${AGENT_NAME:-}"
  if [ -z "$name" ] && [ "$DRY_RUN" != true ]; then
    name=$(wp_cmd option get blogname "${site_args[@]}" 2>/dev/null) || name="$AGENT_SLUG"
  fi

  remove_legacy_compose_agents_md_constant || return $?
  wp_cmd coding-agents setup --preserve-unmanaged --agent="$AGENT_SLUG" \
    --name="${name:-$AGENT_SLUG}" --owner=1 "${site_args[@]}" || return $?

  local slug
  for slug in data-machine intelligence; do
    [ "$DRY_RUN" != true ] || continue
    if plugin_release_zip_owned "$slug" && [ ! -e "$SITE_PATH/wp-content/plugins/$slug/.git" ]; then
      fix_ownership "$SITE_PATH/wp-content/plugins/$slug" || return $?
    fi
  done
}
