#!/bin/bash
# Opt-in WordPress-native chat activation (#779).
#
# The pieces from #772/#773 (durable agents/chat ingress through the inbound
# queue, the Roadie `wordpress` chat platform) are switched on as one unit by
# `--wordpress-chat-agent <slug>` on setup/upgrade:
#
#   1. runtime-chat adapter config — an installer-written mu-plugin maps the
#      agent slug to the runtime ID that claims its queued events, read by
#      WpCodingAgents_Runtime_Chat through adapter_config('runtime-chat').
#   2. shared signing secret — minted once into a 0600 env file loaded by
#      both processes (the Roadie unit via EnvironmentFile, the connector
#      unit directly); reused, never regenerated, on upgrade.
#   3. managed connector service — scripts/inbound-event-connector.py runs
#      next to Roadie (systemd unit on a VPS, launchd plist on local macOS),
#      claiming queued agents-chat events over a generated wp-control wrapper
#      and delivering them to the wordpress-platform loopback ingress.
#   4. Roadie platform list + channel — the rendered Roadie service carries
#      ROADIE_PLATFORM=discord,wordpress (roadie#297 comma list) and
#      ROADIE_CHANNELS_CONFIG gains a `wordpress:<context>` entry so
#      ensureRuntime() admits the bound context instead of refusing with
#      "Channel … is not configured".
#   5. Roadie context binding — the wordpress platform plugin registers only
#      when <roadie-config>/wordpress-context.json exists, and Roadie exits
#      on an unknown platform. A missing file is created with one context
#      bound to this site and agent, before the bridge renders, so a fresh
#      install starts; an existing (operator-owned) file is never rewritten.
#      `wordpress` joins ROADIE_PLATFORM only while that file exists.
#
# Once opted in, the env file is the durable record: upgrades converge without
# repeating the flag. Without the flag and without that file, every hook here
# is inert and rendered service output stays byte-identical to today's.

WORDPRESS_CHAT_AGENT="${WORDPRESS_CHAT_AGENT:-}"
# --no-wordpress-chat (#799): the opt-in persists through the env file, so a
# host-config-driven upgrade needs an explicit disable that removes the
# durable record, not just the flag.
WORDPRESS_CHAT_DISABLE="${WORDPRESS_CHAT_DISABLE:-false}"
WORDPRESS_CHAT_SECRET_ENV_NAME="WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET"

# Instance suffix derived from the Roadie unit, so a second instance
# (roadie-<name>.service) gets its own env file, connector dir, and unit.
wordpress_chat_instance_suffix() {
  local stem="${ROADIE_UNIT:-roadie.service}"
  stem="${stem%.service}"
  [ "$stem" = roadie ] || printf -- '-%s' "${stem#roadie-}"
}

# The 0600 env file both processes load. Lives with the other Roadie secrets.
wordpress_chat_env_file() {
  if [ -n "${WORDPRESS_CHAT_ENV_FILE:-}" ]; then
    printf '%s\n' "$WORDPRESS_CHAT_ENV_FILE"
  elif [ "${LOCAL_MODE:-false}" = true ]; then
    printf '%s/secrets/wordpress-chat.env\n' "${ROADIE_DATA_DIR:-$HOME/.roadie}"
  else
    printf '%s/roadie%s/wordpress-chat.env\n' "${ROADIE_SECRETS_ROOT:-/etc/wp-coding-agents}" "$(wordpress_chat_instance_suffix)"
  fi
}

wordpress_chat_read_env_value() {
  local key="$1" file="$2"
  [ -f "$file" ] || return 0
  sed -n "s/^${key}=//p" "$file" | tail -n 1
}

# Enabled by the flag this run, or durably by the env file a previous opt-in
# wrote. The second branch is what keeps upgrades converging without the flag.
# An explicit disable overrides both, so the Roadie render drops `wordpress`
# from the platform list in the same pass that removes the env file.
wordpress_chat_enabled() {
  [ "${WORDPRESS_CHAT_DISABLE:-false}" != true ] || return 1
  [ -n "${WORDPRESS_CHAT_AGENT:-}" ] && return 0
  [ "$(wordpress_chat_read_env_value WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED "$(wordpress_chat_env_file)")" = 1 ]
}

# Tear down the opt-in: stop and disable the connector unit, remove the
# durable env file, and (via wordpress_chat_enabled returning false) drop
# `wordpress` from the rendered Roadie platform list. Idempotent; a host
# without the opt-in is untouched.
wordpress_chat_disable() {
  local env_file unit unit_dir
  env_file="$(wordpress_chat_env_file)"
  unit="$(wordpress_chat_connector_unit)"
  unit_dir="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would disable WordPress chat: stop/disable $unit, remove $env_file"
    return 0
  fi
  if [ "${LOCAL_MODE:-false}" = true ] && [ "${PLATFORM:-}" = mac ]; then
    local label plist
    label="$(wordpress_chat_connector_label)"
    plist="${WORDPRESS_CHAT_LAUNCHD_DIR:-$HOME/Library/LaunchAgents}/$label.plist"
    if [ -f "$plist" ]; then
      launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
      rm -f "$plist"
      log "WordPress chat: removed connector agent $label"
    fi
  elif [ "${LOCAL_MODE:-false}" != true ] && [ -f "$unit_dir/$unit" ]; then
    systemctl stop "$unit" 2>/dev/null || true
    systemctl disable "$unit" 2>/dev/null || true
    rm -f "$unit_dir/$unit"
    systemctl daemon-reload 2>/dev/null || true
    log "WordPress chat: stopped and removed connector unit $unit"
  fi
  # The runtime-chat binding routes the agent's WordPress chats to the runtime;
  # left behind, chats would queue for a connector that no longer exists.
  if [ -n "${SITE_PATH:-}" ]; then
    local adapter_config
    adapter_config="$(wordpress_chat_adapter_config_path)"
    if [ -f "$adapter_config" ]; then
      rm -f "$adapter_config"
      log "WordPress chat: removed runtime-chat binding $adapter_config"
    fi
  fi
  if [ -f "$env_file" ]; then
    rm -f "$env_file"
    log "WordPress chat: disabled (removed $env_file)"
    [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("WordPress chat disabled ($env_file removed)")
  fi
  return 0
}

wordpress_chat_agent_slug() {
  if [ -n "${WORDPRESS_CHAT_AGENT:-}" ]; then
    printf '%s\n' "$WORDPRESS_CHAT_AGENT"
    return 0
  fi
  wordpress_chat_read_env_value WP_CODING_AGENTS_WORDPRESS_CHAT_AGENT "$(wordpress_chat_env_file)"
}

# The runtime ID the queued events are claimed under. It must match on the
# WordPress side (runtime-chat config) and the connector (WP_CODING_AGENTS_
# RUNTIME_ID), so both read the same resolution: explicit override, the env
# file a previous run recorded, else the Roadie instance name.
wordpress_chat_runtime_id() {
  local value="${WORDPRESS_CHAT_RUNTIME_ID:-}"
  [ -n "$value" ] || value="$(wordpress_chat_read_env_value WP_CODING_AGENTS_RUNTIME_ID "$(wordpress_chat_env_file)")"
  [ -n "$value" ] || value="roadie$(wordpress_chat_instance_suffix)"
  printf '%s\n' "$value"
}

wordpress_chat_endpoint() {
  printf '%s\n' "${WORDPRESS_CHAT_ENDPOINT:-http://127.0.0.1:3712/wordpress/events}"
}

# Roadie accepts several platforms via --platform/ROADIE_PLATFORM (roadie#297).
wordpress_chat_roadie_platform_value() {
  printf '%s\n' "${WORDPRESS_CHAT_ROADIE_PLATFORMS:-discord,wordpress}"
}

# Whether the rendered Roadie service may list the `wordpress` platform. The
# platform plugin registers only when wordpress-context.json exists, and
# Roadie refuses to start on an unregistered platform ("Unknown chat
# platform: wordpress"), so the platform waits for the binding file. A dry
# run counts the file wordpress_chat_ensure_context would create.
wordpress_chat_roadie_platform_ready() {
  wordpress_chat_enabled || return 1
  [ -f "$(wordpress_chat_context_file)" ] && return 0
  [ "${DRY_RUN:-false}" = true ] && [ -n "${SITE_PATH:-}" ]
}

# The slug and runtime ID are interpolated into a PHP mu-plugin and a systemd
# unit, so they are validated against the exact patterns the runtime-chat
# handler and the connector enforce before they go anywhere.
wordpress_chat_validate() {
  local slug runtime_id
  slug="$(wordpress_chat_agent_slug)"
  [ -n "$slug" ] || error "--wordpress-chat-agent requires an agent slug"
  printf '%s' "$slug" | grep -Eq '^[a-z0-9][a-z0-9_-]{0,190}$' \
    || error "Invalid --wordpress-chat-agent '$slug' (expected a lowercase agent slug)"
  runtime_id="$(wordpress_chat_runtime_id)"
  printf '%s' "$runtime_id" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9._-]{0,190}$' \
    || error "Invalid WordPress chat runtime id '$runtime_id'"
}

# Mint the shared signing secret once; every later run (upgrade) reuses it and
# only reconciles the non-secret keys around it. 0600, service-user-owned.
wordpress_chat_write_env() {
  wordpress_chat_enabled || return 0
  wordpress_chat_validate
  local env_file secret
  env_file="$(wordpress_chat_env_file)"
  secret="$(wordpress_chat_read_env_value "$WORDPRESS_CHAT_SECRET_ENV_NAME" "$env_file")"
  if [ "${DRY_RUN:-false}" = true ]; then
    if [ -n "$secret" ]; then
      echo -e "${BLUE}[dry-run]${NC} Would reuse the WordPress chat signing secret in $env_file"
    else
      echo -e "${BLUE}[dry-run]${NC} Would mint a WordPress chat signing secret into $env_file (0600)"
    fi
    return 0
  fi
  if [ -z "$secret" ]; then
    secret="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
    [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("WordPress chat signing secret ($env_file)")
  fi
  mkdir -p "$(dirname "$env_file")"
  local tmp="$env_file.tmp.$$"
  ( umask 077 && {
      printf 'WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED=1\n'
      printf 'WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT=%s\n' "$(wordpress_chat_endpoint)"
      printf 'WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV=%s\n' "$WORDPRESS_CHAT_SECRET_ENV_NAME"
      printf '%s=%s\n' "$WORDPRESS_CHAT_SECRET_ENV_NAME" "$secret"
      printf 'WP_CODING_AGENTS_RUNTIME_ID=%s\n' "$(wordpress_chat_runtime_id)"
      printf 'WP_CODING_AGENTS_WORDPRESS_CHAT_AGENT=%s\n' "$(wordpress_chat_agent_slug)"
    } > "$tmp" )
  chmod 0600 "$tmp"
  if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ]; then
    chown "$SERVICE_USER:$SERVICE_USER" "$tmp" 2>/dev/null || true
  fi
  mv -f "$tmp" "$env_file"
}

wordpress_chat_adapter_config_path() {
  printf '%s/wp-content/mu-plugins/wp-coding-agents-runtime-chat-config.php\n' "$SITE_PATH"
}

# The installer-written runtime-chat config: agent slug -> runtime ID, through
# the generic adapter-config filter the inbound bridge already reads. Values
# were validated above, so interpolation into single-quoted PHP is safe.
wordpress_chat_write_adapter_config() {
  wordpress_chat_enabled || return 0
  [ -n "${SITE_PATH:-}" ] || { warn "  wordpress_chat: SITE_PATH not set — skipping the runtime-chat config"; return 0; }
  local file slug runtime_id content
  file="$(wordpress_chat_adapter_config_path)"
  slug="$(wordpress_chat_agent_slug)"
  runtime_id="$(wordpress_chat_runtime_id)"
  content="<?php
/**
 * Plugin Name: wp-coding-agents - runtime chat binding
 * Description: Installer-written runtime-chat adapter config (agent slug to runtime ID). Managed by wp-coding-agents.
 */

defined( 'ABSPATH' ) || exit;

\$chat_agents = array( '$slug' => '$runtime_id' );

add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function ( \$config ) use ( \$chat_agents ) {
	\$config = is_array( \$config ) ? \$config : array();
	\$entry = isset( \$config['runtime-chat'] ) && is_array( \$config['runtime-chat'] ) ? \$config['runtime-chat'] : array();
	\$agents = isset( \$entry['agents'] ) && is_array( \$entry['agents'] ) ? \$entry['agents'] : array();
	\$entry['agents'] = array_replace( \$agents, \$chat_agents );
	\$config['runtime-chat'] = \$entry;
	return \$config;
} );

add_filter( 'wp_agent_is_human_facing', static function ( bool \$human_facing, WP_Agent \$agent ) use ( \$chat_agents ): bool {
	return isset( \$chat_agents[ \$agent->get_slug() ] ) || \$human_facing;
}, 10, 2 );"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would write runtime-chat adapter config: $file ($slug -> $runtime_id)"
    return 0
  fi
  mkdir -p "$(dirname "$file")"
  if [ ! -f "$file" ] || ! printf '%s\n' "$content" | cmp -s - "$file"; then
    printf '%s\n' "$content" > "$file"
    log "  Wrote runtime-chat adapter config: $file ($slug -> $runtime_id)"
    [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("Runtime chat binding ($slug -> $runtime_id)")
  fi
  service_file_normalize_perms "$file"
}

wordpress_chat_config_dir() {
  if declare -F roadie_config_dir >/dev/null; then
    roadie_config_dir
    return 0
  fi
  printf '%s\n' "${ROADIE_CONFIG_DIR:-/opt/roadie-config}"
}

# The Roadie context serving this agent: the wordpress-context.json context
# whose agentSlug matches, falling back to the slug itself when the binding
# file does not exist yet (the operator writes it; the channel entry then
# already matches once they name the context after the agent).
wordpress_chat_context_key() {
  local slug config
  slug="$(wordpress_chat_agent_slug)"
  config="$(wordpress_chat_config_dir)/wordpress-context.json"
  if [ -f "$config" ]; then
    python3 - "$config" "$slug" <<'PY'
import json, sys
key = sys.argv[2]
try:
    config = json.load(open(sys.argv[1]))
    for context, binding in (config.get("contexts") or {}).items():
        if isinstance(binding, dict) and binding.get("agentSlug") == sys.argv[2]:
            key = context
            break
except (OSError, ValueError, AttributeError):
    pass
print(key)
PY
    return 0
  fi
  printf '%s\n' "$slug"
}

wordpress_chat_context_file() {
  printf '%s/wordpress-context.json\n' "$(wordpress_chat_config_dir)"
}

# Installer-created Roadie config is owned by the service user, like the rest
# of the Roadie config dir, and readable by Roadie (0644).
wordpress_chat_own_config_file() {
  local file="$1"
  chmod 0644 "$file"
  if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ]; then
    chown "$SERVICE_USER:$(id -gn "$SERVICE_USER" 2>/dev/null || echo "$SERVICE_USER")" "$file" 2>/dev/null || true
  fi
}

# Create wordpress-context.json when it is missing: one context, named after
# the agent, bound to this site. The file is operator-owned once it exists:
# an existing file is never rewritten, and one without a context for this
# agent is reported instead of edited.
wordpress_chat_ensure_context() {
  wordpress_chat_enabled || return 0
  local file slug outcome
  file="$(wordpress_chat_context_file)"
  slug="$(wordpress_chat_agent_slug)"
  if [ -f "$file" ]; then
    outcome="$(python3 - "$file" "$slug" <<'PY'
import json, sys
try:
    contexts = json.load(open(sys.argv[1])).get("contexts") or {}
    bound = any(isinstance(b, dict) and b.get("agentSlug") == sys.argv[2] for b in contexts.values())
except (OSError, ValueError, AttributeError):
    bound = False
print("bound" if bound else "unbound")
PY
)"
    if [ "$outcome" != bound ]; then
      warn "  $file has no context bound to agent \"$slug\"; WordPress chat turns for it will be refused."
      warn "  Add a context with \"agentSlug\": \"$slug\" and \"sitePath\" set to the site root."
      ! declare -p PENDING_ITEMS >/dev/null 2>&1 || PENDING_ITEMS+=("Roadie wordpress-context.json context for agent $slug ($file)")
    fi
    return 0
  fi
  [ -n "${SITE_PATH:-}" ] || { warn "  wordpress_chat: SITE_PATH not set — skipping $file"; return 0; }
  wordpress_chat_validate
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would create $file (context \"$slug\" -> $SITE_PATH, agent $slug)"
    return 0
  fi
  mkdir -p "$(dirname "$file")"
  python3 - "$file" "$slug" "$SITE_PATH" <<'PY'
import json, sys
path, slug, site = sys.argv[1:4]
config = {
    "version": 1,
    "defaultContext": slug,
    "contexts": {slug: {"sitePath": site, "agentSlug": slug, "transport": ["wp"]}},
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(config, handle, indent=2)
    handle.write("\n")
PY
  wordpress_chat_own_config_file "$file"
  log "  Created Roadie WordPress context binding: $file ($slug -> $SITE_PATH)"
  ! declare -p UPDATED_ITEMS >/dev/null 2>&1 || UPDATED_ITEMS+=("Roadie WordPress context $slug ($file)")
}

# The Roadie config the wordpress platform needs to start: the context binding
# and its channel entry. Run before the bridge renders (so the unit lists the
# platform and references channels.yaml) and again from wordpress_chat_apply;
# both steps are idempotent.
wordpress_chat_prepare_roadie_config() {
  wordpress_chat_enabled || return 0
  [ "${EXTERNAL_WORDPRESS:-false}" != true ] || return 0
  wordpress_chat_ensure_context
  wordpress_chat_ensure_channel
}

wordpress_chat_channels_file() {
  printf '%s\n' "${ROADIE_CHANNELS_CONFIG:-$(wordpress_chat_config_dir)/channels.yaml}"
}

# Ensure the `wordpress:<context>` channel resolves in ROADIE_CHANNELS_CONFIG
# (ensureRuntime refuses an unconfigured channel). channels.yaml is
# operator-owned policy, so the edit is text-preserving: a missing file is
# created, a block- or flow-style `channels:` mapping gains one entry (or
# upgrades the legacy empty entry), and unsafe edits are left to the operator.
wordpress_chat_ensure_channel() {
  wordpress_chat_enabled || return 0
  local file channel outcome status=0
  file="$(wordpress_chat_channels_file)"
  channel="wordpress:$(wordpress_chat_context_key)"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would ensure channel \"$channel\" in $file"
    return 0
  fi
  outcome="$(python3 - "$file" "$channel" <<'PY'
import re, sys
from pathlib import Path

file = Path(sys.argv[1])
channel = sys.argv[2]
key = '"%s":' % channel
# agents/chat already authorizes the caller before queuing the turn.
policy = '{ respond: always, threads: per-message }'
entry = f'{key} {policy}'
if not file.exists():
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text("channels:\n  %s\n" % entry, encoding="utf-8")
    print("created")
    raise SystemExit
text = file.read_bytes().decode("utf-8")
# Match only the empty entry this installer used to write, in the block
# mapping or immediately after the opening brace of a flow mapping.
flow = re.search(r"^channels:[ \t]*\{", text, flags=re.M)
block = re.search(r"^channels:[ \t]*(?:#[^\r\n]*)?(?:\r?\n|$)", text, flags=re.M)
legacy = None
if flow:
    legacy = re.match(r"[ \t]*" + re.escape(key) + r"[ \t]*(\{\})(?=\s*[,}])", text[flow.end():])
    offset = flow.end()
elif block:
    offset = block.end()
    end = re.search(r"^[^ \t#\r\n]", text[offset:], flags=re.M)
    body = text[offset:offset + end.start()] if end else text[offset:]
    legacy = re.search(r"^  " + re.escape(key) + r"[ \t]*(\{\})(?=[ \t]*(?:#[^\r\n]*)?\r?$)", body, flags=re.M)
if legacy:
    start, end = legacy.span(1)
    file.write_bytes((text[:offset + start] + policy + text[offset + end:]).encode("utf-8"))
    print("upgraded")
    raise SystemExit
if channel in text:
    print("present")
    raise SystemExit
if not text.strip():
    file.write_text("channels:\n  %s\n" % entry, encoding="utf-8")
    print("created")
    raise SystemExit
if block:
    position = block.end()
    header = block.group()
    newline = "\r\n" if header.endswith("\r\n") else "\n"
    prefix = "" if header.endswith("\n") else newline
    file.write_text(text[:position] + prefix + "  " + entry + newline + text[position:], encoding="utf-8")
    print("inserted")
    raise SystemExit
if flow:
    position = flow.end()
    separator = "" if text[position:].lstrip().startswith("}") else ", "
    file.write_text(text[:position] + entry + separator + text[position:], encoding="utf-8")
    print("inserted")
    raise SystemExit
print("manual")
raise SystemExit(3)
PY
)" || status=$?
  [ "$outcome" != created ] || wordpress_chat_own_config_file "$file"
  case "$outcome" in
    created|inserted|upgraded)
      log "  channels.yaml: $outcome \"$channel\" in $file"
      [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("Roadie channel $channel ($file)")
      ;;
    present) ;;
    *)
      warn "  Could not add \"$channel\" to $file automatically (status $status)."
      warn "  Add it under channels: with respond: always and threads: per-message so Roadie answers the bound WordPress context."
      [ -z "${PENDING_ITEMS+x}" ] || PENDING_ITEMS+=("Roadie channels.yaml entry \"$channel\" in $file")
      ;;
  esac
  return 0
}

wordpress_chat_connector_dir() {
  if [ -n "${WORDPRESS_CHAT_CONNECTOR_DIR:-}" ]; then
    printf '%s\n' "$WORDPRESS_CHAT_CONNECTOR_DIR"
  elif [ "${LOCAL_MODE:-false}" = true ]; then
    printf '%s/inbound-connector\n' "${ROADIE_DATA_DIR:-$HOME/.roadie}"
  else
    printf '/usr/local/lib/wp-coding-agents/inbound-connector%s\n' "$(wordpress_chat_instance_suffix)"
  fi
}

wordpress_chat_connector_unit() {
  printf 'wp-coding-agents-inbound-connector%s.service\n' "$(wordpress_chat_instance_suffix)"
}

wordpress_chat_connector_label() {
  printf 'com.wp.wp-coding-agents-inbound-connector\n'
}

# The connector script plus the wp-control wrapper it polls through (it execs
# a sibling named wp-control; on a managed host that is this run's WP-CLI
# transport pinned to the site path). The WP-CLI executable is written as an
# absolute path: the service runs with its own PATH, where a bare `wp` can
# resolve to a different WP-CLI than the one this run probed.
wordpress_chat_install_connector_files() {
  local dir command executable
  dir="$(wordpress_chat_connector_dir)"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would install the inbound-event-connector and wp-control wrapper into $dir"
    return 0
  fi
  mkdir -p "$dir"
  cp "$SCRIPT_DIR/scripts/inbound-event-connector.py" "$dir/inbound-event-connector"
  wp_cli_transport_ensure
  executable="$(command -v "${WP_CLI_TRANSPORT[0]}" 2>/dev/null || true)"
  command="$(
    [ -z "$executable" ] || WP_CLI_TRANSPORT[0]="$executable"
    wp_cli_transport_display
  )"
  printf '#!/bin/sh\n# Managed by wp-coding-agents: WP-CLI control transport for the inbound connector.\nexec %s "$@" --path=%q --allow-root\n' \
    "$command" "$SITE_PATH" > "$dir/wp-control"
  chmod 0755 "$dir/inbound-event-connector" "$dir/wp-control"
}

wordpress_chat_render_connector_systemd() {
  cat <<EOF
[Unit]
Description=wp-coding-agents inbound event connector (WordPress chat)
After=network.target ${ROADIE_UNIT:-roadie.service}

[Service]
Type=simple
User=$SERVICE_USER
WorkingDirectory=$SITE_PATH
Environment=HOME=$SERVICE_HOME
EnvironmentFile=$(wordpress_chat_env_file)
ExecStart=/usr/bin/env python3 $(wordpress_chat_connector_dir)/inbound-event-connector
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

# launchd has no EnvironmentFile, so the delivery env (secret included) is
# inlined from the 0600 env file at render time, like the AI gateway plist env.
wordpress_chat_render_connector_launchd() {
  local label="$1" env_file key value env_xml="" data_dir
  env_file="$(wordpress_chat_env_file)"
  data_dir="${ROADIE_DATA_DIR:-$HOME/.roadie}"
  for key in WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED \
    WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT \
    WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV \
    "$WORDPRESS_CHAT_SECRET_ENV_NAME" \
    WP_CODING_AGENTS_RUNTIME_ID; do
    value="$(wordpress_chat_read_env_value "$key" "$env_file")"
    [ -n "$value" ] || continue
    env_xml="$env_xml
        <key>$key</key>
        <string>$(xml_escape "$value")</string>"
  done
  plist_document <<EOF
    <key>Label</key>
    <string>$(xml_escape "$label")</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/env</string>
        <string>python3</string>
        <string>$(xml_escape "$(wordpress_chat_connector_dir)/inbound-event-connector")</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$(xml_escape "$SITE_PATH")</string>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$data_dir/inbound-connector.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$data_dir/inbound-connector.error.log")</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(xml_escape "${SERVICE_HOME:-$HOME}")</string>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>$env_xml
    </dict>
EOF
}

wordpress_chat_install_connector_service() {
  if [ "${LOCAL_MODE:-false}" = true ] && [ "${PLATFORM:-}" = mac ]; then
    local label plist_dir plist
    label="$(wordpress_chat_connector_label)"
    plist_dir="${WORDPRESS_CHAT_LAUNCHD_DIR:-$HOME/Library/LaunchAgents}"
    plist="$plist_dir/$label.plist"
    run_cmd mkdir -p "$plist_dir"
    write_file "$plist" "$(wordpress_chat_render_connector_launchd "$label")"
    if [ "${DRY_RUN:-false}" = false ]; then
      launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$plist"
    fi
    log "WordPress chat connector: $label"
    return 0
  fi
  if [ "${LOCAL_MODE:-false}" = true ]; then
    log "Local mode: run the inbound connector manually with:"
    log "  set -a; . $(wordpress_chat_env_file); set +a; python3 $(wordpress_chat_connector_dir)/inbound-event-connector"
    return 0
  fi
  local unit_dir unit
  unit_dir="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
  unit="$(wordpress_chat_connector_unit)"
  write_file "$unit_dir/$unit" "$(wordpress_chat_render_connector_systemd)"
  run_cmd systemctl daemon-reload
  run_cmd systemctl enable "$unit"
  run_cmd systemctl restart "$unit"
  log "WordPress chat connector: $unit"
}

# One idempotent pass, called from setup and upgrade. No-op unless opted in.
wordpress_chat_apply() {
  if [ "${WORDPRESS_CHAT_DISABLE:-false}" = true ]; then
    [ -z "${WORDPRESS_CHAT_AGENT:-}" ] \
      || error "--no-wordpress-chat conflicts with --wordpress-chat-agent"
    wordpress_chat_disable
    return 0
  fi
  wordpress_chat_enabled || return 0
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    warn "  --wordpress-chat-agent is not managed on the external WordPress profile; start the installed inbound-event-connector from the runtime environment instead"
    return 0
  fi
  log "WordPress chat: agent $(wordpress_chat_agent_slug) -> runtime $(wordpress_chat_runtime_id)"
  wordpress_chat_write_env
  wordpress_chat_write_adapter_config
  wordpress_chat_prepare_roadie_config
  wordpress_chat_install_connector_files
  wordpress_chat_install_connector_service
}
