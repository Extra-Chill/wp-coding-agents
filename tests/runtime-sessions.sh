#!/bin/bash
# End-to-end: `wp coding-agents session push|pull|list|migrate` against a real WordPress
# with Agents API and its table conversation store, including the migration of
# sessions saved by the earlier posts backend.
#
# Builds a throwaway SQLite-backed site. Inputs default to downloads and can be
# pointed at local copies for offline runs:
#   WP_CLI_PHAR, AGENTS_API_DIR, SQLITE_INTEGRATION_DIR, WP_CLI_CACHE_DIR.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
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
cp -R "$AGENTS_API_DIR" "$SITE/wp-content/plugins/agents-api"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://runtime-sessions.test --title=t --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet
wp user create other other@example.test --role=author --porcelain >/dev/null
wp plugin activate agents-api --quiet

# The installer copies the template mu-plugin into place.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/runtime-sessions.sh"
log() { :; }
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
session_rows() { wp eval 'global $wpdb; echo (int) $wpdb->get_var( "SELECT COUNT(*) FROM {$wpdb->prefix}agents_api_sessions" );'; }
# shellcheck disable=SC2016
session_posts() { wp eval 'global $wpdb; echo (int) $wpdb->get_var( "SELECT COUNT(*) FROM {$wpdb->posts} WHERE post_type = \"agents_api_session\"" );'; }

# 0. A session saved while the site still used the posts backend.
SITE_PATH="$SITE"
DRY_RUN=false
runtime_mu_plugin_install wp-coding-agents-runtime-sessions.php 'Runtime sessions'
cmp "$SCRIPT_DIR/templates/wp-coding-agents-runtime-sessions.php" "$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
step 'installer synced the runtime sessions mu-plugin'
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
if ( false === $wpdb->query( "ALTER TABLE {$table} ADD COLUMN user_id bigint unsigned NOT NULL DEFAULT 0, ADD COLUMN conversation varbinary(191) NOT NULL DEFAULT ''" ) ||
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
if ( in_array( 'conversation', $columns, true ) || in_array( 'user_id', $columns, true ) ) {
    WP_CLI::error( 'Legacy mapping columns were not dropped.' );
}
PHP
wp eval-file "$TMP/check-rename.php" "$old_id" "$legacy_migrate"
[ "$(wp option get wp_coding_agents_runtime_sessions_migrated)" = '2' ]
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
rm "$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
installed="$(EXTERNAL_WORDPRESS=true WORDPRESS_MOUNT="$SITE" WORDPRESS_PATH="$SITE" WORDPRESS_USER=agent runtime_sessions_install 2>&1)"
[ -z "$installed" ]
cmp "$SCRIPT_DIR/templates/wp-coding-agents-runtime-sessions.php" "$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
touch "$TMP/allow-migration"
for ((attempt = 0; attempt < 100; attempt++)); do
  [ "$(wp option get wp_coding_agents_runtime_sessions_migrated 2>/dev/null)" != '2' ] || break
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

# 3. A second push updates the same session.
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
step 'push can reuse the conversation ID after its Agents API session is deleted'

echo 'PASS: runtime sessions round-trip through the site-local runtime table'
