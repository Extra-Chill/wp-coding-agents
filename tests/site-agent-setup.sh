#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
php -l "$ROOT/templates/wp-coding-agents-site-agent-setup.php"
php "$ROOT/tests/site-agent-setup.php"
