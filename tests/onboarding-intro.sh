#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
php -l "$ROOT/carried-plugins/wp-coding-agents-integration/src/Onboarding.php"
php "$ROOT/tests/onboarding-intro.php"
bash "$ROOT/tests/cli-transport-install.sh"
php "$ROOT/tests/smoke-cli-transport.php"
node "$ROOT/tests/roadie-wordpress-context.mjs"
