#!/bin/bash
# Runtime session persistence: `wp coding-agents session push|pull|list|migrate`
# ships in the wp-coding-agents-integration plugin. This retires the mu-plugin
# copy and runs the migration.

runtime_sessions_install() {
  runtime_sessions_retire_mu_plugin
  [ "${DRY_RUN:-false}" != true ] || return 0
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ] && [ -z "${WORDPRESS_MOUNT:-}" ]; then
    return 0
  fi

  # WP.com captures setup output with $(...). The worker must not hold its pipes open.
  (trap '' HUP; runtime_sessions_migrate) </dev/null >/dev/null 2>&1 &
}

# An external site is reachable only through --wordpress-mount.
runtime_sessions_retire_mu_plugin() {
  local root file
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then root="${WORDPRESS_MOUNT:-}"; else root="${SITE_PATH:-}"; fi
  [ -n "$root" ] || return 0
  file="$root/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
  # Keep the mu-plugin until the installed plugin carries runtime sessions.
  if [ ! -f "$root/wp-content/plugins/wp-coding-agents-integration/src/RuntimeSessions.php" ]; then
    # The host installs plugins on an external site, so say what is missing.
    if [ "${EXTERNAL_WORDPRESS:-false}" = true ] && [ ! -f "$file" ]; then
      warn "  Runtime sessions need the WP Coding Agents Integration plugin (wp-coding-agents-integration) on the site at $root. Install or update it there; until then 'wp coding-agents session' is unavailable."
    fi
    return 0
  fi
  [ -f "$file" ] || return 0
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would remove retired runtime sessions mu-plugin at $file"
    return 0
  fi
  rm -f "$file"
  log "  Removed retired runtime sessions mu-plugin: $file"
  [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed retired runtime sessions mu-plugin")
}

runtime_sessions_migrate() {
  local output batch status
  local -a wp_args=()
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    wp_args+=("--path=$WORDPRESS_PATH")
    [ -z "${WORDPRESS_USER:-}" ] || wp_args+=("--user=$WORDPRESS_USER")
  else
    wp_args+=("--path=$SITE_PATH")
    [ -z "${WP_ROOT_FLAG:-}" ] || wp_args+=("$WP_ROOT_FLAG")
  fi

  for ((batch = 1; batch <= 20; batch++)); do
    if output="$(wp_cli "${wp_args[@]}" coding-agents session migrate --batch=500)"; then
      if [[ "$output" =~ (^|$'\n')Migrated:\ [0-9]+[.]\ Remaining:\ ([0-9]+)[.]$'\r'?($|$'\n') ]]; then
        [ "${BASH_REMATCH[2]}" != 0 ] || return 0
        continue
      fi
      logger -t wp-coding-agents 'Runtime session migration stopped: unexpected WP-CLI output.' || true
    else
      status=$?
      # Transport output may contain site details; log the status, not raw output.
      logger -t wp-coding-agents "Runtime session migration stopped: WP-CLI exited $status (check transport, migrate subcommand, and Agents API table store)." || true
    fi
    return 0
  done
  logger -t wp-coding-agents 'Runtime session migration reached its batch limit; a later setup or upgrade will retry.' || true
}
