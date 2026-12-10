#!/bin/bash
# Runtime session persistence: `wp coding-agents session push|pull`.

runtime_sessions_install() {
  runtime_mu_plugin_install wp-coding-agents-runtime-sessions.php "Runtime sessions"
}
