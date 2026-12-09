#!/bin/bash
# End-to-end: `wp-control --batch` runs several WP-CLI commands in one WordPress
# boot against a real SQLite-backed WordPress, with the WP-CLI phar as the
# external control transport.
#
# Inputs default to downloads and can be pointed at local copies for offline runs:
#   WP_CLI_PHAR, SQLITE_INTEGRATION_DIR.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SITE="$TMP/site"
mkdir -p "$SITE" "$TMP/bin"

if [ -z "${WP_CLI_PHAR:-}" ]; then
  WP_CLI_PHAR="$TMP/wp-cli.phar"
  curl -fsSL -o "$WP_CLI_PHAR" https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
fi
if [ -z "${SQLITE_INTEGRATION_DIR:-}" ]; then
  curl -fsSL -o "$TMP/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
  (cd "$TMP" && unzip -q sqlite.zip)
  SQLITE_INTEGRATION_DIR="$TMP/sqlite-database-integration"
fi

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" "$@"; }
step() { printf 'ok   %s\n' "$1"; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://wp-control-batch.test --title=Original --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet

# The transport is `php <phar>`; a `php` wrapper counts each transport invocation.
REAL_PHP="$(command -v php)"
CALLS="$TMP/calls"
cat > "$TMP/bin/php" <<SH
#!/bin/bash
echo call >> "$CALLS"
exec "$REAL_PHP" -d memory_limit=512M "\$@"
SH
chmod +x "$TMP/bin/php"

# Install wp-control the way an external runtime gets it.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/wordpress.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/external-wordpress.sh"
log() { :; }
error() { printf '%s\n' "$*" >&2; exit 1; }
DRY_RUN=false
EXTERNAL_WORDPRESS=true
RUNTIME_PROJECT_ROOT="$TMP/project"
SITE_PATH="$RUNTIME_PROJECT_ROOT"
WORDPRESS_PATH="$SITE"
WORDPRESS_USER=agent
export WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/php\",\"$WP_CLI_PHAR\"]"
external_wordpress_prepare_transport
WP_CONTROL="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/wp-control"
[ -x "$WP_CONTROL" ]

# This suite covers the cold batch path; tests/wp-control-worker.sh covers a batch served warm.
export WP_CONTROL_WORKER=0
batch() { : > "$CALLS"; "$WP_CONTROL" --batch > "$TMP/out" 2> "$TMP/err"; }
fail_with_output() { echo "FAIL: $1"; echo '--- stdout'; cat "$TMP/out"; echo '--- stderr'; cat "$TMP/err"; exit 1; }

# 1. Three commands share one boot and see each other's writes.
batch <<'EOF' || fail_with_output "three-command batch exited $?"
# Comments and blank lines are skipped.

option get blogname
option update blogname X
option get blogname
EOF
[ "$(grep -c '^== wp ' "$TMP/out")" = 3 ] || fail_with_output 'expected three headers'
diff -u <(grep '^== wp ' "$TMP/out") <(printf '%s\n' \
  '== wp option get blogname (exit 0)' \
  '== wp option update blogname X (exit 0)' \
  '== wp option get blogname (exit 0)') || fail_with_output 'headers are wrong or out of order'
[ "$(tail -n 1 "$TMP/out")" = X ] || fail_with_output 'third command did not read X'
[ "$(sed -n 2p "$TMP/out")" = Original ] || fail_with_output 'first command did not read the original title'
[ "$(wc -l < "$CALLS")" = 1 ] || fail_with_output "expected one transport invocation, saw $(wc -l < "$CALLS")"
step 'three commands ran in order in one transport invocation'

# 2. A failing command is reported and the batch continues, then exits 1.
set +e
batch <<'EOF'
post get 999999
option get blogname
EOF
status=$?
set -e
[ "$status" = 1 ] || fail_with_output "batch with a failing command exited $status, want 1"
grep -Eq '^== wp post get 999999 \(exit [1-9][0-9]*\)$' "$TMP/out" || fail_with_output 'failing command header missing a non-zero exit'
grep -Fq 'Could not find the post with ID 999999' "$TMP/out" || fail_with_output 'failing command error missing'
diff -u <(tail -n 2 "$TMP/out") <(printf '%s\n' '== wp option get blogname (exit 0)' X) || fail_with_output 'command after the failure did not run'
[ "$(wc -l < "$CALLS")" = 1 ] || fail_with_output 'failing batch used more than one transport invocation'
step 'a failing command is reported, the next one runs, and the batch exits 1'

# 3. Quoted arguments round-trip intact.
batch <<'EOF' || fail_with_output "quoted batch exited $?"
option update blogname "two words"
option get blogname
EOF
diff -u <(tail -n 2 "$TMP/out") <(printf '%s\n' '== wp option get blogname (exit 0)' 'two words') || fail_with_output 'quoted argument did not round-trip'
[ "$(wp option get blogname)" = 'two words' ] || fail_with_output 'stored title is not "two words"'
step 'a quoted argument round-trips intact'

# 4. An argument containing quotes and backslashes reaches the command byte for byte (eval prints
#    it back unchanged); one WP-CLI's command string cannot carry is reported, not altered.
batch <<'EOF' || fail_with_output "quoting batch exited $?"
eval 'echo "{\"a\":\"b c\\\\d\"}", PHP_EOL;'
EOF
tail -n 1 "$TMP/out" | grep -Fxq '{"a":"b c\\d"}' || fail_with_output 'argument with quotes and backslashes changed on the way through'
# A value with both quote characters runs exactly where this WP-CLI can carry it (3.x) and is
# reported where it cannot (2.x); either way the next command runs and the value is never altered.
set +e
batch <<'EOF'
option update wpc_both "it's \"both\""
option get blogname
EOF
status=$?
set -e
if grep -Fq "option update wpc_both \"it's \\\"both\\\"\" (exit 2)" "$TMP/out"; then
  [ "$status" = 1 ] || fail_with_output "reported batch exited $status"
  [ "$(wp option get wpc_both 2>/dev/null)" = '' ] || fail_with_output 'reported command ran'
else
  [ "$status" = 0 ] || fail_with_output "batch exited $status"
  [ "$(wp option get wpc_both)" = "it's \"both\"" ] || fail_with_output 'value with both quotes changed on the way through'
fi
tail -n 1 "$TMP/out" | grep -Fxq 'two words' || fail_with_output 'command after the both-quotes one did not run'
step 'quotes and backslashes reach the command intact; an argument WP-CLI cannot carry is reported, not altered'

# A boot failure exits with the transport's code; without --batch wp-control is unchanged.
set +e
printf 'option get blogname\n' | WORDPRESS_PATH="$TMP/missing" "$WP_CONTROL" --batch > "$TMP/out" 2> "$TMP/err"
status=$?
set -e
[ "$status" -ne 0 ] && ! grep -q '^== wp ' "$TMP/out" || fail_with_output "boot failure exited $status"
[ "$(WP_CONTROL_WORKER=0 "$WP_CONTROL" option get blogname)" = 'two words' ]
"$WP_CONTROL" --batch --help | grep -Fq 'relies on a'
step 'boot failure is not reported as a batch; plain wp-control is unchanged'

echo 'PASS: wp-control --batch runs several WP-CLI commands in one WordPress boot'
