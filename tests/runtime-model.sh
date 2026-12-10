#!/bin/bash
# End-to-end: the runtime model mu-plugin adds the agent's model to Data
# Machine's injectable memory files, over REST as a runtime requests them, on a
# real WordPress with a released Data Machine.
#
# Builds a throwaway SQLite-backed site. Inputs default to downloads and can be
# pointed at local copies for offline runs:
#   WP_CLI_PHAR, DATA_MACHINE_ZIP, SQLITE_INTEGRATION_DIR.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SITE="$TMP/site"
mkdir -p "$SITE"

if [ -z "${WP_CLI_PHAR:-}" ]; then
  WP_CLI_PHAR="$TMP/wp-cli.phar"
  curl -fsSL -o "$WP_CLI_PHAR" https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
fi
if [ -z "${DATA_MACHINE_ZIP:-}" ]; then
  DATA_MACHINE_ZIP="$TMP/data-machine.zip"
  curl -fsSL -o "$DATA_MACHINE_ZIP" https://github.com/Extra-Chill/data-machine/releases/latest/download/data-machine.zip
fi
if [ -z "${SQLITE_INTEGRATION_DIR:-}" ]; then
  curl -fsSL -o "$TMP/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
  (cd "$TMP" && unzip -q sqlite.zip)
  SQLITE_INTEGRATION_DIR="$TMP/sqlite-database-integration"
fi

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" --skip-themes "$@"; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
(cd "$SITE/wp-content/plugins" && unzip -q "$DATA_MACHINE_ZIP")
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://runtime-model.test --title=t --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet
wp plugin activate data-machine --quiet

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/runtime-model.sh"
log() { :; }
SITE_PATH="$SITE" DRY_RUN=false runtime_model_install
cmp "$SCRIPT_DIR/templates/wp-coding-agents-runtime-model.php" "$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-model.php"

# The request a runtime sends for its context, through the REST server.
# shellcheck disable=SC2016 # PHP code.
model() {
  wp --user=agent eval '
    $request = new WP_REST_Request( "POST", "/wp-abilities/v1/abilities/datamachine/list-injectable-memory-files/run" );
    $request->set_header( "Content-Type", "application/json" );
    $request->set_body( "{\"input\":{\"include_content\":true}}" );
    $response = rest_do_request( $request );
    echo $response->get_status(), " ", wp_json_encode( $response->get_data()["agent"]["model"] ?? null );'
}
expect() {
  got="$(model)"
  [ "$got" = "$2" ] || { printf 'FAIL: %s: got %s, want %s\n' "$1" "$got" "$2"; exit 1; }
  printf 'ok   %s\n' "$1"
}

expect 'no model set' '200 {"provider":"","model":""}'
wp datamachine settings set default_provider openai >/dev/null
wp datamachine settings set default_model gpt-5.5 >/dev/null
expect "the site's default model" '200 {"provider":"openai","model":"gpt-5.5"}'
wp datamachine agents config agent --set='mode_models={"agent":{"provider":"anthropic","model":"claude-sonnet-5-5"}}' >/dev/null
expect "the agent's own model" '200 {"provider":"anthropic","model":"claude-sonnet-5-5"}'
echo 'PASS: runtime model'
