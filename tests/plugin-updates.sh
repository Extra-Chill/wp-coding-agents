#!/bin/bash
# End-to-end: the integration plugin's locked-release updater against a real
# WordPress. Core's update check, `wp plugin update` and background
# auto-updates run unmodified; only HTTP is mocked (a pre_http_request
# mu-plugin serves fixture zips and logs every request).
#
# Builds a throwaway SQLite-backed site. Inputs default to downloads and can be
# pointed at local copies for offline runs: WP_CLI_PHAR, SQLITE_INTEGRATION_DIR.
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

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" --skip-themes "$@"; }
step() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://plugin-updates.test --title=t --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet

PLUGINS="$SITE/wp-content/plugins"
DM_URI=https://github.com/Extra-Chill/data-machine
INT_URI=https://github.com/Automattic/intelligence
DM_ZIP_URL="$DM_URI/releases/download/data-machine-v0.2.0/data-machine.zip"
INT_ZIP_URL="$INT_URI/releases/download/v1.0.0/intelligence.zip"

# Write a managed plugin: <dir> <slug> <version> <update-uri>.
write_plugin() {
  mkdir -p "$1/$2"
  printf '<?php\n/**\n * Plugin Name: %s\n * Version: %s\n * Update URI: %s\n */\n' "$2" "$3" "$4" > "$1/$2/$2.php"
}
write_plugin "$TMP/build" data-machine 0.2.0 "$DM_URI"
(cd "$TMP/build" && zip -qr "$TMP/zips/data-machine.zip" data-machine)
write_plugin "$TMP/build" intelligence 1.0.0 "$INT_URI"
(cd "$TMP/build" && zip -qr "$TMP/zips/intelligence.zip" intelligence)
DM_SHA="$(sha256sum "$TMP/zips/data-machine.zip" | awk '{print $1}')"
INT_SHA="$(sha256sum "$TMP/zips/intelligence.zip" | awk '{print $1}')"

# The installed integration plugin, with the lock packaging writes.
cp -R "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration" "$PLUGINS/"
LOCK="$PLUGINS/wp-coding-agents-integration/locks/plugins.json"
write_lock() {
  jq -n --arg dm "$DM_URI" --arg dmurl "$DM_ZIP_URL" --arg dmsha "$1" --arg int "$INT_URI" --arg inturl "$INT_ZIP_URL" --arg intsha "$INT_SHA" \
    '{($dm): {version: "0.2.0", package: $dmurl, sha256: $dmsha}, ($int): {version: "1.0.0", package: $inturl, sha256: $intsha}}' > "$LOCK"
}
write_lock "$DM_SHA"
SELF_VERSION="$(sed -n 's/^ \* Version: *//p' "$PLUGINS/wp-coding-agents-integration/wp-coding-agents-integration.php")"

# HTTP mock: WordPress.org knows none of these plugins; github.com serves the
# fixture zips and the /releases/latest redirect; everything else is refused.
mkdir -p "$SITE/wp-content/mu-plugins"
jq -n --arg dm "$DM_ZIP_URL" --arg dmzip "$TMP/zips/data-machine.zip" --arg int "$INT_ZIP_URL" --arg intzip "$TMP/zips/intelligence.zip" \
  '{($dm): $dmzip, ($int): $intzip}' > "$TMP/zip-map.json"
printf '%s\n' "$SELF_VERSION" > "$TMP/latest-self"
cat > "$SITE/wp-content/mu-plugins/http-mock.php" <<PHP
<?php
add_filter( 'auto_plugin_update_send_email', '__return_false' );
add_filter( 'pre_http_request', function ( \$pre, \$args, \$url ) {
	file_put_contents( '$TMP/http.log', \$url . "\n", FILE_APPEND );
	\$ok = array( 'headers' => array(), 'body' => '', 'response' => array( 'code' => 200, 'message' => 'OK' ), 'cookies' => array(), 'filename' => null );
	if ( false !== strpos( \$url, 'api.wordpress.org/plugins/update-check' ) ) {
		return array_merge( \$ok, array( 'body' => '{"plugins":[],"translations":[],"no_update":[]}' ) );
	}
	if ( 'https://github.com/Extra-Chill/wp-coding-agents/releases/latest' === \$url && file_exists( '$TMP/repo-moved' ) ) {
		return array_merge( \$ok, array( 'response' => array( 'code' => 301, 'message' => 'Moved Permanently' ), 'headers' => array( 'location' => 'https://github.com/New-Owner/wp-coding-agents/releases/latest' ) ) );
	}
	if ( 1 === preg_match( '#^(https://github.com/(?:Extra-Chill|New-Owner)/wp-coding-agents)/releases/latest\$#', \$url, \$repo ) ) {
		\$tag = \$repo[1] . '/releases/tag/v' . trim( file_get_contents( '$TMP/latest-self' ) );
		return array_merge( \$ok, array( 'response' => array( 'code' => 302, 'message' => 'Found' ), 'headers' => array( 'location' => \$tag ) ) );
	}
	\$zips = json_decode( file_get_contents( '$TMP/zip-map.json' ), true );
	if ( isset( \$zips[ \$url ] ) && ! empty( \$args['filename'] ) ) {
		copy( \$zips[ \$url ], \$args['filename'] );
		return array_merge( \$ok, array( 'filename' => \$args['filename'] ) );
	}
	return new WP_Error( 'http_mock_blocked', "Unmocked request: \$url" );
}, 10, 3 );
PHP

# Report what core's update check offers: "slug version package" per line.
cat > "$TMP/offers.php" <<'PHP'
<?php
delete_site_transient( 'update_plugins' );
wp_update_plugins();
foreach ( get_site_transient( 'update_plugins' )->response as $file => $offer ) {
	echo dirname( $file ), ' ', $offer->new_version, ' ', $offer->package, "\n";
}
PHP
offers() { wp eval-file "$TMP/offers.php"; }
version_of() { wp plugin get "$1" --field=version; }

wp plugin activate wp-coding-agents-integration --quiet
step 'integration plugin active with a lock'

# Below the lock: offered, and installed at the lock through `wp plugin update`.
# Above the lock: not offered.
write_plugin "$PLUGINS" data-machine 0.1.0 "$DM_URI"
write_plugin "$PLUGINS" intelligence 9.0.0 "$INT_URI"
out="$(offers)"
[ "$out" = "data-machine 0.2.0 $DM_ZIP_URL" ] || fail "below-lock offers were: $out"
step 'below the lock: core offers data-machine 0.2.0 from the locked zip'
step 'above the lock: intelligence 9.0.0 is not offered'
wp plugin update data-machine
[ "$(version_of data-machine)" = 0.2.0 ] || fail "data-machine was not installed at the lock"
[ "$(version_of intelligence)" = 9.0.0 ] || fail "intelligence above the lock changed"
step 'wp plugin update installed data-machine 0.2.0 (sha256 verified)'

# Background auto-update converges on the lock too.
write_plugin "$PLUGINS" data-machine 0.1.0 "$DM_URI"
wp plugin auto-updates enable data-machine --quiet
wp eval 'delete_site_transient( "update_plugins" ); wp_update_plugins(); wp_maybe_auto_update();'
[ "$(version_of data-machine)" = 0.2.0 ] || fail "background auto-update did not install the lock"
step 'background auto-update installed data-machine 0.2.0'

# Wrong SHA-256: offered, but the download is refused and nothing changes.
write_plugin "$PLUGINS" data-machine 0.1.0 "$DM_URI"
write_lock "$(printf '0%.0s' $(seq 64))"
wp plugin update data-machine > "$TMP/wrong-sha.out" 2>&1 || true
grep -q 'SHA-256 does not match the lock' "$TMP/wrong-sha.out" || { cat "$TMP/wrong-sha.out"; fail "wrong sha refusal not reported"; }
[ "$(version_of data-machine)" = 0.1.0 ] || fail "zip with a wrong sha256 was installed"
sed 's/^/     /' "$TMP/wrong-sha.out"
step 'wrong sha256: refused, data-machine stays 0.1.0'
write_lock "$DM_SHA"

# A locked plugin accepts no other package; an unlocked plugin is left to core
# with no network call.
: > "$TMP/http.log"
cat > "$TMP/pre-download.php" <<'PHP'
<?php
$other = apply_filters( 'upgrader_pre_download', false, 'https://example.test/data-machine.zip', null, array( 'plugin' => 'data-machine/data-machine.php' ) );
echo is_wp_error( $other ) ? $other->get_error_code() : 'accepted', "\n";
var_export( apply_filters( 'upgrader_pre_download', false, 'https://example.test/hello.zip', null, array( 'plugin' => 'hello.php' ) ) );
PHP
out="$(wp eval-file "$TMP/pre-download.php")"
[ "$out" = $'wp_coding_agents_unlocked_package\nfalse' ] || fail "pre-download results were: $out"
[ ! -s "$TMP/http.log" ] || fail "pre-download made requests: $(cat "$TMP/http.log")"
step 'other package for a locked plugin refused; unlocked plugin untouched, no request'

# Self-update follows the latest wp-coding-agents release, without a lock entry.
echo 99.0.0 > "$TMP/latest-self"
out="$(offers)"
[ "$out" = "data-machine 0.2.0 $DM_ZIP_URL"$'\n'"wp-coding-agents-integration 99.0.0 https://github.com/Extra-Chill/wp-coding-agents/releases/download/v99.0.0/wp-coding-agents-integration.zip" ] || fail "self-update offers were: $out"
step 'integration plugin offered its latest release zip'

# After the repository moves to another owner, GitHub redirects there first.
touch "$TMP/repo-moved"
out="$(offers)"
case "$out" in
  *"wp-coding-agents-integration 99.0.0 https://github.com/New-Owner/wp-coding-agents/releases/download/v99.0.0/wp-coding-agents-integration.zip") ;;
  *) fail "self-update offers after a repository move were: $out" ;;
esac
rm "$TMP/repo-moved"
echo "$SELF_VERSION" > "$TMP/latest-self"
step 'moved repository: still offered its latest release zip'

# Opt-out: nothing is offered.
printf '%s\n' '<?php add_filter( "wp_coding_agents_manage_plugin_updates", "__return_false" );' > "$SITE/wp-content/mu-plugins/opt-out.php"
echo 99.0.0 > "$TMP/latest-self"
out="$(offers)"
[ -z "$out" ] || fail "opt-out still offered: $out"
step 'opt-out filter: nothing offered'

echo 'PASS: managed plugins track the release lock through core update hooks'
