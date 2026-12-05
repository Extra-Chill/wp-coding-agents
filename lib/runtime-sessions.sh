#!/bin/bash
# Runtime session persistence: `wp coding-agents session push|pull`.

runtime_sessions_install() {
  mu_plugin_template_sync wp-coding-agents-runtime-sessions.php "Runtime sessions"
}
