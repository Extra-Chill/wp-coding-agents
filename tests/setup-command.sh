#!/bin/bash
# End-to-end on a throwaway SQLite-backed WordPress with real release zips.
# Only HTTP in WordPress is mocked; core and plugin provisioning run normally.
# WP_CLI_PHAR and SQLITE_INTEGRATION_DIR may point at local copies.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SITE="$TMP/site"
mkdir -p "$SITE" "$TMP/zips"

if [ -z "${WP_CLI_PHAR:-}" ]; then
  WP_CLI_PHAR="$TMP/wp-cli.phar"
  curl -fsSL -o "$WP_CLI_PHAR" https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
fi
if [ -z "${SQLITE_INTEGRATION_DIR:-}" ]; then
  curl -fsSL -o "$TMP/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
  (cd "$TMP" && unzip -q sqlite.zip)
  SQLITE_INTEGRATION_DIR="$TMP/sqlite-database-integration"
fi

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" --skip-themes --allow-root "$@"; }
step() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://setup-command.test --title=t --admin_user=first-admin --admin_password=agent --admin_email=agent@example.test --skip-email --quiet >/dev/null

PLUGINS="$SITE/wp-content/plugins"
DM_URI=https://github.com/Extra-Chill/data-machine
INT_URI=https://github.com/Automattic/intelligence
DM_VERSION=$(<"$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration/locks/data-machine-version")
INT_VERSION=$(<"$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration/locks/intelligence-version")
DM_ZIP_URL="$DM_URI/releases/download/data-machine-v$DM_VERSION/data-machine.zip"
INT_ZIP_URL="$INT_URI/releases/download/v$INT_VERSION/intelligence.zip"


curl -fsSL -o "$TMP/zips/data-machine.zip" "$DM_ZIP_URL"
curl -fsSL -o "$TMP/zips/intelligence.zip" "$INT_ZIP_URL"
DM_SHA="$(sha256sum "$TMP/zips/data-machine.zip" | awk '{print $1}')"
INT_SHA="$(sha256sum "$TMP/zips/intelligence.zip" | awk '{print $1}')"
cp -R "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration" "$PLUGINS/"
LOCK="$PLUGINS/wp-coding-agents-integration/locks/plugins.json"
write_lock() {
  jq -n --arg dm "$DM_URI" --arg dmurl "$DM_ZIP_URL" --arg dmsha "$1" --arg dmv "$DM_VERSION" \
    --arg int "$INT_URI" --arg inturl "$INT_ZIP_URL" --arg intsha "$INT_SHA" --arg intv "$INT_VERSION" \
    '{($dm): {version: $dmv, package: $dmurl, sha256: $dmsha}, ($int): {version: $intv, package: $inturl, sha256: $intsha}}' > "$LOCK"
}
write_lock "$DM_SHA"

mkdir -p "$SITE/wp-content/mu-plugins"
cat > "$SITE/wp-content/mu-plugins/http-mock.php" <<PHP
<?php
add_filter( 'pre_http_request', function ( \$pre, \$args, \$url ) {
	\$zips = array( '$DM_ZIP_URL' => '$TMP/zips/data-machine.zip', '$INT_ZIP_URL' => '$TMP/zips/intelligence.zip' );
	if ( isset( \$zips[ \$url ], \$args['filename'] ) && copy( \$zips[ \$url ], \$args['filename'] ) ) {
		file_put_contents( '$TMP/downloads', \$url . "\n", FILE_APPEND );
		return array( 'headers' => array(), 'body' => '', 'response' => array( 'code' => 200, 'message' => 'OK' ), 'cookies' => array(), 'filename' => \$args['filename'] );
	}
	return new WP_Error( 'http_mock_blocked', "Unmocked request: \$url" );
}, 10, 3 );
file_put_contents( '$TMP/processes', "1\n", FILE_APPEND );
register_shutdown_function( static fn() => file_put_contents( '$TMP/processes', "-1\n", FILE_APPEND ) );
PHP

setup() { wp --url=http://setup-command.test coding-agents setup "$@"; }
version_of() { wp plugin get "$1" --field=version; }
agents() { wp eval 'echo wp_json_encode( ( new DataMachine\Core\Database\Agents\Agents() )->get_all() );'; }
expect_error() {
  local reason="$1" status=0
  shift
  setup "$@" > "$TMP/out" 2> "$TMP/err" || status=$?
  [ "$status" -eq 1 ] && [ "$(<"$TMP/err")" = "Error: $reason" ] || {
    cat "$TMP/out" "$TMP/err"
    fail "expected exit 1 with: $reason (got exit $status)"
  }
}

wp plugin activate wp-coding-agents-integration --quiet
wp user set-role first-admin subscriber --quiet
wp user create owner owner@example.test --role=administrator --quiet >/dev/null
wp user create second-admin second@example.test --role=administrator --quiet >/dev/null
wp eval 'update_option( "blogname", "<b>Example</b> &amp; Co" );'
: > "$TMP/processes"
setup
# A small host kills the whole session when three WordPress processes are in memory together.
most=$(awk '{ n += $1; if (n > most) most = n } END { print most }' "$TMP/processes")
[ "$most" -eq 2 ] || fail "setup ran $most WordPress processes at once"
wp plugin is-active data-machine
wp plugin is-active intelligence
[ "$(version_of data-machine)" = "$DM_VERSION" ] || fail 'Data Machine is not at the lock'
[ "$(version_of intelligence)" = "$INT_VERSION" ] || fail 'Intelligence is not at the lock'
first_id=$(wp user get owner --field=ID)
before=$(agents)
jq -e --argjson owner "$first_id" 'length == 1 and .[0].agent_slug == "site-agent" and .[0].agent_name == "Example & Co Agent" and (.[0].owner_id | tonumber) == $owner' <<< "$before" >/dev/null || fail "unexpected agents: $before"
step 'empty site converged to both locked releases and one agent owned by its first administrator'

: > "$TMP/downloads"
setup
[ "$(agents)" = "$before" ] && [ ! -s "$TMP/downloads" ] || fail 'second setup changed the site'
setup --name='Do not rename' --owner=missing
[ "$(agents)" = "$before" ] || fail 'setup changed the existing agent'
step 'repeat setup and new defaults leave the existing agent unchanged'

wp plugin deactivate intelligence --quiet
setup --agent=other --name="Other Agent's Name" --owner=second@example.test
wp plugin is-active intelligence
second_id=$(wp user get second-admin --field=ID)
jq -e --argjson owner "$second_id" 'length == 2 and any(.[]; .agent_slug == "other" and .agent_name == "Other Agent\u0027s Name" and ( .owner_id | tonumber ) == $owner)' <<< "$(agents)" >/dev/null || fail 'explicit slug/owner were not honored'
step 'explicit slug, name and owner survive the restart after reactivation'

# Change headers only: keep the actual plugin bootstrap and agent store in use.
sed -i.bak "s/^\( \* Version: *\).*/\10.0.1/" "$PLUGINS/data-machine/data-machine.php"
sed -i.bak "s/^\( \* Version: *\).*/\1999.0.0/" "$PLUGINS/intelligence/intelligence.php"
printf '%s\n' '<?php add_filter( "wp_coding_agents_manage_plugin_updates", "__return_false" );' > "$SITE/wp-content/mu-plugins/opt-out.php"
setup
[ "$(version_of data-machine)" = "$DM_VERSION" ] || fail 'below-lock release was not updated'
[ "$(version_of intelligence)" = 999.0.0 ] || fail 'above-lock release was downgraded'
[ "$(<"$TMP/downloads")" = "$DM_ZIP_URL" ] || fail 'unexpected release downloaded'
step 'setup updates below the lock even with background updates off, and does not downgrade'

# A git worktree has a .git file rather than a directory.
sed -i.bak "s/^\( \* Version: *\).*/\10.0.1/" "$PLUGINS/data-machine/data-machine.php"
printf '%s\n' 'gitdir: /elsewhere' > "$PLUGINS/data-machine/.git"
expect_error 'The data-machine git checkout is below the locked version and was left untouched.'
[ "$(version_of data-machine)" = 0.0.1 ] || fail 'git checkout was overwritten'
setup --preserve-unmanaged
rm "$PLUGINS/data-machine/.git"
setup --preserve-unmanaged
[ "$(version_of data-machine)" = 0.0.1 ] || fail 'externally managed plugin was overwritten'
setup
step 'git worktrees are not overwritten and installer mode preserves external copies'

wp plugin deactivate intelligence --quiet
wp plugin delete intelligence --quiet
DM_SHA_WRONG="$(printf '0%.0s' $(seq 64))"
# Also exercise lock verification on an initial install, not only an update.
cp "$LOCK" "$TMP/good-lock"
jq --arg uri "$INT_URI" --arg sha "$DM_SHA_WRONG" '.[$uri].sha256 = $sha' "$TMP/good-lock" > "$LOCK"
expect_error "Refusing $INT_ZIP_URL: its SHA-256 does not match the lock."
[ ! -d "$PLUGINS/intelligence" ] || fail 'bad zip was installed'
mv "$TMP/good-lock" "$LOCK"
step 'wrong SHA-256 refused with exit 1'

wp datamachine agents delete other --delete-files --yes --quiet
wp datamachine agents delete site-agent --delete-files --yes --quiet
wp user set-role owner subscriber --quiet
wp user set-role second-admin subscriber --quiet
expect_error 'This site has no administrator to own the agent.'
[ "$(agents)" = '[]' ] || fail 'an agent was created without an administrator'
step 'no administrator reported with exit 1'
