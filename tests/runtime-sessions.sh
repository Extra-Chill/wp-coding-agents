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
$raw_row = $wpdb->get_row( $wpdb->prepare( "SELECT conversation, encoding, bytes, sha256 FROM {$wpdb->prefix}wp_coding_agents_runtime_sessions WHERE session_id = %s", $args[0] ), ARRAY_A );
$raw = file_get_contents( $args[2] );
if ( $args[1] !== ( $metadata['runtime_conversation'] ?? null ) || array_key_exists( 'wp_coding_agents_runtime', $metadata ) ||
     $args[1] !== ( $raw_row['conversation'] ?? null ) || 'gzip+base64' !== $raw_row['encoding'] ||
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
legacy_migrate="$(wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-migrate '2020-01-01 00:00:00')"
legacy_push="$(wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-push '2020-01-02 00:00:00')"
legacy_other="$(wp --user=other eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-other '2020-01-03 00:00:00')"
wp --user=agent coding-agents session pull legacy-push | cmp "$FIXTURE" -
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
$result = wp_get_ability( "agents/list-conversation-sessions" )->execute( array() );
if ( is_wp_error( $result ) || 3 !== count( $result["sessions"] ) || str_contains( wp_json_encode( $result ), "wp_coding_agents_runtime" ) ) {
    WP_CLI::error( "Expected all three Agents API sessions without their private metadata." );
}'
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
global $wpdb;
if ( 1 !== $wpdb->update( $wpdb->prefix . "wp_coding_agents_runtime_sessions", array( "updated_at" => "2020-01-01 12:00:00" ), array( "user_id" => get_current_user_id() ) ) ) {
    WP_CLI::error( "Could not set the runtime update time." );
}'
[ "$(wp --user=agent coding-agents session list)" = $'legacy-push\nconv-legacy\nlegacy-migrate' ]
[ "$(wp --user=other coding-agents session list)" = legacy-other ]
step 'list includes unmigrated sessions, newest first and scoped to their owner'

[ "$(wp coding-agents session migrate --batch=1)" = 'Migrated: 1. Remaining: 2.' ]
[ "$(wp --user=agent coding-agents session list)" = $'legacy-migrate\nlegacy-push\nconv-legacy' ]
# Also exercise an ID present in both sources, as during an interrupted migration.
legacy_duplicate="$(wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-migrate '2020-01-01 00:00:00')"
[ "$(wp --user=agent coding-agents session list)" = $'legacy-migrate\nlegacy-push\nconv-legacy' ]
cat > "$TMP/delete-session.php" <<'PHP'
<?php
if ( ! AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store()->delete_session( $args[0] ) ) {
    WP_CLI::error( 'Could not delete the duplicate fixture.' );
}
PHP
wp eval-file "$TMP/delete-session.php" "$legacy_duplicate"
step 'after partial migration, migrated and unmigrated IDs each appear once'
wp eval-file "$TMP/check-storage.php" "$legacy_migrate" legacy-migrate "$FIXTURE" check-transcript
wp --user=agent coding-agents session pull legacy-migrate | cmp "$FIXTURE" -
[ "$(wp --user=agent coding-agents session push legacy-push --porcelain < "$FIXTURE")" = "$legacy_push" ]
wp eval-file "$TMP/check-storage.php" "$legacy_push" legacy-push "$FIXTURE"
[ "$(wp coding-agents session migrate)" = 'Migrated: 1. Remaining: 0.' ]
wp eval-file "$TMP/check-storage.php" "$legacy_other" legacy-other "$FIXTURE" check-transcript
[ "$(wp option get wp_coding_agents_runtime_sessions_migrated)" = 'done' ]
# A legacy-only row must not be listed once the site is marked done.
legacy_ignored="$(wp --user=agent eval-file "$TMP/seed-legacy.php" "$FIXTURE" legacy-ignored '2020-01-04 00:00:00')"
[ "$(wp --user=agent coding-agents session list)" = $'legacy-push\nlegacy-migrate\nconv-legacy' ]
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
step 'bounded migration and push move legacy blobs in place; repeat migration does not scan'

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
  [ "$(wp option get wp_coding_agents_runtime_sessions_migrated 2>/dev/null)" != 'done' ] || break
  sleep 0.05
done
[ "$attempt" -lt 100 ] || { echo 'FAIL: background migration did not complete'; exit 1; }
wp eval-file "$TMP/check-storage.php" "$legacy_ignored" legacy-ignored "$FIXTURE" check-transcript
wp eval-file "$TMP/delete-session.php" "$legacy_ignored"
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
[[ "$first" =~ ^[0-9a-f-]{36}$ ]] || { echo "FAIL: push returned '$first'"; exit 1; }
wp eval-file "$TMP/check-storage.php" "$first" conv-962 "$FIXTURE"
step "push created session $first without storing the blob in session metadata"

# 2. Pull is byte-identical.
wp --user=agent coding-agents session pull conv-962 > "$TMP/pulled.jsonl"
cmp "$FIXTURE" "$TMP/pulled.jsonl"
step "pull is byte-identical ($(wc -c < "$FIXTURE") bytes)"

# 3. A second push updates the same session, including after a schema upgrade.
# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp eval '
global $wpdb;
if ( false === $wpdb->query( "ALTER TABLE {$wpdb->prefix}wp_coding_agents_runtime_sessions DROP COLUMN pushed_messages" ) ) {
    WP_CLI::error( "Could not recreate the previous schema." );
}
update_option( "wp_coding_agents_runtime_sessions_schema", 1 );'
{ cat "$FIXTURE"; printf '%s\n' '{"type":"message","id":"ffff0001","parentId":"0216e280","timestamp":"2026-12-05T16:20:00.000Z","message":{"role":"user","content":"Thanks!","timestamp":1796487600000}}'; } > "$TMP/grown.jsonl"
second="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$TMP/grown.jsonl")"
[ "$first" = "$second" ] || { echo "FAIL: second push created $second instead of updating $first"; exit 1; }
wp --user=agent coding-agents session pull conv-962 | cmp "$TMP/grown.jsonl" -
[ "$(session_rows)" = 5 ] && [ "$(session_posts)" = 0 ] || { echo "FAIL: expected 5 table sessions and no posts, found $(session_rows) and $(session_posts)"; exit 1; }
step 'second push updated the same session'

# 4. List and get show the runtime conversation ID, not the raw file.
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
for response in (listed_session, session):
    assert response["metadata"]["runtime_conversation"] == "conv-962"
for response in [*listed, session]:
    assert "wp_coding_agents_runtime" not in response["metadata"], "Private runtime metadata leaked"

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
step 'Agents API list and get expose the runtime conversation ID but not the private blob'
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
[ "$(wp --user=agent coding-agents session list | sort | tr '\n' ' ')" = 'conv-962 conv-962-large conv-legacy legacy-migrate legacy-push ' ] || { echo "FAIL: list printed '$(wp --user=agent coding-agents session list | tr '\n' ' ')'"; exit 1; }
[ "$(wp --user=other coding-agents session list)" = 'legacy-other' ] || { echo 'FAIL: another user listed the sessions'; exit 1; }
step 'list names the stored conversations, for their owner only'

# Sessions are private: another user neither sees nor reads it.
set +e
wp --user=other coding-agents session pull conv-962 > /dev/null 2>&1; other_status=$?
# 5. Unknown conversation reports not found.
wp --user=agent coding-agents session pull conv-unknown > "$TMP/unknown.out" 2> "$TMP/unknown.err"; unknown_status=$?
set -e
[ "$other_status" = 3 ] || { echo "FAIL: another user's pull exited $other_status, want 3"; exit 1; }
step "another user's pull reports not found"
[ "$unknown_status" = 3 ] || { echo "FAIL: unknown pull exited $unknown_status, want 3"; cat "$TMP/unknown.err"; exit 1; }
[ ! -s "$TMP/unknown.out" ] && grep -Fq 'No stored session for conversation conv-unknown' "$TMP/unknown.err"
step 'unknown conversation pull exits 3 (not found)'

other_id="$(wp --user=other coding-agents session push conv-962 --porcelain < "$FIXTURE")"
[ "$other_id" != "$first" ]
wp --user=other coding-agents session pull conv-962 | cmp "$FIXTURE" -
wp --user=agent coding-agents session pull conv-962 | cmp "$TMP/grown.jsonl" -
step 'two users can push and pull different files under the same conversation ID'

# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval 'global $wpdb; if ( false === $wpdb->update( $wpdb->prefix . "wp_coding_agents_runtime_sessions", array( "sha256" => str_repeat( "0", 64 ) ), array( "user_id" => get_current_user_id() ) ) ) { WP_CLI::error( "Could not corrupt the checksum." ); }'
if wp --user=agent coding-agents session pull conv-962 > "$TMP/corrupt.out" 2> "$TMP/corrupt.err"; then
  echo 'FAIL: pull accepted a corrupt checksum'; exit 1
fi
[ ! -s "$TMP/corrupt.out" ]
grep -Fq 'failed its integrity check' "$TMP/corrupt.err"
step 'pull rejects a checksum mismatch without emitting raw data'

# shellcheck disable=SC2016 # PHP code, expanded by WordPress.
wp --user=agent eval '
$store = AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions::get_store();
$scope = AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope::from_parts( "site", (string) get_current_blog_id() );
foreach ( $store->list_sessions( $scope, get_current_user_id() ) as $session ) {
    if ( "conv-962" === ( $session["metadata"]["runtime_conversation"] ?? null ) && $store->delete_session( $session["session_id"] ) ) { return; }
}
WP_CLI::error( "Could not delete the Agents API session." );'
if wp --user=agent coding-agents session list | grep -Fxq 'conv-962'; then
  echo 'FAIL: list returned a deleted conversation'; exit 1
fi
replacement="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$FIXTURE")"
[ "$replacement" != "$first" ]
wp --user=agent coding-agents session pull conv-962 | cmp "$FIXTURE" -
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
wp --user=agent eval-file "$TMP/append-other-agent.php" "$shared"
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
assert session["metadata"]["runtime_conversation"] == "shared"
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
step 'push appends newly projected messages with authors and preserves the other agent reply'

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

echo 'PASS: runtime sessions round-trip through the site-local runtime table'
