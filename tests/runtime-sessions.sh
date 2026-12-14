#!/bin/bash
# End-to-end: `wp coding-agents session push|pull|list` against a real WordPress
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
SITE_PATH="$SITE" DRY_RUN=false runtime_sessions_install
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
step 'the posts-backend session moved into the table, byte-identical'

# 1. Push a real Pi session.
first="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$FIXTURE")"
[[ "$first" =~ ^[0-9a-f-]{36}$ ]] || { echo "FAIL: push returned '$first'"; exit 1; }
step "push created session $first"

# 2. Pull is byte-identical.
wp --user=agent coding-agents session pull conv-962 > "$TMP/pulled.jsonl"
cmp "$FIXTURE" "$TMP/pulled.jsonl"
step "pull is byte-identical ($(wc -c < "$FIXTURE") bytes)"

# 3. A second push updates the same session.
{ cat "$FIXTURE"; printf '%s\n' '{"type":"message","id":"ffff0001","parentId":"0216e280","timestamp":"2026-12-05T16:20:00.000Z","message":{"role":"user","content":"Thanks!","timestamp":1796487600000}}'; } > "$TMP/grown.jsonl"
second="$(wp --user=agent coding-agents session push conv-962 --porcelain < "$TMP/grown.jsonl")"
[ "$first" = "$second" ] || { echo "FAIL: second push created $second instead of updating $first"; exit 1; }
wp --user=agent coding-agents session pull conv-962 | cmp "$TMP/grown.jsonl" -
[ "$(session_rows)" = 2 ] && [ "$(session_posts)" = 0 ] || { echo "FAIL: expected 2 table sessions and no posts, found $(session_rows) and $(session_posts)"; exit 1; }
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
[ "$(wp --user=agent coding-agents session list | sort | tr '\n' ' ')" = 'conv-962 conv-962-large conv-legacy ' ] || { echo "FAIL: list printed '$(wp --user=agent coding-agents session list | tr '\n' ' ')'"; exit 1; }
[ -z "$(wp --user=other coding-agents session list)" ] || { echo 'FAIL: another user listed the sessions'; exit 1; }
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

echo 'PASS: runtime sessions round-trip through the Agents API conversation store'
