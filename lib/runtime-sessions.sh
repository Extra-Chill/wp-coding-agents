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
    mu_plugin_template_sync wp-coding-agents-runtime-sessions.php "Runtime sessions" "$WORDPRESS_MOUNT" || return
    runtime_sessions_migrate
    return
  fi
  mu_plugin_template_sync wp-coding-agents-runtime-sessions.php "Runtime sessions" || return
  runtime_sessions_migrate
}

# The mu-plugin selects the Agents API table store; move sessions saved in
# posts into it. Agents API refuses unless the table store is active, and a
# re-run with nothing left to copy is a no-op.
runtime_sessions_migrate() {
  [ "${DRY_RUN:-false}" = true ] && return 0
  local output
  if output="$(wp_cmd agents sessions migrate --from=posts --to=table 2>&1 </dev/null)"; then
    log "  Runtime sessions: $(printf '%s\n' "$output" | grep -E '^(Copied|Deleted posts):' | tr '\n' ' ')"
  else
    warn "  Runtime sessions: sessions stay in posts until the table store migration runs: $(printf '%s\n' "$output" | tail -n 1)"
  fi
}
