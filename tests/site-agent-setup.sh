#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
php -l "$ROOT/carried-plugins/wp-coding-agents-integration/src/SiteAgentSetup.php"
php "$ROOT/tests/site-agent-setup.php"
