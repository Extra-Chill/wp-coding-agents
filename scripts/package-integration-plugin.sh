#!/bin/bash
# Build wp-coding-agents-integration.zip with the managed-plugin lock inside.
#
# Usage: scripts/package-integration-plugin.sh [output-dir]
#
# Stamps the plugin header with this checkout's VERSION, reads each
# locks/<slug>-version file, resolves that release's zip URL and SHA-256 from
# the GitHub release asset `digest`, and writes locks/plugins.json, which the
# plugin's updater reads. Sites never call the GitHub API themselves.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-$ROOT/dist}" && cd "${1:-$ROOT/dist}" && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

warn() { printf 'WARN: %s\n' "$*" >&2; }
# shellcheck disable=SC1091
source "$ROOT/lib/wordpress.sh"

cp -R "$ROOT/carried-plugins/wp-coding-agents-integration" "$STAGE/"
integration_plugin_finalize "$STAGE/wp-coding-agents-integration"
rm -f "$OUT/wp-coding-agents-integration.zip"
(cd "$STAGE" && zip -qr "$OUT/wp-coding-agents-integration.zip" wp-coding-agents-integration)
echo "$OUT/wp-coding-agents-integration.zip"
