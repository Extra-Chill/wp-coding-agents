#!/bin/bash
# Runtime session persistence: `wp coding-agents session push|pull|list|migrate`.

runtime_sessions_install() {
  local sync_status
  runtime_mu_plugin_install wp-coding-agents-runtime-sessions.php "Runtime sessions"
  sync_status=$?
  [ "$sync_status" -eq 0 ] || return "$sync_status"
  [ "${DRY_RUN:-false}" != true ] || return 0
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ] && [ -z "${WORDPRESS_MOUNT:-}" ]; then
    return 0
  fi

  # WP.com captures setup output with $(...). The worker must not hold its pipes open.
  (trap '' HUP; runtime_sessions_migrate) </dev/null >/dev/null 2>&1 &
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
