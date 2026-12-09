#!/bin/bash
# Runtime session persistence: `wp coding-agents session push|pull`.

# External WordPress runtimes install into the site only through
# --wordpress-mount; without a mount the host installs the mu-plugin itself.
runtime_sessions_install() {
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    if [ -z "${WORDPRESS_MOUNT:-}" ]; then
      log "  Runtime sessions: no --wordpress-mount — the host installs the mu-plugin"
      return 0
    fi
    mu_plugin_template_sync wp-coding-agents-runtime-sessions.php "Runtime sessions" "$WORDPRESS_MOUNT"
    return
  fi
  mu_plugin_template_sync wp-coding-agents-runtime-sessions.php "Runtime sessions"
}
