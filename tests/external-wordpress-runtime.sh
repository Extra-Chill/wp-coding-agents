#!/bin/bash
# Pi-only external WordPress transport and projected context contract.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/wordpress.sh"
source "$SCRIPT_DIR/lib/external-wordpress.sh"
source "$SCRIPT_DIR/lib/ai-gateway.sh"
source "$SCRIPT_DIR/lib/agents-md-guidance.sh"
source "$SCRIPT_DIR/lib/runtime-sessions.sh"
log() { :; }
warn() { :; }
error() { printf '%s\n' "$*" >&2; exit 1; }
DRY_RUN=false
LOCAL_MODE=true
EXTERNAL_WORDPRESS=true
RUNTIME_PROJECT_ROOT="$TMP/project"
SITE_PATH="$RUNTIME_PROJECT_ROOT"
WORDPRESS_PATH='/remote/site root'
WORDPRESS_USER='agent user'
UPDATED_ITEMS=()
mkdir -p "$RUNTIME_PROJECT_ROOT" "$TMP/bin"
export WP_TEST_FIXTURES="$TMP"
python3 - "$TMP" <<'PY'
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
entries = [
    {"filename": "SOUL.md", "layer": "agent", "content": "Tabs\t, quotes\"' and $backticks` 雪\r\n" * 4096},
    {"filename": "SITE.md", "layer": "site", "content": "Site context\n"},
]
for entry in entries:
    (root / entry["filename"]).write_bytes(entry["content"].encode("utf-8"))
(root / "inline.json").write_text(json.dumps(entries))
del entries[1]["content"]
(root / "partial.json").write_text(json.dumps(entries))
del entries[0]["content"]
(root / "plain.json").write_text(json.dumps(entries))
PY
cat > "$TMP/bin/wp" <<'SH'
#!/bin/bash
printf '%s\n' 'CALL' "$@" >> "$WP_TEST_ARGS"
shift 3 # Transport credential, WordPress user and WordPress path.
case "$*" in
  'option get siteurl') echo https://example.test ;;
  'datamachine memory injectable-files --with-content --format=json '*)
    [ "$WP_TEST_MODE" != reject ] || exit 1
    printf '%s\n' 'Bootstrap notice'
    cat "$WP_TEST_FIXTURES/$WP_TEST_MODE.json"
    ;;
  'datamachine memory injectable-files --format=json '*) cat "$WP_TEST_FIXTURES/plain.json" ;;
  'datamachine memory read '*) cat "$WP_TEST_FIXTURES/$4" ;;
  *) exit 1 ;;
esac
SH
chmod +x "$TMP/bin/wp"
export WP_TEST_ARGS="$TMP/args"
export WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/wp\",\"secret value with spaces\"]"
external_wordpress_prepare_transport
"$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/wp-control" option get siteurl
# Runtime launchers preserve path/user without writing transport credentials.
grep -Fx -- '--path=/remote/site root' "$WP_TEST_ARGS"
grep -Fx -- '--user=agent user' "$WP_TEST_ARGS"
grep -Fx -- 'secret value with spaces' "$WP_TEST_ARGS"
# The Roadie launcher exists only when the install runs the Roadie chat bridge.
roadie_launcher="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/roadie"
[ ! -e "$roadie_launcher" ]
INSTALL_CHAT=true CHAT_BRIDGE=roadie external_wordpress_prepare_transport
[ -x "$roadie_launcher" ]
cmp "$SCRIPT_DIR/scripts/external-wordpress-roadie.py" "$roadie_launcher"
INSTALL_CHAT=false CHAT_BRIDGE=roadie external_wordpress_prepare_transport
[ ! -e "$roadie_launcher" ]
INSTALL_CHAT=true CHAT_BRIDGE=roadie external_wordpress_prepare_transport
INSTALL_CHAT=true CHAT_BRIDGE='' external_wordpress_prepare_transport
[ ! -e "$roadie_launcher" ]
# The unmounted runtime describes remote source and confines edits to configured checkout roots.
[ ! -e "$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/site-exec" ]
IS_STUDIO=false
runtime_generate_instructions
grep -Fx 'Treat the installed WordPress filesystem as remote in this runtime.' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F 'Confine code changes to the explicitly configured Git checkout roots. Use the runtime configuration as the source of truth for local paths and repository authority.' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F 'pipe them into `./.wp-coding-agents/bin/wp-control --batch`, one per line starting with the subcommand or its global flags' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F 'Run commands that need a fresh process or their own stdin in separate calls' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F 'site-exec' "$RUNTIME_PROJECT_ROOT/AGENTS.md" && exit 1
# A runtime that supplies a mount and site-exec gets the wrapper and both facts in AGENTS.md.
export SITE_EXEC_TRANSPORT_JSON="[\"$TMP/bin/wp\",\"exec secret\"]"
WORDPRESS_MOUNT=/workspace/site
external_wordpress_prepare_transport
: > "$WP_TEST_ARGS"
"$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/site-exec" grep -rl 'two words' /remote 2>/dev/null || true
diff -u <(printf '%s\n' CALL 'exec secret' grep -rl 'two words' /remote) "$WP_TEST_ARGS"
rm "$RUNTIME_PROJECT_ROOT/AGENTS.md"
runtime_generate_instructions
grep -F 'The WordPress files at `/remote/site root` are mounted at `/workspace/site`.' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F '`./.wp-coding-agents/bin/site-exec <command> [args...]` runs a command on the WordPress host' "$RUNTIME_PROJECT_ROOT/AGENTS.md"
grep -F -e 'as remote in this runtime' -e 'Confine code changes' -e '{{' -e 'exec secret' "$RUNTIME_PROJECT_ROOT/AGENTS.md" && exit 1
grep -Fx '### Host' "$RUNTIME_PROJECT_ROOT/AGENTS.md" && exit 1
# Host guidance renders verbatim as its own section; without it AGENTS.md is unchanged.
cp "$RUNTIME_PROJECT_ROOT/AGENTS.md" "$TMP/agents-without-host.md"
printf '%s\n' 'Sessions persist only /workspace.' '' '- Scheduled wakes arrive as `wake:` messages.' > "$TMP/host-guidance.md"
HOST_GUIDANCE_FILE="$TMP/host-guidance.md"
external_wordpress_prepare_transport
rm "$RUNTIME_PROJECT_ROOT/AGENTS.md"
runtime_generate_instructions
diff -u <(cat "$TMP/agents-without-host.md"; printf '\n### Host\n\n'; cat "$TMP/host-guidance.md") "$RUNTIME_PROJECT_ROOT/AGENTS.md"
for bad in host-guidance.md "$TMP/missing.md"; do
  if (HOST_GUIDANCE_FILE="$bad"; external_wordpress_prepare_transport) > "$TMP/failure" 2>&1; then
    echo "FAIL: accepted --host-guidance $bad"; exit 1
  fi
  grep -F -e '--host-guidance must be an absolute path' -e '--host-guidance file is missing or unreadable' "$TMP/failure"
done
unset HOST_GUIDANCE_FILE
rm "$RUNTIME_PROJECT_ROOT/AGENTS.md"
runtime_generate_instructions
cmp "$TMP/agents-without-host.md" "$RUNTIME_PROJECT_ROOT/AGENTS.md"
unset SITE_EXEC_TRANSPORT_JSON WORDPRESS_MOUNT
external_wordpress_prepare_transport
[ ! -e "$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/site-exec" ]
AGENT_SLUG=test-agent
check_context() {
  export WP_TEST_MODE="$1"
  shift
  : > "$WP_TEST_ARGS"
  external_wordpress_project_context
  context="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/context"
  [[ "$(readlink "$context")" =~ ^context-generations/generation-[A-Za-z0-9]+$ ]] \
    || { echo "FAIL: projected context link targets $(readlink "$context")"; exit 1; }
  cmp "$TMP/SOUL.md" "$context/agent/SOUL.md"
  cmp "$TMP/SITE.md" "$context/site/SITE.md"
  [ "$DM_AGENT_FILES" = $'.wp-coding-agents/context/agent/SOUL.md\n.wp-coding-agents/context/site/SITE.md' ]
  diff -u <([ "$#" -eq 0 ] || printf '%s\n' "$@") <(grep -E '^(CALL|injectable-files|--with-content|read|.*\.md|--agent=)' "$WP_TEST_ARGS")
}
check_context inline CALL injectable-files --with-content --agent=test-agent
check_context partial CALL injectable-files --with-content --agent=test-agent CALL read SITE.md --agent=test-agent
check_context reject CALL injectable-files --with-content --agent=test-agent CALL injectable-files --agent=test-agent \
  CALL read SOUL.md --agent=test-agent CALL read SITE.md --agent=test-agent
# Supplied context projects without a WordPress call.
EXTERNAL_WORDPRESS_CONTEXT_FILE="$TMP/inline.json" check_context reject
! grep -R -F 'secret value with spaces' "$RUNTIME_PROJECT_ROOT"
# Gateway credentials on external hosts remain environment-only.
WITH_AI_GATEWAY=true
OPENAI_BASE_URL=https://runtime.invalid/private
OPENAI_API_KEY=runtime-secret
ai_gateway_write_env
[ ! -e "$RUNTIME_PROJECT_ROOT/.wp-coding-agents/wp-ai-gateway.env" ]
[ ! -e "$RUNTIME_PROJECT_ROOT/opencode.json" ]
[ ! -e "$RUNTIME_PROJECT_ROOT/wp-content" ]
WP_CONTROL_TRANSPORT_JSON='["/does/not/exist"]'
external_wordpress_prepare_transport
if (sleep() { :; }; external_wordpress_project_context) > "$TMP/failure" 2>&1; then
  echo 'FAIL: unavailable transport projected context'; exit 1
fi
grep -F 'Could not list injectable Data Machine context through the external control transport' "$TMP/failure"
# The runtime sessions mu-plugin leaves the mount once the site's plugin carries the class.
warn() { printf '%s\n' "$*" >> "$TMP/warnings"; }
runtime_sessions_migrate() { :; }
WORDPRESS_MOUNT="$TMP/mount"
mounted="$WORDPRESS_MOUNT/wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php"
plugin="$WORDPRESS_MOUNT/wp-content/plugins/wp-coding-agents-integration"
mkdir -p "${mounted%/*}" "$plugin/src"
UPDATED_ITEMS=(seed)
# Neither copy: setup names the plugin the host has to install, and writes nothing.
runtime_sessions_install
grep -F 'Runtime sessions need the WP Coding Agents Integration plugin' "$TMP/warnings"
[ -z "$(ls -A "${mounted%/*}")" ]
rm "$TMP/warnings"
# An installed plugin without the class keeps the mu-plugin.
printf '<?php\n' > "$mounted"
touch "$plugin/src/RuntimeBridge.php"
runtime_sessions_install
[ -f "$mounted" ]
touch "$plugin/src/RuntimeSessions.php"
DRY_RUN=true runtime_sessions_install | grep -F "Would remove retired runtime sessions mu-plugin at $mounted"
[ -f "$mounted" ]
# Without a mount there is nothing to remove, here or in the project root.
(unset WORDPRESS_MOUNT; runtime_sessions_install)
[ -f "$mounted" ]
[ "${#UPDATED_ITEMS[@]}" -eq 1 ]
runtime_sessions_install
[ ! -e "$mounted" ]
[ "${#UPDATED_ITEMS[@]}" -eq 2 ]
runtime_sessions_install
[ "${#UPDATED_ITEMS[@]}" -eq 2 ]
[ ! -e "$TMP/warnings" ]
unset WORDPRESS_MOUNT
[ ! -e "$RUNTIME_PROJECT_ROOT/wp-content" ]
echo 'PASS: external WordPress Pi-only transport'
