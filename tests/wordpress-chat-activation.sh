#!/bin/bash
# WordPress chat activation (#779) — the opt-in flag turns the merged
# #772/#773 pieces on as one unit, and stays inert without it.
#
# Covered here:
#   1. Disabled is a no-op: no env file, no connector unit, and the Roadie
#      env/render carries no ROADIE_PLATFORM or wordpress-chat lines. The
#      enabled render is the disabled render plus EXACTLY the two added lines
#      (byte-level), which is the "byte-identical without the flag" guarantee
#      from the other direction.
#   2. The signing secret is minted once into a 0600 env file and REUSED on a
#      second (upgrade) pass — including a pass that does not repeat the flag,
#      because the env file is the durable opt-in record.
#   3. The runtime-chat adapter config mu-plugin maps agent slug -> runtime ID
#      through the adapter_config filter and marks the mapped agent as
#      human-facing (both exercised when PHP is available).
#   4. channels.yaml gains a wordpress:<context> entry: created when missing,
#      inserted text-preservingly into an existing operator file (block and
#      flow style), idempotent, and keyed by the wordpress-context.json
#      context bound to the agent when that file exists.
#   4b. wordpress-context.json is created on a fresh opt-in (the wordpress
#      platform plugin registers only when it exists), `wordpress` joins the
#      platform list only once it does, and an operator's file is never
#      rewritten.
#   5. The connector service unit is rendered/installed only when enabled,
#      loads the same env file the Roadie unit references, and execs the
#      installed connector next to its generated wp-control wrapper.
#
# tests/bridge-render.sh keeps the committed golden snapshots (rendered
# without the flag) honest; this file is separate because it needs its own
# hermetic temp config root (#776) rather than the host-managed roadie-config.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
fail() { echo "FAIL: $1"; exit 1; }
ok() { PASS=$((PASS + 1)); echo "  ok: $1"; }

# ---------------------------------------------------------------------------
# Deterministic mock host under a temp config root — nothing host-managed.
# ---------------------------------------------------------------------------
unset HOMEBOY_DATA_DIR ROADIE_CHANNELS_CONFIG ROADIE_PI_MODEL ROADIE_PI_BIN \
  ROADIE_POOL_URL WORDPRESS_CHAT_AGENT WORDPRESS_CHAT_RUNTIME_ID 2>/dev/null || true

source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/grants.sh"
source "$SCRIPT_DIR/bridges/_dispatch.sh"
source "$SCRIPT_DIR/bridges/roadie.sh"
source "$SCRIPT_DIR/lib/wordpress-chat.sh"

_resolve_node_bin_dir() { printf '/usr/bin'; }
systemctl() { printf '%s\n' "$*" >> "$TMP/systemctl-calls"; }
launchctl() { printf '%s\n' "$*" >> "$TMP/launchctl-calls"; }

LOCAL_MODE=false
DRY_RUN=false
PLATFORM=linux
SERVICE_USER=agent
SERVICE_HOME="$TMP/home"
SITE_PATH="$TMP/site"
ROADIE_DATA_DIR="$SERVICE_HOME/.roadie"
ROADIE_BIN=/usr/bin/roadie
ROADIE_CONFIG_DIR="$TMP/roadie-config"
ROADIE_SECRETS_ROOT="$TMP/secrets-root"
SYSTEMD_UNIT_DIR="$TMP/systemd"
WORDPRESS_CHAT_ENV_FILE="$TMP/secrets/wordpress-chat.env"
WORDPRESS_CHAT_CONNECTOR_DIR="$TMP/connector"
WORDPRESS_CHAT_LAUNCHD_DIR="$TMP/launchagents"
AGENT_SLUG=intelligence
WP_CMD=wp
UPDATED_ITEMS=()
PENDING_ITEMS=()
mkdir -p "$SERVICE_HOME" "$SITE_PATH" "$SYSTEMD_UNIT_DIR" "$ROADIE_CONFIG_DIR"

# ---------------------------------------------------------------------------
# 1. Without the flag everything is inert
# ---------------------------------------------------------------------------
wordpress_chat_enabled && fail "activation reports enabled without the flag or env file"
wordpress_chat_apply
[ -e "$WORDPRESS_CHAT_ENV_FILE" ] && fail "disabled apply wrote the env file"
[ -n "$(ls -A "$SYSTEMD_UNIT_DIR")" ] && fail "disabled apply installed a connector unit"
[ -e "$ROADIE_CONFIG_DIR/channels.yaml" ] && fail "disabled apply touched channels.yaml"
ok "disabled apply is a no-op (no env file, no connector unit, no channels.yaml)"

disabled_env="$(_roadie_append_env_files "$(_roadie_template_env /usr/bin)")"
grep -q 'ROADIE_PLATFORM' <<<"$disabled_env" && fail "disabled env block leaks ROADIE_PLATFORM"
grep -q 'wordpress-chat' <<<"$disabled_env" && fail "disabled env block leaks the wordpress-chat env file"
disabled_unit="$(bridge_render_systemd roadie.service "$disabled_env")"
grep -q 'ROADIE_PLATFORM' <<<"$disabled_unit" && fail "disabled Roadie unit carries ROADIE_PLATFORM"
grep -q 'wordpress-chat' <<<"$disabled_unit" && fail "disabled Roadie unit references the wordpress-chat env file"
ok "disabled Roadie render carries no wordpress-chat lines"

# ---------------------------------------------------------------------------
# 2. Secret minted once, 0600, reused on upgrade (flag repeated or not)
# ---------------------------------------------------------------------------
WORDPRESS_CHAT_AGENT=intelligence
wordpress_chat_write_env
[ -f "$WORDPRESS_CHAT_ENV_FILE" ] || fail "env file was not written"
mode="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$WORDPRESS_CHAT_ENV_FILE")"
[ "$mode" = "0o600" ] || fail "env file mode is $mode, expected 0600"
secret1="$(wordpress_chat_read_env_value WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET "$WORDPRESS_CHAT_ENV_FILE")"
[ -n "$secret1" ] || fail "no signing secret minted"
grep -q '^WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED=1$' "$WORDPRESS_CHAT_ENV_FILE" || fail "env file missing ENABLED=1"
grep -q '^WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT=http://127.0.0.1:3712/wordpress/events$' "$WORDPRESS_CHAT_ENV_FILE" || fail "env file missing endpoint"
grep -q '^WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV=WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET$' "$WORDPRESS_CHAT_ENV_FILE" || fail "env file missing secret env name"
grep -q '^WP_CODING_AGENTS_RUNTIME_ID=roadie$' "$WORDPRESS_CHAT_ENV_FILE" || fail "env file missing runtime id"
ok "env file minted with 0600 mode, secret, endpoint, and runtime id"

# Upgrade pass with the flag repeated: secret unchanged.
wordpress_chat_write_env
[ "$(wordpress_chat_read_env_value WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET "$WORDPRESS_CHAT_ENV_FILE")" = "$secret1" ] \
  || fail "secret regenerated on upgrade with the flag"
# Upgrade pass WITHOUT the flag: env file is the durable record.
WORDPRESS_CHAT_AGENT=""
wordpress_chat_enabled || fail "env file does not re-enable activation on upgrade"
[ "$(wordpress_chat_agent_slug)" = intelligence ] || fail "agent slug not recovered from the env file"
[ "$(wordpress_chat_runtime_id)" = roadie ] || fail "runtime id not recovered from the env file"
wordpress_chat_write_env
[ "$(wordpress_chat_read_env_value WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET "$WORDPRESS_CHAT_ENV_FILE")" = "$secret1" ] \
  || fail "secret regenerated on upgrade without the flag"
ok "signing secret reused across upgrades, with and without the flag"

# ---------------------------------------------------------------------------
# 2b. wordpress-context.json: the wordpress platform plugin registers only when
#     it exists, and Roadie exits on an unregistered platform ("Unknown chat
#     platform: wordpress"). A fresh install creates it; the platform waits
#     for it; an operator's file is never rewritten.
# ---------------------------------------------------------------------------
context_file="$ROADIE_CONFIG_DIR/wordpress-context.json"
[ -e "$context_file" ] && fail "fixture already has wordpress-context.json"
no_context_env="$(_roadie_append_env_files "$(_roadie_template_env /usr/bin)")"
grep -q 'ROADIE_PLATFORM' <<<"$no_context_env" && fail "platform list names wordpress before wordpress-context.json exists"
grep -q 'ROADIE_PLATFORM' <<<"$(_roadie_wordpress_chat_launchd_env_xml)" && fail "launchd platform list names wordpress before wordpress-context.json exists"
ok "wordpress stays off the platform list until wordpress-context.json exists"

DRY_RUN=true
wordpress_chat_ensure_context >/dev/null
[ -e "$context_file" ] && fail "dry run created wordpress-context.json"
grep -qx 'Environment=ROADIE_PLATFORM=discord,wordpress' <<<"$(_roadie_template_env /usr/bin)" \
  || fail "dry-run render omits the platform the real run would enable"
DRY_RUN=false
ok "dry run reports the context binding and previews the platform it enables"

wordpress_chat_ensure_context >/dev/null
[ -f "$context_file" ] || fail "opt-in did not create wordpress-context.json"
python3 - "$context_file" "$SITE_PATH" <<'PY' || fail "created wordpress-context.json has the wrong binding"
import json, sys
config = json.load(open(sys.argv[1]))
assert config == {
    "version": 1,
    "defaultContext": "intelligence",
    "contexts": {"intelligence": {"sitePath": sys.argv[2], "agentSlug": "intelligence", "transport": ["wp"]}},
}, config
PY
mode="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$context_file")"
[ "$mode" = "0o644" ] || fail "wordpress-context.json mode is $mode, expected 0644"
if command -v node >/dev/null 2>&1; then
  node --input-type=module - "$SCRIPT_DIR/bridges/roadie/roadie-plugins/wordpress-platform.mjs" "$context_file" <<'JS' \
    || fail "the wordpress platform does not resolve the created binding"
import { pathToFileURL } from 'node:url'
const [modulePath, configPath] = process.argv.slice(2)
const { loadConfig, bindingForAgent } = await import(pathToFileURL(modulePath).href)
const found = bindingForAgent(loadConfig(configPath), 'intelligence')
if (!found || found.contextKey !== 'intelligence') process.exit(1)
JS
fi
[ "$(wordpress_chat_context_key)" = intelligence ] || fail "channel key does not follow the created context"
ok "fresh opt-in creates a 0644 wordpress-context.json binding the agent to this site"

printf '{"version":1,"contexts":{"ops":{"agentSlug":"intelligence","sitePath":"/srv/elsewhere"}}}\n' > "$context_file"
operator_context="$(cat "$context_file")"
wordpress_chat_ensure_context >/dev/null
[ "$(cat "$context_file")" = "$operator_context" ] || fail "existing wordpress-context.json was rewritten"
printf '{"version":1,"contexts":{"ops":{"agentSlug":"someone-else","sitePath":"/srv/elsewhere"}}}\n' > "$context_file"
operator_context="$(cat "$context_file")"
PENDING_ITEMS=()
wordpress_chat_ensure_context >/dev/null 2>&1
[ "$(cat "$context_file")" = "$operator_context" ] || fail "wordpress-context.json without this agent was rewritten"
printf '%s\n' "${PENDING_ITEMS[@]}" | grep -qF "context for agent intelligence" \
  || fail "missing context for the agent not reported as pending"
PENDING_ITEMS=()
rm -f "$context_file"
wordpress_chat_ensure_context >/dev/null
ok "existing wordpress-context.json is never rewritten; a missing agent context is reported"

# The pre-render pass setup and upgrade run: on a fresh config root it leaves
# both files the platform needs, so the first render already lists the
# platform and binds ROADIE_CHANNELS_CONFIG, and a second pass changes nothing.
(
  ROADIE_CONFIG_DIR="$TMP/fresh-roadie-config"
  wordpress_chat_prepare_roadie_config >/dev/null
  [ -f "$ROADIE_CONFIG_DIR/wordpress-context.json" ] || fail "prepare did not create wordpress-context.json"
  grep -qF '"wordpress:intelligence": { respond: always, threads: per-message }' "$ROADIE_CONFIG_DIR/channels.yaml" \
    || fail "prepare did not create channels.yaml with the agent's channel"
  fresh_env="$(_roadie_template_env /usr/bin)"
  grep -qx 'Environment=ROADIE_PLATFORM=discord,wordpress' <<<"$fresh_env" || fail "fresh render lacks the wordpress platform"
  grep -qxF "Environment=ROADIE_CHANNELS_CONFIG=\"$ROADIE_CONFIG_DIR/channels.yaml\"" <<<"$fresh_env" \
    || fail "fresh render lacks ROADIE_CHANNELS_CONFIG"
  before="$(cat "$ROADIE_CONFIG_DIR/wordpress-context.json" "$ROADIE_CONFIG_DIR/channels.yaml")"
  wordpress_chat_prepare_roadie_config >/dev/null
  [ "$before" = "$(cat "$ROADIE_CONFIG_DIR/wordpress-context.json" "$ROADIE_CONFIG_DIR/channels.yaml")" ] \
    || fail "second prepare pass changed the Roadie config"
)
ok "pre-render pass gives a fresh host the context binding and channel, idempotently"

# ---------------------------------------------------------------------------
# 3. Enabled render = disabled render + exactly the two wordpress-chat lines
# ---------------------------------------------------------------------------
enabled_env="$(_roadie_append_env_files "$(_roadie_template_env /usr/bin)")"
grep -qx 'Environment=ROADIE_PLATFORM=discord,wordpress' <<<"$enabled_env" \
  || fail "enabled env block lacks ROADIE_PLATFORM=discord,wordpress"
grep -qxF "EnvironmentFile=-$WORDPRESS_CHAT_ENV_FILE" <<<"$enabled_env" \
  || fail "enabled env block lacks EnvironmentFile for the shared secret"
stripped="$(grep -vx 'Environment=ROADIE_PLATFORM=discord,wordpress' <<<"$enabled_env" \
  | grep -vxF "EnvironmentFile=-$WORDPRESS_CHAT_ENV_FILE")"
diff <(printf '%s\n' "$disabled_env") <(printf '%s\n' "$stripped") >/dev/null \
  || fail "enabled env block differs from disabled beyond the two wordpress-chat lines"
enabled_unit="$(bridge_render_systemd roadie.service "$enabled_env")"
stripped_unit="$(grep -vx 'Environment=ROADIE_PLATFORM=discord,wordpress' <<<"$enabled_unit" \
  | grep -vxF "EnvironmentFile=-$WORDPRESS_CHAT_ENV_FILE")"
diff <(printf '%s\n' "$disabled_unit") <(printf '%s\n' "$stripped_unit") >/dev/null \
  || fail "enabled Roadie unit differs from disabled beyond the two wordpress-chat lines"
ok "enabled Roadie render adds exactly ROADIE_PLATFORM and the EnvironmentFile line"

# launchd render inlines the platform list and the delivery env (incl. secret).
launchd_xml="$(_roadie_wordpress_chat_launchd_env_xml)"
grep -q '<key>ROADIE_PLATFORM</key>' <<<"$launchd_xml" || fail "launchd env XML lacks ROADIE_PLATFORM"
grep -q 'discord,wordpress' <<<"$launchd_xml" || fail "launchd env XML lacks the platform list"
grep -qF -- "$secret1" <<<"$launchd_xml" || fail "launchd env XML does not inline the shared secret"
saved_agent="$WORDPRESS_CHAT_AGENT"; WORDPRESS_CHAT_AGENT=""
saved_env_file="$WORDPRESS_CHAT_ENV_FILE"; WORDPRESS_CHAT_ENV_FILE="$TMP/nonexistent.env"
[ -z "$(_roadie_wordpress_chat_launchd_env_xml)" ] || fail "launchd env XML rendered while disabled"
WORDPRESS_CHAT_AGENT="$saved_agent"; WORDPRESS_CHAT_ENV_FILE="$saved_env_file"
ok "launchd env XML inlines the shared secret only when enabled"

# ---------------------------------------------------------------------------
# 4. runtime-chat adapter config: agent slug -> runtime ID
# ---------------------------------------------------------------------------
wordpress_chat_write_adapter_config
adapter_file="$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-runtime-chat-config.php"
[ -f "$adapter_file" ] || fail "adapter config mu-plugin not written"
grep -qF "'intelligence' => 'roadie'" "$adapter_file" || fail "adapter config lacks the slug -> runtime mapping"
grep -qF "wp_coding_agents_inbound_event_adapter_config" "$adapter_file" || fail "adapter config does not use the adapter-config filter"
if command -v php >/dev/null 2>&1; then
  php -l "$adapter_file" >/dev/null || fail "adapter config is not valid PHP"
  resolved="$(php -r '
    define( "ABSPATH", "/tmp/" );
    $filters = array();
    function add_filter( $hook, $callback, $priority = 10, $accepted_args = 1 ) {
      global $filters;
      $filters[ $hook ][] = static function ( ...$args ) use ( $callback, $accepted_args ) {
        return $callback( ...array_slice( $args, 0, $accepted_args ) );
      };
    }
    class WP_Agent {
      private $slug;
      public function __construct( $slug ) { $this->slug = $slug; }
      public function get_slug(): string { return $this->slug; }
    }
    require $argv[1];
    $config = array( "runtime-chat" => array( "existing" => true ) );
    foreach ( $filters["wp_coding_agents_inbound_event_adapter_config"] as $callback ) { $config = $callback( $config ); }
    echo $config["runtime-chat"]["agents"]["intelligence"] . "|" . var_export( $config["runtime-chat"]["existing"], true );

    $human_facing = $filters["wp_agent_is_human_facing"][0] ?? null;
    $internal = new WP_Agent( "internal" );
    if ( ! $human_facing || true !== $human_facing( false, new WP_Agent( "intelligence" ) )
      || false !== $human_facing( false, $internal ) || true !== $human_facing( true, $internal ) ) {
      fwrite( STDERR, "FAIL: human-facing filter should enable the mapped agent and leave unmapped agents unchanged\n" );
      exit( 1 );
    }
  ' "$adapter_file")"
  [ "$resolved" = "roadie|true" ] || fail "adapter config filter resolved '$resolved', expected 'roadie|true'"
  ok "mapped chat agent becomes human-facing and unmapped agents stay unchanged"
fi
ok "runtime-chat adapter config maps intelligence -> roadie through adapter_config()"

# ---------------------------------------------------------------------------
# 5. channels.yaml: created, inserted, upgraded, idempotent, context-bound
# ---------------------------------------------------------------------------
channels="$ROADIE_CONFIG_DIR/channels.yaml"
answering='{ respond: always, threads: per-message }'
entry="\"wordpress:intelligence\": $answering"
wordpress_chat_ensure_channel
grep -qF "$entry" "$channels" || fail "missing channels.yaml was not created with an answering channel"
before="$(cat "$channels")"
wordpress_chat_ensure_channel
[ "$before" = "$(cat "$channels")" ] || fail "second ensure-channel pass rewrote channels.yaml"
ok "channels.yaml created with wordpress:intelligence and left alone when present"

printf '# operator file\napplication:\n  channel: "123"\nchannels:\n  "*": { respond: never }\n  "123": {}\n' > "$channels"
wordpress_chat_ensure_channel
grep -qF "$entry" "$channels" || fail "answering channel not inserted into a block-style channels map"
grep -qF '"*": { respond: never }' "$channels" || fail "catch-all response policy changed"
grep -qF '"123": {}' "$channels" || fail "existing block-style entry lost"
grep -qF '# operator file' "$channels" || fail "operator comment lost"
printf 'channels: {"123": {}}\n' > "$channels"
wordpress_chat_ensure_channel
grep -qF "$entry, \"123\": {}" "$channels" || fail "answering channel not inserted into a flow-style channels map"
ok "answering channel inserted text-preservingly into block- and flow-style operator files"

printf 'channels:\n  "wordpress:intelligence": {} # existing entry\n  "*": { respond: never }\n' > "$channels"
wordpress_chat_ensure_channel
printf 'channels:\n  %s # existing entry\n  "*": { respond: never }\n' "$entry" | cmp -s - "$channels" || fail "legacy block entry was not upgraded in place"
printf 'channels: {"wordpress:intelligence": {}, "*": { respond: never }}\n' > "$channels"
wordpress_chat_ensure_channel
printf 'channels: {%s, "*": { respond: never }}\n' "$entry" | cmp -s - "$channels" || fail "legacy flow entry was not upgraded in place"
printf 'channels:\n  "wordpress:intelligence":\n    respond: never\n' > "$channels"
wordpress_chat_ensure_channel
printf 'channels:\n  "wordpress:intelligence":\n    respond: never\n' | cmp -s - "$channels" || fail "operator-edited policy was overwritten"
ok "legacy empty entries are upgraded without overwriting operator policy"

printf '{"version":1,"contexts":{"prod":{"agentSlug":"intelligence","sitePath":"%s"}}}\n' "$SITE_PATH" \
  > "$ROADIE_CONFIG_DIR/wordpress-context.json"
[ "$(wordpress_chat_context_key)" = prod ] || fail "context key not resolved from wordpress-context.json"
rm -f "$channels"
wordpress_chat_ensure_channel
grep -qF "\"wordpress:prod\": $answering" "$channels" || fail "answering channel entry not keyed by the bound context"
rm -f "$ROADIE_CONFIG_DIR/wordpress-context.json"
ok "channel entry follows the wordpress-context.json binding for the agent"

# ---------------------------------------------------------------------------
# 6. Connector: files + systemd unit only when enabled
# ---------------------------------------------------------------------------
wordpress_chat_install_connector_files
[ -x "$WORDPRESS_CHAT_CONNECTOR_DIR/inbound-event-connector" ] || fail "connector script not installed"
cmp -s "$WORDPRESS_CHAT_CONNECTOR_DIR/inbound-event-connector" "$SCRIPT_DIR/scripts/inbound-event-connector.py" \
  || fail "installed connector drifts from scripts/inbound-event-connector.py"
[ -x "$WORDPRESS_CHAT_CONNECTOR_DIR/wp-control" ] || fail "wp-control wrapper not installed"
grep -qF -- "--path=$SITE_PATH" "$WORDPRESS_CHAT_CONNECTOR_DIR/wp-control" || fail "wp-control wrapper not pinned to the site path"
ok "connector and wp-control wrapper installed next to each other"

# The service has its own PATH, so another `wp` there must not win.
mkdir -p "$TMP/probed-bin" "$TMP/service-bin"
printf '#!/bin/sh\necho probed\n' > "$TMP/probed-bin/wp"
printf '#!/bin/sh\necho other\n' > "$TMP/service-bin/wp"
chmod +x "$TMP/probed-bin/wp" "$TMP/service-bin/wp"
( PATH="$TMP/probed-bin:$PATH"; WP_CLI_TRANSPORT=(wp); wordpress_chat_install_connector_files )
[ "$(PATH="$TMP/service-bin:/usr/bin:/bin" "$WORDPRESS_CHAT_CONNECTOR_DIR/wp-control")" = probed ] \
  || fail "wp-control runs whichever wp is first on the service PATH"
ok "wp-control runs the WP-CLI this run probed, whatever the service PATH"

wordpress_chat_install_connector_service
unit_file="$SYSTEMD_UNIT_DIR/wp-coding-agents-inbound-connector.service"
[ -f "$unit_file" ] || fail "connector systemd unit not written"
grep -qxF "EnvironmentFile=$WORDPRESS_CHAT_ENV_FILE" "$unit_file" || fail "connector unit does not load the shared env file"
grep -qxF "ExecStart=/usr/bin/env python3 $WORDPRESS_CHAT_CONNECTOR_DIR/inbound-event-connector" "$unit_file" \
  || fail "connector unit ExecStart wrong"
grep -qxF "User=agent" "$unit_file" || fail "connector unit does not run as the service user"
grep -qF 'After=network.target roadie.service' "$unit_file" || fail "connector unit not ordered after Roadie"
grep -q 'enable wp-coding-agents-inbound-connector.service' "$TMP/systemctl-calls" || fail "connector unit not enabled"
ok "connector systemd unit present, env-file-backed, ordered next to Roadie"

# Both processes read the same secret: the Roadie unit's EnvironmentFile and
# the connector unit's EnvironmentFile are the same path.
roadie_env_path="$(grep -ox "EnvironmentFile=-$WORDPRESS_CHAT_ENV_FILE" <<<"$enabled_env" | sed 's/^EnvironmentFile=-//')"
connector_env_path="$(sed -n 's/^EnvironmentFile=//p' "$unit_file")"
[ "$roadie_env_path" = "$connector_env_path" ] || fail "Roadie and connector read different env files"
ok "Roadie and connector share one signing-secret env file"

# Named Roadie instance renders a suffixed unit name and env path default.
suffixed_unit="$(ROADIE_UNIT=roadie-extrachill.service wordpress_chat_connector_unit)"
[ "$suffixed_unit" = "wp-coding-agents-inbound-connector-extrachill.service" ] || fail "instance suffix not applied to connector unit"
default_env="$(WORDPRESS_CHAT_ENV_FILE= ROADIE_UNIT=roadie-extrachill.service wordpress_chat_env_file)"
[ "$default_env" = "$ROADIE_SECRETS_ROOT/roadie-extrachill/wordpress-chat.env" ] || fail "instance suffix not applied to the env file path"
ok "named Roadie instances get suffixed connector unit and env file paths"

# launchd variant (local mac): plist written, env inlined, parseable.
LOCAL_MODE=true PLATFORM=mac wordpress_chat_install_connector_service
plist="$WORDPRESS_CHAT_LAUNCHD_DIR/com.wp.wp-coding-agents-inbound-connector.plist"
[ -f "$plist" ] || fail "connector launchd plist not written"
grep -qF -- "$secret1" "$plist" || fail "connector plist does not inline the shared secret"
python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1],"rb"))' "$plist" || fail "connector plist is not valid"
grep -q 'bootstrap' "$TMP/launchctl-calls" || fail "connector plist not bootstrapped"
ok "connector launchd plist rendered with the inlined delivery env"

# ---------------------------------------------------------------------------
# 7. --no-wordpress-chat (#799): removing the host-config key removes the
#    effect — the connector unit is stopped/disabled/removed, the durable env
#    file goes away, and the render drops wordpress from the platform list.
# ---------------------------------------------------------------------------
LOCAL_MODE=false
WORDPRESS_CHAT_DISABLE=true
wordpress_chat_enabled && fail "--no-wordpress-chat does not override the durable env file"
( WORDPRESS_CHAT_AGENT=intelligence wordpress_chat_apply ) >/dev/null 2>&1 \
  && fail "--no-wordpress-chat combined with --wordpress-chat-agent did not error"
ok "--no-wordpress-chat overrides the env file and conflicts with the opt-in flag"

wordpress_chat_apply
[ -e "$WORDPRESS_CHAT_ENV_FILE" ] && fail "disable did not remove the env file"
[ -e "$unit_file" ] && fail "disable did not remove the connector unit"
grep -q '^stop wp-coding-agents-inbound-connector.service$' "$TMP/systemctl-calls" || fail "connector unit not stopped"
grep -q '^disable wp-coding-agents-inbound-connector.service$' "$TMP/systemctl-calls" || fail "connector unit not disabled"
[ -e "$(wordpress_chat_adapter_config_path)" ] && fail "disable left the runtime-chat binding mu-plugin"
ok "disable stops and disables the connector unit and removes the env file and runtime-chat binding"

# The render after disabling is byte-identical to a never-enabled render
# taken at the same point: wordpress is gone from the platform list, the env
# file reference with it. (A fresh baseline, because unrelated state — pool
# files, channels.yaml — accumulated since the section-1 render.)
WORDPRESS_CHAT_DISABLE=false
never_enabled_env="$(_roadie_append_env_files "$(_roadie_template_env /usr/bin)")"
WORDPRESS_CHAT_DISABLE=true
after_disable_env="$(_roadie_append_env_files "$(_roadie_template_env /usr/bin)")"
[ "$after_disable_env" = "$never_enabled_env" ] || fail "render after disable differs from the never-enabled render"
grep -q 'ROADIE_PLATFORM' <<<"$after_disable_env" && fail "platform list still carries wordpress after disable"
grep -q 'wordpress-chat' <<<"$after_disable_env" && fail "env block still references the wordpress-chat env file after disable"
WORDPRESS_CHAT_DISABLE=false
wordpress_chat_enabled && fail "opt-in resurrected after disable (env file should be gone)"
ok "after disable the Roadie render and enablement match a never-enabled host"

# Idempotent on a host that never opted in: nothing to remove, no failure.
WORDPRESS_CHAT_DISABLE=true
wordpress_chat_apply || fail "disable pass on a never-enabled host failed"
WORDPRESS_CHAT_DISABLE=false
ok "disable is idempotent and inert without a prior opt-in"

# launchd variant: the plist from section 6 is booted out and removed.
mkdir -p "$(dirname "$WORDPRESS_CHAT_ENV_FILE")"
printf 'WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED=1\n' > "$WORDPRESS_CHAT_ENV_FILE"
( LOCAL_MODE=true; PLATFORM=mac; WORDPRESS_CHAT_DISABLE=true; wordpress_chat_disable )
[ -e "$plist" ] && fail "disable did not remove the launchd plist"
[ -e "$WORDPRESS_CHAT_ENV_FILE" ] && fail "local disable did not remove the env file"
grep -q 'bootout' "$TMP/launchctl-calls" || fail "launchd connector not booted out"
ok "local mac disable boots out and removes the connector plist and env file"

echo "wordpress-chat-activation: $PASS checks passed"
