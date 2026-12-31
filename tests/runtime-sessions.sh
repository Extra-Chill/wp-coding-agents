#!/bin/bash
# End-to-end: `wp coding-agents session push|pull|list|migrate` against a real WordPress
# with Agents API and its table conversation store, including the migration of
# sessions saved by the earlier posts backend.
#
# The commands run from the integration plugin, which loads after Agents API.
#
# Builds a throwaway SQLite-backed site. Inputs default to downloads and can be
# pointed at local copies for offline runs:
#   WP_CLI_PHAR, AGENTS_API_DIR, SQLITE_INTEGRATION_DIR, WP_CLI_CACHE_DIR, DATA_MACHINE_DIR.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'if [ -n "${rest_pid:-}" ]; then kill "$rest_pid" 2>/dev/null || :; wait "$rest_pid" 2>/dev/null || :; fi; rm -rf "$TMP"' EXIT
FIXTURE="$SCRIPT_DIR/tests/fixtures/runtime-sessions/pi-session.jsonl"
SITE="$TMP/site"
mkdir -p "$SITE"

if [ -z "${WP_CLI_PHAR:-}" ]; then
  WP_CLI_PHAR="$TMP/wp-cli.phar"
  curl -fsSL -o "$WP_CLI_PHAR" https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
fi
if [ -z "${AGENTS_API_DIR:-}" ]; then
  AGENTS_API_DIR="$TMP/agents-api"
  git clone -q --depth 1 https://github.com/Automattic/agents-api.git "$AGENTS_API_DIR"
fi
if [ -z "${SQLITE_INTEGRATION_DIR:-}" ]; then
  curl -fsSL -o "$TMP/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
  (cd "$TMP" && unzip -q sqlite.zip)
  SQLITE_INTEGRATION_DIR="$TMP/sqlite-database-integration"
fi

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" --skip-themes "$@"; }
step() { printf 'ok   %s\n' "$1"; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
# As on a real site, Agents API comes with Data Machine, which loads before the integration plugin.
mkdir -p "$SITE/wp-content/plugins/data-machine/vendor/wordpress"
cp -R "$AGENTS_API_DIR" "$SITE/wp-content/plugins/data-machine/vendor/wordpress/agents-api"
printf '%s\n' '<?php' '/* Plugin Name: Data Machine */' 'require_once __DIR__ . "/vendor/wordpress/agents-api/agents-api.php";' > "$SITE/wp-content/plugins/data-machine/data-machine.php"
PLUGIN="$SITE/wp-content/plugins/wp-coding-agents-integration"
cp -R "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration" "$PLUGIN"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://runtime-sessions.test --title=t --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet
wp user create other other@example.test --role=author --porcelain >/dev/null
wp plugin activate wp-coding-agents-integration data-machine --quiet

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/runtime-sessions.sh"
log() { :; }
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
session_rows() { wp eval 'global $wpdb; echo (int) $wpdb->get_var( "SELECT COUNT(*) FROM {$wpdb->prefix}agents_api_sessions" );'; }
# shellcheck disable=SC2016
session_posts() { wp eval 'global $wpdb; echo (int) $wpdb->get_var( "SELECT COUNT(*) FROM {$wpdb->posts} WHERE post_type = \"agents_api_session\"" );'; }

SITE_PATH="$SITE"
DRY_RUN=false
MU="$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
mkdir -p "${MU%/*}"
# The retired mu-plugin was the same class, registering itself.
leave_mu_plugin() {
  { cat "$SCRIPT_DIR/carried-plugins/wp-coding-agents-integration/src/RuntimeSessions.php"; printf '%s\n' 'WpCodingAgents_Runtime_Sessions::register();'; } > "$MU"
}

# Whichever copy is loaded registers once, and Agents API gets its answer on the first ask.
cat > "$SITE/wp-content/mu-plugins/record-store-choice.php" <<'PHP'
<?php
add_filter( 'agents_api_enable_default_conversation_store', static function ( $backend ) {
    // Skip the question nested inside our own answer, which looks for a host's store.
    if ( ! doing_filter( 'wp_agent_conversation_store' ) ) { $GLOBALS['store_choices'][] = array( $backend, doing_action( 'init' ) ); }
    return $backend;
}, PHP_INT_MAX );
PHP
cat > "$TMP/check-load.php" <<'PHP'
<?php
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Database\Chat\WP_Agent_Table_Conversation_Store;

$order = array_values( array_intersect( get_option( 'active_plugins' ), array( 'data-machine/data-machine.php', 'wp-coding-agents-integration/wp-coding-agents-integration.php' ) ) );
if ( 'data-machine/data-machine.php' !== $order[0] || 2 !== count( $order ) ) { WP_CLI::error( 'Expected Agents API to load before the integration plugin.' ); }
if ( $args[0] !== realpath( ( new ReflectionClass( 'WpCodingAgents_Runtime_Sessions' ) )->getFileName() ) ) { WP_CLI::error( 'Runtime sessions loaded from the wrong copy.' ); }
if ( AgentsAPI\Core\Database\Chat\agents_api_site_has_agents() ) { WP_CLI::error( 'With an agent registered, Agents API picks the table store by itself.' ); }
// The first ask is the one at init that installs the tables.
if ( array( 'table', true ) !== $GLOBALS['store_choices'][0] ) { WP_CLI::error( 'Agents API asked for a store before the filter applied: ' . wp_json_encode( $GLOBALS['store_choices'][0] ) ); }
if ( ! WP_Agent_Conversation_Sessions::get_store() instanceof WP_Agent_Table_Conversation_Store ) { WP_CLI::error( 'Expected the table store.' ); }
$keys = apply_filters( 'agents_conversation_session_private_metadata_keys', array() );
sort( $keys );
if ( array( 'wp_coding_agents_has_runtime_file', 'wp_coding_agents_runtime' ) !== $keys ) { WP_CLI::error( 'Expected each private key once.' ); }
echo 'loaded';
PHP
check_load() {
  local output
  output="$(wp --exec='define( "WP_DEBUG", true );' eval-file "$TMP/check-load.php" "$(realpath "$1")" 2>&1)" || true
  [ "$output" = loaded ] || { printf 'FAIL: %s\n' "$output"; exit 1; }
}
check_load "$PLUGIN/src/RuntimeSessions.php"
step 'the plugin selects the table store in time when Agents API loads first'
printf '%s\n' '<?php add_filter( "agents_api_enable_default_conversation_store", "__return_false" );' > "$SITE/wp-content/mu-plugins/no-default-store.php"
[ "$(wp eval 'var_export( AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store() );')" = NULL ] || { echo 'FAIL: the plugin overrode a host that turned the default store off'; exit 1; }
rm "$SITE/wp-content/mu-plugins/no-default-store.php"
step 'a host that turns the default store off still wins'

leave_mu_plugin
check_load "$MU"
rm "$SITE/wp-content/mu-plugins/record-store-choice.php"
step 'a leftover mu-plugin and the plugin load together without errors'
# An installed plugin from before the move has no RuntimeSessions.php.
mv "$PLUGIN/src/RuntimeSessions.php" "$TMP/RuntimeSessions.php"
runtime_sessions_retire_mu_plugin
[ -f "$MU" ] || { echo 'FAIL: the mu-plugin was removed before the plugin could replace it'; exit 1; }
mv "$TMP/RuntimeSessions.php" "$PLUGIN/src/RuntimeSessions.php"
DRY_RUN=true runtime_sessions_retire_mu_plugin > "$TMP/dry-run.out"
grep -Fq "Would remove retired runtime sessions mu-plugin at $MU" "$TMP/dry-run.out"
[ -f "$MU" ]
runtime_sessions_retire_mu_plugin
[ ! -e "$MU" ] || { echo 'FAIL: the leftover mu-plugin was not removed'; exit 1; }
step 'the mu-plugin stays with an older plugin and goes once the plugin carries runtime sessions'

# 0. A session saved while the site still used the posts backend.
# The loads above already marked the import of posts as done.
wp eval 'delete_option( AgentsAPI\Core\Database\Chat\WP_Agent_Table_Conversation_Store::MIGRATION_OPTION );'
printf '%s\n' '<?php add_filter( "agents_api_enable_default_conversation_store", fn() => "posts", 5 );' > "$SITE/wp-content/mu-plugins/legacy-posts-backend.php"
wp --user=agent coding-agents session push conv-legacy --porcelain < "$FIXTURE" > /dev/null
[ "$(session_posts)" = 1 ] || { echo 'FAIL: legacy session was not saved as a post'; exit 1; }
wp --user=agent coding-agents session pull conv-legacy | cmp "$FIXTURE" -
if wp coding-agents session migrate > "$TMP/posts-migration.out" 2>&1; then
  echo 'FAIL: migration accepted the posts backend'; exit 1
fi
grep -Fq 'Runtime sessions left unmigrated' "$TMP/posts-migration.out"
rm "$SITE/wp-content/mu-plugins/legacy-posts-backend.php"

# With the table store selected, Agents API moves the post into the table on the next load.
wp eval 'echo "loaded";' > /dev/null
[ "$(session_posts)" = 0 ] && [ "$(session_rows)" = 1 ] || { echo "FAIL: migration left $(session_posts) posts and $(session_rows) rows"; exit 1; }
wp --user=agent coding-agents session pull conv-legacy | cmp "$FIXTURE" -
step 'the posts-backend session moved into the Agents API table, byte-identical'

# Seed the original metadata format directly; push no longer writes it.
cat > "$TMP/seed-legacy.php" <<'PHP'
<?php
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

$raw = file_get_contents( $args[0] );
$store = WP_Agent_Conversation_Sessions::get_store();
$scope = WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() );
$metadata = array(
    'unrelated' => 'preserved',
    'wp_coding_agents_runtime' => array(
        'conversation' => $args[1],
        'encoding' => 'gzip+base64',
        'bytes' => strlen( $raw ),
        'sha256' => hash( 'sha256', $raw ),
        'session' => base64_encode( gzencode( $raw, 9 ) ),
    ),
);
$id = $store->create_session( $scope, get_current_user_id(), '', $metadata );
if ( '' === $id || ! $store->update_session( $id, array( array( 'role' => 'user', 'content' => 'Keep this transcript.' ) ), $metadata ) ) {
    WP_CLI::error( 'Could not seed legacy session.' );
}
// Make ordering across the legacy and runtime sources independent of CLI timing.
global $wpdb;
if ( 1 !== $wpdb->update( $store->table_name(), array( 'updated_gmt' => $args[2] ), array( 'session_id' => $id ) ) ) {
    WP_CLI::error( 'Could not set the legacy update time.' );
}
echo $id;
PHP
cat > "$TMP/check-storage.php" <<'PHP'
<?php
global $wpdb;
$metadata = json_decode( $wpdb->get_var( $wpdb->prepare( "SELECT metadata FROM {$wpdb->prefix}agents_api_sessions WHERE session_id = %s", $args[0] ) ), true );
$raw_row = $wpdb->get_row( $wpdb->prepare( "SELECT session_id, encoding, bytes, sha256 FROM {$wpdb->prefix}wp_coding_agents_runtime_sessions WHERE session_id = %s", $args[0] ), ARRAY_A );
$raw = file_get_contents( $args[2] );
if ( ! is_array( $metadata ) || array_key_exists( 'runtime_conversation', $metadata ) || array_key_exists( 'wp_coding_agents_runtime', $metadata ) ||
     $args[1] !== ( $raw_row['session_id'] ?? null ) || 'gzip+base64' !== $raw_row['encoding'] ||
     strlen( $raw ) !== (int) $raw_row['bytes'] || hash( 'sha256', $raw ) !== $raw_row['sha256'] ) {
    WP_CLI::error( 'Expected the payload in the runtime table and only small metadata in Agents API.' );
}
if ( isset( $args[3] ) ) {
    $session = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store()->get_session( $args[0] );
    if ( 'preserved' !== ( $metadata['unrelated'] ?? null ) || 'Keep this transcript.' !== ( $session['messages'][0]['content'] ?? null ) ) {
        WP_CLI::error( 'Migration did not preserve transcript or unrelated metadata.' );
    }
}
PHP
# Recreate the v1 runtime schema, including a table payload linked to a UUID.
# Use text for the legacy ID in SQLite: its strict BLOB columns reject WPDB strings.
cat > "$TMP/seed-v1.php" <<'PHP'
<?php
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

global $wpdb;
$table = $wpdb->prefix . 'wp_coding_agents_runtime_sessions';
$store = WP_Agent_Conversation_Sessions::get_store();
$scope = WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() );
$session = $store->get_session( 'conv-legacy' );
$old_id = wp_generate_uuid4();
$metadata = wp_json_encode( array( 'runtime_conversation' => 'conv-legacy', 'unrelated' => 'preserved' ) );
if ( false === $wpdb->query( "ALTER TABLE {$table} DROP COLUMN pushed_messages, ADD COLUMN user_id bigint unsigned NOT NULL DEFAULT 0, ADD COLUMN conversation varchar(191) NOT NULL DEFAULT ''" ) ||
     1 !== $wpdb->update( $table, array( 'session_id' => $old_id, 'user_id' => get_current_user_id(), 'conversation' => 'conv-legacy' ), array( 'session_id' => 'conv-legacy' ) ) ||
     false === $wpdb->query( "ALTER TABLE {$table} ADD UNIQUE KEY user_conversation (user_id, conversation)" ) ||
     1 !== $wpdb->update( $store->table_name(), array( 'session_id' => $old_id, 'metadata' => $metadata ), array( 'session_id' => $session['session_id'] ) ) ) {
    WP_CLI::error( 'Could not seed v1 runtime table.' );
}
$owner = array( 'type' => 'user', 'key' => (string) get_current_user_id() );
if ( 'child' !== $store->create_named_session( 'child', $scope, $owner, '', array(), '', $old_id ) ||
     'conv-legacy' !== $store->create_named_session( 'conv-legacy', $scope, $owner ) ) {
    WP_CLI::error( 'Could not seed parent reference and collision.' );
}
update_option( 'wp_coding_agents_runtime_sessions_schema', 1 );
update_option( 'wp_coding_agents_runtime_sessions_migrated', 'done' );
echo $old_id;
PHP
old_id="$(wp --user=agent eval-file "$TMP/seed-v1.php")"
legacy_migrate="$(wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-migrate '2020-01-01 00:00:00')"
wp --user=other eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-other '2020-01-03 00:00:00' >/dev/null
[ -z "$(wp --user=agent coding-agents session list)" ]
[ "$(wp coding-agents session migrate --batch=1 2> "$TMP/collision.err")" = 'Migrated: 0. Remaining: 3.' ]
grep -Fq 'target session ID conv-legacy is already taken' "$TMP/collision.err"
[ "$(wp coding-agents session migrate --batch=2)" = 'Migrated: 2. Remaining: 1.' ]
[ "$(wp option get wp_coding_agents_runtime_sessions_schema)" = '1' ]
cat > "$TMP/delete-session.php" <<'PHP'
<?php
if ( ! AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store()->delete_session( $args[0] ) ) {
    WP_CLI::error( 'Could not delete the fixture session.' );
}
PHP
wp eval-file "$TMP/delete-session.php" conv-legacy
if wp coding-agents session migrate >/dev/null 2>&1; then
  echo 'FAIL: the migration cursor did not finish the pass with an outstanding row'; exit 1
fi
[ "$(wp coding-agents session migrate)" = 'Migrated: 1. Remaining: 0.' ]
wp eval-file "$TMP/check-storage.php" conv-legacy conv-legacy "$FIXTURE"
wp eval-file "$TMP/check-storage.php" legacy-migrate legacy-migrate "$FIXTURE" check-transcript
wp eval-file "$TMP/check-storage.php" legacy-other legacy-other "$FIXTURE" check-transcript
wp --user=agent coding-agents session pull conv-legacy | cmp "$FIXTURE" -
wp --user=agent coding-agents session pull legacy-migrate | cmp "$FIXTURE" -
cat > "$TMP/check-rename.php" <<'PHP'
<?php
$store = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store();
$parent = $store->get_session( 'conv-legacy' );
if ( null !== $store->get_session( $args[0] ) || null !== $store->get_session( $args[1] ) ||
     'conv-legacy' !== $store->get_session( 'child' )['parent_session_id'] ||
     ! str_contains( $parent['messages'][0]['content'], 'list the draft posts' ) ||
     'preserved' !== $parent['metadata']['unrelated'] ) {
    WP_CLI::error( 'Rename did not preserve transcript, metadata or parent references.' );
}
global $wpdb;
$columns = $wpdb->get_col( "SHOW COLUMNS FROM {$wpdb->prefix}wp_coding_agents_runtime_sessions" );
if ( in_array( 'conversation', $columns, true ) || in_array( 'user_id', $columns, true ) || ! in_array( 'pushed_messages', $columns, true ) ) {
    WP_CLI::error( 'Expected a cursor column and no legacy mapping columns.' );
}
PHP
wp eval-file "$TMP/check-rename.php" "$old_id" "$legacy_migrate"
[ "$(wp option get wp_coding_agents_runtime_sessions_schema)" = '3' ]
[ "$(wp option get wp_coding_agents_runtime_sessions_migrated)" = '3' ]
step 'bounded migration skips collisions, renames both legacy formats, preserves messages and parents, and drops the old mapping'
# A legacy-only row must not be listed once the site is marked done.
wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-ignored '2020-01-04 00:00:00' >/dev/null
[ "$(wp --user=agent coding-agents session list)" = $'legacy-migrate\nconv-legacy' ]
cat > "$SITE/wp-content/mu-plugins/no-legacy-scan.php" <<'PHP'
<?php
add_filter( 'query', static function ( $sql ) {
    if ( str_contains( $sql, 'JSON_EXTRACT' ) && str_contains( $sql, 'wp_coding_agents_runtime.session' ) ) {
        WP_CLI::error( 'A completed site must not scan legacy session metadata.' );
    }
    return $sql;
} );
PHP
[ "$(wp coding-agents session migrate)" = 'Migrated: 0. Remaining: 0.' ]
rm "$SITE/wp-content/mu-plugins/no-legacy-scan.php"
step 'repeat migration does not scan'

# Hold the transport until the captured installer returns. The deadline makes
# a synchronous worker (or one that inherits either output pipe) fail the test.
wp option delete wp_coding_agents_runtime_sessions_migrated
held_wp() {
  local deadline=$((SECONDS + 10))
  [ "$*" = "--path=$SITE --user=agent coding-agents session migrate --batch=500" ] || return 1
  while [ ! -f "$TMP/allow-migration" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.05
  done
  wp "$@"
}
wp_cli_transport_set held_wp
leave_mu_plugin
installed="$(EXTERNAL_WORDPRESS=true WORDPRESS_MOUNT="$SITE" WORDPRESS_PATH="$SITE" WORDPRESS_USER=agent runtime_sessions_install 2>&1)"
[ -z "$installed" ]
[ ! -e "$MU" ]
touch "$TMP/allow-migration"
for ((attempt = 0; attempt < 100; attempt++)); do
  [ "$(wp option get wp_coding_agents_runtime_sessions_migrated 2>/dev/null)" != '3' ] || break
  sleep 0.05
done
[ "$attempt" -lt 100 ] || { echo 'FAIL: background migration did not complete'; exit 1; }
wp eval-file "$TMP/check-storage.php" legacy-ignored legacy-ignored "$FIXTURE" check-transcript
wp eval-file "$TMP/delete-session.php" legacy-ignored
step 'installer returns before the worker migrates a legacy session through the external transport'

missing_migrate() { printf 'Error: migrate is not a registered subcommand.\n' >&2; return 1; }
logger() { printf '%s\n' "$*" >> "$TMP/migration.log"; }
wp_cli_transport_set missing_migrate
runtime_sessions_install
wait "$!"
grep -Fq 'Runtime session migration stopped: WP-CLI exited 1' "$TMP/migration.log"
[ "$(wc -l < "$TMP/migration.log")" -eq 1 ]
step 'an absent migrate subcommand is logged without failing the installer'

# A worker with more rows left must leave them for a later run at the cap.
more_batches() {
  printf '%s\n' "$*" >> "$TMP/batches"
  printf 'Migrated: 500. Remaining: 1.\n'
}
wp_cli_transport_set more_batches
runtime_sessions_migrate
[ "$(wc -l < "$TMP/batches")" -eq 20 ]
step 'background migration stops at the batch limit'

# 1. Push a real Pi session.
first="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$FIXTURE")"
[ "$first" = conv-962 ] || { echo "FAIL: push returned '$first'"; exit 1; }
wp eval-file "$TMP/check-storage.php" "$first" conv-962 "$FIXTURE"
step "push created session $first without storing the blob in session metadata"

# 2. Pull is byte-identical.
wp --user=agent coding-agents session pull conv-962 > "$TMP/pulled.jsonl"
cmp "$FIXTURE" "$TMP/pulled.jsonl"
step "pull is byte-identical ($(wc -c < "$FIXTURE") bytes)"

# 3. A second push updates the same session, using the transcript as the baseline for a legacy null cursor.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp eval '
global $wpdb;
if ( 1 !== $wpdb->update( $wpdb->prefix . "wp_coding_agents_runtime_sessions", array( "pushed_messages" => null ), array( "session_id" => "conv-962" ) ) ) {
    WP_CLI::error( "Could not seed a legacy null cursor." );
}'
{ cat "$FIXTURE"; printf '%s\n' '{"type":"message","id":"ffff0001","parentId":"0216e280","timestamp":"2026-12-05T16:20:00.000Z","message":{"role":"user","content":"Thanks!","timestamp":1796487600000}}'; } > "$TMP/grown.jsonl"
second="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$TMP/grown.jsonl")"
[ "$first" = "$second" ] || { echo "FAIL: second push created $second instead of updating $first"; exit 1; }
wp --user=agent coding-agents session pull conv-962 | cmp "$TMP/grown.jsonl" -
[ "$(session_rows)" = 5 ] && [ "$(session_posts)" = 0 ] || { echo "FAIL: expected 5 table sessions and no posts, found $(session_rows) and $(session_posts)"; exit 1; }
step 'second push updated the same session'

# 4. List and get show the Agents API session ID, not the raw file.
# shellcheck disable=SC2016 # PHP variables are expanded by WordPress.
wp --user=agent eval '
$result = wp_get_ability( "agents/list-conversation-sessions" )->execute( array() );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
echo wp_json_encode( $result );
' > "$TMP/sessions.json"
cat > "$TMP/get-session.php" <<'PHP'
<?php
$result = wp_get_ability( "agents/get-conversation-session" )->execute( array( "session_id" => $args[0] ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
echo wp_json_encode( $result );
PHP
wp --user=agent eval-file "$TMP/get-session.php" "$first" > "$TMP/session.json"
python3 - "$TMP/sessions.json" "$TMP/session.json" "$first" <<'PY'
import json, sys
listed = json.load(open(sys.argv[1]))["sessions"]
listed_session = next(session for session in listed if session["session_id"] == sys.argv[3])
session = json.load(open(sys.argv[2]))["session"]
assert listed_session["session_id"] == session["session_id"] == "conv-962"
for response in [*listed, session]:
    assert "wp_coding_agents_runtime" not in response["metadata"], "Private runtime metadata leaked"
    assert "wp_coding_agents_has_runtime_file" not in response["metadata"], "Private runtime marker leaked"

messages = session["messages"]
expected = [
    ("user", 'Can you list the draft posts on the site? Quote "titles" exactly.'),
    ("assistant", "Checking the drafts now."),
    ("assistant", "There is one draft: “Café \"Notes\" — draft” (ID 12). Want me to publish it?"),
    ("user", "Yes, do it."),
    ("assistant", "Published post 12.\nLink: https://example.test/?p=12"),
    ("user", "Actually, schedule it for tomorrow instead."),
    ("assistant", "Scheduled post 12 for tomorrow at 09:00. 🗓️"),
    ("user", "Thanks!"),
]
actual = [(m["role"], m["content"]) for m in messages]
assert actual == expected, json.dumps(actual, ensure_ascii=False, indent=1)
PY
step 'Agents API list and get expose the session ID but not the private blob'
step 'agents/get-conversation-session shows the projected user/assistant text'

# A large session (multi-MiB, poorly compressible tool output) survives too.
python3 - "$FIXTURE" > "$TMP/large.jsonl" <<'PY'
import base64, json, os, sys
sys.stdout.write(open(sys.argv[1], encoding="utf-8").read())
for i in range(64):
    text = base64.b64encode(os.urandom(48 * 1024)).decode()
    print(json.dumps({"type": "message", "id": f"big{i:05d}", "parentId": None, "timestamp": "2026-12-05T16:30:00.000Z", "message": {"role": "toolResult", "toolCallId": f"call_big{i}", "toolName": "bash", "content": [{"type": "text", "text": text}], "isError": False, "timestamp": 1796488200000}}))
PY
wp --user=agent coding-agents session push conv-962-large --porcelain < "$TMP/large.jsonl" > /dev/null
wp --user=agent coding-agents session pull conv-962-large | cmp "$TMP/large.jsonl" -
step "large session round-trips byte-identical ($(wc -c < "$TMP/large.jsonl") bytes)"

# List names each conversation with a stored session, for its owner only.
[ "$(wp --user=agent coding-agents session list | sort | tr '\n' ' ')" = 'conv-962 conv-962-large conv-legacy legacy-migrate ' ] || { echo "FAIL: list printed '$(wp --user=agent coding-agents session list | tr '\n' ' ')'"; exit 1; }
[ "$(wp --user=other coding-agents session list)" = 'legacy-other' ] || { echo 'FAIL: another user listed the sessions'; exit 1; }
step 'list names the stored conversations, for their owner only'

# A missing ID is different from a known session the current user cannot access.
for spec in 'other pull conv-962 1' 'other push conv-962 1' 'agent pull conv-unknown 3'; do
  read -r actor operation session_id expected <<< "$spec"
  status=0
  wp --user="$actor" coding-agents session "$operation" "$session_id" < "$FIXTURE" > "$TMP/access.out" 2> "$TMP/access.err" || status=$?
  [ "$status" = "$expected" ] && [ ! -s "$TMP/access.out" ] || { printf 'FAIL: %s exited %s\n' "$spec" "$status"; exit 1; }
done
wp --user=agent coding-agents session pull conv-962 | cmp "$TMP/grown.jsonl" -
step 'another user cannot pull or push an existing ID; only a missing session exits 3'

cat > "$TMP/seed-channel.php" <<'PHP'
<?php
use AgentsAPI\Core\Database\Chat\WP_Agent_Channel_Owner_Access;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

$channels = WP_Agent_Channel_Owner_Access::store();
$channel = $channels->upsert_channel( '', 'test-channel' );
$store = WP_Agent_Conversation_Sessions::get_store();
$scope = WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() );
if ( ! $channels->record_participant( $channel['id'], 'wp:' . get_current_user_id() ) ||
     'channel-session' !== $store->create_named_session( 'channel-session', $scope, array( 'type' => 'channel', 'key' => (string) $channel['id'] ) ) ) {
    WP_CLI::error( 'Could not seed channel session.' );
}
PHP
wp --user=agent eval-file "$TMP/seed-channel.php"
[ "$(wp --user=agent coding-agents session push channel-session --porcelain < "$FIXTURE")" = channel-session ]
wp --user=agent coding-agents session pull channel-session | cmp "$FIXTURE" -
wp --user=agent coding-agents session list | grep -Fxq channel-session
for operation in pull push; do
  status=0
  wp --user=other coding-agents session "$operation" channel-session < "$FIXTURE" > "$TMP/channel.out" 2> "$TMP/channel.err" || status=$?
  [ "$status" = 1 ] && [ ! -s "$TMP/channel.out" ] || { printf 'FAIL: non-participant %s exited %s\n' "$operation" "$status"; exit 1; }
done
step 'only a channel participant can save and restore its session'

# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval 'global $wpdb; if ( false === $wpdb->update( $wpdb->prefix . "wp_coding_agents_runtime_sessions", array( "sha256" => str_repeat( "0", 64 ) ), array( "session_id" => "conv-962" ) ) ) { WP_CLI::error( "Could not corrupt the checksum." ); }'
if wp --user=agent coding-agents session pull conv-962 > "$TMP/corrupt.out" 2> "$TMP/corrupt.err"; then
  echo 'FAIL: pull accepted a corrupt checksum'; exit 1
fi
[ ! -s "$TMP/corrupt.out" ]
grep -Fq 'failed its integrity check' "$TMP/corrupt.err"
step 'pull rejects a checksum mismatch without emitting raw data'

wp eval-file "$TMP/delete-session.php" conv-962
if wp --user=agent coding-agents session list | grep -Fxq 'conv-962'; then
  echo 'FAIL: list returned a deleted conversation'; exit 1
fi
# Recreate the ID for another user without pushing a runtime file first.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=other eval '
$store = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store();
$scope = AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope::from_parts( "site", (string) get_current_blog_id() );
if ( "conv-962" !== $store->create_named_session( "conv-962", $scope, array( "type" => "user", "key" => (string) get_current_user_id() ), "", array( "wp_coding_agents_has_runtime_file" => true ) ) ) {
    WP_CLI::error( "Could not recreate the session." );
}'
status=0
wp --user=other coding-agents session pull conv-962 > "$TMP/recreated.out" 2> "$TMP/recreated.err" || status=$?
[ "$status" = 3 ] && [ ! -s "$TMP/recreated.out" ] || { echo 'FAIL: recreated session could read the old payload'; exit 1; }
wp eval-file "$TMP/delete-session.php" conv-962
replacement="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$FIXTURE")"
[ "$replacement" = "$first" ]
wp --user=agent coding-agents session pull conv-962 | cmp "$FIXTURE" -
wp --user=agent eval-file "$TMP/get-session.php" "$replacement" | python3 -c 'import json, sys; assert len(json.load(sys.stdin)["session"]["messages"]) == 7'
step 'push can reuse the conversation ID after its Agents API session is deleted'

# A different agent may append between saves of the same Pi conversation.
cat > "$TMP/multi-agent.jsonl" <<'JSONL'
{"type":"message","message":{"role":"user","content":"Ask the runtime"}}
{"type":"message","message":{"role":"assistant","content":"Runtime reply"}}
JSONL
shared="$(wp --user=agent coding-agents session push shared --agent=runtime-agent --porcelain < "$TMP/multi-agent.jsonl")"
cat > "$TMP/append-other-agent.php" <<'PHP'
<?php
$store = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store();
if ( ! $store->append_messages( $args[0], array( array(
    'role' => 'assistant',
    'content' => 'Other agent reply',
    'metadata' => array( 'agent_slug' => 'other-agent' ),
) ) ) ) {
    WP_CLI::error( 'Could not append the other agent reply.' );
}
PHP
[ "$shared" = shared ]
wp --user=agent eval-file "$TMP/append-other-agent.php" "$shared"

# Simulate main's v2 layout: the transcript has three messages, but the cursor is two.
# The next push must use that cursor after the runtime and Agents API rows move.
cat > "$TMP/seed-v2.php" <<'PHP'
<?php
global $wpdb;
$table = $wpdb->prefix . "wp_coding_agents_runtime_sessions";
if ( false === $wpdb->query( "ALTER TABLE {$table} ADD COLUMN user_id bigint unsigned NOT NULL DEFAULT 0, ADD COLUMN conversation varchar(191) NOT NULL DEFAULT ''" ) ||
     false === $wpdb->query( "UPDATE {$table} SET conversation = session_id" ) ||
     1 !== $wpdb->update( $table, array( "session_id" => "old-shared", "user_id" => get_current_user_id(), "conversation" => "shared" ), array( "session_id" => "shared", "pushed_messages" => 2 ) ) ||
     false === $wpdb->query( "ALTER TABLE {$table} ADD UNIQUE KEY user_conversation (user_id, conversation)" ) ||
     1 !== $wpdb->update( $wpdb->prefix . "agents_api_sessions", array( "session_id" => "old-shared", "metadata" => wp_json_encode( array( "runtime_conversation" => "shared" ) ) ), array( "session_id" => "shared" ) ) ) {
    WP_CLI::error( "Could not seed a v2 session with a saved cursor." );
}
update_option( "wp_coding_agents_runtime_sessions_schema", 2 );
delete_option( "wp_coding_agents_runtime_sessions_migrated" );
PHP
wp --user=agent eval-file "$TMP/seed-v2.php"
if wp --user=agent coding-agents session push old-shared < "$TMP/multi-agent.jsonl" > "$TMP/needs-migration.out" 2>&1; then
  echo 'FAIL: push accepted an unmigrated v2 schema'; exit 1
fi
grep -Fq 'Run the runtime session migration' "$TMP/needs-migration.out"
[ "$(wp option get wp_coding_agents_runtime_sessions_schema)" = '2' ]
[ "$(wp coding-agents session migrate --batch=1)" = 'Migrated: 1. Remaining: 0.' ]
[ "$(wp option get wp_coding_agents_runtime_sessions_schema)" = '3' ]
wp --user=agent coding-agents session pull shared | cmp "$TMP/multi-agent.jsonl" -
step 'v2 migration renames the session and preserves its saved file and cursor'

cat >> "$TMP/multi-agent.jsonl" <<'JSONL'
{"type":"message","message":{"role":"user","content":"Ask again"}}
{"type":"message","message":{"role":"assistant","content":"Second runtime reply"}}
JSONL
[ "$(wp --user=agent coding-agents session push shared --agent=runtime-agent --porcelain < "$TMP/multi-agent.jsonl")" = "$shared" ]
wp --user=agent eval-file "$TMP/get-session.php" "$shared" > "$TMP/shared.json"
agent_id="$(wp user get agent --field=ID)"
agent_name="$(wp user get agent --field=display_name)"
python3 - "$TMP/shared.json" "$agent_id" "$agent_name" <<'PY'
import json, sys
session = json.load(open(sys.argv[1]))["session"]
assert session["title"] == "Ask the runtime"
assert session["session_id"] == "shared"
assert session["agent_slug"] == "runtime-agent"
assert "runtime_conversation" not in session["metadata"]
messages = session["messages"]
assert [(m["role"], m["content"], m["metadata"].get("agent_slug")) for m in messages] == [
    ("user", "Ask the runtime", None),
    ("assistant", "Runtime reply", "runtime-agent"),
    ("assistant", "Other agent reply", "other-agent"),
    ("user", "Ask again", None),
    ("assistant", "Second runtime reply", "runtime-agent"),
]
for m in (messages[0], messages[3]):
    assert m["metadata"]["author_id"] == sys.argv[2]
    assert m["metadata"]["author_display_name"] == sys.argv[3]
    assert m["metadata"]["author_is_bot"] is False
PY
step 'push saves a new conversation as its agent, appends newly projected messages with authors, and preserves the other agent reply'

# The site can write in a conversation before the runtime first saves it.
cat > "$TMP/notice.php" <<'PHP'
<?php
$store = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store();
$scope = AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() );
$store->create_named_session( 'noticed', $scope, array( 'type' => 'user', 'key' => (string) get_current_user_id() ), 'runtime-agent' );
$result = wp_get_ability( 'agents/append-conversation-session' )->execute( array( 'session_id' => 'noticed', 'messages' => array( array(
    'id' => 'wca-notice-1', 'role' => 'assistant', 'type' => 'text', 'content' => 'Out of credits',
    'metadata' => array( 'wp_coding_agents_notice' => 'ai_credit_allowance_exhausted' ),
) ) ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
PHP
wp --user=agent eval-file "$TMP/notice.php"
# Agents API announces each save to other plugins, such as one that titles conversations.
printf '%s\n' '<?php add_action( "agents_api_conversation_messages_saved", fn( $event ) => file_put_contents( ABSPATH . "saved.json", wp_json_encode( $event ) . "\n", FILE_APPEND ) );' > "$SITE/wp-content/mu-plugins/saved-listener.php"
wp --user=agent coding-agents session push noticed --agent=runtime-agent --porcelain < "$TMP/multi-agent.jsonl" > /dev/null
wp --user=agent coding-agents session push noticed --agent=runtime-agent --porcelain < "$TMP/multi-agent.jsonl" > /dev/null
python3 -c '
import json, sys
event, = [json.loads(line) for line in open(sys.argv[1])]
assert (event["session_id"], event["agent_slug"]) == ("noticed", "runtime-agent"), event
assert [m["role"] for m in event["messages"]] == ["user", "assistant"] * 2, event' "$SITE/saved.json"
rm "$SITE/wp-content/mu-plugins/saved-listener.php"
step 'push announces the messages it saved, once'
wp --user=agent eval-file "$TMP/get-session.php" noticed | python3 -c '
import json, sys
messages = json.load(sys.stdin)["session"]["messages"]
assert [m["content"] for m in messages] == ["Out of credits", "Ask the runtime", "Runtime reply", "Ask again", "Second runtime reply"], messages'
step 'the first save after a notice from the site keeps every message'

# The runtime reads only its own file, so each turn's chat context carries what the site added.
context() { wp --user=agent agents chat-context --session-id="$1" | python3 -c 'import json, sys; print(json.load(sys.stdin)["text"])'; }
cat > "$TMP/add-message.php" <<'PHP'
<?php
$result = wp_get_ability( 'agents/append-conversation-session' )->execute( array( 'session_id' => $args[0], 'messages' => array( array( 'role' => 'user', 'type' => 'text', 'content' => $args[1], 'metadata' => array( 'pending_action_id' => $args[2] ) ) ) ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
PHP
add_message() { wp --user=agent eval-file "$TMP/add-message.php" "$1" "$2" "$3"; }
add_message noticed 'Approved: Edit “One”' act_1
add_message noticed 'Declined: Edit “Two”' act_2
context noticed > "$TMP/context-1.txt"
# The next turn saves its messages; what the site added before it stays, in place.
cp "$TMP/multi-agent.jsonl" "$TMP/next-turn.jsonl"
cat >> "$TMP/next-turn.jsonl" <<'JSONL'
{"type":"message","message":{"role":"user","content":"What was decided?"}}
{"type":"message","message":{"role":"assistant","content":"One yes, two no"}}
JSONL
wp --user=agent coding-agents session push noticed --agent=runtime-agent --porcelain < "$TMP/next-turn.jsonl" > /dev/null
add_message noticed 'Approved: Edit “Three”' act_3
context noticed > "$TMP/context-2.txt"
python3 - "$TMP/context-1.txt" "$TMP/context-2.txt" <<'PY'
import sys
first, second = (open(path, encoding="utf-8").read() for path in sys.argv[1:])
wanted = ["Before the first message", "Out of credits", 'After your reply "Second runtime reply"', "Approved: Edit “One” (request act_1)", "Declined: Edit “Two” (request act_2)"]
for text, parts in ((first, wanted), (second, wanted + ['After your reply "One yes, two no"', "Approved: Edit “Three” (request act_3)"])):
    places = [text.index(part) for part in parts]
    assert places == sorted(places), text
    assert all(text.count(part) == 1 for part in parts if ": Edit" in part), text
    assert "Ask again" not in text and "What was decided?" not in text, text
PY
# Messages saved before the marker existed are not taken for the site's.
# shellcheck disable=SC2016
wp eval 'global $wpdb; foreach ( array( "metadata", "envelope" ) as $column ) { $wpdb->query( "UPDATE {$wpdb->prefix}agents_api_session_messages SET {$column} = REPLACE( {$column}, \"wp_coding_agents_runtime_message\", \"old\" ) WHERE session_id = ( SELECT id FROM {$wpdb->prefix}agents_api_sessions WHERE session_id = \"noticed\" )" ); }'
[ -z "$(context noticed | grep -F 'After your reply')" ] || { echo 'FAIL: the runtime was shown its own older messages'; exit 1; }
step 'chat context carries each message the site added, once and in order, on every later turn'

# Shrinking the projection keeps history and lets the next save append again.
head -n 1 "$TMP/multi-agent.jsonl" > "$TMP/reset.jsonl"
wp --user=agent coding-agents session push shared --porcelain < "$TMP/reset.jsonl" > /dev/null
printf '%s\n' '{"type":"message","message":{"role":"assistant","content":"Reply after reset"}}' >> "$TMP/reset.jsonl"
wp --user=agent coding-agents session push shared --porcelain < "$TMP/reset.jsonl" > /dev/null
wp --user=agent eval-file "$TMP/get-session.php" "$shared" > "$TMP/reset-session.json"
python3 - "$TMP/shared.json" "$TMP/reset-session.json" <<'PY'
import json, sys
before, after = (json.load(open(path))["session"]["messages"] for path in sys.argv[1:])
assert after[:-1] == before
assert after[-1]["content"] == "Reply after reset"
assert "agent_slug" not in (after[-1].get("metadata") or {})
PY
step 'a shorter projection preserves history and resets the cursor'

# Force the second append to fail, check the persisted checkpoint, then retry.
python3 - > "$TMP/batch.jsonl" <<'PY'
import json
for i in range(101):
    print(json.dumps({"type": "message", "message": {"role": "user", "content": f"Batch message {i}"}}))
PY
cat > "$SITE/wp-content/mu-plugins/fail-second-append.php" <<'PHP'
<?php
add_filter( 'query', static function ( $sql ) {
    if ( str_starts_with( $sql, 'INSERT INTO' ) && str_contains( $sql, 'agents_api_session_messages' ) && str_contains( $sql, 'Batch message 100' ) ) {
        return 'INSERT INTO missing_test_table VALUES (1)';
    }
    return $sql;
} );
PHP
if wp --user=agent coding-agents session push resume-batch < "$TMP/batch.jsonl" > "$TMP/batch-failure.out" 2>&1; then
  echo 'FAIL: push did not report the failed append'; exit 1
fi
grep -Fq 'did not append the session messages' "$TMP/batch-failure.out"
rm "$SITE/wp-content/mu-plugins/fail-second-append.php"
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
[ "$(wp eval 'global $wpdb; echo $wpdb->get_var( $wpdb->prepare( "SELECT pushed_messages FROM %i WHERE session_id = %s", $wpdb->prefix . "wp_coding_agents_runtime_sessions", "resume-batch" ) );')" = '100' ]
wp --user=agent coding-agents session push resume-batch --porcelain < "$TMP/batch.jsonl" > /dev/null
wp eval 'echo wp_json_encode( AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store()->get_session( "resume-batch" ) );' \
  | python3 -c 'import json, sys; assert [m["content"] for m in json.load(sys.stdin)["messages"]] == [f"Batch message {i}" for i in range(101)]'
step 'a failed second append leaves a checkpoint and the retry appends only the remainder'

# A turn names its conversation in WP_AGENT_SESSION_ID; approval requests its commands raise keep it.
cat > "$TMP/turn-session.php" <<'PHP'
<?php
use AgentsAPI\AI\Approvals\WP_Agent_Approval_Decision;
use AgentsAPI\AI\Approvals\WP_Agent_Pending_Action;
use AgentsAPI\AI\Approvals\WP_Agent_Resolution_Actor;
use AgentsAPI\AI\WP_Agent_Execution_Principal;
use function AgentsAPI\AI\Approvals\agents_get_pending_action_store;

$store = agents_get_pending_action_store();
$id    = 'act_' . wp_generate_uuid4();
$store->store( WP_Agent_Pending_Action::from_array( array( 'action_id' => $id, 'kind' => 'test', 'summary' => 'Test', 'preview' => array(), 'apply_input' => array( 'a' => 1 ), 'created_at' => gmdate( 'c' ) ) ) );
$action = $store->get( $id );
$actor  = WP_Agent_Resolution_Actor::from_principal( WP_Agent_Execution_Principal::user_session( get_current_user_id(), 'test' ) );
$may    = apply_filters( 'agents_pending_action_can_resolve', true, $action, WP_Agent_Approval_Decision::accepted(), $actor, array(), array() );
echo wp_json_encode( array( $action->get_session_id(), $may ) );
PHP
turn_session() {
  local got
  got="$(WP_AGENT_SESSION_ID="$1" wp --user="$2" eval-file "$TMP/turn-session.php")"
  [ "$got" = "$3" ] || { echo "FAIL: turn '$1' as $2 gave $got, expected $3"; exit 1; }
}
turn_session '' agent '[null,true]'
turn_session resume-batch agent '["resume-batch",false]'
turn_session not-saved-yet agent '["not-saved-yet",false]'
turn_session resume-batch other '[null,false]'
turn_session 'bad id' agent '[null,false]'
step "a turn's approval requests keep its conversation, and the turn can't decide them"

# An agent sends work to another channel from its own turn, and gets a turn with the reply when that's done.
# Both are the site's own agents, whose turns nobody runs unless the site asks, as with WordPress.com.
printf '%s\n' '<?php add_action( "wp_agents_api_init", static function () { foreach ( array( "lead", "helper" ) as $slug ) { wp_register_agent( $slug, array( "label" => $slug ) ); } } );' > "$SITE/wp-content/mu-plugins/site-agents.php"
cat > "$TMP/register-senders.php" <<'PHP'
<?php
foreach ( array( 'lead', 'helper' ) as $slug ) {
    $result = wp_get_ability( 'wp-coding-agents/register-runtime-agent' )->execute( array( 'agent_slug' => $slug, 'label' => $slug ) );
    if ( is_wp_error( $result ) ) { WP_CLI::error( $result ); }
}
PHP
cat > "$TMP/send-work.php" <<'PHP'
<?php
use AgentsAPI\AI\Abilities\WP_Agent_Ability_Dispatcher;

$run = static function ( string $name, array $input ) {
    $result = wp_get_ability( $name )->execute( $input );
    if ( is_wp_error( $result ) ) { WP_CLI::error( $name . ': ' . $result->get_error_message() ); }
    return $result;
};
$claim = static fn( string $agent ) => $run( 'wp-coding-agents/claim-runtime-turn', array( 'runtime_id' => 'user-' . get_current_user_id() . '-' . $agent ) )['claim'] ?? null;
$finish = static function ( array $claim, string $reply ) use ( $run ): void {
    $turn = array_intersect_key( $claim['event']['attributes'], array( 'run_id' => 1, 'claim_token' => 1 ) );
    $run( 'agents/append-chat-run-messages', $turn + array( 'messages' => array( array( 'role' => 'assistant', 'content' => $reply ) ) ) );
    $run( 'agents/set-chat-run-status', $turn + array( 'status' => 'completed' ) );
    $run( 'wp-coding-agents/ack-runtime-turn', array( 'claim_id' => $claim['id'], 'lease_token' => $claim['lease_token'] ) );
};
$check = static function ( bool $ok, string $what ): void { if ( ! $ok ) { WP_CLI::error( $what ); } };
$channels = array();
foreach ( array( 'Origin', 'Target' ) as $name ) {
    $channels[] = $id = $run( 'agents/create-channel', array( 'name' => $name, 'agent' => 'lead', 'members' => array( 'user:' . get_current_user_id() ) ) )['channel']['id'];
    $run( 'agents/update-member', array( 'scope' => array( 'type' => 'channel', 'id' => (string) $id ), 'member' => 'agent:helper', 'operation' => 'set' ) );
}
$origin = $run( 'agents/create-conversation-session', array( 'main' => true, 'session_owner' => array( 'type' => 'channel', 'key' => (string) $channels[0] ) ) )['session']['session_id'];
$send = static fn( string $agent ) => WP_Agent_Ability_Dispatcher::dispatch_for_model( 'agents/send-message', array(
    'idempotency_key' => 'one', 'channel_id' => $channels[1], 'start_thread' => true, 'message' => 'Count the pages',
    'mentions' => array( array( 'type' => 'agent', 'id' => 'helper' ) ),
), WP_Agent_Ability_Dispatcher::CALLER_TOOL_EXECUTOR, $agent, null, null, $origin );

// The site may start one turn a day by itself. What that turn leads to doesn't count.
add_filter( 'wp_coding_agents_site_starts_runtime', '__return_true' );
add_filter( 'wp_coding_agents_site_started_turn_refusal', static fn() => 1 > WpCodingAgents_Inbound_Events::count_site_started( DAY_IN_SECONDS ) ? null : new WP_Error( 'limit', 'limit' ) );
$ask = static fn() => wp_get_ability( 'agents/chat' )->execute( array( 'agent' => 'lead', 'session_id' => $origin, 'message' => 'Get help', 'mentions' => array( array( 'type' => 'agent', 'id' => 'lead' ) ) ) );
$ask();
$check( is_wp_error( $send( 'lead' ) ), 'An agent sent before its runtime held the turn.' );
$asked = $claim( 'lead' );
$check( is_wp_error( $send( 'helper' ) ), "An agent sent from another agent's turn." );
$sent = $send( 'lead' );
$check( ! is_wp_error( $sent ), is_wp_error( $sent ) ? $sent->get_error_message() : '' );
$finish( $asked, 'I asked helper.' );
$check( is_wp_error( $send( 'lead' ) ), 'An agent sent after its turn.' );
$check( null === $claim( 'lead' ), 'The agent was called back before the work was done.' );
$finish( $claim( 'helper' ), 'There are 7 pages.' );
$back = $claim( 'lead' );
$check( $origin === ( $back['event']['conversation_id'] ?? null ) && 'Get help' !== $back['event']['message'], 'The agent was not called back where it was asked.' );
$context = static fn() => $run( 'agents/compose-chat-context', array( 'agent' => 'lead', 'session_id' => $origin ) )['text'];
$check( str_contains( $context(), 'There are 7 pages.' ), 'The reply is not in the context of the turn.' );
$finish( $back, 'Helper counted them.' );
$check( ! str_contains( $context(), 'There are 7 pages.' ), 'The reply outlived its turn.' );
$ask();
$check( null === $claim( 'lead' ), 'The daily limit let a second turn start.' );
PHP
wp --user=agent eval-file "$TMP/register-senders.php"
wp --user=agent eval-file "$TMP/send-work.php"
step 'an agent sends work to another channel only from its own claimed turn, and is called back with the reply'

cat > "$TMP/wake-channel-thread.php" <<'PHP'
<?php
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;

$run = static function ( string $name, array $input ) {
    $result = wp_get_ability( $name )->execute( $input );
    if ( is_wp_error( $result ) ) { WP_CLI::error( $name . ': ' . $result->get_error_code() . ': ' . $result->get_error_message() ); }
    return $result;
};
$operator = get_current_user_id();
$person = get_user_by( 'login', 'other' )->ID;
$channel = $run( 'agents/create-channel', array( 'name' => 'Wake test', 'agent' => 'lead', 'members' => array( 'user:' . $operator, 'user:' . $person ) ) )['channel']['id'];
$scope = array( 'type' => 'channel', 'id' => (string) $channel );
$owner = array( 'type' => 'channel', 'key' => (string) $channel );
$run( 'agents/update-member', array( 'scope' => $scope, 'member' => 'agent:lead', 'operation' => 'set', 'policy' => array( 'respond' => 'mention' ) ) );
$run( 'agents/update-member', array( 'scope' => $scope, 'member' => 'agent:helper', 'operation' => 'set' ) );
$run( 'agents/grant-agent-access', array( 'agent' => 'helper', 'user_id' => $person, 'role' => 'operator' ) );
$main = $run( 'agents/create-conversation-session', array( 'main' => true, 'session_owner' => $owner ) )['session']['session_id'];
$thread = $run( 'agents/create-conversation-session', array( 'parent_session_id' => $main, 'session_owner' => $owner, 'agent' => 'lead' ) )['session']['session_id'];
$runtime = 'user-' . $operator . '-helper';
wp_set_current_user( $person );
$run( 'agents/chat', array( 'agent' => 'helper', 'session_id' => $thread, 'message' => 'Can you help?', 'mentions' => array( array( 'type' => 'agent', 'id' => 'helper' ) ), 'client_context' => array( 'runtime_id' => $runtime ) ) );
wp_set_current_user( $operator );
$claim = $run( 'wp-coding-agents/claim-runtime-turn', array( 'runtime_id' => $runtime ) )['claim'] ?? null;
if ( $thread !== ( $claim['event']['conversation_id'] ?? null ) || ! WpCodingAgents_Runtime_Chat::write_reply( $claim['event'], 'Yes.', 'completed' ) ) {
    WP_CLI::error( 'The runtime did not answer the person in the thread.' );
}
$run( 'wp-coding-agents/ack-runtime-turn', array( 'claim_id' => $claim['id'], 'lease_token' => $claim['lease_token'] ) );

$input = array( 'agent' => 'helper', 'session_id' => $thread, 'runtime_id' => $runtime );
$opened = $run( 'wp-coding-agents/start-runtime-chat-run', $input );
$turn = array_intersect_key( $opened, array( 'run_id' => true, 'claim_token' => true ) );
$run( 'agents/append-chat-run-messages', $turn + array( 'messages' => array( array( 'role' => 'assistant', 'content' => 'Follow-up from the idle runtime.' ) ) ) );
$finished = $run( 'agents/set-chat-run-status', $turn + array( 'status' => 'completed' ) );
$saved = WP_Agent_Conversation_Sessions::get_store()->get_session( $thread );
$reply = end( $saved['messages'] );
if ( 'completed' !== $finished['status'] || 'lead' !== $saved['agent_slug'] || 'helper' !== ( $reply['metadata']['agent_slug'] ?? null ) || 'Follow-up from the idle runtime.' !== $reply['content'] ) {
    WP_CLI::error( 'The idle run did not finish with a reply attributed to helper in the thread.' );
}

$run( 'agents/update-member', array( 'scope' => $scope, 'member' => 'user:' . $person, 'operation' => 'remove' ) );
$ability = wp_get_ability( 'wp-coding-agents/start-runtime-chat-run' );
$refused = $ability->execute( $input );
if ( ! is_wp_error( $refused ) || 'agents_a2a_context_unavailable' !== $refused->get_error_code() ) {
    WP_CLI::error( 'Agents API did not refuse the run for a person who lost access to the channel.' );
}
$unmapped = $ability->execute( array( 'session_id' => $main ) + $input );
if ( ! is_wp_error( $unmapped ) || 'wp_coding_agents_runtime_chat_unmapped' !== $unmapped->get_error_code() ) {
    WP_CLI::error( 'The runtime was not refused an unmapped conversation.' );
}
PHP
wp --user=agent eval-file "$TMP/wake-channel-thread.php"
step 'an idle runtime replies as the thread agent only for a prior asker who still has access'

# Move a registered site agent back to the site, even while an old runtime has work.
cat > "$SITE/wp-content/mu-plugins/test-placement.php" <<'PHP'
<?php
add_action( 'wp_agents_api_init', static function () {
    foreach ( array( 'placement-local', 'placement-remote', 'placement-fixed' ) as $slug ) {
        wp_register_agent( $slug, array( 'label' => $slug, 'meta' => array( 'fixture' => true ) ) );
    }
} );
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function ( array $config ): array {
    $config['runtime-chat']['agents']['placement-fixed'] = 'fixed-host';
    return $config;
} );
add_filter( 'wp_agent_chat_handler', static function ( $handler, array $input ) {
    if ( null !== $handler || 'placement-local' !== $input['agent'] ) { return $handler; }
    return static fn( array $turn ): array => array( 'session_id' => $turn['session_id'], 'reply' => 'Answered on the site.', 'completed' => true );
}, 20, 2 );
PHP
cat > "$TMP/check-placement.php" <<'PHP'
<?php
$run = static function ( string $name, array $input ) {
    $result = wp_get_ability( $name )->execute( $input );
    if ( is_wp_error( $result ) ) { WP_CLI::error( $result ); }
    return $result;
};
$check = static function ( bool $ok, string $message ): void { if ( ! $ok ) { WP_CLI::error( $message ); } };
$local = 'placement-local';
$remote = 'placement-remote';
$offer = static fn( string $slug ) => array( 'agent_slug' => $slug, 'label' => $slug );
$runtime = static fn( string $slug ) => 'user-' . get_current_user_id() . '-' . $slug;
$chat = static fn( string $slug, string $id, string $host, array $extra = array() ) => $run( 'agents/chat', $extra + array(
    'agent' => $slug, 'run_id' => $id, 'message' => 'Where do you run?', 'client_context' => array( 'runtime_id' => $host ),
) );
$claim = static fn( string $slug ) => $run( 'wp-coding-agents/claim-runtime-turn', array( 'runtime_id' => $runtime( $slug ) ) )['claim'] ?? null;
if ( 'before' === $args[0] ) {
    foreach ( array( $local, $remote ) as $slug ) {
        $run( 'wp-coding-agents/register-runtime-agent', $offer( $slug ) );
        $run( 'agents/grant-agent-access', array( 'agent' => $slug, 'user_id' => get_current_user_id(), 'role' => 'operator' ) );
    }
    $chat( $local, 'placement-leased', $runtime( $local ) );
    $leased = $claim( $local );
    $check( 'placement-leased' === ( $leased['event']['attributes']['run_id'] ?? null ), 'Expected a leased turn before marking.' );
    file_put_contents( $args[1], wp_json_encode( $leased ) );
    $chat( $local, 'placement-queued', $runtime( $local ) );
} elseif ( 'marked' === $args[0] ) {
    $result = wp_get_ability( 'wp-coding-agents/register-runtime-agent' )->execute( $offer( $local ) );
    $check( is_wp_error( $result ) && 'wp_coding_agents_runtime_registration_conflict' === $result->get_error_code(), 'The former runtime owner could register again.' );
    $check( ! WpCodingAgents_Runtime_Chat::has_runtime( $local ), 'The marked site agent still has a runtime.' );
    $owner = get_current_user_id();
    $host = $runtime( $local );
    wp_set_current_user( get_user_by( 'login', 'other' )->ID );
    $capability = static fn() => 'edit_posts';
    add_filter( 'wp_coding_agents_runtime_agent_capability', $capability );
    $conflict = wp_get_ability( 'wp-coding-agents/register-runtime-agent' )->execute( $offer( $local ) );
    $forbidden = wp_get_ability( 'wp-coding-agents/claim-runtime-turn' )->execute( array( 'runtime_id' => $host ) );
    $check( is_wp_error( $conflict ) && 'wp_coding_agents_runtime_registration_conflict' === $conflict->get_error_code(), 'Another eligible user could register the marked agent.' );
    $check( is_wp_error( $forbidden ) && 'wp_coding_agents_runtime_forbidden' === $forbidden->get_error_code(), 'Another user could claim the draining turn.' );
    remove_filter( 'wp_coding_agents_runtime_agent_capability', $capability );
    wp_set_current_user( $owner );
    $roster = array_column( $run( 'agents/list-accessible-agents', array() )['agents'], 'meta', 'slug' );
    $check( true === ( $roster[ $local ]['runs_on_site'] ?? null ) && true === ( $roster[ $local ]['fixture'] ?? null ) && isset( $roster[ $remote ] ) && ! isset( $roster[ $remote ]['runs_on_site'] ), 'The placement is missing from registered metadata or present for the wrong agent.' );
    // Even the runtime the agent would inherit from the site is ignored.
    $session = $run( 'agents/create-conversation-session', array( 'agent' => $local ) )['session']['session_id'];
    $reply = $chat( $local, 'placement-site', $runtime( $remote ), array( 'session_id' => $session ) );
    $check( 'Answered on the site.' === $reply['reply'], 'The site handler did not answer.' );
    global $wpdb;
    $check( ! $wpdb->get_var( "SELECT id FROM {$wpdb->prefix}wp_coding_agents_inbound_events WHERE external_id = 'turn-placement-site'" ), 'The site turn queued a runtime event.' );
    $check( ! isset( wp_load_alloptions()['wp_coding_agents_runs_on_site'] ), 'The site placement option was autoloaded.' );
    $finish = static function ( array $turn ) use ( $run, $check ): void {
        $run( 'agents/set-chat-run-status', array_intersect_key( $turn['event']['attributes'], array( 'run_id' => 1, 'claim_token' => 1 ) ) + array( 'status' => 'completed' ) );
        $ack = $run( 'wp-coding-agents/ack-runtime-turn', array( 'claim_id' => $turn['id'], 'lease_token' => $turn['lease_token'] ) );
        $check( true === $ack['acknowledged'], 'The original runtime could not acknowledge its turn.' );
    };
    $leased = json_decode( file_get_contents( $args[1] ), true );
    $finish( $leased );
    $queued = $claim( $local );
    $check( 'placement-queued' === ( $queued['event']['attributes']['run_id'] ?? null ), 'The previously queued turn was lost.' );
    $finish( $queued );
    $chat( $remote, 'placement-runtime', $runtime( $remote ) );
    $still_remote = $claim( $remote );
    $check( 'placement-runtime' === ( $still_remote['event']['attributes']['run_id'] ?? null ), 'The unmarked agent did not route to its runtime.' );
    $finish( $still_remote );
} else {
    $run( 'wp-coding-agents/register-runtime-agent', $offer( $local ) );
    $check( WpCodingAgents_Runtime_Chat::has_runtime( $local ), 'Setting default did not allow registration again.' );
}
PHP
wp --user=agent eval-file "$TMP/check-placement.php" before "$TMP/placement-lease.json"
[ "$(wp --user=agent coding-agents runs-on placement-local)" = default ]
if wp --user=other coding-agents runs-on placement-local site || wp --user=agent coding-agents runs-on no-such-agent || wp --user=agent coding-agents runs-on placement-fixed site; then
  echo 'FAIL: unauthorized, unknown or fixed placement was accepted'; exit 1
fi
[ "$(wp --user=agent coding-agents runs-on placement-local site)" = site ]
[ "$(wp --user=agent coding-agents runs-on placement-local)" = site ]
wp --user=agent eval-file "$TMP/check-placement.php" marked "$TMP/placement-lease.json"
[ "$(wp --user=agent coding-agents runs-on placement-local default)" = default ]
wp --user=agent eval-file "$TMP/check-placement.php" default
wp --user=agent coding-agents runs-on placement-local site >/dev/null
wp --user=agent eval 'do_action( "wp_agent_deleted", "placement-local" );'
[ "$(wp --user=agent coding-agents runs-on placement-local)" = default ]
# Leave the original shared runtime setup intact for the rest of the suite.
wp --user=agent eval 'wp_get_ability( "wp-coding-agents/register-runtime-agent" )->execute( array( "agent_slug" => "placement-remote", "operation" => "remove" ) );'
rm "$SITE/wp-content/mu-plugins/test-placement.php"
step 'an agent marked to stay on the site is answered there, and its old runtime only finishes what it had'

# A person who has changes approved for them gets the result of what they ask for, and only they do.
cat > "$SITE/wp-content/mu-plugins/held-tool.php" <<'PHP'
<?php
use AgentsAPI\AI\Approvals\WP_Agent_Approval_Decision;
use AgentsAPI\AI\Approvals\WP_Agent_Pending_Action;
use AgentsAPI\AI\Approvals\WP_Agent_Pending_Action_Handler;
use function AgentsAPI\AI\Approvals\agents_get_pending_action_store;

add_filter( 'wp_agent_pending_action_handlers', static fn( array $handlers ) => $handlers + array( 'test/rename' => new class() implements WP_Agent_Pending_Action_Handler {
    public function can_resolve_pending_action( WP_Agent_Pending_Action $action, WP_Agent_Approval_Decision $decision, array $payload = array(), array $context = array() ): bool {
        return current_user_can( $action->get_metadata()['test_capability'] );
    }
    public function handle_pending_action( WP_Agent_Pending_Action $action, WP_Agent_Approval_Decision $decision, array $payload = array(), array $context = array() ): mixed {
        update_option( 'blogname', $action->get_apply_input()['name'] );
        return array( 'renamed' => $action->get_apply_input()['name'], 'applied_by' => get_current_user_id(), 'action_id' => $action->get_action_id() );
    }
} ) );
// The first set of cases isolates Agents API approvals; the real transport takes over below.
add_action( 'wp_abilities_api_init', static fn() => ! class_exists( DataMachine\Abilities\AgentToolAbilities::class ) && wp_register_ability( 'datamachine/run-agent-tool', array(
    'label' => 'Run', 'description' => 'Run', 'category' => 'agents-api', 'input_schema' => array( 'type' => 'object' ), 'permission_callback' => '__return_true',
    'execute_callback' => static function ( array $input ): array {
        $action = WP_Agent_Pending_Action::from_array( array( 'action_id' => 'act_' . wp_generate_uuid4(), 'kind' => 'test/rename', 'summary' => 'Rename the site', 'preview' => array(), 'apply_input' => $input['parameters'], 'agent' => $input['agent_slug'], 'metadata' => array( 'always_ask' => 'always-ask' === $input['tool'], 'test_capability' => 'editor-ok' === $input['tool'] ? 'edit_posts' : 'manage_options' ), 'created_at' => gmdate( 'c' ) ) + array_filter( array( 'session_id' => AgentsAPI\AI\Abilities\WP_Agent_Ability_Dispatcher::current_session_id() ) ) );
        agents_get_pending_action_store()->store( $action );
        $held = $action->to_approval_envelope();
        return 'nested' === $input['tool'] ? array( 'success' => true, 'result' => $held ) : $held;
    },
) ) );
PHP
cat > "$TMP/ask.php" <<'PHP'
<?php
// Usage: ask.php <who wrote it> <run id>. Prints the conversation, with the agent's runtime holding the turn.
global $wpdb;
list( $by, $run_id ) = $args;
$agent = get_user_by( 'login', 'agent' );
$run   = static function ( string $name, array $input ) {
    $result = wp_get_ability( $name )->execute( $input );
    if ( is_wp_error( $result ) ) { WP_CLI::error( $name . ': ' . $result->get_error_message() ); }
    return $result;
};
// Finish what an earlier case left open.
$wpdb->query( "UPDATE {$wpdb->prefix}wp_coding_agents_inbound_events SET status = 'acked' WHERE status IN ('queued', 'leased')" );
remove_all_filters( 'wp_coding_agents_site_started_turn_refusal' );
add_filter( 'wp_coding_agents_site_starts_runtime', '__return_true' );
if ( 'cron' === $by ) { add_filter( 'wp_doing_cron', '__return_true' ); }
if ( in_array( $by, array( 'admin', 'editor' ), true ) ) {
    wp_set_current_user( get_user_by( 'login', $by )->ID );
}
$session = $run( 'agents/chat', array( 'agent' => 'lead', 'message' => 'Rename the site', 'run_id' => $run_id ) )['session_id'];
wp_set_current_user( $agent->ID );
$turn    = $run( 'wp-coding-agents/claim-runtime-turn', array( 'runtime_id' => 'user-' . $agent->ID . '-lead' ) )['claim'];
if ( $session !== $turn['event']['conversation_id'] ) { WP_CLI::error( 'The runtime holds another turn.' ); }
if ( 'joined' === $by ) {
    WpCodingAgents_Inbound_Events::submit( array( 'source' => 'agents-api', 'external_id' => 'input-' . $run_id, 'type' => 'chat_input', 'conversation_id' => $session, 'runtime_id' => $turn['event']['runtime_id'], 'message' => 'input', 'attributes' => array( 'run_id' => $run_id, 'actor_user_id' => (string) get_user_by( 'login', 'other' )->ID ) ) );
}
WP_CLI::line( $session );
PHP
cat > "$TMP/check-held.php" <<'PHP'
<?php
use function AgentsAPI\AI\Approvals\agents_get_pending_action_store;

list( $file, $login, $outcome ) = $args;
$result = json_decode( file_get_contents( $file ), true );
$id = $result['action_id'] ?? $result['payload']['action_id'];
$record = agents_get_pending_action_store()->find( $id );
$person = get_user_by( 'login', $login )->ID;
if ( null === $record || $person !== $record['user_id'] || 'user:' . $person !== $record['action']->get_creator() ) {
    WP_CLI::error( 'The request was not raised for ' . $login );
}
$action = $record['action'];
if ( 'after' === $outcome ) {
    if ( $person !== $result['applied_by'] || 'accepted' !== $action->get_status() || 'user:' . $person !== $action->get_resolver() ) {
        WP_CLI::error( 'The request was not approved and applied as ' . $login );
    }
    return;
}
if ( 'pending' !== $action->get_status() ) { WP_CLI::error( 'The request did not stay pending.' ); }
// Simulate an authenticated session to check the decisions offered to each viewer.
$GLOBALS['wp_rest_auth_cookie'] = true;
foreach ( array_unique( array( $person, get_current_user_id() ) ) as $viewer ) {
    wp_set_current_user( $viewer );
    $visible = wp_get_ability( 'agents/get-pending-action' )->execute( array( 'action_id' => $id ) );
    if ( empty( $visible['action'] ) ) { WP_CLI::error( 'The pending request is not visible to user ' . $viewer ); }
    $may_accept = in_array( 'accepted', $visible['action']['allowed_decisions'], true );
    if ( $may_accept !== user_can( $viewer, $action->get_metadata()['test_capability'] ) ) { WP_CLI::error( 'The decision does not respect user ' . $viewer . ' permissions.' ); }
}
PHP
held() { # name, account mode, who wrote it, run ID, tool, expected site name, [request owner]
  local session got
  wp --user=agent eval "AgentsAPI\\AI\\Approvals\\agents_set_approval_mode( get_current_user_id(), '$2' );"
  wp option update blogname before --quiet
  session="$(wp --user=agent eval-file "$TMP/ask.php" "$3" "$4")"
  [ "$3" != elsewhere ] || session=''
  printf '%s' '{"name":"after"}' | WP_AGENT_SESSION_ID="$session" wp --user=agent coding-agents tools run "$5" --agent=lead > "$TMP/held.json"
  got="$(wp option get blogname)"
  [ "$got" = "$6" ] || { echo "FAIL: $1: the site is called $got, expected $6: $(cat "$TMP/held.json")"; exit 1; }
  if [ "$6" = after ]; then grep -Fq '"renamed":"after"' "$TMP/held.json"; else grep -Fq approval_required "$TMP/held.json"; fi
  if [ -n "${7:-}" ]; then wp --user=agent eval-file "$TMP/check-held.php" "$TMP/held.json" "$7" "$6"; fi
}
held 'approved for them'           approve person    run-a             plain  after
held 'approved inside a result'    approve person    run-b             nested after
held 'asked by default'            ask     person    run-c             plain  before
held 'started in the background'   approve cron      run-d             plain  before
held 'someone else joined'         approve joined    run-e             plain  before
held 'outside the turn'            approve elsewhere run-f             plain  before
wp user create admin admin@example.test --role=administrator --porcelain >/dev/null
wp user create editor editor@example.test --role=editor --porcelain >/dev/null
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
// The approval-mode ability requires an authenticated session, not just WP-CLI --user.
$GLOBALS["wp_rest_auth_cookie"] = true;
$mode = wp_get_ability( "agents/set-approval-mode" )->execute( array( "agent" => "lead", "scope" => "agent", "mode" => "approve" ) );
if ( is_wp_error( $mode ) ) { WP_CLI::error( $mode->get_error_message() ); }
'
held 'approved as another administrator' ask     admin   run-admin        plain      after  admin
held 'always ask'                        approve admin   run-always-ask   always-ask before admin
wp --user=admin eval 'AgentsAPI\AI\Approvals\agents_set_approval_mode( get_current_user_id(), "ask", "lead" );'
held 'the asker chose ask'               approve admin  run-ask          plain before admin
held 'an automation wrote it'            approve person datamachine-job-7 plain before agent
step 'a held change uses the effective mode, permissions and identity of the turn asker; other turns still wait'

# Use the actual person-aware Data Machine transport on the same real site.
if [ -z "${DATA_MACHINE_DIR:-}" ]; then
  curl -fsSL -o "$TMP/data-machine.zip" https://github.com/Extra-Chill/data-machine/releases/download/data-machine-v0.314.0/data-machine.zip
  unzip -q "$TMP/data-machine.zip" -d "$TMP"
  DATA_MACHINE_DIR="$TMP/data-machine"
fi
rm -rf "$SITE/wp-content/plugins/data-machine"
cp -R "$DATA_MACHINE_DIR" "$SITE/wp-content/plugins/data-machine"
rm -rf "$SITE/wp-content/plugins/data-machine/vendor/wordpress/agents-api"
cp -R "$AGENTS_API_DIR" "$SITE/wp-content/plugins/data-machine/vendor/wordpress/agents-api"
wp plugin deactivate data-machine --quiet
wp --user=agent plugin activate data-machine --quiet

# These abilities exercise the real Data Machine permission checks, execution and approvals.
cat > "$SITE/wp-content/mu-plugins/person-tools.php" <<'PHP'
<?php
use AgentsAPI\AI\Approvals\WP_Agent_Pending_Action;
use function AgentsAPI\AI\Approvals\agents_get_pending_action_store;

add_action( 'wp_abilities_api_init', static function () {
    foreach ( array( 'record-editor' => 'edit_posts', 'record-admin' => 'manage_options', 'record-confirm' => 'edit_posts' ) as $name => $cap ) {
        wp_register_ability( 'test/' . $name, array(
            'label' => $name, 'description' => $name, 'category' => 'agents-api',
            'permission_callback' => static fn() => current_user_can( $cap ),
            'execute_callback' => static function () use ( $name, $cap ): array {
                if ( 'record-editor' === $name ) {
                    return array( 'ran_as' => get_current_user_id() );
                }
                $action = WP_Agent_Pending_Action::from_array( array(
                    'action_id' => 'act_' . wp_generate_uuid4(), 'kind' => 'test/rename', 'summary' => 'Rename the site',
                    'preview' => array(), 'apply_input' => array( 'name' => 'confirmed' ), 'agent' => 'lead',
                    'metadata' => array( 'always_ask' => 'record-confirm' === $name, 'test_capability' => $cap ),
                    'session_id' => AgentsAPI\AI\Abilities\WP_Agent_Ability_Dispatcher::current_session_id(), 'created_at' => gmdate( 'c' ),
                ) );
                agents_get_pending_action_store()->store( $action );
                return $action->to_approval_envelope();
            },
        ) );
    }
} );
add_filter( 'datamachine_ability_tool_projections', static function ( array $tools ): array {
    foreach ( array( 'record-editor' => 'record-editor', 'record-admin' => 'record-admin', 'record-confirm' => 'record-confirm', 'bash' => 'record-editor', 'denied' => 'record-editor' ) as $name => $ability ) {
        $tools[$name] = array( 'ability' => 'test/' . $ability, 'modes' => array( 'runtime' ) );
    }
    return $tools;
} );
add_filter( 'wp_register_ability_args', static function ( array $args, string $name ): array {
    if ( getenv( 'TEST_OLD_DATA_MACHINE' ) && 'datamachine/run-agent-tool' === $name ) {
        unset( $args['input_schema']['properties']['person_id'] );
    }
    return $args;
}, 10, 2 );
PHP
cat > "$TMP/create-tool-agent.php" <<'PHP'
<?php
$repo = new DataMachine\Core\Database\Agents\Agents();
$id = $repo->create_if_missing( 'lead', 'Lead', get_current_user_id() );
if ( ! $id ) { WP_CLI::error( 'Could not create the agent.' ); }
// A second runtime agent has no policy: administrators should still see no tool limit there.
if ( ! $repo->create_if_missing( 'helper', 'Helper', get_current_user_id() ) ) { WP_CLI::error( 'Could not create the helper.' ); }
if ( ! $repo->update_agent( $id, array( 'agent_config' => array( 'tool_policy' => array( 'mode' => 'allow', 'tools' => array( 'record-editor', 'record-admin', 'record-confirm', 'bash' ) ) ) ) ) ) {
    WP_CLI::error( 'Could not set the tool policy.' );
}
PHP
wp --user=agent eval-file "$TMP/create-tool-agent.php"
# Data Machine supplies its own agent access store once the real plugin is active.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
$result = wp_get_ability( "agents/grant-agent-access" )->execute( array( "agent" => "lead", "user_id" => get_user_by( "login", "editor" )->ID, "role" => "operator" ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
'

check_access_tools() {
  # shellcheck disable=SC2016 # PHP code, expanded by WordPress.
  wp --user="$1" eval '
  add_filter( "datamachine_trusted_runtime_context", "__return_false" );
  $turn = array( "agent" => getenv( "TEST_AGENT" ) ?: "lead" );
  echo wp_json_encode( array(
      "can_chat"   => AgentsAPI\AI\Connectors\agents_chat_permission( $turn ),
      "chat_tools" => AgentsAPI\AI\Connectors\agents_chat_tools( $turn + array( "session_id" => (string) getenv( "TEST_SESSION" ) ) ),
  ) );
  ' > "$TMP/access.json"
  python3 - "$TMP/access.json" "$2" "$3" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
expected = json.loads(sys.argv[3])
assert result['can_chat'] == json.loads(sys.argv[2]), result
actual = result['chat_tools']
assert actual == expected or (isinstance(actual, list) and isinstance(expected, list) and sorted(actual) == sorted(expected)), result
PY
}
TEST_AGENT=helper check_access_tools admin true null
check_access_tools other false '[]'
check_access_tools editor true '[]'
session="$(wp --user=agent eval-file "$TMP/ask.php" admin run-admin-tools)"
TEST_SESSION="$session" check_access_tools editor true '[]'
step 'an editor gets no tools without a turn of their own, which a tool would need to know who asks'

session="$(wp --user=agent eval-file "$TMP/ask.php" editor run-editor-tools)"
TEST_SESSION="$session" check_access_tools editor true '["record-editor","record-admin","record-confirm"]'
step 'an editor is never offered Pi tools, even when a site tool is called bash'

turn_tools() { WP_AGENT_SESSION_ID="$session" wp --user=agent coding-agents tools "$@" --agent=lead; }
run_tool() { printf '%s' '{}' | turn_tools run "$1"; }
turn_tools list > "$TMP/site-tools.json"
python3 - "$TMP/site-tools.json" <<'PY'
import json, sys
assert sorted(tool['name'] for tool in json.load(open(sys.argv[1]))) == ['record-admin', 'record-confirm', 'record-editor']
PY
run_tool record-editor > "$TMP/tool-result.json"
python3 - "$TMP/tool-result.json" "$(wp user get editor --field=ID)" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result['success'] and result['result']['ran_as'] == int(sys.argv[2]), result
PY
step 'the turn lists the same site tools and runs them as the editor'

# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
pending_rows() { wp eval '
    global $wpdb;
    $store = AgentsAPI\AI\Approvals\agents_get_pending_action_store();
    if ( ! $store->maybe_install_schema() ) { WP_CLI::error( "Could not install the pending actions table." ); }
    $count = $wpdb->get_var( "SELECT COUNT(*) FROM " . $store->table_name() );
    if ( null === $count ) { WP_CLI::error( "Could not count pending actions." ); }
    echo (int) $count;
'; }
before="$(pending_rows)"
run_tool record-admin > "$TMP/tool-result.json"
python3 - "$TMP/tool-result.json" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert not result['success'] and 'permission' in result['error'], result
PY
[ "$before" = "$(pending_rows)" ]
step 'the editor gets a permission refusal in words, with no pending action'

run_tool record-confirm > "$TMP/tool-result.json"
cat > "$TMP/confirm-tool.php" <<'PHP'
<?php
use function AgentsAPI\AI\Approvals\agents_get_pending_action_store;

$held = json_decode( file_get_contents( $args[0] ), true )['result'];
$id = $held['payload']['action_id'];
$record = agents_get_pending_action_store()->find( $id );
$person = get_current_user_id();
if ( $person !== $record['user_id'] || 'user:' . $person !== $record['action']->get_creator() || 'pending' !== $record['action']->get_status() ) {
    WP_CLI::error( 'The pending change does not belong to the editor.' );
}
$GLOBALS['wp_rest_auth_cookie'] = true;
$result = wp_get_ability( 'agents/resolve-pending-action' )->execute( array( 'action_id' => $id, 'decision' => 'accepted' ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
if ( $person !== ( $result['result']['applied_by'] ?? null ) || 'confirmed' !== get_option( 'blogname' ) ) {
    WP_CLI::error( 'The editor did not apply the change.' );
}
PHP
wp --user=editor eval-file "$TMP/confirm-tool.php" "$TMP/tool-result.json"
step 'a held change belongs to the editor, who can confirm it themselves'

session="$(wp --user=agent eval-file "$TMP/ask.php" editor datamachine-job-editor)"
[ "$(turn_tools list)" = '[]' ]
run_tool record-editor > "$TMP/tool-result.json"
grep -Fq 'not answering a message from one identifiable person' "$TMP/tool-result.json"
step 'an automated turn for an editor has no tools'

session=private-chat-its-host-runs
[ "$(turn_tools list)" != '[]' ]
run_tool record-editor > "$TMP/tool-result.json"
grep -Fq '"success":true' "$TMP/tool-result.json"
step 'a private chat its host runs, with no turn on the site, has the tools of the runtime account'

# Use the actual Abilities REST route and WordPress application password authentication.
wp config set WP_ENVIRONMENT_TYPE local --quiet
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
php -S "127.0.0.1:$port" -t "$SITE" > "$TMP/rest.log" 2>&1 &
rest_pid=$!
rest="http://127.0.0.1:$port/index.php?rest_route="
for attempt in {1..50}; do
  if curl -fsS --max-time 1 "$rest/" > /dev/null 2>&1; then break; fi
  sleep 0.1
done
admin_auth="admin:$(wp user application-password create admin private-turn --porcelain)"
agent_auth="agent:$(wp user application-password create agent private-turn --porcelain)"
editor_auth="editor:$(wp user application-password create editor private-turn --porcelain)"
private_turn() {
  local status
  status="$(curl -sS --max-time 10 -u "$1" -H 'Content-Type: application/json' -o "$TMP/private-turn.json" -w '%{http_code}' \
    --data "{\"input\":{\"agent\":\"lead\",\"session_id\":\"$session\",\"state\":\"$2\"}}" "$rest/wp-abilities/v1/abilities/wp-coding-agents/private-turn/run")"
  [ "$status" = "${3:-200}" ] || { printf 'FAIL: private turn %s (%s): ' "$2" "$status"; head -c 1000 "$TMP/private-turn.json"; exit 1; }
}
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
private_asker() { TEST_SESSION="$session" wp eval 'echo WpCodingAgents_Inbound_Events::turn_asker( "lead", getenv( "TEST_SESSION" ) );'; }

# The runtime account is not the administrator who chose the approval mode.
wp --user=agent eval 'AgentsAPI\AI\Approvals\agents_set_approval_mode( get_current_user_id(), "ask", "lead" );'
for mode in approve ask; do
  session="private-admin-$mode"
  wp --user=admin coding-agents session push "$session" --agent=lead --porcelain < "$FIXTURE" > /dev/null
  wp --user=admin eval "AgentsAPI\\AI\\Approvals\\agents_set_approval_mode( get_current_user_id(), '$mode', 'lead' );"
  private_turn "$admin_auth" started
  wp option update blogname before --quiet
  run_tool record-admin > "$TMP/tool-result.json"
  if [ "$mode" = approve ]; then
    [ "$(wp option get blogname)" = confirmed ]
    python3 - "$TMP/tool-result.json" "$(wp user get admin --field=ID)" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result['success'] and result['result']['applied_by'] == int(sys.argv[2]), result
PY
  else
    [ "$(wp option get blogname)" = before ]
    grep -Fq approval_required "$TMP/tool-result.json"
    private_turn "$agent_auth" started 403
    private_turn "$agent_auth" ended 403
    [ "$(private_asker)" = "$(wp user get admin --field=ID)" ]
    step 'another administrator cannot start or end a private turn they do not own'
  fi
  step "a private turn respects the administrator's effective $mode mode"
  private_turn "$admin_auth" ended
  [ "$(private_asker)" = 0 ]
done
step 'ending a private turn clears the asker'

session=private-editor
private_turn "$editor_auth" started
private_turn "$agent_auth" started 403
TEST_SESSION="$session" check_access_tools editor true '["record-editor","record-admin","record-confirm"]'
turn_tools list > "$TMP/site-tools.json"
python3 - "$TMP/site-tools.json" <<'PY'
import json, sys
assert sorted(tool['name'] for tool in json.load(open(sys.argv[1]))) == ['record-admin', 'record-confirm', 'record-editor']
PY
run_tool record-editor > "$TMP/tool-result.json"
python3 - "$TMP/tool-result.json" "$(wp user get editor --field=ID)" <<'PY'
import json, sys
result = json.load(open(sys.argv[1]))
assert result['success'] and result['result']['ran_as'] == int(sys.argv[2]), result
PY
step 'a private turn lists the mediated tools and runs them as the editor'

# Expire the record without sleeping: check its original deadline first.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
TEST_SESSION="$session" wp eval '
$key = hash( "sha256", getenv( "TEST_SESSION" ) );
$name = "wp_coding_agents_private_turns";
$turns = json_decode( get_option( $name ), true );
if ( $turns[$key]["expires"] <= time() || $turns[$key]["expires"] > time() + 15 * MINUTE_IN_SECONDS || isset( wp_load_alloptions()[$name] ) ) {
    WP_CLI::error( "Expected a private, non-autoloaded record with a deadline of at most 15 minutes." );
}
$turns[$key]["expires"] = time();
update_option( $name, wp_json_encode( $turns ), false );
'
[ "$(private_asker)" = 0 ]
step 'an expired private turn has no asker'

for number in {1..20}; do
  session="private-quota-$number"
  private_turn "$admin_auth" started
done
# Refreshing a turn replaces it and moves it to the newest end of the quota.
session=private-quota-1
private_turn "$admin_auth" started
session=private-quota-21
private_turn "$admin_auth" started
session=private-quota-2
[ "$(private_asker)" = 0 ]
session=private-quota-1
[ "$(private_asker)" = "$(wp user get admin --field=ID)" ]
step 'a private turn replaces its earlier record and the oldest of more than 20 is dropped'

session=channel-session
private_turn "$agent_auth" started 403
session="$(wp --user=agent eval-file "$TMP/ask.php" admin run-private-site-owned)"
private_turn "$admin_auth" started 403
step 'neither channels nor site-managed conversations can start a private turn'

# Even a CLI invocation with a user and REST-like globals cannot record a turn.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=admin eval '
define( "REST_REQUEST", true );
$GLOBALS["wp_rest_auth_cookie"] = true;
$result = wp_get_ability( "wp-coding-agents/private-turn" )->execute( array( "agent" => "lead", "session_id" => "private-cli", "state" => "started" ) );
if ( ! is_wp_error( $result ) || WpCodingAgents_Inbound_Events::turn_asker( "lead", "private-cli" ) ) { WP_CLI::error( "WP-CLI started a private turn." ); }
'
step 'WP-CLI cannot record a private turn'

session="$(wp --user=agent eval-file "$TMP/ask.php" editor run-editor-old-data-machine)"
TEST_SESSION="$session" TEST_OLD_DATA_MACHINE=1 check_access_tools editor true '[]'
[ "$(TEST_OLD_DATA_MACHINE=1 turn_tools list)" = '[]' ]
TEST_OLD_DATA_MACHINE=1 run_tool record-editor > "$TMP/tool-result.json"
grep -Fq 'cannot run tools as the person who asked' "$TMP/tool-result.json"
step 'an older Data Machine without person_id leaves an editor with no tools'

claimed_session="$session"
session=private-editor-revoked
private_turn "$editor_auth" started
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
$result = wp_get_ability( "agents/revoke-agent-access" )->execute( array( "agent" => "lead", "user_id" => get_user_by( "login", "editor" )->ID ) );
if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
'
[ "$(private_asker)" = 0 ]
[ "$(turn_tools list)" = '[]' ]
run_tool record-editor > "$TMP/tool-result.json"
grep -Fq 'not answering a message from one identifiable person' "$TMP/tool-result.json"
private_turn "$editor_auth" ended
step 'revoking chat access clears private turn attribution without lending the runtime account access'

session="$claimed_session"
[ "$(turn_tools list)" = '[]' ]
if run_tool record-confirm > "$TMP/tool-result.json" 2>&1; then
  echo 'FAIL: an editor who lost chat access ran a site tool'; exit 1
fi
grep -Fq 'does not have permission to chat' "$TMP/tool-result.json"
step 'revoking chat access also removes tools from an already claimed turn'

echo 'PASS: runtime sessions round-trip through the site-local runtime table'
