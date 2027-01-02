#!/bin/bash
# bridges/roadie.sh — Roadie Discord bridge, the only chat bridge.
#
# Roadie (https://github.com/Extra-Chill/roadie) is the host-agnostic
# chat-to-agent bridge that replaced Kimaki. The host supplies configuration;
# Roadie owns the behavior Kimaki needed outside-in workarounds for:
#
#   Kimaki workaround                         Roadie
#   ----------------------------------------  ----------------------------------
#   restart-continuation.py (ExecStartPost)    resumes interrupted runs itself
#   post-upgrade.sh prompt patch + skill pass  ROADIE_PROMPT_CONFIG, host skills
#   self-upgrade suppression                   ROADIE_MANAGED=1
#   sudoers dispatch wrapper                   send token + POST /roadie/send
#   seed-kimaki-credential.mjs                 ROADIE_BOT_TOKEN_FILE
#
# Install layout:
#   VPS:   Roadie package  /usr/local/lib/wp-coding-agents/roadie  (root-owned,
#                          world-readable so www-data can run `roadie send`)
#          Config          /opt/roadie-config/{roadie-plugins,prompt-config.yaml}
#          Secrets         /etc/wp-coding-agents/roadie<suffix>/{bot-token,send-token}
#          Unit            /etc/systemd/system/roadie[-<name>].service
#   Local: npm global install of the pinned tarball; config under
#          $ROADIE_DATA_DIR/roadie-config; launchd plist com.wp.roadie on macOS.
#
# The release is pinned in bridges/roadie/roadie-version; the host owns
# upgrades (ROADIE_MANAGED=1), so Roadie never upgrades itself.

ROADIE_RELEASE_URL_TEMPLATE='https://github.com/Extra-Chill/roadie/releases/download/v%s/extrachill-roadie-%s.tgz'
ROADIE_PACKAGE_NAME='@extrachill/roadie'
# Floor of last resort for the node that runs the Roadie service: the
# pinned release uses `await using`, which needs Node >= 24, and on an
# older node the unit crash-loops with `SyntaxError: Unexpected identifier`
# while systemd still reports it active (--auto-restart keeps the wrapper
# up, #692). roadie_min_node_major prefers a simple ">=N" engines.node from
# the installed package when one appears; today's package has no engines
# field at all.
ROADIE_MIN_NODE_MAJOR=24
# Pi is Roadie's only agent backend (v0.67.0): the pinned Pi package is
# installed alongside Roadie and verified as the service user.
ROADIE_PI_PACKAGE_NAME='@earendil-works/pi-coding-agent'
# Roadie refuses Pi below this major (agent-backend/registry.ts MIN_PI_MAJOR).
ROADIE_PI_MIN_MAJOR=1

# ============================================================================
# Identity
# ============================================================================

bridge_systemd_units()  { echo "${ROADIE_UNIT:-roadie.service}"; }
bridge_launchd_labels() { echo "com.wp.roadie"; }
# Kimaki units this bridge migrates from; read for service identity only.
bridge_legacy_systemd_units() { echo "kimaki$(_roadie_instance_suffix).service"; }
bridge_binaries()       { echo "roadie"; }
bridge_display_name()   { echo "roadie"; }
bridge_display_title()  { echo "Roadie"; }

# Ready when Roadie can authenticate: a token from setup, a token file, or
# saved credentials in an existing data dir (onboarding or a Kimaki migration).
bridge_is_ready() {
  [ -n "${ROADIE_BOT_TOKEN:-}" ] && return 0
  [ -s "$(_roadie_bot_token_file)" ] 2>/dev/null && return 0
  [ -n "${ROADIE_DATA_DIR:-}" ] && [ -s "$ROADIE_DATA_DIR/discord-sessions.db" ]
}

roadie_pinned_version() {
  local file="$SCRIPT_DIR/bridges/roadie/roadie-version" version
  version="$(tr -d '[:space:]' < "$file" 2>/dev/null || true)"
  [ -n "$version" ] || error "Roadie release pin is missing: $file"
  printf '%s\n' "$version"
}

roadie_release_url() {
  local version
  version="$(roadie_pinned_version)"
  # shellcheck disable=SC2059
  printf "$ROADIE_RELEASE_URL_TEMPLATE\n" "$version" "$version"
}

_roadie_unit_env_value() {
  local unit_file="$1" key="$2"
  sed -n "s/^Environment=${key}=//p" "$unit_file" | head -1
}

_roadie_validate_lock_port() {
  [ -z "${ROADIE_LOCK_PORT:-}" ] && return 0
  case "$ROADIE_LOCK_PORT" in *[!0-9]*) error "Invalid Roadie lock port '$ROADIE_LOCK_PORT'" ;; esac
  if [ "$ROADIE_LOCK_PORT" -lt 1 ] || [ "$ROADIE_LOCK_PORT" -gt 65535 ]; then
    error "Invalid Roadie lock port '$ROADIE_LOCK_PORT' (expected 1-65535)"
  fi
}

# ROADIE_SEND_LISTEN (Roadie v0.91.0): a send-only listener serving just
# POST /roadie/send and GET /health behind the same send token, so a runner on
# another (tailnet) machine can deliver Homeboy run-completion notifications.
# Accepted forms: <host>:<port> or [<ipv6>]:<port>, port 1-65535. Unset means
# no listener and no rendered env line.
_roadie_validate_send_listen() {
  _roadie_validate_listen "${ROADIE_SEND_LISTEN:-}" --roadie-send-listen
}

# Validate nonempty values adopted from an existing service (or the env)
# as well as inputs to the renderers. Empty values are intentionally omitted.
_roadie_validate_report() {
  if [ -n "${ROADIE_REPORT_CHANNEL_ID:-}" ] && ! roadie_report_channel_valid "$ROADIE_REPORT_CHANNEL_ID"; then
    error "Invalid ROADIE_REPORT_CHANNEL_ID (expected digits only; see --roadie-report-channel)"
    return 1
  fi
  if [ -n "${ROADIE_REPORT_PERMISSIONS:-}" ] && ! roadie_report_permissions_valid "$ROADIE_REPORT_PERMISSIONS"; then
    error "Invalid ROADIE_REPORT_PERMISSIONS (expected inherit or comma-separated tool[:pattern]:allow|deny|ask rules; see --roadie-report-permissions)"
    return 1
  fi
}

_roadie_report_carry_from_plist() {
  local plist="$1" key explicit
  [ -f "$plist" ] || return 0
  for key in ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS; do
    explicit="${key}_EXPLICIT"
    if [ "${!explicit:-false}" != true ]; then
      printf -v "$key" '%s' "$(_plist_string_after_key "$plist" "$key" || true)"
    fi
  done
}

_roadie_report_plist_env() {
  local key
  for key in ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS; do
    if [ -n "${!key:-}" ]; then
      printf '\n        <key>%s</key>\n        <string>%s</string>' "$key" "$(xml_escape "${!key}")"
    fi
  done
}

# _roadie_validate_listen <value> <flag> — shared <host>:<port> validation for
# the send listener and the credential pool host (--roadie-pool-listen).
_roadie_validate_listen() {
  local value="$1" flag="$2" host port
  [ -n "$value" ] || return 0
  case "$value" in
    \[*\]:*)
      host="${value%%]:*}"; host="${host#[}"; port="${value##*]:}"
      case "$host" in ''|*[!0-9A-Fa-f:.%]*) host="" ;; esac
      ;;
    *:*:*) host="" ;;
    *:*)
      host="${value%:*}"; port="${value##*:}"
      case "$host" in *[!A-Za-z0-9.-]*) host="" ;; esac
      ;;
    *) host="" ;;
  esac
  case "${port:-}" in ''|*[!0-9]*|??????*) port="" ;; esac
  if [ -z "$host" ] || [ -z "$port" ] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
    error "Invalid $flag '$value' (expected <host>:<port> or [<ipv6>]:<port>, port 1-65535)"
    return 1
  fi
}

# The URL a remote runner posts to. A wildcard bind is not an address a peer
# can dial, so the summary leaves a placeholder for this machine's address.
_roadie_send_listen_url() {
  local value="${ROADIE_SEND_LISTEN:-}" host port
  [ -n "$value" ] || return 0
  port="${value##*:}"
  host="${value%:*}"
  case "$host" in 0.0.0.0|'[::]'|'[0:0:0:0:0:0:0:0]') host="<this-host>" ;; esac
  printf 'http://%s:%s/roadie/send\n' "$host" "$port"
}

# Remote sender settings for the setup summary; silent without a listener.
roadie_send_listen_summary() {
  [ -n "${ROADIE_SEND_LISTEN:-}" ] || return 0
  echo "Roadie send listener:"
  echo "  Listen:    $ROADIE_SEND_LISTEN"
  echo "  Remote runners send with:"
  echo "    HOMEBOY_SESSION_SEND_URL=$(_roadie_send_listen_url)"
  echo "    HOMEBOY_SESSION_SEND_TOKEN_FILE=$(_roadie_send_token_file)"
  echo ""
}

_roadie_normalize_unit_name() {
  local unit="$1" stem
  [ -n "$unit" ] || error "Invalid Roadie unit: name cannot be empty"
  case "$unit" in
    *.service) ;;
    *) unit="$unit.service" ;;
  esac
  case "$unit" in
    */*|*\\*|*..*|*[!A-Za-z0-9_.@-]*)
      error "Invalid Roadie unit '$unit' (expected a traversal-safe unit basename)"
      ;;
  esac
  stem="${unit%.service}"
  case "$stem" in
    roadie|roadie-?*) ;;
    *) error "Invalid Roadie unit '$unit' (expected roadie.service or roadie-<name>.service)" ;;
  esac
  printf '%s\n' "$unit"
}

_roadie_remove_systemd_env_key() {
  local env_block="$1" key="$2"
  printf '%s\n' "$env_block" | grep -v -e "^Environment=${key}=" -e "^Environment=\"${key}=" || true
}

_roadie_unit_dir() {
  printf '%s\n' "${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
}

# Select an installed Roadie instance by exact WordPress WorkingDirectory.
# Explicit inputs win; otherwise zero matches keeps the default only when no
# Roadie unit exists, one match is adopted, and ambiguity is fatal.
_roadie_resolve_instance() {
  local unit_dir
  unit_dir="$(_roadie_unit_dir)"
  ROADIE_UNIT=$(_roadie_normalize_unit_name "${ROADIE_UNIT:-roadie.service}")

  local unit working normalized_site="$SITE_PATH" matches=() installed=()
  if [ -d "$SITE_PATH" ]; then
    normalized_site=$(cd "$SITE_PATH" 2>/dev/null && pwd -P || printf '%s' "$SITE_PATH")
  fi

  if [ "${ROADIE_UNIT_EXPLICIT:-false}" != true ]; then
    for unit in "$unit_dir"/roadie*.service; do
      [ -f "$unit" ] || continue
      installed+=("$unit")
      working=$(sed -n 's/^WorkingDirectory=//p' "$unit" | head -1)
      [ -n "$working" ] || continue
      if [ -d "$working" ]; then
        working=$(cd "$working" 2>/dev/null && pwd -P || printf '%s' "$working")
      fi
      [ "$working" = "$normalized_site" ] && matches+=("$unit")
    done
    if [ ${#matches[@]} -eq 1 ]; then
      ROADIE_UNIT=$(basename "${matches[0]}")
      log "  Selected $ROADIE_UNIT for WorkingDirectory=$SITE_PATH"
    elif [ ${#matches[@]} -gt 1 ]; then
      error "Multiple Roadie units target $SITE_PATH: ${matches[*]}. Pass --roadie-unit <unit>."
    elif [ ${#installed[@]} -gt 0 ]; then
      error "No Roadie unit targets $SITE_PATH. Pass --roadie-unit <unit> to select or create one. Installed: ${installed[*]}"
    fi
  fi

  local unit_file="$unit_dir/$ROADIE_UNIT"
  if [ ! -f "$unit_file" ]; then
    _roadie_validate_lock_port
    _roadie_validate_send_listen || return $?
    _roadie_validate_report || return $?
    return 0
  fi

  local value unit_user unit_home key explicit
  unit_user=$(_systemd_unit_user "$unit_file" || true)
  unit_home=$(_roadie_unit_env_value "$unit_file" HOME)
  if [ "${SERVICE_USER_FORCED:-false}" != true ] && [ -n "$unit_user" ]; then
    SERVICE_USER="$unit_user"
    [ -n "$unit_home" ] || unit_home=$(getent passwd "$unit_user" 2>/dev/null | cut -d: -f6)
    [ -n "$unit_home" ] || { [ "$unit_user" = root ] && unit_home=/root || unit_home="/home/$unit_user"; }
    SERVICE_HOME="$unit_home"
    # Consumed by the install flow that sources this bridge (infrastructure,
    # summary), not within this file.
    # shellcheck disable=SC2034
    [ "$unit_user" = root ] && RUN_AS_ROOT=true || RUN_AS_ROOT=false
  fi

  if [ "${ROADIE_DATA_DIR_EXPLICIT:-false}" != true ]; then
    value=$(_roadie_unit_env_value "$unit_file" ROADIE_DATA_DIR)
    ROADIE_DATA_DIR="${value:-$SERVICE_HOME/.roadie}"
  fi
  if [ "${ROADIE_LOCK_PORT_EXPLICIT:-false}" != true ]; then
    ROADIE_LOCK_PORT=$(_roadie_unit_env_value "$unit_file" ROADIE_LOCK_PORT)
  fi
  if [ "${ROADIE_POOL_URL_EXPLICIT:-false}" != true ]; then
    ROADIE_POOL_URL=$(_roadie_unit_env_value "$unit_file" ROADIE_POOL_URL)
  fi
  if [ "${ROADIE_SEND_LISTEN_EXPLICIT:-false}" != true ]; then
    ROADIE_SEND_LISTEN=$(_roadie_unit_env_value "$unit_file" ROADIE_SEND_LISTEN)
  fi
  for key in ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS; do
    explicit="${key}_EXPLICIT"
    if [ "${!explicit:-false}" != true ]; then
      printf -v "$key" '%s' "$(_roadie_unit_env_value "$unit_file" "$key")"
    fi
  done
  if [ "${ROADIE_PI_MODEL_EXPLICIT:-false}" != true ]; then
    ROADIE_PI_MODEL=$(_roadie_unit_env_value "$unit_file" ROADIE_PI_MODEL)
  fi
  if [ "${ROADIE_PI_TITLE_MODEL_EXPLICIT:-false}" != true ]; then
    ROADIE_PI_TITLE_MODEL=$(_roadie_unit_env_value "$unit_file" ROADIE_PI_TITLE_MODEL)
  fi
  if [ -z "${AGENT_SLUG:-}" ]; then
    AGENT_SLUG=$(_roadie_unit_env_value "$unit_file" DATAMACHINE_AGENT_SLUG)
  fi
  _roadie_validate_lock_port
  _roadie_validate_send_listen || return $?
  _roadie_validate_report
}

_roadie_instance_suffix() {
  local unit="${ROADIE_UNIT:-roadie.service}"
  [ "$unit" = "roadie.service" ] && return 0
  unit="${unit%.service}"
  unit="${unit#roadie-}"
  printf -- '-%s' "$unit"
}

_roadie_effective_uid() {
  printf '%s\n' "${WP_CODING_AGENTS_TEST_EUID:-$(id -u)}"
}

_roadie_shell_quote() {
  local value="$1"
  value=${value//\'/\'\\\'\'}
  printf "'%s'" "$value"
}

# The `--roadie-only` re-run that repairs any root-owned Roadie artifact.
_roadie_root_repair_command() {
  local command
  printf -v command 'sudo -- %q --roadie-only --wp-path %q --roadie-unit %q' \
    "$SCRIPT_DIR/upgrade.sh" "$SITE_PATH" "${ROADIE_UNIT:-roadie.service}"
  printf '%s\n' "$command"
}

# ============================================================================
# Package (pinned release tarball)
# ============================================================================

_roadie_uses_system_prefix() {
  [ "${LOCAL_MODE:-false}" != true ]
}

# Run an npm command under the bounded reconciler's progress contract (#725).
#
# npm only prints on completion ("changed 185 packages in 9m"), so the
# bounded reconcile step that wraps this function sees a silent child and
# kills it at the fixed step budget — a cold global install (empty npm cache)
# took 514s against the 420s deadline. The bounded runner extends the
# deadline while RECONCILER_STEP_PROGRESS_FILE is touched, so heartbeat while
# the npm child is still accumulating CPU time: an active download and reify
# keep the CPU busy, while a stalled npm stops the heartbeat and the fixed
# step deadline applies again. Outside the reconciler (no progress file
# advertised, dry-run) this is a plain run_cmd.
_roadie_run_with_progress() {
  local progress_file="${RECONCILER_STEP_PROGRESS_FILE:-}"
  if [ -z "$progress_file" ] || [ "${DRY_RUN:-false}" = true ]; then
    run_cmd npm "$@"
    return
  fi
  local pid cpu last_cpu=""
  npm "$@" &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    cpu="$(ps -o time= -p "$pid" 2>/dev/null | tr -d '[:space:]')"
    if [ -n "$cpu" ] && [ "$cpu" != "$last_cpu" ]; then
      last_cpu="$cpu"
      touch "$progress_file" 2>/dev/null || true
    fi
    sleep 5
  done
  wait "$pid"
}

# Root-owned and world-readable: the service user runs it, and www-data runs
# `roadie send` from the dispatch transport without any sudo hop.
_roadie_system_prefix() {
  printf '%s\n' "${ROADIE_SYSTEM_PREFIX:-/usr/local/lib/wp-coding-agents/roadie}"
}

# The installed Roadie package directory (system prefix or global npm root).
roadie_package_dir() {
  if _roadie_uses_system_prefix; then
    printf '%s/lib/node_modules/%s\n' "$(_roadie_system_prefix)" "$ROADIE_PACKAGE_NAME"
  else
    printf '%s/%s\n' "$(npm root -g 2>/dev/null)" "$ROADIE_PACKAGE_NAME"
  fi
}

_roadie_installed_version() {
  local package_json
  package_json="$(roadie_package_dir)/package.json"
  [ -f "$package_json" ] || return 0
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$package_json" 2>/dev/null || true
}

_roadie_provision_package() {
  local want have url prefix
  want="$(roadie_pinned_version)"
  have="$(_roadie_installed_version)"
  if [ "$have" = "$want" ] && [ "${DRY_RUN:-false}" != true ]; then
    log "Roadie $want already installed"
    return 0
  fi
  url="$(roadie_release_url)"

  if ! _roadie_uses_system_prefix; then
    _roadie_run_with_progress install -g "$url" || return 1
    return 0
  fi

  prefix="$(_roadie_system_prefix)"
  # A user-owned prefix (the credential pool host's user scope) needs no root.
  if [ "${ROADIE_PREFIX_USER_OWNED:-false}" != true ] && \
     [ "$(_roadie_effective_uid)" -ne 0 ] && [ "${DRY_RUN:-false}" != true ]; then
    warn "  Roadie ${have:-(not installed)} needs $want; installing into $prefix requires root."
    warn "  Root repair required: $(_roadie_root_repair_command)"
    PENDING_ITEMS+=("Roadie $want install (root)")
    return 0
  fi
  run_cmd mkdir -p "$prefix" || return 1
  # A failed npm install (e.g. a dependency not yet on the registry) leaves the
  # previous Roadie in place. Report it instead of claiming the upgrade, so the
  # caller stops before restarting onto a version that is not there.
  if ! _roadie_run_with_progress install -g --prefix "$prefix" "$url"; then
    warn "  Roadie $want install into $prefix failed; ${have:-no version} remains installed."
    return 1
  fi
  if [ "${DRY_RUN:-false}" != true ]; then
    chmod -R a+rX "$prefix"
    local installed
    installed="$(_roadie_installed_version)"
    if [ "$installed" != "$want" ]; then
      warn "  Roadie install reported success but ${installed:-nothing} is installed in $prefix, not $want."
      return 1
    fi
    log "Roadie ${have:+$have → }$want installed in $prefix"
    UPDATED_ITEMS+=("Roadie $want")
  fi
}

# ============================================================================
# Pi agent backend (pinned npm package)
# ============================================================================

roadie_pi_pinned_version() {
  local file="$SCRIPT_DIR/bridges/roadie/pi-version" version
  version="$(tr -d '[:space:]' < "$file" 2>/dev/null || true)"
  [ -n "$version" ] || error "Pi release pin is missing: $file"
  printf '%s\n' "$version"
}

# Root-owned and world-readable beside the Roadie prefix, like Roadie itself.
_roadie_pi_system_prefix() {
  printf '%s\n' "${ROADIE_PI_SYSTEM_PREFIX:-/usr/local/lib/wp-coding-agents/pi}"
}

_roadie_pi_prefix() {
  if _roadie_uses_system_prefix; then
    _roadie_pi_system_prefix
  else
    npm prefix -g 2>/dev/null
  fi
}

_roadie_pi_bin() {
  printf '%s/bin/pi\n' "$(_roadie_pi_prefix)"
}

_roadie_pi_installed_version() {
  local package_json
  package_json="$(_roadie_pi_prefix)/lib/node_modules/$ROADIE_PI_PACKAGE_NAME/package.json"
  [ -f "$package_json" ] || return 0
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$package_json" 2>/dev/null || true
}

# Install the pinned Pi. Returns non-zero when it is not installed afterwards.
_roadie_provision_pi() {
  local want have prefix
  want="$(roadie_pi_pinned_version)"
  have="$(_roadie_pi_installed_version)"
  [ "$have" != "$want" ] || return 0
  if ! _roadie_uses_system_prefix; then
    _roadie_run_with_progress install -g "$ROADIE_PI_PACKAGE_NAME@$want"
    return
  fi
  prefix="$(_roadie_pi_system_prefix)"
  if [ "$(_roadie_effective_uid)" -ne 0 ] && [ "${DRY_RUN:-false}" != true ]; then
    warn "  Pi ${have:-(not installed)} needs $want; installing into $prefix requires root."
    warn "  Root repair required: $(_roadie_root_repair_command)"
    PENDING_ITEMS+=("Pi $want install (root)")
    return 1
  fi
  run_cmd mkdir -p "$prefix" || return 1
  _roadie_run_with_progress install -g --prefix "$prefix" "$ROADIE_PI_PACKAGE_NAME@$want" || return 1
  if [ "${DRY_RUN:-false}" != true ]; then
    chmod -R a+rX "$prefix"
    log "Pi ${have:+$have → }$want installed in $prefix"
    UPDATED_ITEMS+=("Pi $want")
  fi
}

# Run Pi as the identity the service runs under, through the node the Roadie
# service uses, against Roadie's own agent dir (where the credential pools
# write models.json). Extra `VAR=value` env goes before the binary.
_roadie_pi_agent_dir() {
  printf '%s/pi-agent\n' "${ROADIE_DATA_DIR:-${SERVICE_HOME:-$HOME}/.roadie}"
}

_roadie_pi_run() {
  local bin="$1" node_dir agent_dir
  shift
  node_dir="$(_resolve_node_bin_dir "$ROADIE_BIN")"
  agent_dir="$(_roadie_pi_agent_dir)"
  if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ] && [ "$(id -un)" != "$SERVICE_USER" ]; then
    sudo -n -H -u "$SERVICE_USER" env HOME="$SERVICE_HOME" PATH="$node_dir:/usr/local/bin:/usr/bin:/bin" PI_CODING_AGENT_DIR="$agent_dir" "$bin" "$@" 2>&1
  else
    PATH="$node_dir:$PATH" PI_CODING_AGENT_DIR="$agent_dir" "$bin" "$@" 2>&1
  fi
}

# `pi --version` as the service user. Prints the version on success.
_roadie_pi_service_version() {
  local output
  output="$(_roadie_pi_run "$1" --version)" || return 1
  printf '%s\n' "$output" | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1
}

# Install and verify Pi once per run (every instance on a host shares the one
# install). Sets ROADIE_PI_VERIFIED to the verified binary, or `none`.
_roadie_verify_pi() {
  [ -z "${ROADIE_PI_VERIFIED:-}" ] || return 0
  ROADIE_PI_VERIFIED=none
  local bin version
  if ! _roadie_provision_pi; then
    warn "  Pi is not installed; Roadie cannot start without it."
    return 0
  fi
  [ "${DRY_RUN:-false}" != true ] || return 0
  bin="$(_roadie_pi_bin)"
  version="$(_roadie_pi_service_version "$bin" || true)"
  if [ -n "$version" ] && [ "${version%%.*}" -ge "$ROADIE_PI_MIN_MAJOR" ]; then
    ROADIE_PI_VERIFIED="$bin"
    log "Roadie agent backend: Pi $version ($bin)"
  else
    warn "  $bin --version failed or is below ${ROADIE_PI_MIN_MAJOR}.x as ${SERVICE_USER:-$(id -un)} (${version:-no version}); Roadie cannot start until Pi passes its version gate."
    PENDING_ITEMS+=("Pi ${ROADIE_PI_MIN_MAJOR}.x for Roadie ($bin)")
  fi
}

# Pi built-ins Roadie sessions get on top of Pi's defaults (read, bash, edit,
# write): the read-only search tools, so a team seat without bash can still
# research code (#898). Roadie gates them as the grep/find/ls permissions; the
# team-seat rules in roadie-plugins/wordpress-context.mjs scope them to
# wp-content.
ROADIE_PI_EXTRA_TOOLS=(grep find ls)

# Merge `"defaultTools": ["+grep", "+find", "+ls"]` into the settings.json of
# the agent dir Roadie runs Pi against. Idempotent: other keys are kept, an
# entry is never duplicated, and a tool the operator already names in any form
# (`grep`, `+grep`, `-grep`) is left as the operator set it. An unreadable or
# non-object settings.json, or a non-list defaultTools, is reported and left
# untouched. Unchanged files are not rewritten.
_roadie_configure_pi_settings() {
  local agent_dir settings data_dir created=() result
  agent_dir="$(_roadie_pi_agent_dir)"
  settings="$agent_dir/settings.json"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would merge defaultTools +${ROADIE_PI_EXTRA_TOOLS[*]} into $settings"
    return 0
  fi
  data_dir="$(dirname "$agent_dir")"
  [ -d "$data_dir" ] || created+=("$data_dir")
  [ -d "$agent_dir" ] || created+=("$agent_dir")
  mkdir -p "$agent_dir" || { warn "  Could not create $agent_dir; Pi search tools not enabled."; return 0; }
  result="$(python3 - "$settings" "${ROADIE_PI_EXTRA_TOOLS[@]}" <<'PY'
import json
import os
import sys

path = sys.argv[1]
tools = sys.argv[2:]
try:
    with open(path, encoding="utf-8") as handle:
        original = handle.read()
except FileNotFoundError:
    original = None
try:
    data = {} if original is None or not original.strip() else json.loads(original)
except ValueError:
    print("invalid: not valid JSON")
    sys.exit(0)
if not isinstance(data, dict):
    print("invalid: not a JSON object")
    sys.exit(0)
current = data.get("defaultTools")
if current is None:
    current = []
if not isinstance(current, list):
    print("invalid: defaultTools is not a list")
    sys.exit(0)
named = {entry.lstrip("+-") for entry in current if isinstance(entry, str)}
added = ["+" + tool for tool in tools if tool not in named]
if not added and original is not None:
    print("unchanged")
    sys.exit(0)
data["defaultTools"] = current + added
temp = path + ".tmp"
with open(temp, "w", encoding="utf-8") as handle:
    handle.write(json.dumps(data, indent=2) + "\n")
if original is not None:
    os.chmod(temp, os.stat(path).st_mode & 0o7777)
else:
    os.chmod(temp, 0o644)
os.replace(temp, path)
print("updated")
PY
)" || result="invalid: merge failed"
  case "$result" in
    updated)
      if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ]; then
        chown "$SERVICE_USER:$SERVICE_USER" ${created[@]+"${created[@]}"} "$settings" 2>/dev/null || true
      fi
      log "Pi settings: defaultTools enables ${ROADIE_PI_EXTRA_TOOLS[*]} ($settings)"
      UPDATED_ITEMS+=("Pi settings.json defaultTools ($settings)")
      ;;
    unchanged) ;;
    *)
      warn "  $settings: ${result#invalid: }; left untouched, so Roadie sessions lack Pi's ${ROADIE_PI_EXTRA_TOOLS[*]} tools."
      PENDING_ITEMS+=("Pi defaultTools in $settings")
      ;;
  esac
}

# Resolve the Pi keys for the instance being rendered. ROADIE_PI_BIN names the
# managed binary once it verifies; otherwise it is left out and Roadie looks
# for `pi` on PATH, failing at startup with its own error when none works.
_roadie_select_pi() {
  _roadie_configure_pi_settings
  if [ "${DRY_RUN:-false}" = true ]; then
    ROADIE_PI_BIN="$(_roadie_pi_bin)"
    return 0
  fi
  _roadie_verify_pi
  if [ "$ROADIE_PI_VERIFIED" != none ]; then
    ROADIE_PI_BIN="$ROADIE_PI_VERIFIED"
  else
    ROADIE_PI_BIN=""
    error "Pi could not be installed or verified; refusing to configure Roadie."
    return 1
  fi
}

# The Pi model the rendered service carries. With the WP AI Gateway opted in
# (#774) the gateway provider wins over whatever a previously rendered unit
# carried (e.g. roadie/opus), unless the operator pinned ROADIE_PI_MODEL
# explicitly for this run. Without the gateway, the resolved value (operator,
# existing unit/plist, or empty for Roadie's credential-pool default) passes
# through unchanged.
_roadie_pi_model_value() {
  if [ "${ROADIE_PI_MODEL_EXPLICIT:-false}" != true ] \
    && declare -F ai_gateway_enabled >/dev/null && ai_gateway_enabled \
    && declare -F ai_gateway_pi_model >/dev/null; then
    ai_gateway_pi_model
    return
  fi
  printf '%s' "${ROADIE_PI_MODEL:-}"
}

roadie_bin() {
  if _roadie_uses_system_prefix; then
    printf '%s/bin/roadie\n' "$(_roadie_system_prefix)"
    return 0
  fi
  command -v roadie 2>/dev/null || printf '%s\n' roadie
}

bridge_runtime_bin() { roadie_bin; }

bridge_session_sender_env() {
  local token_file
  token_file="$(_roadie_send_token_file)"
  printf 'Environment=%s\n' \
    "$(systemd_quote "HOMEBOY_SESSION_SEND_URL=$(_roadie_local_send_url)")" \
    "$(systemd_quote "HOMEBOY_SESSION_SEND_TOKEN_FILE=${token_file//%/%%}")"
}

# ============================================================================
# Node preflight (the pinned release needs Node >= ROADIE_MIN_NODE_MAJOR)
# ============================================================================

# Minimum Node major the pinned Roadie release runs on. The installed
# package's engines.node wins when it carries a simple ">=N" (so a future
# Roadie that raises its floor is honored without touching this file);
# today's package declares no engines field, so the constant answers.
roadie_min_node_major() {
  local package_json major
  package_json="$(roadie_package_dir)/package.json"
  if [ -f "$package_json" ]; then
    major="$(python3 -c 'import json,re,sys; engines=json.load(open(sys.argv[1])).get("engines",{}).get("node",""); m=re.fullmatch(r">=\s*(\d+)", engines.strip()); print(m.group(1) if m else "")' "$package_json" 2>/dev/null || true)"
    case "$major" in
      ''|*[!0-9]*) ;;
      *) printf '%s\n' "$major"; return 0 ;;
    esac
  fi
  printf '%s\n' "$ROADIE_MIN_NODE_MAJOR"
}

# The node binary the Roadie service will actually run: the same resolution
# the rendered service PATH uses (bridges/_dispatch.sh reads it out of the
# roadie bin's npm shim), falling back to this shell's node.
_roadie_service_node_bin() {
  local node_dir
  node_dir="$(_resolve_node_bin_dir "${ROADIE_BIN:-$(roadie_bin)}")"
  if [ -n "$node_dir" ] && [ -x "$node_dir/node" ]; then
    printf '%s/node\n' "$node_dir"
    return 0
  fi
  command -v node 2>/dev/null || return 1
}

# Why the resolved node cannot run the pinned release, printed with the
# found version, the required one, and the fix; prints nothing and returns
# 0 when the node is fine. Callers only choose the tone.
_roadie_node_preflight_refusal() {
  local min node_bin node_version major=""
  min="$(roadie_min_node_major)"
  if ! node_bin="$(_roadie_service_node_bin)"; then
    printf 'no node binary found on the service PATH: Roadie %s needs Node >= %s; install Node >= %s (e.g. from NodeSource) and re-run\n' \
      "$(roadie_pinned_version)" "$min" "$min"
    return 1
  fi
  node_version="$("$node_bin" --version 2>/dev/null || true)"
  case "$node_version" in
    v[0-9]*) major="${node_version#v}"; major="${major%%.*}" ;;
  esac
  if [ -n "$major" ] && [ "$major" -ge "$min" ]; then
    return 0
  fi
  local found="node at $node_bin reported no version"
  [ -n "$node_version" ] && found="node $node_version at $node_bin"
  printf 'unsuitable node (%s): Roadie %s needs Node >= %s; install Node >= %s (e.g. from NodeSource) and re-run\n' \
    "$found" "$(roadie_pinned_version)" "$min" "$min"
  return 1
}

# _roadie_node_preflight <what> <fatal|warn> [<consequence-note>]
#
# Gates every path that would leave a Roadie service behind. A refusal is
# fatal for the Kimaki migration — Kimaki is still running there as the
# fallback bridge, and error() keeps it that way — and a loud skip for a
# fresh install: nothing would be lost, but one broken bridge must not
# abort the whole install, so warn + pending item and the caller leaves the
# service uninstalled (a re-run after installing Node >= N converges).
# Dry-run reports the refusal as a dry-run line instead of acting.
_roadie_node_preflight() {
  local what="$1" tone="$2" note="${3:-}" refusal
  if refusal="$(_roadie_node_preflight_refusal)"; then
    return 0
  fi
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Refusing $what: $refusal${note:+ $note}"
    return 1
  fi
  if [ "$tone" = fatal ]; then
    error "Refusing $what: $refusal${note:+ $note}"
  fi
  warn "  Refusing $what: $refusal"
  warn "  Roadie service not installed; install Node >= $(roadie_min_node_major) and re-run"
  if declare -p PENDING_ITEMS >/dev/null 2>&1; then
    PENDING_ITEMS+=("Roadie skipped: needs Node >= $(roadie_min_node_major) ($(roadie_pinned_version))")
  fi
  return 1
}

# ============================================================================
# Secrets (bot token, send token)
# ============================================================================

_roadie_secrets_dir() {
  if [ "${LOCAL_MODE:-false}" = true ]; then
    printf '%s/secrets\n' "${ROADIE_DATA_DIR:-$HOME/.roadie}"
  else
    printf '%s/roadie%s\n' "${ROADIE_SECRETS_ROOT:-/etc/wp-coding-agents}" "$(_roadie_instance_suffix)"
  fi
}

_roadie_recorder_env_file() { printf '%s/wordpress-recorder.env\n' "$(_roadie_secrets_dir)"; }

_roadie_bot_token_file()  { printf '%s/bot-token\n' "$(_roadie_secrets_dir)"; }
_roadie_send_token_file() { printf '%s/send-token\n' "$(_roadie_secrets_dir)"; }

# WordPress CLI dispatch still runs as the web user. Keep its copy separate
# from the private credential file referenced by Roadie and Homeboy.
_roadie_dispatch_token_file() {
  if [ "${LOCAL_MODE:-false}" != true ] && getent group "$(_roadie_dispatch_group)" >/dev/null 2>&1; then
    printf '%s/dispatch-token\n' "$(_roadie_secrets_dir)"
  else
    _roadie_send_token_file
  fi
}
_roadie_pool_key_file()   { printf '%s/pool-key\n' "$(_roadie_secrets_dir)"; }
_roadie_pool_admin_key_file() { printf '%s/pool-admin-key\n' "$(_roadie_secrets_dir)"; }

# ============================================================================
# Remote credential pool (Extra-Chill/roadie#226)
# ============================================================================
# A bot with ROADIE_POOL_URL keeps no accounts: Roadie relays its Pi sessions
# to a pool host (`roadie credentials serve`) under this bot's client key
# (`roadie credentials client add` on the host). The key is a secret file, the
# same as the bot token. Both keys render only together, and only once the key
# exists: a URL without its key would start Roadie against a pool it cannot
# use, so the bot keeps its local pool and the gap is reported instead.

_roadie_remote_pool_url() {
  case "${ROADIE_POOL_URL:-}" in
    ''|local) return 1 ;;
    http://*|https://*) printf '%s\n' "${ROADIE_POOL_URL%/}" ;;
    *) error "Invalid --roadie-pool-url '$ROADIE_POOL_URL' (expected an http(s) URL or \"local\")" ;;
  esac
}

# Succeeds when the unit should run against the remote pool.
#
# The bridge reports readiness before _roadie_install_secrets writes a key
# passed this run (ROADIE_POOL_KEY), so that key is not "missing": a dry run
# renders the pool it will enable, and a live run waits for the key file
# without a report. The key file still decides a live render, so a unit never
# points at a key that was not written; when the write needs root,
# _roadie_install_secrets reports that itself.
_roadie_remote_pool_ready() {
  _roadie_remote_pool_url >/dev/null || return 1
  [ -s "$(_roadie_pool_key_file)" ] && return 0
  if [ -n "${ROADIE_POOL_KEY:-}" ]; then
    [ "${DRY_RUN:-false}" = true ]
    return
  fi
  if [ "${ROADIE_POOL_KEY_REPORTED:-false}" != true ]; then
    ROADIE_POOL_KEY_REPORTED=true
    warn "  ROADIE_POOL_URL is set but $(_roadie_pool_key_file) is missing; Roadie keeps its local credential pool."
    warn "  Register this bot on the pool host (roadie credentials client add <name>), then re-run with ROADIE_POOL_KEY=<key>."
    PENDING_ITEMS+=("Roadie pool client key ($(_roadie_pool_key_file))")
  fi
  return 1
}

# Optional admin client key (`client add <name> --admin` on the host,
# Extra-Chill/roadie#238): with it, /credentials, /login and the
# `roadie credentials` account verbs manage the pool host's accounts.
# Rendered only alongside a ready remote pool and only once the file exists.
_roadie_remote_pool_admin_ready() {
  _roadie_remote_pool_ready && [ -s "$(_roadie_pool_admin_key_file)" ]
}

# The dispatch copy lets the web user run scheduled `roadie send` without
# sudo. Anyone who can read it can prompt the agent: treat this group like
# shell access.
_roadie_dispatch_group() {
  printf '%s\n' "${ROADIE_DISPATCH_GROUP:-www-data}"
}

_roadie_write_secret() {
  local file="$1" value="$2" owner="$3" group="$4" mode="$5"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would write $file ($mode $owner:$group)"
    return 0
  fi
  local tmp="$file.tmp.$$"
  ( umask 077 && printf '%s\n' "$value" > "$tmp" )
  chown "$owner:$group" "$tmp" 2>/dev/null || true
  chmod "$mode" "$tmp"
  mv -f "$tmp" "$file"
}

_roadie_install_secrets() {
  local dir bot_file send_file owner group dispatch_file token
  dir="$(_roadie_secrets_dir)"
  bot_file="$(_roadie_bot_token_file)"
  send_file="$(_roadie_send_token_file)"
  owner="${SERVICE_USER:-$(id -un)}"
  group="$(id -gn "$owner" 2>/dev/null || echo "$owner")"
  dispatch_file="$(_roadie_dispatch_token_file)"

  if [ "${LOCAL_MODE:-false}" != true ] && [ "$(_roadie_effective_uid)" -ne 0 ] && [ "${DRY_RUN:-false}" != true ]; then
    if [ -s "$send_file" ] && [ "$(file_mode "$send_file")" = 600 ] && [ -s "$dispatch_file" ]; then
      return 0
    fi
    warn "  Roadie secrets in $dir need root."
    warn "  Root repair required: $(_roadie_root_repair_command)"
    PENDING_ITEMS+=("Roadie secrets (root)")
    return 0
  fi

  run_cmd mkdir -p "$dir"
  [ "${DRY_RUN:-false}" = true ] || chmod 0755 "$dir"

  if [ -n "${ROADIE_BOT_TOKEN:-}" ]; then
    _roadie_write_secret "$bot_file" "$ROADIE_BOT_TOKEN" "$owner" "$group" 0600
  fi
  if [ -n "${ROADIE_POOL_KEY:-}" ]; then
    _roadie_write_secret "$(_roadie_pool_key_file)" "$ROADIE_POOL_KEY" "$owner" "$group" 0600
    UPDATED_ITEMS+=("Roadie pool client key")
  fi
  if [ -n "${ROADIE_POOL_ADMIN_KEY:-}" ]; then
    _roadie_write_secret "$(_roadie_pool_admin_key_file)" "$ROADIE_POOL_ADMIN_KEY" "$owner" "$group" 0600
    UPDATED_ITEMS+=("Roadie pool admin key")
  fi

  if [ ! -s "$send_file" ]; then
    token="$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')"
    _roadie_write_secret "$send_file" "$token" "$owner" "$group" 0600 || return $?
    UPDATED_ITEMS+=("Roadie send token")
  fi
  if [ "${DRY_RUN:-false}" != true ]; then
    if [ "$dispatch_file" != "$send_file" ]; then
      _roadie_write_secret "$dispatch_file" "$(< "$send_file")" "$owner" "$(_roadie_dispatch_group)" 0640 || return $?
    fi
    chown "$owner:$group" "$send_file" || return $?
    chmod 0600 "$send_file" || return $?
  fi
}

# ============================================================================
# Config (managed plugins + prompt config)
# ============================================================================

roadie_config_dir() {
  if [ "${LOCAL_MODE:-false}" = true ]; then
    printf '%s/roadie-config\n' "${ROADIE_DATA_DIR:-$HOME/.roadie}"
  else
    printf '%s\n' "${ROADIE_CONFIG_DIR:-/opt/roadie-config}"
  fi
}

# retired (#718); upgrade keeps resolving it only to remove stale files.
bridge_managed_plugins_dir() {
  printf '%s/plugins\n' "$(roadie_config_dir)"
}

roadie_plugins_dir() {
  printf '%s/roadie-plugins\n' "$(roadie_config_dir)"
}

roadie_plugins_value() {
  # wordpress-ability.mjs and wordpress-ability-tools.mjs are helpers these
  # plugins import; they are synced but register nothing, so are not listed.
  local dir
  dir="$(roadie_plugins_dir)"
  printf '%s/host-upgrade.mjs,%s/wordpress-context.mjs,%s/wordpress-platform.mjs,%s/wordpress-recorder.mjs,%s/fork-workspace.mjs\n' "$dir" "$dir" "$dir" "$dir" "$dir"
}

# ROADIE_PLUGINS is installer-owned: its value is the managed plugin set this
# installer ships. An existing unit keeps any extra plugin an operator added,
# but never loses a managed one (#724). Managed entries come first, in the
# order roadie_plugins_value renders them; extras follow in installed order.
roadie_merged_plugins_value() {
  local installed="$1" managed entry merged
  managed="$(roadie_plugins_value)"
  merged="$managed"
  local IFS=','
  for entry in $installed; do
    [ -n "$entry" ] || continue
    case ",$merged," in
      *",$entry,"*) ;;
      *) merged="$merged,$entry" ;;
    esac
  done
  printf '%s\n' "$merged"
}

# ROADIE_PLUGINS as the installed service would run it: the systemd unit's
# value, else the launchd plist's. Empty when neither service file exists
# yet (a fresh install has no unit to read, and the unit that gets rendered
# carries the template plugin set).
_roadie_service_plugins_value() {
  local unit_file plist
  unit_file="$(_roadie_unit_dir)/$(bridge_systemd_units)"
  if [ -f "$unit_file" ]; then
    grep '^Environment=ROADIE_PLUGINS=' "$unit_file" \
      | sed -n 's/^Environment=ROADIE_PLUGINS=//p' | tail -n 1 | tr -d '"'
    return 0
  fi
  plist="$HOME/Library/LaunchAgents/com.wp.roadie.plist"
  [ -f "$plist" ] && _plist_string_after_key "$plist" ROADIE_PLUGINS
  return 0
}

roadie_speaker_context_enabled() {
  [ "${CHAT_BRIDGE:-}" = roadie ] || return 1
  [ -f "$(roadie_config_dir)/wordpress-context.json" ] || return 1
  # The context provider is the wordpress-context Roadie plugin, so managed
  # plugin (#729). A unit whose ROADIE_PLUGINS pre-dates the managed merge
  # would otherwise lose SOUL/MEMORY/SITE/RULES/USER memory entirely: the
  # mapping removed from instructions, the plugin never loaded. No service
  # file yet means a fresh install whose next render carries the template set.
  if [ ! -f "$(_roadie_unit_dir)/$(bridge_systemd_units)" ] &&
     [ ! -f "$HOME/Library/LaunchAgents/com.wp.roadie.plist" ]; then
    return 0
  fi
  local plugins entry basenames="" oldIFS
  plugins="$(_roadie_service_plugins_value 2>/dev/null || true)"
  oldIFS=$IFS
  IFS=','
  for entry in $plugins; do
    basenames="$basenames,${entry##*/}"
  done
  IFS=$oldIFS
  case "$basenames," in
    *,wordpress-context.mjs,*) return 0 ;;
    *) return 1 ;;
  esac
}

roadie_prompt_config_file() {
  printf '%s/prompt-config.yaml\n' "$(roadie_config_dir)"
}

# Operator-owned application/channel policy. Discover it without creating or
# overwriting bindings; service reconciliation must retain the explicit contract.
roadie_channels_config_file() {
  if [ -n "${ROADIE_CHANNELS_CONFIG:-}" ]; then
    printf '%s\n' "$ROADIE_CHANNELS_CONFIG"
    return 0
  fi
  local file
  file="$(roadie_config_dir)/channels.yaml"
  [ -f "$file" ] || return 0
  printf '%s\n' "$file"
}

# (wp-coding-agents#718): memory flows through the wordpress-context Roadie
# plugin / --context-provider, project channels came from
# ROADIE_CHANNELS_CONFIG only (roadie#187), shell attribution comes from
# --shell-env / ROADIE_SHELL_ENV templates (roadie#186), and claude-code-auth
# registers nothing under Roadie (credential pools serve Anthropic).

# Roadie plugin modules this bridge no longer ships. runtime-config.mjs fed
# the wordpress-context plugin's own resolver; the plugin now calls Data
# Machine's resolve-chat-person ability instead (#711).
RETIRED_ROADIE_PLUGIN_MODULES=(
  runtime-config.mjs
  wordpress-context.php
)

# The WordPress identity plugins (wordpress-context.mjs, wordpress-platform.mjs)
# call Data Machine's datamachine/resolve-chat-person ability, first shipped in
# Data Machine v0.184.0 (#711). Installing them against an older Data Machine
# denies every chat user on the next restart (#793), and Data Machine installed
# from a release zip is not updated by upgrade.sh. So before the bridge touches
# the plugin files or ROADIE_PLUGINS, the target site must provide the ability.
ROADIE_IDENTITY_ABILITY=datamachine/resolve-chat-person
ROADIE_IDENTITY_MIN_DATAMACHINE=0.244.1

_roadie_wordpress_context_file() {
  printf '%s/wordpress-context.json\n' "$(roadie_config_dir)"
}

# Legacy `people` entries (`<platform>:<space>:<actor>` -> userId) are no longer
# read; print the chat-identity links that replace them. Links are per
# platform, not per guild, so the actor id is the key's last segment.
_roadie_print_legacy_people_links() {
  local context_file="$1" commands
  commands="$(python3 - "$context_file" <<'PY' 2>/dev/null
import json, sys
try:
    people = json.load(open(sys.argv[1])).get("people")
except Exception:
    sys.exit(0)
if not isinstance(people, dict):
    sys.exit(0)
seen = []
for key, entry in people.items():
    parts = str(key).split(":")
    if len(parts) < 2 or not parts[0] or not parts[-1]:
        continue
    user = entry.get("userId") if isinstance(entry, dict) else None
    if user in (None, ""):
        continue
    command = "wp datamachine chat-identity link %s %s --target-user=%s" % (parts[0], parts[-1], user)
    if command not in seen:
        seen.append(command)
print("\n".join(seen))
PY
)"
  [ -n "$commands" ] || return 0
  warn "  $context_file still has a legacy \`people\` map, which Roadie no longer reads."
  warn "  Link each chat actor in Data Machine (run in $SITE_PATH), then delete the \`people\` block:"
  local command
  while IFS= read -r command; do
    warn "    $command"
  done <<< "$commands"
  PENDING_ITEMS+=("Roadie: link legacy wordpress-context.json people with wp datamachine chat-identity link (see upgrade log)")
}

# Like the runtime session upgrade, do bounded batches through WP-CLI,
# never through a WordPress web request. A later run retries failed rows.
_roadie_migrate_recorder_sessions() {
  local url="$1" user="$2" agent="$3" cursor=0 moved=0 failed=0 output
  while :; do
    if ! output="$(wp_cmd eval-file "$SCRIPT_DIR/bridges/roadie/migrate-recorder-sessions.php" "$user" "$agent" "$cursor" --url="$url" 2>/dev/null | wp_cli_strip_php_diagnostics)"; then
      warn '  WordPress recorder: legacy session migration failed; rerun setup or upgrade to retry'
      return 1
    fi
    [ "$output" != unsupported ] || return 2
    if ! [[ "$output" =~ ^([0-9]+)\ ([0-9]+)\ ([0-9]+)$ ]]; then
      warn '  WordPress recorder: unexpected legacy session migration output'
      return 1
    fi
    moved=$((moved + BASH_REMATCH[2]))
    failed=$((failed + BASH_REMATCH[3]))
    if [ "${BASH_REMATCH[1]}" = 0 ]; then break; fi
    if [ "${BASH_REMATCH[1]}" -le "$cursor" ]; then return 1; fi
    cursor="${BASH_REMATCH[1]}"
  done
  log "  WordPress recorder: migrated $moved legacy session(s), $failed failed for $agent"
  [ "$failed" = 0 ]
}

# Revoke only the dedicated legacy credential, never the user's other passwords.
_roadie_revoke_recorder_password() {
  local url="$1" user="$2" ids id
  ids="$(wp_cmd user application-password list "$user" --fields=uuid,name --format=json --url="$url" 2>/dev/null |
    wp_cli_strip_php_diagnostics | jq -r '.[] | select(.name == "roadie-recorder") | .uuid | select(test("^[0-9a-fA-F-]{36}$"))')" || return 1
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    wp_cmd user application-password delete "$user" "$id" --url="$url" >/dev/null 2>&1 || return 1
  done <<< "$ids"
}

# Provision credentials for opted-in contexts on this install. Generated
# variable names are stable across runs of setup and upgrade.
_roadie_provision_recorder() (
  # Do not trace the one-time token or its persisted value.
  set +x
  set -o pipefail
  local config env_file plan key url agent var user token owner group contents existing ids id migration_status
  local warned_unsupported=false
  config="${WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG:-$(_roadie_wordpress_context_file)}"
  [ -f "$config" ] || return 0
  [ "${DRY_RUN:-false}" != true ] || return 0
  [ "${EXTERNAL_WORDPRESS:-false}" != true ] || return 0
  env_file="$(_roadie_recorder_env_file)"
  plan="$(python3 - "$config" "${SITE_PATH:-}" "${WP_CODING_AGENTS_ROADIE_RECORDER:-}" "${WP_CODING_AGENTS_ROADIE_RECORDER_USER:-}" <<'PY'
import json, os, sys
file, site, enabled, old_user = sys.argv[1:]
try:
    with open(file) as source:
        config = json.load(source)
except (OSError, ValueError):
    sys.exit(0)
if not isinstance(config, dict) or config.get('version') != 1 or not site:
    sys.exit(0)
contexts = config.get('contexts')
if not isinstance(contexts, dict):
    sys.exit(0)
for key, binding in contexts.items():
    if not isinstance(binding, dict) or not isinstance(binding.get('sitePath'), str) or os.path.realpath(binding['sitePath']) != os.path.realpath(site):
        continue
    shared, local = config.get('recorder'), binding.get('recorder')
    if local is False or not (enabled == '1' or local is True or shared is True or isinstance(local, dict) or isinstance(shared, dict)):
        continue
    settings = {**(shared if isinstance(shared, dict) else {}), **(local if isinstance(local, dict) else {})}
    agent = binding.get('agentSlug')
    if not isinstance(agent, str) or not agent or agent.startswith('-'):
        continue
    # A local token config may already have been migrated while the shared
    # defaults still serve contexts from other sites.
    legacy = local if isinstance(local, dict) and local.get('tokenEnv') else settings
    user = legacy.get('user') or (old_user if legacy.get('passwordEnv') else '')
    if str(user).startswith('-'):
        continue
    values = [key, settings.get('url') or '-', agent, settings.get('tokenEnv') or '-', str(user or '-')]
    if all(isinstance(v, str) and v and not any(c in v for c in '\r\n\t') for v in values):
        print(*values, sep='\t')
PY
)" || return 0
  [ -n "$plan" ] || return 0
  owner="${SERVICE_USER:-$(id -un)}"
  group="$(id -gn "$owner" 2>/dev/null || printf '%s' "$owner")"
  while IFS=$'\t' read -r key url agent var user; do
    if [ "$url" = - ]; then
      url="$(wp_cmd option get home 2>/dev/null | wp_cli_strip_php_diagnostics)" || url=''
    fi
    case "$url" in
      http://*|https://*) ;;
      *) warn '  WordPress recorder: configure recorder.url with the site URL'; continue ;;
    esac
    if [ "$var" = - ]; then
      var="WP_CODING_AGENTS_ROADIE_RECORDER_TOKEN_$(python3 - "$url" "$agent" <<'PY'
import hashlib, sys
print(hashlib.sha256('\0'.join(sys.argv[1:]).encode()).hexdigest()[:16].upper())
PY
)"
    fi
    if ! [[ "$var" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      warn '  WordPress recorder: tokenEnv must name an environment variable'
      continue
    fi
    if [ "$user" != - ]; then
      migration_status=0
      _roadie_migrate_recorder_sessions "$url" "$user" "$agent" || migration_status=$?
      if [ "$migration_status" = 2 ]; then
        if [ "$warned_unsupported" = false ]; then
          warn '  WordPress recorder: legacy session migration requires Agents API 0.28 or newer; retry after updating the site'
          warned_unsupported=true
        fi
        continue
      fi
      [ "$migration_status" = 0 ] || return 1
    fi
    if [ -z "${!var:-}" ] && ! grep -q "^${var}=." "$env_file" 2>/dev/null; then
      if ! [[ "$var" =~ ^WP_CODING_AGENTS_ROADIE_RECORDER_TOKEN_[A-Z0-9_]+$ ]]; then
        # Do not write arbitrary environment keys into a managed service.
        warn '  WordPress recorder: supply the custom tokenEnv variable in the Roadie environment'
        continue
      fi
      if ! [ -w "$(dirname "$env_file")" ] || { [ -e "$env_file" ] && ! [ -r "$env_file" ]; }; then
        warn '  WordPress recorder: root repair required to update the Roadie secrets directory'
        continue
      fi
      if ! existing="$(wp_cmd datamachine agents token list "$agent" --format=json --url="$url" 2>/dev/null | wp_cli_strip_php_diagnostics)" ||
        ! ids="$(jq -r '.[] | select(.label == "roadie-recorder") | .token_id | tostring | select(test("^[1-9][0-9]*$"))' <<< "${existing:-[]}")"; then
        warn '  WordPress recorder: could not check existing agent tokens'
        continue
      fi
      # Data Machine prints no JSON when there are no tokens. Tokens that do
      # exist cannot be read back; revoke the recorder label before reminting.
      while IFS= read -r id; do
        [ -n "$id" ] || continue
        if ! wp_cmd datamachine agents token revoke "$agent" "$id" --url="$url" >/dev/null 2>&1; then
          warn '  WordPress recorder: failed to revoke a lost agent token'
          continue 2
        fi
      done <<< "$ids"
      if ! token="$(wp_cmd datamachine agents token create "$agent" --label=roadie-recorder --capabilities='["read"]' --format=json --url="$url" 2>/dev/null |
        wp_cli_strip_php_diagnostics | jq -er '.raw_token' 2>/dev/null)" || [[ ! "$token" =~ ^datamachine_[[:alnum:]_-]+$ ]]; then
        warn '  WordPress recorder: failed to provision an agent token'
        continue
      fi
      contents=''
      if [ -f "$env_file" ]; then
        contents="$(grep -v "^${var}=" "$env_file" || true)"
        [ -z "$contents" ] || contents+=$'\n'
      fi
      _roadie_write_secret "$env_file" "${contents}${var}=${token}" "$owner" "$group" 0600 || return 1
    fi
    if [ "$user" != - ] && ! _roadie_revoke_recorder_password "$url" "$user"; then
      warn '  WordPress recorder: could not revoke the legacy application password; rerun setup or upgrade to retry'
      return 1
    fi
    python3 - "$config" "$key" "$url" "$var" <<'PY' || return 1
import json, os, stat, sys, tempfile
file, key, url, var = sys.argv[1:]
file = os.path.realpath(file)
with open(file) as source:
    config = json.load(source)
binding = config['contexts'][key]
settings = dict(binding['recorder']) if isinstance(binding.get('recorder'), dict) else {}
settings.pop('user', None)
settings.pop('passwordEnv', None)
settings.update(url=url, tokenEnv=var)
shared = config.get('recorder')
changed = settings != binding.get('recorder')
binding['recorder'] = settings
if isinstance(shared, dict) and all(
    ctx.get('recorder') is False or
    (isinstance(ctx.get('recorder'), dict) and ctx['recorder'].get('tokenEnv')
     and not {'user', 'passwordEnv'}.intersection(ctx['recorder']))
    for ctx in config['contexts'].values() if isinstance(ctx, dict)
):
    changed |= 'user' in shared or 'passwordEnv' in shared
    shared.pop('user', None)
    shared.pop('passwordEnv', None)
if not changed:
    sys.exit(0)
info = os.stat(file)
with tempfile.NamedTemporaryFile(mode='w', dir=os.path.dirname(file), delete=False) as target:
    try:
        if os.geteuid() == 0:
            os.fchown(target.fileno(), info.st_uid, info.st_gid)
        os.fchmod(target.fileno(), stat.S_IMODE(info.st_mode))
        json.dump(config, target, indent=2)
        target.write('\n')
        target.close()
        os.replace(target.name, file)
    finally:
        if os.path.exists(target.name):
            os.unlink(target.name)
PY
  done <<< "$plan"
)

# Gate for the Roadie WordPress identity plugins. No wordpress-context.json
# means the plugins are inert, so there is nothing to verify. Returns non-zero
# (and the caller must stop before switching plugin files or ROADIE_PLUGINS)
# when the site does not provide the ability or cannot be asked.
_roadie_require_identity_ability() {
  local context_file output status=0 prefix="" target
  context_file="$(_roadie_wordpress_context_file)"
  [ -f "$context_file" ] || return 0
  [ "${DRY_RUN:-false}" != true ] || prefix="[dry-run] "

  _roadie_print_legacy_people_links "$context_file"

  # wp_cmd targets WORDPRESS_PATH on the external-WordPress profile.
  target="$SITE_PATH"
  [ "${EXTERNAL_WORDPRESS:-false}" != true ] || target="${WORDPRESS_PATH:-$SITE_PATH}"

  # Read-only probe, so it runs under --dry-run too: a dry run must predict the
  # real failure.
  output="$(DRY_RUN=false wp_cmd eval "echo ( function_exists( 'wp_get_ability' ) && wp_get_ability( '$ROADIE_IDENTITY_ABILITY' ) ) ? 'ability:present' : 'ability:missing';" 2>&1)" || status=$?
  if [ "$status" -eq 0 ] && [[ "$output" == *ability:present* ]]; then
    return 0
  fi

  if [ "$status" -ne 0 ] || [[ "$output" != *ability:missing* ]]; then
    warn "  ${prefix}Roadie bridge step failed: could not verify the $ROADIE_IDENTITY_ABILITY ability on $target via WP-CLI."
    [ -z "$output" ] || warn "  WP-CLI said: $(printf '%s' "$output" | tail -n 3)"
  else
    warn "  ${prefix}Roadie bridge step failed: $target does not provide the $ROADIE_IDENTITY_ABILITY ability."
  fi
  warn "  Roadie's WordPress identity plugins need Data Machine >= v$ROADIE_IDENTITY_MIN_DATAMACHINE. Update it, then re-run the upgrade:"
  warn "    Re-run upgrade.sh --plugins-only --wp-path=$target to install the latest stable Data Machine component release zip."
  warn "  Roadie plugin files and ROADIE_PLUGINS were left unchanged. Do not restart Roadie until this passes."
  return 1
}

# Copy the wp-coding-agents-owned assets (Roadie prompt config and plugins)
# into the durable config dir. Idempotent; reports what changed.
_roadie_sync_assets() {
  local config_dir plugins_dir src
  config_dir="$(roadie_config_dir)"
  plugins_dir="$(bridge_managed_plugins_dir)"

  if declare -F agent_state_ownership_can_maintain >/dev/null && \
     [ -d "$config_dir" ] && ! agent_state_ownership_can_maintain "$config_dir"; then
    warn "  Skipping: $config_dir is not maintainable by $(id -un) (see agent-state root repair)"
    PENDING_ITEMS+=("roadie-config sync (root-owned $config_dir)")
    return 0
  fi

  run_cmd mkdir -p "$plugins_dir"

  run_cmd mkdir -p "$(roadie_plugins_dir)"
  # wordpress-ability.mjs runs its site calls through wp-control-transport.py.
  for src in "$SCRIPT_DIR/bridges/roadie/prompt-config.yaml" \
              "$SCRIPT_DIR/scripts/wp-control-transport.py" \
              "$SCRIPT_DIR"/bridges/roadie/roadie-plugins/*.mjs; do
    [ -f "$src" ] || continue
    local name dest
    name="$(basename "$src")"
    case "$src" in
      */roadie-plugins/*|*/scripts/*) dest="$(roadie_plugins_dir)/$name" ;;
      *)    dest="$config_dir/$name" ;;
    esac
    if cmp -s "$src" "$dest" 2>/dev/null; then
      continue
    fi
    if [ "${DRY_RUN:-false}" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} Would update $dest"
      continue
    fi
    cp "$src" "$dest"
    log "  Updated $dest"
    UPDATED_ITEMS+=("roadie-config/${dest#"$config_dir"/}")
  done

  # accounts.mjs was the subrouter account mover; Roadie's own
  # subrouter package it loaded is leaving the Roadie package (#709).
  if [ -f "$config_dir/accounts.mjs" ]; then
    if [ "${DRY_RUN:-false}" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} Would remove retired $config_dir/accounts.mjs"
    else
      rm -f "$config_dir/accounts.mjs"
      log "  Removed retired $config_dir/accounts.mjs"
      UPDATED_ITEMS+=("roadie-config/accounts.mjs removed")
    fi
  fi

  # this list.
  local retired

  local modules_dir
  modules_dir="$(roadie_plugins_dir)"
  for retired in "${RETIRED_ROADIE_PLUGIN_MODULES[@]}"; do
    [ -e "$modules_dir/$retired" ] || continue
    if [ "${DRY_RUN:-false}" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} Would remove retired $modules_dir/$retired"
      continue
    fi
    rm -f "$modules_dir/$retired"
    log "  Removed retired $modules_dir/$retired"
    UPDATED_ITEMS+=("roadie-config/roadie-plugins/$retired removed (retired module)")
  done
}

# ============================================================================
# Kimaki → Roadie migration (one-shot, existing installs)
# ============================================================================

# Migrates a Kimaki install to Roadie on the same host, in place:
#   1. stop the Kimaki unit/plist
#   2. SQLite online backup of discord-sessions.db into the Roadie data dir
#      (a plain copy can catch the WAL mid-write); copy the remaining state
#   3. carry KIMAKI_BOT_TOKEN / KIMAKI_LOCK_PORT / DATAMACHINE_* over
#   4. move Kimaki's existing subscription accounts (OpenCode-format auth) into
#      Roadie's shared credential pool. Only while Kimaki is stopped:
#      refresh tokens rotate on use, so two live copies invalidate each other.
#   5. route model choices on those providers through Roadie rotations: one
#      rotation per model in use (exactly that model; fallbacks are operator
#      policy), in the Roadie database copy
#   6. disable the Kimaki unit, keep it and ~/.kimaki untouched as rollback
# A node too old for the pinned release refuses the whole migration before
# step 1 (#692). Bridge install then proves the replacement: it starts the
# unit and waits for a healthy Discord gateway, rolling back to Kimaki when
# it never comes up (_roadie_verify_migration_health). A healthy gateway is
# also a proven bot token, so the Discord access roles left behind by the
# cutover are reconciled there: the kimaki role is renamed to Roadie (#705).
# Roadie's own schema migrations run on first start. Idempotent: a Roadie data
# dir that already holds a database is never overwritten.
_roadie_kimaki_unit() {
  local unit_dir unit="${KIMAKI_UNIT:-}"
  unit_dir="$(_roadie_unit_dir)"
  if [ -z "$unit" ]; then
    local suffix
    suffix="$(_roadie_instance_suffix)"
    unit="kimaki${suffix}.service"
  fi
  [ -f "$unit_dir/$unit" ] && printf '%s\n' "$unit"
}


# Legacy Kimaki auth data, read only for the one-time credential migration.
_roadie_opencode_data_dir() {
  if [ "${LOCAL_MODE:-false}" = true ]; then
    printf '%s/opencode\n' "${XDG_DATA_HOME:-$HOME/.local/share}"
  else
    printf '%s/.local/share/opencode\n' "$SERVICE_HOME"
  fi
}

# Run `roadie credentials ...` as the service user against the bridge's data
# dir, so the pool is created under (and owned by) the service home. Called
# from upgrade/migration shells, never an agent tool shell, so the agent-mode
# markers are stripped rather than trusted.
_roadie_credentials() {
  local bin
  bin="${ROADIE_BIN:-$(roadie_bin)}"
  local envs=(-u ROADIE_AGENT_TOKEN ROADIE_DATA_DIR="$ROADIE_DATA_DIR")
  if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ] && [ "$(id -un)" != "$SERVICE_USER" ]; then
    sudo -n -H -u "$SERVICE_USER" env "${envs[@]}" HOME="$SERVICE_HOME" "$bin" credentials "$@"
  else
    env "${envs[@]}" "$bin" credentials "$@"
  fi
}


# Move Kimaki's OpenCode-format accounts into Roadie's shared credential pool.
_roadie_accounts_import() {
  _roadie_credentials import-opencode --opencode-data "$(_roadie_opencode_data_dir)" --pool shared
}

# The files `roadie credentials import-opencode` reads: auth.json and the
# <provider>-oauth-accounts.json pools. Without any, the import refuses (exit
# 64), which means there is nothing to import, not that the move failed.
_roadie_opencode_accounts_present() {
  local dir file
  dir="$(_roadie_opencode_data_dir)"
  [ -s "$dir/auth.json" ] && return 0
  for file in "$dir"/*-oauth-accounts.json; do
    [ -s "$file" ] && return 0
  done
  return 1
}

# Why the migration's account move does not apply, or nothing (status 1) when
# it does. A bot on a remote pool keeps no local accounts. The pool key is
# written after the migration, so the key from this run counts as well as the
# file a previous run wrote; this check reports nothing about a missing key.
_roadie_accounts_import_skip_reason() {
  local pool_url
  if pool_url="$(_roadie_remote_pool_url 2>/dev/null)" &&
     { [ -n "${ROADIE_POOL_KEY:-}" ] || [ -s "$(_roadie_pool_key_file)" ]; }; then
    printf 'this bot uses the remote credential pool at %s, so it keeps no local accounts\n' "$pool_url"
    return 0
  fi
  if ! _roadie_opencode_accounts_present; then
    printf 'no OpenCode login in %s, so there are no accounts to import\n' "$(_roadie_opencode_data_dir)"
    return 0
  fi
  return 1
}

# The shared pool's rotation file (name -> ordered provider/model list).
_roadie_rotation_file() {
  printf '%s/credentials/shared/rotation.json
' "$ROADIE_DATA_DIR"
}

# Create a single-model rotation for each entry of a {name: [provider/model]}
# JSON object. A rotation the pool already has is kept as it is, so operator
# edits (cross-provider fallbacks) survive upgrades.
_roadie_ensure_rotations() {
  local wanted="$1" rotation_file name models
  rotation_file="$(_roadie_rotation_file)"
  while IFS=$'\t' read -r name models; do
    [ -n "$name" ] || continue
    if python3 -c 'import json,sys
try: rotations=json.load(open(sys.argv[1]))
except (OSError, ValueError): rotations={}
sys.exit(0 if isinstance(rotations, dict) and sys.argv[2] in rotations else 1)' "$rotation_file" "$name" 2>/dev/null; then
      printf 'rotation %s: kept existing\n' "$name"
      continue
    fi
    # shellcheck disable=SC2086  # models is a space-separated provider/model list
    _roadie_credentials rotation set "$name" $models --pool shared >/dev/null || return 1
    printf 'rotation %s: %s\n' "$name" "$models"
  done < <(printf '%s' "$wanted" | python3 -c 'import json,sys
for name, models in sorted(json.load(sys.stdin).items()):
    print(name + "\t" + " ".join(models))')
}

# Kimaki's service state before the migration touched it, recorded by
# _roadie_record_kimaki_state just before the stop. A rollback restores this
# state, never more: a Kimaki that was already disabled and stopped (retired
# by hand, or a binary that no longer starts) stays that way.
ROADIE_KIMAKI_WAS_ENABLED="${ROADIE_KIMAKI_WAS_ENABLED:-1}"
ROADIE_KIMAKI_WAS_ACTIVE="${ROADIE_KIMAKI_WAS_ACTIVE:-1}"

_roadie_record_kimaki_state() {
  local unit="$1"
  ROADIE_KIMAKI_WAS_ENABLED=0
  ROADIE_KIMAKI_WAS_ACTIVE=0
  if [ -n "$unit" ]; then
    systemctl is-enabled --quiet "$unit" 2>/dev/null && ROADIE_KIMAKI_WAS_ENABLED=1
    systemctl is-active --quiet "$unit" 2>/dev/null && ROADIE_KIMAKI_WAS_ACTIVE=1
  elif [ "${PLATFORM:-}" = mac ]; then
    # A loaded launchd agent is both: it runs and it starts at login.
    if launchctl print "gui/$(id -u)/com.wp.kimaki" >/dev/null 2>&1; then
      ROADIE_KIMAKI_WAS_ENABLED=1
      ROADIE_KIMAKI_WAS_ACTIVE=1
    fi
  fi
  return 0
}

# A failed migration must not leave the host without the bridge it had:
# restore the Kimaki service to the state it was in before the migration
# stopped it. The enable matters when the migration got as far as disabling
# Kimaki — the post-migration health gate (#692) lands here after a completed
# cutover.
_roadie_restore_kimaki() {
  local unit="$1"
  if [ -n "$unit" ]; then
    [ "$ROADIE_KIMAKI_WAS_ENABLED" != 1 ] || systemctl enable "$unit" 2>/dev/null || true
    [ "$ROADIE_KIMAKI_WAS_ACTIVE" != 1 ] || systemctl start "$unit" 2>/dev/null || true
  elif [ "${PLATFORM:-}" = mac ] && [ "$ROADIE_KIMAKI_WAS_ACTIVE" = 1 ]; then
    launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.wp.kimaki.plist" 2>/dev/null || true
  fi
}

# Kimaki's restore state in words, for the rollback errors.
_roadie_kimaki_restored_text() {
  if [ "$ROADIE_KIMAKI_WAS_ACTIVE" = 1 ]; then
    printf 'Kimaki restarted'
  else
    printf 'Kimaki left stopped, as it was before'
  fi
}

# Roadie's health endpoint answers on the loopback lock port once its
# Discord gateway is connected; the default matches the unit template.
_roadie_health_port() { printf '%s\n' "${ROADIE_LOCK_PORT:-29988}"; }

_roadie_local_send_url() {
  local port
  port="$(_roadie_cli_channel_lock_port)"
  if [ -z "$port" ]; then
    # Match Roadie's getLockPort() for custom --data-dir values (a signed
    # 32-bit hash of the resolved path's UTF-16 code units).
    port="$(python3 - "$ROADIE_DATA_DIR" "${SITE_PATH:-$PWD}" <<'PY'
import os, struct, sys

path = os.path.normpath(os.path.join(sys.argv[2], sys.argv[1]))
value = 0
for (unit,) in struct.iter_unpack('<H', path.encode('utf-16-le')):
    value = (31 * value + unit) & 0xffffffff
if value >= 2**31:
    value -= 2**32
print(12000 + abs(value) % 10000)
PY
)"
  fi
  printf 'http://127.0.0.1:%s/roadie/send\n' "$((10#$port))"
}

# Active unit AND a connected Discord gateway. Roadie's --auto-restart
# wrapper keeps systemd reporting active through a crash loop (#692), so
# the health probe is what actually proves the bridge works.
_roadie_is_healthy() {
  local unit="${1:-${ROADIE_UNIT:-roadie.service}}"
  systemctl is-active --quiet "$unit" || return 1
  curl -fsS -m 5 "http://127.0.0.1:$(_roadie_health_port)/health" 2>/dev/null | grep -q '"discordReady":true'
}

# The state copy carries the database's operational directory bindings
# verbatim, so channels, thread working directories, and scheduled tasks
# would keep pointing beneath the retired Kimaki data directory after their
# projects were copied (#660). Relocate exactly the references into the
# copied projects root: component-safe, outside paths and historical error
# text untouched, conversation payloads never rewritten, backend session
# history reported rather than re-keyed. Failures roll the migration back.
_roadie_relocate_copied_bindings() {
  local kimaki_data="$1" target_db="$2" relocate_out
  if ! relocate_out="$(python3 "$SCRIPT_DIR/bridges/roadie/relocate-project-paths.py" apply \
         --db "$target_db" \
         --source-root "$kimaki_data/projects" \
         --target-root "$ROADIE_DATA_DIR/projects" 2>&1)"; then
    printf '%s\n' "$relocate_out" >&2
    return 1
  fi
  while IFS= read -r entry; do
    [ -n "$entry" ] && log "  $entry"
  done <<< "$relocate_out"
}

# An install migrated before #660 was fixed keeps a Roadie copy whose
# bindings still point beneath the retired Kimaki projects root. Relocation
# is a text mapping and idempotent, so the existing copy converges without
# recopying state — and without the retired directory even existing. A value
# is rewritten only when its mapped target was actually copied; the rest are
# reported instead of silently pointing a channel at nothing. Best-effort:
# a locked or unreadable database defers to the next run rather than failing
# the install.
_roadie_relocate_existing_copy_bindings() {
  local kimaki_data="$1" relocate_out status=0
  [ -d "$ROADIE_DATA_DIR/projects" ] || return 0
  local args=(apply --db "$ROADIE_DATA_DIR/discord-sessions.db"
    --source-root "$kimaki_data/projects" --target-root "$ROADIE_DATA_DIR/projects"
    --opencode-db "$(_roadie_opencode_data_dir)/opencode.db" --require-target-exists)
  [ "${DRY_RUN:-false}" != true ] || args+=(--dry-run)
  if [ "${LOCAL_MODE:-false}" != true ] && [ -n "${SERVICE_USER:-}" ] && [ "$(id -un)" != "$SERVICE_USER" ]; then
    # Same deliberate redirect as _roadie_accounts_import: the calling shell opens
    # the script so the service user needs no read access to the checkout.
    # shellcheck disable=SC2024
    relocate_out="$(sudo -n -H -u "$SERVICE_USER" python3 - "${args[@]}" \
      < "$SCRIPT_DIR/bridges/roadie/relocate-project-paths.py" 2>&1)" || status=$?
  else
    relocate_out="$(python3 "$SCRIPT_DIR/bridges/roadie/relocate-project-paths.py" "${args[@]}" 2>&1)" || status=$?
  fi
  while IFS= read -r entry; do
    [ -n "$entry" ] && log "  $entry"
  done <<< "$relocate_out"
  if [ "${DRY_RUN:-false}" != true ] && grep -Eq ': [1-9][0-9]* (binding|reference)\(s\) relocated$' <<< "$relocate_out" && declare -p UPDATED_ITEMS >/dev/null 2>&1; then
    UPDATED_ITEMS+=("relocated Kimaki project paths in the existing Roadie copy (#660)")
  fi
  if [ "$status" -ne 0 ]; then
    warn "  Copied project-path reconciliation requires follow-up:"
    warn "  $relocate_out"
    if declare -p PENDING_ITEMS >/dev/null 2>&1; then
      PENDING_ITEMS+=("Kimaki project-path relocation in $ROADIE_DATA_DIR: keep the source until the reported references are resolved")
    fi
    return 0
  fi
}

# Kimaki's data dir as its unit runs it: KIMAKI_DATA_DIR in the unit env,
# else `--data-dir <dir>` / `--data-dir=<dir>` on ExecStart (units that pass
# it as an argument, often as root with /root/.kimaki). Empty when neither.
_roadie_kimaki_unit_data_dir() {
  local unit_file="$1" value
  value="$(_roadie_unit_env_value "$unit_file" KIMAKI_DATA_DIR)"
  if [ -z "$value" ]; then
    value="$(sed -n 's/^ExecStart=.*--data-dir[= ]["'"'"']\{0,1\}\([^ "'"'"']*\).*/\1/p' "$unit_file" 2>/dev/null | head -1)"
  fi
  printf '%s\n' "$value"
}

# Also repair installations cut over before project paths were relocated.
# This runs through ordinary bridge sync even when the legacy unit/data is gone.
_roadie_reconcile_existing_project_paths() {
  [ -f "$ROADIE_DATA_DIR/discord-sessions.db" ] || return 0
  local kimaki_data="${KIMAKI_DATA_DIR:-${SERVICE_HOME:-$HOME}/.kimaki}" unit value
  if [ "${LOCAL_MODE:-false}" != true ]; then
    unit="$(_roadie_kimaki_unit || true)"
    if [ -n "$unit" ]; then
      value="$(_roadie_kimaki_unit_data_dir "$(_roadie_unit_dir)/$unit")"
      [ -z "$value" ] || kimaki_data="$value"
    fi
  fi
  _roadie_relocate_existing_copy_bindings "$kimaki_data"
}

roadie_migrate_from_kimaki() {
  local unit_dir kimaki_unit unit_file kimaki_data
  # "A migration happened this run" only when the copy + cutover below
  # actually execute; bridge_install's health gate keys off this.
  ROADIE_MIGRATED_THIS_RUN=0
  ROADIE_MIGRATION_KIMAKI_UNIT=""
  unit_dir="$(_roadie_unit_dir)"

  if [ "${LOCAL_MODE:-false}" = true ]; then
    kimaki_data="${KIMAKI_DATA_DIR:-$HOME/.kimaki}"
    local kimaki_plist="$HOME/Library/LaunchAgents/com.wp.kimaki.plist"
    if [ -f "$kimaki_plist" ]; then
      [ -n "${ROADIE_BOT_TOKEN:-}" ] || ROADIE_BOT_TOKEN="$(_plist_string_after_key "$kimaki_plist" KIMAKI_BOT_TOKEN || true)"
      if [ -z "${ROADIE_LOCK_PORT:-}" ]; then
        local plist_port
        plist_port="$(_plist_string_after_key "$kimaki_plist" KIMAKI_LOCK_PORT || true)"
        [ -z "$plist_port" ] || ROADIE_LOCK_PORT="$plist_port"
      fi
    fi
  else
    kimaki_unit="$(_roadie_kimaki_unit || true)"
    [ -n "$kimaki_unit" ] || return 0
    unit_file="$unit_dir/$kimaki_unit"
    kimaki_data="$(_roadie_kimaki_unit_data_dir "$unit_file")"
    [ -n "$kimaki_data" ] || kimaki_data="$SERVICE_HOME/.kimaki"

    local value
    [ -n "${ROADIE_BOT_TOKEN:-}" ] || ROADIE_BOT_TOKEN="$(_roadie_unit_env_value "$unit_file" KIMAKI_BOT_TOKEN)"
    if [ -z "${ROADIE_LOCK_PORT:-}" ]; then
      value="$(_roadie_unit_env_value "$unit_file" KIMAKI_LOCK_PORT)"
      # Pre-#334 Kimaki units passed the port as an ExecStart argument.
      [ -n "$value" ] || value="$(sed -n 's/^ExecStart=.*--lock-port[= ]\([0-9][0-9]*\).*/\1/p' "$unit_file" | head -1)"
      [ -z "$value" ] || ROADIE_LOCK_PORT="$value"
    fi
    [ -n "${AGENT_SLUG:-}" ] || AGENT_SLUG="$(_roadie_unit_env_value "$unit_file" DATAMACHINE_AGENT_SLUG)"
  fi

  local source_db="$kimaki_data/discord-sessions.db"
  local target_db="$ROADIE_DATA_DIR/discord-sessions.db"
  if [ -f "$target_db" ]; then
    log "  Roadie data already present at $ROADIE_DATA_DIR; Kimaki state not copied"
    _roadie_relocate_existing_copy_bindings "$kimaki_data"
    return 0
  fi
  [ -f "$source_db" ] || return 0

  log "Migrating Kimaki → Roadie: $kimaki_data → $ROADIE_DATA_DIR"

  # Node preflight BEFORE any destructive step: the pinned release does not
  # even parse on an older node (#692), and cutting over into a crash-looping
  # unit leaves the host with no bridge at all. A refusal stops, disables,
  # and copies nothing — Kimaki keeps running as the bridge. Dry-run reports
  # the refusal in place of the "Would stop" line below; live, error()
  # exits with Kimaki untouched.
  if ! _roadie_node_preflight "the Kimaki → Roadie migration" fatal "Kimaki was left running as the bridge."; then
    return 0
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would stop ${kimaki_unit:-the Kimaki service}, back up $source_db, copy state, move accounts into the Roadie credential pool, disable Kimaki"
    return 0
  fi

  _roadie_record_kimaki_state "${kimaki_unit:-}"
  if [ -n "${kimaki_unit:-}" ]; then
    systemctl stop "$kimaki_unit" 2>/dev/null || true
  elif [ "${PLATFORM:-}" = mac ]; then
    launchctl bootout "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.wp.kimaki.plist" 2>/dev/null || true
  fi

  mkdir -p "$ROADIE_DATA_DIR"
  if ! sqlite3 -readonly "$source_db" ".backup '$target_db'"; then
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "SQLite backup of $source_db failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi
  if [ "$(sqlite3 "$target_db" 'PRAGMA integrity_check;' 2>/dev/null | head -1)" != ok ]; then
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Migrated database failed integrity_check; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi

  local entry
  for entry in attachments session-system session-system-pinned projects; do
    [ -e "$kimaki_data/$entry" ] || continue
    # Merge into an existing directory, so a re-run after a partial failure
    # converges instead of nesting a second copy (#660 repeat application).
    mkdir -p "$ROADIE_DATA_DIR/$entry"
    cp -a "$kimaki_data/$entry/." "$ROADIE_DATA_DIR/$entry/"
  done

  _roadie_relocate_copied_bindings "$kimaki_data" "$target_db" || {
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Relocating copied project paths failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  }

  # Accounts, and a Roadie rotation for each direct model the stored choices
  # use (derived from them, no routing policy). Without them Roadie cannot
  # reach a model, so a failure rolls the whole migration back.
  local accounts_out models_out rotations_json rotations_out
  if ! rotations_json="$(python3 "$SCRIPT_DIR/bridges/roadie/repoint-models.py" rotations \
         --db "$target_db" 2>&1)"; then
    printf '%s\n' "$rotations_json" >&2
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Reading stored model choices failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi
  local accounts_skip="" accounts_moved=0
  if accounts_skip="$(_roadie_accounts_import_skip_reason)"; then
    accounts_out="skipped: $accounts_skip"
  elif ! accounts_out="$(_roadie_accounts_import 2>&1)"; then
    printf '%s\n' "$accounts_out" >&2
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Moving subscription accounts into the Roadie credential pool failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi
  [ -n "$accounts_skip" ] || accounts_moved=1
  while IFS= read -r entry; do
    [ -n "$entry" ] && log "  pool: $entry"
  done <<< "$accounts_out"
  if ! rotations_out="$(_roadie_ensure_rotations "$rotations_json" 2>&1)"; then
    printf '%s\n' "$rotations_out" >&2
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Creating Roadie rotations failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi
  while IFS= read -r entry; do
    [ -n "$entry" ] && log "  $entry"
  done <<< "$rotations_out"

  # Point those choices at the rotations, in the Roadie copy of the database
  if ! models_out="$(python3 "$SCRIPT_DIR/bridges/roadie/repoint-models.py" apply \
         --db "$target_db" 2>&1)"; then
    printf '%s\n' "$models_out" >&2
    rm -f "$target_db"
    _roadie_restore_kimaki "${kimaki_unit:-}"
    error "Moving model choices to Roadie rotations failed; Kimaki state left untouched and $(_roadie_kimaki_restored_text)"
  fi
  while IFS= read -r entry; do
    [ -n "$entry" ] && log "  $entry"
  done <<< "$models_out"

  if [ -n "${SERVICE_USER:-}" ] && [ "$(_roadie_effective_uid)" -eq 0 ]; then
    chown -R "$SERVICE_USER:$(id -gn "$SERVICE_USER" 2>/dev/null || echo "$SERVICE_USER")" "$ROADIE_DATA_DIR"
  fi

  # Bridge relocation does not own backend session storage. Surface those
  # dependencies in the fresh migration's pending summary too.
  _roadie_relocate_existing_copy_bindings "$kimaki_data"

  if [ -n "${kimaki_unit:-}" ]; then
    systemctl disable "$kimaki_unit" 2>/dev/null || true
    log "  Disabled $kimaki_unit (kept as rollback with $kimaki_data)"
  fi
  ROADIE_MIGRATED_THIS_RUN=1
  ROADIE_MIGRATION_KIMAKI_UNIT="${kimaki_unit:-}"
  UPDATED_ITEMS+=("migrated Kimaki → Roadie ($kimaki_data kept as rollback)")
  if [ "$accounts_moved" = 1 ]; then
    UPDATED_ITEMS+=("subscription accounts moved into the Roadie credential pool; Roadie refreshes them, so a rollback to Kimaki needs a fresh OpenCode login")
  else
    UPDATED_ITEMS+=("no subscription accounts imported: $accounts_skip")
  fi
  UPDATED_ITEMS+=("model choices routed through Roadie rotations; add fallbacks with 'roadie credentials rotation set'")
}

# A migration that leaves Roadie crash-looping behind an --auto-restart
# wrapper systemd still reports active is the #692 outage. Once a migration
# actually happened this run, start the unit and require a connected Discord
# gateway within ~60s; otherwise stop and disable Roadie, re-enable and
# restart Kimaki, surface the journal tail, and fail — the host keeps a
# working bridge either way. The Roadie data dir copy is never deleted, so
# a retry after the real fix converges instead of recopying (#660). A
# healthy gateway is also what proves the bot token works, so the Discord
# access-role reconciliation (#705) runs only here, after it.
_roadie_verify_migration_health() {
  [ "${ROADIE_MIGRATED_THIS_RUN:-0}" = 1 ] || return 0
  # systemd-only on purpose: launchd's KeepAlive owns restarts on a mac/local
  # install and there is no journal to tail there, and the external-WordPress
  # runtime starts Roadie in its own environment this host cannot probe.
  [ "${LOCAL_MODE:-false}" = true ] && return 0
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] && return 0

  local unit="${ROADIE_UNIT:-roadie.service}"
  run_cmd systemctl restart "$unit"
  # 30 polls x 2s: bounded at ~60s; sleep is stubbed in tests.
  for _ in $(seq 1 30); do
    if _roadie_is_healthy "$unit"; then
      log "  $unit healthy after the migration (discordReady on 127.0.0.1:$(_roadie_health_port))"
      _roadie_migrate_access_roles
      return 0
    fi
    sleep 2
  done

  systemctl stop "$unit" 2>/dev/null || true
  systemctl disable "$unit" 2>/dev/null || true
  # Accounts need nothing: the import copied them, and a Roadie that never
  # came up never refreshed a token, so Kimaki's copies are still current.
  _roadie_restore_kimaki "$ROADIE_MIGRATION_KIMAKI_UNIT"
  log "  Roadie never became healthy; last journal lines for $unit:"
  journalctl -u "$unit" -n 20 --no-pager 2>/dev/null || true
  local restored="Kimaki re-enabled and restarted" bridge_note="Kimaki re-enabled as the bridge"
  if [ "$ROADIE_KIMAKI_WAS_ACTIVE" != 1 ]; then
    restored="Kimaki left stopped, as it was before the migration"
    bridge_note="$restored"
  fi
  if declare -p PENDING_ITEMS >/dev/null 2>&1; then
    PENDING_ITEMS+=("$unit never reported discordReady after the Kimaki migration; $bridge_note — inspect with journalctl -u $unit")
  fi
  error "Refusing to leave the host on an unhealthy Roadie: $unit never became healthy within 60s; $restored (Roadie data kept at ${ROADIE_DATA_DIR:-unknown} for a retry)"
}

# ============================================================================
# Discord access roles (#705)
# ============================================================================

# Roadie grants session access to the guild owner, Administrator, Manage
# Server, or a role named "roadie" (case-insensitive; cli/src/discord-utils.ts
# hasRoadieBotPermission). Kimaki-era installs handed users a "kimaki" role,
# which Roadie stopped reading when it made a clean break from Kimaki install
# compatibility (roadie#32) — so after a cutover every non-owner user is
# told to find a Roadie role that does not exist (#705). Once the gateway is
# healthy (the same proof that the bot token works), rename the kimaki role
# to Roadie with the bot token. When the bot cannot — no Manage Roles, an
# integration-managed role, or a Discord error — the exact operator action
# lands in the upgrade summary instead. Best-effort by design: the state
# cutover has already succeeded here, so a Discord hiccup warns and never
# rolls the migration back.

# The bot token for direct Discord REST calls: the carried token, else the
# token file. Sent only as the Authorization header over stdin, never logged.
_roadie_bot_token_for_api() {
  if [ -n "${ROADIE_BOT_TOKEN:-}" ]; then
    printf '%s\n' "$ROADIE_BOT_TOKEN"
    return 0
  fi
  local file
  file="$(_roadie_bot_token_file)"
  [ -s "$file" ] && head -n 1 "$file"
}

# Minimal Discord REST client for the role reconciliation. -f turns HTTP
# errors into a non-zero exit with the error body suppressed, so callers
# branch on success and never parse failure pages.
_roadie_discord_api() {
  local method="$1" endpoint="$2" data="${3:-}" token
  token="$(_roadie_bot_token_for_api)" || return 1
  # The auth header goes over stdin (-H @-), never argv: a command line is
  # readable by every local user through ps / /proc for the call's lifetime.
  local args=(-fsS -m 15 -X "$method" -H @- -H "Content-Type: application/json")
  [ -z "$data" ] || args+=(-d "$data")
  printf 'Authorization: Bot %s\n' "$token" | curl "${args[@]}" "https://discord.com/api/v10$endpoint"
}

_roadie_access_roles_pending() {
  local message="$1"
  declare -p PENDING_ITEMS >/dev/null 2>&1 || return 0
  printf '%s\n' "${PENDING_ITEMS[@]}" | grep -qxF "$message" && return 0
  PENDING_ITEMS+=("$message")
}

# Per-guild verdict from the guild object (carries roles and owner_id) and
# the bot's member object: "none" (no kimaki role), "present" (a Roadie role
# already exists), "rename <role id>" (the bot may edit roles), "manual"
# (kimaki users exist but the bot cannot rename), or "unknown" (the API
# answers could not be parsed). Permission bits: Administrator 0x8, Manage
# Roles 0x10000000. Discord sends permissions as decimal strings that can
# exceed 2^53, so the bitmask math runs in python, not the shell.
_roadie_guild_role_plan() {
  python3 - "$1" "$2" <<'PY'
import json, sys

try:
    guild, member = (json.loads(arg) for arg in sys.argv[1:3])
    roles = guild["roles"]
    owner_id = guild.get("owner_id", "")
except Exception:
    print("unknown")
    raise SystemExit

kimaki = None
kimaki_managed = False
roadie_exists = False
for role in roles:
    name = str(role.get("name", "")).strip().lower()
    if name == "kimaki" and kimaki is None:
        kimaki = role
        kimaki_managed = bool(role.get("managed", False))
    if name == "roadie" and not roadie_exists:
        roadie_exists = True

if kimaki is None:
    print("present" if roadie_exists else "none")
    raise SystemExit
if roadie_exists:
    # Renaming would duplicate the existing Roadie role; the operator
    # assigns it instead.
    print("assign")
    raise SystemExit
if kimaki_managed:
    print("manual")
    raise SystemExit

perms = 0
for role in roles:
    if role.get("id") == guild.get("id") or role.get("id") in member.get("roles", []):
        try:
            perms |= int(role.get("permissions", "0"))
        except ValueError:
            pass
is_owner = bool(owner_id) and member.get("user", {}).get("id") == owner_id
if is_owner or perms & 0x8 or perms & 0x10000000:
    print("rename", kimaki.get("id", ""))
else:
    print("manual")
PY
}

# Rename the kimaki role to Roadie where the bot can, else surface the exact
# action in the upgrade summary. One call per guild the bot is in. Quiet mode
# (the upgrade pass) reports an unverifiable guild in the log only — a
# summary item there would repeat on every upgrade — while a confirmed
# kimaki role in need of a manual rename stays loud in both modes.
# The bot's member object is fetched by its user id: Discord answers a bot's
# GET /guilds/{id}/members/@me with 400 (that alias is OAuth-only), which made
# every guild "unknown" on live hosts (#707).
_roadie_migrate_guild_access_role() {
  local gid="$1" gname="$2" mode="${3:-loud}" bot_id="${4:-}" guild_json member_json plan action kid
  if [ -z "$bot_id" ] \
     || ! guild_json="$(_roadie_discord_api GET "/guilds/$gid")" \
     || ! member_json="$(_roadie_discord_api GET "/guilds/$gid/members/$bot_id")"; then
    plan="unknown"
    action="unknown"
    kid=""
  else
    plan="$(_roadie_guild_role_plan "$guild_json" "$member_json")"
    action="${plan%% *}"
    kid="${plan#* }"
    [ "$kid" = "$plan" ] && kid=""
  fi
  case "$action" in
    none)
      return 0
      ;;
    present)
      log "  $gname: a Roadie role already exists, the kimaki role is left as is"
      return 0
      ;;
    assign)
      _roadie_access_roles_pending \
        "A Roadie role already exists in $gname: assign it to the users holding kimaki so they keep access (#705)"
      return 0
      ;;
    rename)
      if [ "${DRY_RUN:-false}" = true ]; then
        echo -e "${BLUE}[dry-run]${NC} Would rename the kimaki role to Roadie in $gname (#705)"
        return 0
      fi
      if _roadie_discord_api PATCH "/guilds/$gid/roles/$kid" '{"name":"Roadie"}'; then
        log "  Renamed the kimaki role to Roadie in $gname (#705)"
        if declare -p UPDATED_ITEMS >/dev/null 2>&1; then
          UPDATED_ITEMS+=("renamed the kimaki Discord role to Roadie in $gname (#705)")
        fi
        return 0
      fi
      ;;
  esac
  if [ "$mode" = quiet ] && [ "$plan" = unknown ]; then
    log "  $gname: could not verify the Discord access roles (#705)"
    return 0
  fi
  _roadie_access_roles_pending \
    "Rename the kimaki Discord role to Roadie in $gname: Roadie grants session access to a role named Roadie, and Kimaki-era users hold only kimaki (#705)"
}

_roadie_migrate_access_roles() {
  local mode="${1:-loud}" guilds_json gid gname bot_json bot_id=""
  [ -n "$(_roadie_bot_token_for_api 2>/dev/null)" ] || return 0
  if bot_json="$(_roadie_discord_api GET /users/@me)"; then
    bot_id="$(BOT_JSON="$bot_json" python3 -c 'import json,os
try: print(json.loads(os.environ["BOT_JSON"]).get("id",""))
except Exception: pass' 2>/dev/null)"
  fi
  if ! guilds_json="$(_roadie_discord_api GET /users/@me/guilds)"; then
    warn "  Could not list Discord guilds with the bot token; skipping the access-role reconciliation (#705)"
    if [ "$mode" = loud ]; then
      _roadie_access_roles_pending \
        "Verify the Discord access roles after the Kimaki → Roadie migration: rename the kimaki role to Roadie where users hold it (Roadie grants session access to a role named Roadie) (#705)"
    fi
    return 0
  fi
  while IFS=$'\t' read -r gid gname; do
    [ -n "$gid" ] || continue
    _roadie_migrate_guild_access_role "$gid" "$gname" "$mode" "$bot_id"
  done < <(GUILDS_JSON="$guilds_json" python3 - <<'PY'
import json, os

try:
    for guild in json.loads(os.environ["GUILDS_JSON"]):
        print(f"{guild.get('id', '')}\t{guild.get('name', '')}")
except Exception:
    pass
PY
)
}

# ============================================================================
# Install (setup-time)
# ============================================================================

bridge_install() {
  _roadie_require_identity_ability || return 1
  _roadie_provision_package || return 1
  ROADIE_BIN="$(roadie_bin)"
  _roadie_select_pi || return $?
  # Report a missing pool key here: the renderers run in subshells.
  _roadie_remote_pool_ready >/dev/null || true
  roadie_migrate_from_kimaki
  _roadie_install_secrets
  _roadie_provision_recorder || return $?
  _roadie_sync_assets

  # Fresh-install Node gate (#692): the same preflight the migration runs,
  # with a softer tone. This host has no Kimaki fallback, but one broken
  # bridge must not abort the whole install — so warn + pending item and
  # leave the service uninstalled (a crash-looping unit is what must not
  # ship silently); installing Node >= N and re-running converges. A
  # migration host never reaches this on an old node: its preflight above
  # hard-failed while Kimaki still runs. External WordPress runs Roadie on
  # the runtime environment's own node, which this host cannot see.
  if [ "${EXTERNAL_WORDPRESS:-false}" != true ] && ! _roadie_node_preflight "the Roadie install" warn; then
    return 0
  fi

  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    log "External WordPress profile: Roadie installed. Start it from the runtime environment with:"
    log "  WP_CONTROL_TRANSPORT_JSON='<argv-json>' $(external_wordpress_bridge_command)"
  elif [ "$LOCAL_MODE" = true ] && [ "$PLATFORM" = "mac" ]; then
    _roadie_install_launchd
  elif [ "$LOCAL_MODE" = true ]; then
    log "Local mode: Roadie installed. Run manually with:"
    log "  cd $SITE_PATH && $(_roadie_manual_command)"
  else
    _roadie_install_systemd
  fi

  [ "${EXTERNAL_WORDPRESS:-false}" != true ] || return 0
  _roadie_verify_migration_health
  _roadie_register_cli_channel
}

_roadie_manual_command() {
  local pi_model
  pi_model="$(_roadie_pi_model_value)"
  if [ -s "$(_roadie_recorder_env_file)" ]; then
    printf '(set -a; . %s && set +a && ' "$(_roadie_shell_quote "$(_roadie_recorder_env_file)")"
  fi
  printf 'ROADIE_MANAGED=1'
  [ -z "${ROADIE_PI_BIN:-}" ] || printf ' ROADIE_PI_BIN=%s' "$(_roadie_shell_quote "$ROADIE_PI_BIN")"
  [ -z "$pi_model" ] || printf ' ROADIE_PI_MODEL=%s' "$(_roadie_shell_quote "$pi_model")"
  [ -z "${ROADIE_PI_TITLE_MODEL:-}" ] || printf ' ROADIE_PI_TITLE_MODEL=%s' "$(_roadie_shell_quote "$ROADIE_PI_TITLE_MODEL")"
  if _roadie_remote_pool_ready; then
    printf ' ROADIE_POOL_URL=%s ROADIE_POOL_KEY_FILE=%s' "$(_roadie_shell_quote "$(_roadie_remote_pool_url)")" "$(_roadie_shell_quote "$(_roadie_pool_key_file)")"
  fi
  if _roadie_remote_pool_admin_ready; then
    printf ' ROADIE_POOL_ADMIN_KEY_FILE=%s' "$(_roadie_shell_quote "$(_roadie_pool_admin_key_file)")"
  fi
  printf ' ROADIE_PROMPT_CONFIG=%s ROADIE_SERVICE_TOKEN_FILE=%s roadie --data-dir %s' \
    "$(_roadie_shell_quote "$(roadie_prompt_config_file)")" \
    "$(_roadie_shell_quote "$(_roadie_send_token_file)")" \
    "$(_roadie_shell_quote "$ROADIE_DATA_DIR")"
  if [ -s "$(_roadie_recorder_env_file)" ]; then printf ')'; fi
}

# Lock port the web-user `roadie send` must use to reach the running bot.
# Roadie serves the default lock port (29988) when its data dir is the service
# user's own ~/.roadie, and a port hashed from the path otherwise. The CLI
# channel runs with HOME=/tmp, so the caller cannot recognize the service's
# default data dir and would hash it to a port nobody listens on. Pin the
# default port in that case; an explicit ROADIE_LOCK_PORT always wins, and a
# custom data dir hashes identically for both users.
_roadie_cli_channel_lock_port() {
  if [ -n "${ROADIE_LOCK_PORT:-}" ]; then
    printf '%s\n' "$ROADIE_LOCK_PORT"
    return 0
  fi
  local service_home="${SERVICE_HOME:-$HOME}"
  case "${ROADIE_DATA_DIR:-}" in
    ""|"$service_home/.roadie"|"$service_home/.roadie/") printf '29988\n' ;;
  esac
}

# Register `roadie send` so `agents/dispatch-message` can select the Roadie
# connector. The Discord channel is the recipient, not the connector. The
# transport runs as the web user, which cannot open the Roadie data dir;
# Roadie posts to the running bot with the send token instead.
#
# `roadie` continues the thread named by conversation_id and otherwise starts a
# new one in the recipient channel. `roadie-notify` always posts to the channel:
# `roadie send` rejects --notify-only together with --thread.
_roadie_register_cli_channel() {
  local env_json
  # A transport from before conditional groups drops a channel that uses one.
  # --roadie-only never reaches the transport phase, and in a full run that phase
  # comes later, so update the transport before writing the config.
  if declare -F cli_transport_install >/dev/null 2>&1; then
    cli_transport_install || return 1
  fi
  local token_file
  token_file="$(_roadie_dispatch_token_file)"
  [ -s "$token_file" ] || token_file="$(_roadie_send_token_file)"
  env_json=$(python3 - "$token_file" "${ROADIE_DATA_DIR:-}" "$(_roadie_cli_channel_lock_port)" <<'PY'
import json, sys
token_file, data_dir, lock_port = sys.argv[1:4]
env = {"ROADIE_SERVICE_TOKEN_FILE": token_file, "HOME": "/tmp"}
if data_dir:
    env["ROADIE_DATA_DIR"] = data_dir
if lock_port:
    env["ROADIE_LOCK_PORT"] = lock_port
print(json.dumps(env, separators=(",", ":")))
PY
)
  cli_channel_register \
    "roadie" \
    "$(roadie_bin)" \
    '["send",{"if":"{conversation_id}","then":["--thread","{conversation_id}"],"else":["--channel","{recipient}"]},"--prompt","{message}"]' \
    "600" \
    "$env_json"
  cli_channel_register \
    "roadie-notify" \
    "$(roadie_bin)" \
    '["send","--channel","{recipient}","--prompt","{message}","--notify-only"]' \
    "600" \
    "$env_json"
}

# Directory of the service-owned Homeboy on managed non-root installs, empty
# otherwise. It must lead the service PATH: a legacy ~/.local/bin/homeboy seed
# copy is never upgraded and would otherwise shadow the managed binary.
_roadie_managed_homeboy_dir() {
  if [ "${LOCAL_MODE:-false}" != true ] && [ "${EXTERNAL_WORDPRESS:-false}" != true ] \
     && [ -n "${SERVICE_USER:-}" ] && [ "$SERVICE_USER" != root ]; then
    dirname "${WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN:-/usr/local/lib/wp-coding-agents/bin/homeboy}"
  fi
}

# Put the shared Homeboy resolution ahead of the default service directories
# so the fork-workspace plugin runs it rather than a legacy ~/.local/bin seed.
_roadie_launchd_path_value() {
  local bin dir
  if declare -F homeboy_bin >/dev/null 2>&1; then
    bin="$(homeboy_bin)"
    case "$bin" in
      /*)
        dir="$(dirname "$bin")"
        if [ -z "$(homeboy_path_bin "$(_compose_path_value "$@")")" ] && [ "$bin" = "$(homeboy_launchd_bin)" ]; then
          printf 'Keeping Homeboy directory %s from the existing Roadie service PATH.\n' "$dir" >&2
        fi
        _compose_path_value "$dir" "$@"
        return
        ;;
    esac
  fi
  _compose_path_value "$@"
}

_roadie_path_value() {
  local roadie_bin_dir node_bin_dir homeboy_bin_dir
  roadie_bin_dir=$(dirname "$ROADIE_BIN")
  node_bin_dir=$(_resolve_node_bin_dir "$ROADIE_BIN")
  homeboy_bin_dir="$(_roadie_managed_homeboy_dir)"
  _service_path_value "$homeboy_bin_dir" "$roadie_bin_dir" "$node_bin_dir"
}

# Read the configured agent's display name from this site's Data Machine
# record, never from the slug or the current shell's attribution.
_roadie_agent_display_name() {
  [ -n "${AGENT_SLUG:-}" ] || return 0
  local site_args=() record
  [ "${MULTISITE:-false}" != true ] || site_args=("--url=$SITE_DOMAIN")
  record="$(DRY_RUN=false wp_cmd datamachine agents show "$AGENT_SLUG" --format=json ${site_args[@]+"${site_args[@]}"} </dev/null 2>/dev/null)" || return 0
  printf '%s' "$record" | wp_cli_strip_php_diagnostics | python3 -c '
import json, sys
try:
    name = json.load(sys.stdin).get("agent_name")
except (ValueError, AttributeError):
    sys.exit(0)
if isinstance(name, str) and name.strip() and not any(ord(ch) < 32 and ch != "\t" for ch in name):
    print(name)
'
}

# Environment every Roadie service carries. Secrets are file references.
_roadie_template_env() {
  local path_value="$1" channels_config
  channels_config="$(roadie_channels_config_file)"
  cat <<EOF
Environment=HOME=$SERVICE_HOME
Environment=PATH=$path_value
Environment=ROADIE_DATA_DIR=$ROADIE_DATA_DIR
Environment=ROADIE_MANAGED=1
Environment=ROADIE_NO_DEFAULT_CHANNEL=1
Environment=ROADIE_PROMPT_CONFIG=$(roadie_prompt_config_file)
Environment=ROADIE_PLUGINS=$(roadie_plugins_value)
Environment=ROADIE_SERVICE_TOKEN_FILE=$(_roadie_send_token_file)
Environment=DATAMACHINE_SITE_PATH=$SITE_PATH
$(_roadie_datamachine_wp_transport_systemd_env)
$(_roadie_shell_env_systemd_env)
EOF
  if [ -n "${ROADIE_PI_BIN:-}" ]; then
    printf 'Environment=ROADIE_PI_BIN=%s\n' "$ROADIE_PI_BIN"
  fi
  local pi_model
  pi_model="$(_roadie_pi_model_value)"
  if [ -n "$pi_model" ]; then
    printf 'Environment=ROADIE_PI_MODEL=%s\n' "$pi_model"
  fi
  if [ -n "${ROADIE_PI_TITLE_MODEL:-}" ]; then
    printf 'Environment=ROADIE_PI_TITLE_MODEL=%s\n' "$ROADIE_PI_TITLE_MODEL"
  fi
  if [ -n "${HOMEBOY_DATA_DIR:-}" ]; then
    printf 'Environment=HOMEBOY_DATA_DIR=%s\n' "$HOMEBOY_DATA_DIR"
  fi
  agent_tmpdir_systemd_env
  if [ -n "$channels_config" ]; then
    printf 'Environment=ROADIE_CHANNELS_CONFIG="%s"\n' "$channels_config"
  fi
  if [ -s "$(_roadie_bot_token_file)" ] || [ -n "${ROADIE_BOT_TOKEN:-}" ]; then
    echo "Environment=ROADIE_BOT_TOKEN_FILE=$(_roadie_bot_token_file)"
  fi
  if _roadie_remote_pool_ready; then
    echo "Environment=ROADIE_POOL_URL=$(_roadie_remote_pool_url)"
    echo "Environment=ROADIE_POOL_KEY_FILE=$(_roadie_pool_key_file)"
  fi
  if _roadie_remote_pool_admin_ready; then
    echo "Environment=ROADIE_POOL_ADMIN_KEY_FILE=$(_roadie_pool_admin_key_file)"
  fi
  if [ -n "${ROADIE_LOCK_PORT:-}" ]; then
    echo "Environment=ROADIE_LOCK_PORT=$ROADIE_LOCK_PORT"
  fi
  if [ -n "${ROADIE_SEND_LISTEN:-}" ]; then
    echo "Environment=ROADIE_SEND_LISTEN=$ROADIE_SEND_LISTEN"
  fi
  if [ -n "${ROADIE_REPORT_CHANNEL_ID:-}" ]; then
    printf 'Environment=ROADIE_REPORT_CHANNEL_ID=%s\n' "$ROADIE_REPORT_CHANNEL_ID"
  fi
  if [ -n "${ROADIE_REPORT_PERMISSIONS:-}" ]; then
    printf 'Environment=ROADIE_REPORT_PERMISSIONS=%s\n' "$ROADIE_REPORT_PERMISSIONS"
  fi
  if [ -n "${AGENT_SLUG:-}" ]; then
    echo "Environment=DATAMACHINE_AGENT_SLUG=$AGENT_SLUG"
  fi
  # WordPress chat opt-in (#779): the platform list gains `wordpress`
  # (roadie#297 comma list) only when the activation flag or its durable env
  # file enables it; otherwise this renders nothing and output stays
  # byte-identical.
  # The platform itself waits for wordpress-context.json: Roadie refuses to
  # start on a platform the plugin did not register.
  if declare -F wordpress_chat_roadie_platform_ready >/dev/null && wordpress_chat_roadie_platform_ready; then
    printf 'Environment=ROADIE_PLATFORM=%s\n' "$(wordpress_chat_roadie_platform_value)"
  fi
  local agent_name
  agent_name="$(_roadie_agent_display_name)"
  if [ -n "$agent_name" ]; then
    # Environment= expands systemd specifiers, but not shell variables.
    printf 'Environment=%s\n' "$(systemd_quote "HOMEBOY_AGENT=${agent_name//%/%%}")"
  fi
}

_roadie_append_env_files() {
  local env_block="$1"
  if declare -F ai_gateway_enabled >/dev/null && ai_gateway_enabled; then
    local gateway_env_line
    gateway_env_line="EnvironmentFile=-$(ai_gateway_env_file)"
    grep -qF "$gateway_env_line" <<< "$env_block" || env_block="$env_block
$gateway_env_line"
  fi
  if declare -F codebox_database_enabled >/dev/null && codebox_database_enabled; then
    local codebox_db_env_line="EnvironmentFile=-$CODEBOX_DATABASE_ENV_FILE"
    grep -qF "$codebox_db_env_line" <<< "$env_block" || env_block="$env_block
$codebox_db_env_line"
  fi
  # The shared WordPress chat signing secret (#779): the same 0600 env file
  # the connector unit loads, so the HMAC secret matches on both processes.
  if declare -F wordpress_chat_enabled >/dev/null && wordpress_chat_enabled; then
    local wordpress_chat_env_line
    wordpress_chat_env_line="EnvironmentFile=-$(wordpress_chat_env_file)"
    grep -qF "$wordpress_chat_env_line" <<< "$env_block" || env_block="$env_block
$wordpress_chat_env_line"
  fi
  if [ -s "$(_roadie_recorder_env_file)" ]; then
    local recorder_env_line
    recorder_env_line="EnvironmentFile=-$(_roadie_recorder_env_file)"
    grep -qxF "$recorder_env_line" <<< "$env_block" || env_block="$env_block
$recorder_env_line"
  fi
  printf '%s\n' "$env_block"
}

_roadie_install_systemd() {
  local unit_dir env_block
  unit_dir="$(_roadie_unit_dir)"
  _roadie_validate_send_listen || return $?
  _roadie_validate_report || return $?
  env_block="$(_roadie_append_env_files "$(_roadie_template_env "$(_roadie_path_value)")")"
  write_file "$unit_dir/$ROADIE_UNIT" "$(bridge_render_systemd "$ROADIE_UNIT" "$env_block")"
  run_cmd systemctl daemon-reload
  run_cmd systemctl enable "$ROADIE_UNIT"
}

_roadie_install_launchd() {
  local label="com.wp.roadie" plist_dir="$HOME/Library/LaunchAgents"
  local plist="$plist_dir/$label.plist"
  if [ "${ROADIE_PI_MODEL_EXPLICIT:-false}" != true ] && [ -f "$plist" ]; then
    ROADIE_PI_MODEL="$(_plist_string_after_key "$plist" ROADIE_PI_MODEL || true)"
  fi
  if [ "${ROADIE_PI_TITLE_MODEL_EXPLICIT:-false}" != true ] && [ -f "$plist" ]; then
    ROADIE_PI_TITLE_MODEL="$(_plist_string_after_key "$plist" ROADIE_PI_TITLE_MODEL || true)"
  fi
  if [ "${ROADIE_SEND_LISTEN_EXPLICIT:-false}" != true ] && [ -f "$plist" ]; then
    ROADIE_SEND_LISTEN="$(_plist_string_after_key "$plist" ROADIE_SEND_LISTEN || true)"
  fi
  _roadie_validate_send_listen || return $?
  _roadie_report_carry_from_plist "$plist"
  _roadie_validate_report || return $?
  run_cmd mkdir -p "$ROADIE_DATA_DIR" "$plist_dir"
  write_file "$plist" "$(bridge_render_launchd "$label")"
  _roadie_install_upgrade_launchd "$plist_dir"

  if [ "$DRY_RUN" = false ] && bridge_is_ready; then
    launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$plist"
    log "Roadie launchd service installed and started"
  elif [ "$DRY_RUN" = false ]; then
    log "No Discord bot token yet — service not started. Run onboarding, then enable it:"
    log "  cd $SITE_PATH && $(_roadie_manual_command)"
    log "  launchctl bootstrap gui/$(id -u) $plist"
  fi
}

# One-shot launchd job that moves Roadie to this checkout's pin and restarts
# it (scripts/roadie-local-upgrade). The host-upgrade plugin starts it; being
# its own job, it outlives the Roadie restart it triggers. The config tells the
# plugin where things are; the script reads the pin from main when it runs.
_roadie_install_upgrade_launchd() {
  local plist_dir="$1" plist="$1/com.wp.roadie-upgrade.plist" rendered
  run_cmd mkdir -p "$(roadie_config_dir)"
  write_file "$(roadie_config_dir)/roadie-upgrade.json" "$(python3 - "$plist" "$ROADIE_DATA_DIR" <<'PY'
import json, sys
plist, data = sys.argv[1:]
print(json.dumps({"plist": plist, "label": "com.wp.roadie-upgrade", "log": data + "/roadie-upgrade.log", "state": data + "/roadie-upgrade-state.json"}))
PY
)"
  rendered="$(roadie_render_upgrade_launchd)"
  if [ ! -f "$plist" ] || ! printf '%s\n' "$rendered" | cmp -s - "$plist"; then
    [ "$DRY_RUN" = true ] && { echo -e "${BLUE}[dry-run]${NC} Would update $plist"; return 0; }
    printf '%s\n' "$rendered" > "$plist"
    if [ -f "${plist_dir}/com.wp.roadie.plist" ]; then
      launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$plist"
    fi
  fi
}

# ============================================================================
# Upgrade-time config sync (Phase 2)
# ============================================================================

bridge_sync_config() {
  log "Phase 2: Syncing Roadie config ($(roadie_config_dir))..."
  _roadie_require_identity_ability || return 1
  _roadie_provision_package || return 1
  ROADIE_BIN="$(roadie_bin)"
  _roadie_select_pi || return $?
  # Report a missing pool key here: the renderers run in subshells.
  _roadie_remote_pool_ready >/dev/null || true
  _roadie_install_secrets
  _roadie_provision_recorder || return $?
  _roadie_sync_assets
  _roadie_reconcile_existing_project_paths
  [ "${EXTERNAL_WORDPRESS:-false}" != true ] && _roadie_register_cli_channel
  log "  Done."
  # Consumed downstream by upgrade.sh and agent-state ownership, which source
  # this bridge; not referenced within this file.
  # shellcheck disable=SC2034
  RESOLVED_ROADIE_CONFIG_DIR="$(roadie_config_dir)"
  # shellcheck disable=SC2034
  RESOLVED_ROADIE_PLUGINS_DIR="$(bridge_managed_plugins_dir)"
}

# ============================================================================
# Upgrade-time service refresh (Phase 5)
# ============================================================================

# Kimaki privilege and service artifacts left after the migration (#667). The
# Kimaki unit is kept disabled as the rollback right after migrating; once
# Roadie is running and answering on its lock port, its grants are a hazard:
# `sudo systemctl restart kimaki` would start a second bot on the same token,
# and Kimaki's single-instance eviction on the shared lock port protocol would
# kill Roadie. The data dir is never touched here: it is the only copy of the
# old history, and removing it is the operator's call.
roadie_retire_kimaki_artifacts() {
  [ "${LOCAL_MODE:-false}" = true ] && return 0
  [ "$(_roadie_effective_uid)" -eq 0 ] || return 0
  local suffix sudoers_dir unit_dir unit
  suffix="$(_roadie_instance_suffix)"
  sudoers_dir="${KIMAKI_RETIRE_SUDOERS_DIR:-/etc/sudoers.d}"
  unit_dir="$(_roadie_unit_dir)"
  unit="kimaki${suffix}.service"

  local artifacts=(
    "$sudoers_dir/wp-coding-agents-kimaki${suffix}-dispatch"
    "$sudoers_dir/wp-coding-agents-kimaki${suffix}-restart"
    "$sudoers_dir/wp-coding-agents-kimaki${suffix}-upgrade"
    "${KIMAKI_DISPATCH_WRAPPER_DIR:-/usr/local/bin}/wp-coding-agents-kimaki${suffix}-dispatch"
    "${KIMAKI_DISPATCH_TARGET_DIR:-/usr/local/lib/wp-coding-agents}/kimaki${suffix}-dispatch-target"
  )
  # Hand-added Kimaki grants (e.g. `kimaki upgrade`) have no fixed name. Any
  # sudoers file whose every rule names kimaki is Kimaki-only and goes too; a
  # file mixing kimaki with anything else is left for the operator.
  local grant
  for grant in "$sudoers_dir"/*; do
    [ -f "$grant" ] || continue
    case "$(basename "$grant")" in README|*~|*.*) continue ;; esac
    local rules
    rules="$(grep -vE '^[[:space:]]*(#|$)' "$grant" 2>/dev/null || true)"
    [ -n "$rules" ] || continue
    if ! grep -viq 'kimaki' <<< "$rules"; then
      artifacts+=("$grant")
    elif grep -iq 'kimaki' <<< "$rules"; then
      warn "  $grant mixes Kimaki rules with others; remove its Kimaki lines by hand"
    fi
  done

  local present=() path
  for path in "${artifacts[@]}"; do [ -e "$path" ] && present+=("$path"); done
  [ -f "$unit_dir/$unit" ] && present+=("$unit_dir/$unit")
  [ "${#present[@]}" -gt 0 ] || return 0

  # Only retire the rollback once the replacement is proven: Roadie's unit
  # active and its health endpoint answering.
  if ! _roadie_is_healthy "$ROADIE_UNIT"; then
    log "  Keeping Kimaki rollback artifacts until $ROADIE_UNIT is healthy"
    return 0
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    for path in "${present[@]}"; do echo -e "${BLUE}[dry-run]${NC} Would remove Kimaki artifact: $path"; done
    return 0
  fi

  if [ -f "$unit_dir/$unit" ]; then
    systemctl stop "$unit" 2>/dev/null || true
    systemctl disable "$unit" 2>/dev/null || true
    rm -f "$unit_dir/$unit"
    systemctl daemon-reload
    systemctl reset-failed "$unit" 2>/dev/null || true
  fi
  for path in "${artifacts[@]}"; do [ -e "$path" ] && rm -f "$path"; done
  log "  Retired Kimaki: ${present[*]}"
  UPDATED_ITEMS+=("retired Kimaki unit and grants (data dir kept; remove it when you no longer need the history)")
}

bridge_update_systemd() {
  log "Phase 5: Checking $ROADIE_UNIT template..."
  local unit_file
  unit_file="$(_roadie_unit_dir)/$ROADIE_UNIT"
  if [ ! -f "$unit_file" ]; then
    if [ -n "$(_roadie_kimaki_unit || true)" ]; then
      log "  $ROADIE_UNIT missing but a Kimaki unit exists — migrating"
      bridge_install
      return 0
    fi
    warn "  $unit_file does not exist — skipping"
    return 0
  fi

  ROADIE_BIN="$(roadie_bin)"
  _roadie_validate_send_listen || return $?
  _roadie_validate_report || return $?
  _roadie_select_pi || return $?
  # Report a missing pool key here: the renderers run in subshells.
  _roadie_remote_pool_ready >/dev/null || true
  local path_value current_env merged_env installed_slug
  local ROADIE_LOCK_PORT="${ROADIE_LOCK_PORT:-}"
  if [ -z "$ROADIE_LOCK_PORT" ]; then
    ROADIE_LOCK_PORT="$(_roadie_unit_env_value "$unit_file" ROADIE_LOCK_PORT)"
  fi
  _roadie_validate_lock_port || return $?
  local AGENT_SLUG="${AGENT_SLUG:-}"
  if [ "${AGENT_SLUG_EXPLICIT:-false}" != true ]; then
    installed_slug="$(_roadie_unit_env_value "$unit_file" DATAMACHINE_AGENT_SLUG)"
    AGENT_SLUG="${installed_slug:-$AGENT_SLUG}"
  fi
  path_value="$(_roadie_path_value)"
  current_env=$(grep '^Environment=' "$unit_file" || true)
  local key
  local installed_plugins
  installed_plugins=$(printf '%s\n' "$current_env" | sed -n 's/^Environment=ROADIE_PLUGINS=//p' | tail -n 1 | tr -d '"')
  # ROADIE_PI_BIN is re-verified every run. The Pi models, send listener
  # and reporting settings were already resolved from this unit (or the
  # operator). HOMEBOY_AGENT is read from WordPress, so discard the installed
  # name even when the lookup cannot supply a replacement. ROADIE_BACKEND is no
  # longer rendered because Pi is Roadie's only backend.
  for key in DATAMACHINE_WP_CMD DATAMACHINE_WP_TRANSPORT_JSON ROADIE_BOT_TOKEN \
    ROADIE_BACKEND ROADIE_PI_BIN ROADIE_PI_MODEL ROADIE_PI_TITLE_MODEL ROADIE_POOL_URL ROADIE_POOL_KEY_FILE ROADIE_POOL_ADMIN_KEY_FILE \
    ROADIE_SEND_LISTEN ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS HOMEBOY_AGENT ROADIE_SERVICE_TOKEN_FILE; do
    current_env=$(_roadie_remove_systemd_env_key "$current_env" "$key")
  done
  # Installer-owned plugin list: managed set plus operator extras (#724),
  # rewritten in place so repeated upgrades leave the unit byte-identical.
  if [ -n "$installed_plugins" ]; then
    current_env=$(PLUGINS="$(roadie_merged_plugins_value "$installed_plugins")" \
      awk '/^Environment=ROADIE_PLUGINS=/ { if (!done) print "Environment=ROADIE_PLUGINS=" ENVIRON["PLUGINS"]; done = 1; next } { print }' \
      <<< "$current_env")
  fi
  [ "${ROADIE_DATA_DIR_EXPLICIT:-false}" != true ] || current_env=$(_roadie_remove_systemd_env_key "$current_env" ROADIE_DATA_DIR)
  [ "${ROADIE_LOCK_PORT_EXPLICIT:-false}" != true ] || current_env=$(_roadie_remove_systemd_env_key "$current_env" ROADIE_LOCK_PORT)
  [ "${AGENT_SLUG_EXPLICIT:-false}" != true ] || current_env=$(_roadie_remove_systemd_env_key "$current_env" DATAMACHINE_AGENT_SLUG)
  current_env=$(_ensure_systemd_path_contains "$current_env" "$(dirname "$ROADIE_BIN")")
  # Converge existing units too: preserving PATH verbatim kept pnpm missing
  # after the Kimaki cutover. Add available user-tool dirs without dropping
  if [ -n "${SERVICE_HOME:-}" ]; then
    local tool_dir
    for tool_dir in "$SERVICE_HOME/.bun/bin" "$SERVICE_HOME/.local/share/pnpm" \
      "$SERVICE_HOME/.local/bin" ; do
      [ -d "$tool_dir" ] || continue
      current_env=$(_ensure_systemd_path_first "$current_env" "$tool_dir")
    done
  fi
  # Prepending user-tool dirs must not demote the managed Homeboy: a stale
  # ~/.local/bin/homeboy would win and agent shells would run an old
  # controller. Keep the fresh-render order: managed Homeboy first.
  current_env=$(_ensure_systemd_path_first "$current_env" "$(_roadie_managed_homeboy_dir)")
  # Existing PATH wins the env merge, so converge the pre-#923 system order
  # without moving operator-added directories or replacing their PATH.
  current_env=$(_normalize_systemd_path_tail "$current_env")

  # Regenerate the managed shell mapping, retaining any operator sender.
  local roadie_previous_service="$unit_file"
  current_env=$(_roadie_remove_systemd_env_key "$current_env" ROADIE_SHELL_ENV)
  merged_env=$(MANAGED_ENV_KEYS="ROADIE_SHELL_ENV" \
    _merge_systemd_env_lines "$current_env" "$(_roadie_template_env "$path_value")")
  # Scratch is installer-owned. The environment merge drops non-Environment
  # directives, so reapply the complete policy (including BindPaths) together.
  if [ -n "${AGENT_TMPDIR:-}" ]; then
    merged_env=$(_roadie_remove_systemd_env_key "$merged_env" TMPDIR)
    merged_env="$merged_env
$(agent_tmpdir_systemd_env)"
  fi
  merged_env=$(_preserve_systemd_umask "$unit_file" "$merged_env")
  merged_env=$(_roadie_append_env_files "$merged_env")

  _smart_update_systemd_unit "$unit_file" "$(bridge_render_systemd "$ROADIE_UNIT" "$merged_env")" "$ROADIE_UNIT"
  roadie_retire_kimaki_artifacts
  # Hosts cut over before #705 never run the migration again, so the upgrade
  # pass proves the gateway the same way the migration gate does and only
  # then reconciles the Discord access roles the cutover left behind. Quiet
  # mode: an install whose bot cannot see roles must not grow a summary item
  # on every upgrade — only a confirmed kimaki role in need of a manual
  # rename is loud here.
  if _roadie_is_healthy "$ROADIE_UNIT"; then
    _roadie_migrate_access_roles quiet
  fi
}

bridge_update_launchd() {
  log "Phase 5a: Checking com.wp.roadie launchd template..."
  local plist="$HOME/Library/LaunchAgents/com.wp.roadie.plist"
  if [ ! -f "$plist" ]; then
    if [ -f "$HOME/Library/LaunchAgents/com.wp.kimaki.plist" ]; then
      log "  com.wp.roadie missing but com.wp.kimaki exists — migrating"
      bridge_install
      return 0
    fi
    warn "  $plist does not exist — skipping"
    return 0
  fi

  ROADIE_BIN="$(roadie_bin)"
  _roadie_install_upgrade_launchd "$HOME/Library/LaunchAgents"
  _roadie_select_pi || return $?
  # Report a missing pool key here: the renderers run in subshells.
  _roadie_remote_pool_ready >/dev/null || true
  if [ "${ROADIE_POOL_URL_EXPLICIT:-false}" != true ]; then
    ROADIE_POOL_URL="$(_plist_string_after_key "$plist" ROADIE_POOL_URL || true)"
  fi
  if [ "${ROADIE_PI_MODEL_EXPLICIT:-false}" != true ]; then
    ROADIE_PI_MODEL="$(_plist_string_after_key "$plist" ROADIE_PI_MODEL || true)"
  fi
  if [ "${ROADIE_PI_TITLE_MODEL_EXPLICIT:-false}" != true ]; then
    ROADIE_PI_TITLE_MODEL="$(_plist_string_after_key "$plist" ROADIE_PI_TITLE_MODEL || true)"
  fi
  if [ "${ROADIE_SEND_LISTEN_EXPLICIT:-false}" != true ]; then
    ROADIE_SEND_LISTEN="$(_plist_string_after_key "$plist" ROADIE_SEND_LISTEN || true)"
  fi
  _roadie_validate_send_listen || return $?
  _roadie_report_carry_from_plist "$plist"
  _roadie_validate_report || return $?
  if [ "${ROADIE_LOCK_PORT_EXPLICIT:-false}" != true ]; then
    local installed_lock_port
    installed_lock_port="$(_plist_string_after_key "$plist" ROADIE_LOCK_PORT || true)"
    ROADIE_LOCK_PORT="${installed_lock_port:-${ROADIE_LOCK_PORT:-}}"
  fi
  local new_plist AGENT_SLUG="${AGENT_SLUG:-}"
  if [ -z "$AGENT_SLUG" ] && [ "${AGENT_SLUG_EXPLICIT:-false}" != true ]; then
    AGENT_SLUG="$(_plist_string_after_key "$plist" DATAMACHINE_AGENT_SLUG || true)"
  fi
  local roadie_previous_service="$plist"
  new_plist=$(bridge_render_launchd com.wp.roadie) || return $?
  if echo "$new_plist" | cmp -s - "$plist"; then
    log "  com.wp.roadie.plist: unchanged"
    return 0
  fi
  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would update $plist"
    return 0
  fi
  cp "$plist" "${plist}.backup.$TIMESTAMP"
  echo "$new_plist" > "$plist"
  log "  Updated $plist (backup: ${plist}.backup.$TIMESTAMP)"
  log "  NOTE: com.wp.roadie NOT restarted — run the restart command in the summary when ready"
  UPDATED_ITEMS+=("com.wp.roadie.plist (not restarted)")
}

# ============================================================================
# Templates: systemd unit + launchd plist
# ============================================================================

bridge_render_systemd() {
  local unit="$1" env_block="$2" resource_policy
  resource_policy="$(agent_systemd_resource_policy bridge)" || return $?
  local normalized_unit
  normalized_unit=$(_roadie_normalize_unit_name "$unit")
  [ "$normalized_unit" = "$unit" ] || { echo "roadie has no unit '$unit'" >&2; return 1; }
  _roadie_validate_lock_port
  _roadie_validate_send_listen || return $?

  # The lock port is part of instance identity: two instances on one port
  # evict each other. Re-assert it even if the caller's env block lost it.
  if [ -n "${ROADIE_LOCK_PORT:-}" ] && \
     ! printf '%s\n' "$env_block" | grep -q '^Environment=ROADIE_LOCK_PORT='; then
    env_block="$env_block
Environment=ROADIE_LOCK_PORT=$ROADIE_LOCK_PORT"
  fi

  cat <<EOF
[Unit]
Description=Roadie Discord bridge (wp-coding-agents)
After=network.target

[Service]
$resource_policy
Type=simple
User=$SERVICE_USER
WorkingDirectory=$SITE_PATH
$env_block
# Roadie stops its own orphaned agent server on start, resumes runs a restart
# interrupted, and never upgrades itself (ROADIE_MANAGED=1). SIGTERM stops it
# within 15s; SIGUSR2 restarts it in place.
ExecStart=$ROADIE_BIN --data-dir $ROADIE_DATA_DIR --auto-restart
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
}

bridge_render_launchd() {
  _roadie_validate_report || return $?
  _roadie_validate_lock_port || return $?
  local label="$1"
  [ "$label" = "com.wp.roadie" ] || { echo "roadie has no label '$label'" >&2; return 1; }
  local roadie_bin_dir node_bin_dir path_value datamachine_wp_transport_json shell_env_json channels_config pi_model agent_name recorder_args=''
  agent_name="$(_roadie_agent_display_name)"
  channels_config="$(roadie_channels_config_file)"
  pi_model="$(_roadie_pi_model_value)"
  roadie_bin_dir="$(dirname "$ROADIE_BIN")"
  node_bin_dir="$(_resolve_node_bin_dir "$ROADIE_BIN")"
  path_value="$(_roadie_launchd_path_value "$HOME/.local/bin" "$roadie_bin_dir" "$node_bin_dir" "$HOME/.bun/bin" /opt/homebrew/bin /usr/local/bin /usr/bin /bin /usr/sbin /sbin)"
  datamachine_wp_transport_json=$(xml_escape "$(_roadie_datamachine_wp_transport_json)")
  shell_env_json="$(_roadie_shell_env_value)" || return $?
  shell_env_json="$(xml_escape "$shell_env_json")"
  if [ -s "$(_roadie_recorder_env_file)" ]; then
    recorder_args="$(printf '        <string>/bin/sh</string>\n        <string>-c</string>\n        <string>%s</string>\n        <string>roadie</string>\n        <string>%s</string>' \
      "$(xml_escape 'set -a; . "$1" || exit; set +a; shift; exec "$@"')" \
      "$(xml_escape "$(_roadie_recorder_env_file)")")"$'\n'
  fi
  plist_document <<EOF
    <key>Label</key>
    <string>$(xml_escape "$label")</string>
    <key>ProgramArguments</key>
    <array>
${recorder_args}        <string>$(xml_escape "$ROADIE_BIN")</string>
        <string>--data-dir</string>
        <string>$(xml_escape "$ROADIE_DATA_DIR")</string>
        <string>--auto-restart</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$(xml_escape "$SITE_PATH")</string>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$ROADIE_DATA_DIR/roadie.stdout.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$ROADIE_DATA_DIR/roadie.stderr.log")</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>$(xml_escape "$path_value")</string>
        <key>ROADIE_DATA_DIR</key>
        <string>$(xml_escape "$ROADIE_DATA_DIR")</string>
        <key>ROADIE_MANAGED</key>
        <string>1</string>
        <key>ROADIE_NO_DEFAULT_CHANNEL</key>
        <string>1</string>$(if [ -n "${ROADIE_LOCK_PORT:-}" ]; then printf '\n        <key>ROADIE_LOCK_PORT</key>\n        <string>%s</string>' "$ROADIE_LOCK_PORT"; fi)$(if [ -n "${ROADIE_PI_BIN:-}" ]; then printf '\n        <key>ROADIE_PI_BIN</key>\n        <string>%s</string>' "$(xml_escape "$ROADIE_PI_BIN")"; fi)$(if [ -n "$pi_model" ]; then printf '\n        <key>ROADIE_PI_MODEL</key>\n        <string>%s</string>' "$(xml_escape "$pi_model")"; fi)$(if [ -n "${ROADIE_PI_TITLE_MODEL:-}" ]; then printf '\n        <key>ROADIE_PI_TITLE_MODEL</key>\n        <string>%s</string>' "$(xml_escape "$ROADIE_PI_TITLE_MODEL")"; fi)
        <key>ROADIE_PROMPT_CONFIG</key>
        <string>$(xml_escape "$(roadie_prompt_config_file)")</string>$(if [ -n "$channels_config" ]; then printf '\n        <key>ROADIE_CHANNELS_CONFIG</key>\n        <string>%s</string>' "$(xml_escape "$channels_config")"; fi)
        <key>ROADIE_PLUGINS</key>
        <string>$(xml_escape "$(roadie_plugins_value)")</string>
        <key>ROADIE_SERVICE_TOKEN_FILE</key>
        <string>$(xml_escape "$(_roadie_send_token_file)")</string>$(if [ -n "${ROADIE_SEND_LISTEN:-}" ]; then printf '\n        <key>ROADIE_SEND_LISTEN</key>\n        <string>%s</string>' "$(xml_escape "$ROADIE_SEND_LISTEN")"; fi)$(_roadie_report_plist_env)
        <key>DATAMACHINE_SITE_PATH</key>
        <string>$(xml_escape "$SITE_PATH")</string>
        <key>DATAMACHINE_WP_TRANSPORT_JSON</key>
        <string>$datamachine_wp_transport_json</string>
        <key>ROADIE_SHELL_ENV</key>
        <string>$shell_env_json</string>$(if [ -s "$(_roadie_bot_token_file)" ] || [ -n "${ROADIE_BOT_TOKEN:-}" ]; then echo "
        <key>ROADIE_BOT_TOKEN_FILE</key>
        <string>$(xml_escape "$(_roadie_bot_token_file)")</string>"; fi)$(if [ -n "${AGENT_SLUG:-}" ]; then echo "
        <key>DATAMACHINE_AGENT_SLUG</key>
        <string>$(xml_escape "$AGENT_SLUG")</string>"; fi)$(if [ -n "$agent_name" ]; then printf '\n        <key>HOMEBOY_AGENT</key>\n        <string>%s</string>' "$(xml_escape "$agent_name")"; fi)$(if _roadie_remote_pool_ready; then echo "
        <key>ROADIE_POOL_URL</key>
        <string>$(xml_escape "$(_roadie_remote_pool_url)")</string>
        <key>ROADIE_POOL_KEY_FILE</key>
        <string>$(xml_escape "$(_roadie_pool_key_file)")</string>"; fi)$(if _roadie_remote_pool_admin_ready; then echo "
        <key>ROADIE_POOL_ADMIN_KEY_FILE</key>
        <string>$(xml_escape "$(_roadie_pool_admin_key_file)")</string>"; fi)$(_roadie_wordpress_chat_launchd_env_xml)$(_roadie_ai_gateway_launchd_env_xml)
    </dict>
EOF
}

roadie_render_upgrade_launchd() {
  local script="$SCRIPT_DIR/scripts/roadie-local-upgrade" path_value
  # npm from the node Roadie runs on, so the install lands where Roadie runs from.
  path_value="$(_compose_path_value "$(_resolve_node_bin_dir "$ROADIE_BIN")" /opt/homebrew/bin /usr/local/bin /usr/bin /bin)"
  plist_document <<EOF
    <key>Label</key>
    <string>com.wp.roadie-upgrade</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$(xml_escape "$script")</string>
    </array>
    <key>WorkingDirectory</key>
    <string>$(xml_escape "$SCRIPT_DIR")</string>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$ROADIE_DATA_DIR/roadie-upgrade.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$ROADIE_DATA_DIR/roadie-upgrade.log")</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(xml_escape "$HOME")</string>
        <key>PATH</key>
        <string>$(xml_escape "$path_value")</string>
        <key>ROADIE_DATA_DIR</key>
        <string>$(xml_escape "$ROADIE_DATA_DIR")</string>
        <key>ROADIE_MANAGED</key>
        <string>1</string>
    </dict>
EOF
}

_roadie_datamachine_wp_transport_json() {
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    python3 - "$(external_wordpress_control_command)" <<'PY'
import json, sys
print(json.dumps(sys.argv[1:], separators=(",", ":")))
PY
    return 0
  fi
  wp_cli_transport_json
}

# Session attribution for agent shells: Roadie's --shell-env / ROADIE_SHELL_ENV
# plugin (wp-coding-agents#718). The mapping keeps Homeboy's bridge-neutral
# contract (Extra-Chill/homeboy-extensions#2910):
#
#   HOMEBOY_CALLER_CONTEXT        roadie:session:{session_id}
#   HOMEBOY_REQUESTER             {actor_name} (speaker display name, PR attribution)
#   HOMEBOY_SESSION_THREAD_ID     {thread_id}
#   HOMEBOY_SESSION_SEND_URL      Roadie's authenticated loopback endpoint
#   HOMEBOY_SESSION_SEND_TOKEN_FILE  Path to the managed send token
#
# Roadie substitutes the session fields itself wherever it builds an agent
# shell environment, falling back to the session's thread binding the way the
# plugin's `roadie session discord-url` lookup did; a field with no value for
# a turn leaves its variable unset, which also preserves the plugin's
# fork rule (an agent shell never inherits a parent's caller context). The
# bot token is still never exported.
_roadie_shell_env_value() {
  python3 - "$(_roadie_local_send_url)" "$(_roadie_send_token_file)" \
    "${roadie_previous_service:-}" "${ROADIE_BIN:-$(roadie_bin)}" <<'PY'
import json, plistlib, re, sys

url, token_file, previous, binary = sys.argv[1:]
command_key = "HOMEBOY_SESSION_SEND_COMMAND"
url_key = "HOMEBOY_SESSION_SEND_URL"
file_key = "HOMEBOY_SESSION_SEND_TOKEN_FILE"
shell_env = {
    "HOMEBOY_CALLER_CONTEXT": "roadie:session:{session_id}",
    "HOMEBOY_REQUESTER": "{actor_name}",
    "HOMEBOY_SESSION_THREAD_ID": "{thread_id}",
}
old_env = {}
if previous.endswith('.plist'):
    try:
        with open(previous, 'rb') as source:
            plist = plistlib.load(source)
    except (ValueError, plistlib.InvalidFileException):
        plist = {}
    old_env = plist.get('EnvironmentVariables', {})
    args = plist.get('ProgramArguments', [])
    if '--data-dir' in args:
        binary = args[args.index('--data-dir') - 1]
elif previous:
    with open(previous) as source:
        for line in source:
            if line.startswith('ExecStart='):
                binary = line.split('=', 1)[1].partition(' --data-dir ')[0].strip() or binary
            if line.startswith('Environment='):
                key, sep, value = line.rstrip('\n').split('=', 1)[1].partition('=')
                if sep:
                    if key.startswith('"'):
                        key, value = key[1:], value[:-1]
                    elif value.startswith('"'):
                        value = value[1:-1]
                    old_env[key] = re.sub(r'\\(["\\])', r'\1', value).replace('%%', '%')
try:
    old_shell_env = json.loads(old_env.get('ROADIE_SHELL_ENV', '{}'))
except ValueError:
    old_shell_env = {}
if not isinstance(old_shell_env, dict):
    old_shell_env = {}
if old_env.get(command_key) or old_env.get(url_key):
    shell_env.update({key: old_env[key] for key in (command_key, url_key, file_key) if old_env.get(key)})
elif old_shell_env.get(command_key) and old_shell_env[command_key] != f'{binary} send':
    shell_env[command_key] = old_shell_env[command_key]
elif isinstance(old_shell_env.get(url_key), str) and old_shell_env[url_key] and (
    not re.fullmatch(r'http://127\.0\.0\.1:\d+/roadie/send', old_shell_env[url_key])
    or old_shell_env.get(file_key) != old_env.get('ROADIE_SERVICE_TOKEN_FILE')
):
    shell_env.update({key: old_shell_env[key] for key in (url_key, file_key) if old_shell_env.get(key)})
else:
    shell_env.update({url_key: url, file_key: token_file})
print(json.dumps(shell_env, separators=(",", ":")))
PY
}

_roadie_shell_env_systemd_env() {
  local value
  value=$(_roadie_shell_env_value) || return 0
  value=${value//%/%%}
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  printf 'Environment=ROADIE_SHELL_ENV="%s"\n' "$value"
}

_roadie_datamachine_wp_transport_systemd_env() {
  local value
  value=$(_roadie_datamachine_wp_transport_json)
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  printf 'Environment=DATAMACHINE_WP_TRANSPORT_JSON="%s"\n' "$value"
}

# WordPress chat opt-in (#779) on launchd: the platform list plus the ingress
# delivery env inlined from the shared 0600 env file (launchd has no
# EnvironmentFile). Renders nothing unless the activation is enabled.
_roadie_wordpress_chat_launchd_env_xml() {
  declare -F wordpress_chat_enabled >/dev/null || return 0
  wordpress_chat_enabled || return 0
  local env_file key value
  env_file="$(wordpress_chat_env_file)"
  if wordpress_chat_roadie_platform_ready; then
    echo "
        <key>ROADIE_PLATFORM</key>
        <string>$(xml_escape "$(wordpress_chat_roadie_platform_value)")</string>"
  fi
  for key in WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED \
    WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT \
    WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV \
    WP_CODING_AGENTS_RUNTIME_ID \
    "$WORDPRESS_CHAT_SECRET_ENV_NAME"; do
    value="$(wordpress_chat_read_env_value "$key" "$env_file")"
    [ -n "$value" ] || continue
    echo "        <key>$key</key>
        <string>$(xml_escape "$value")</string>"
  done
}

_roadie_ai_gateway_launchd_env_xml() {
  declare -F ai_gateway_enabled >/dev/null || return 0
  ai_gateway_enabled || return 0
  declare -F ai_gateway_read_env_value >/dev/null || return 0

  local env_file base_url api_key
  env_file="$(ai_gateway_env_file)"
  base_url="$(ai_gateway_read_env_value OPENAI_BASE_URL "$env_file")"
  api_key="$(ai_gateway_read_env_value OPENAI_API_KEY "$env_file")"
  [ -n "$base_url" ] || base_url="$(ai_gateway_base_url)"

  echo "
        <key>OPENAI_BASE_URL</key>
        <string>$(xml_escape "$base_url")</string>"
  if [ -n "$api_key" ]; then
    echo "        <key>OPENAI_API_KEY</key>
        <string>$(xml_escape "$api_key")</string>"
  fi
}

# ============================================================================
# Human-facing command accessors
# ============================================================================

bridge_restart_cmd() {
  local env="$1"
  case "$env" in
    local-launchd)
      local domain plist
      domain="gui/$(id -u)"
      plist=$(_roadie_shell_quote "$HOME/Library/LaunchAgents/com.wp.roadie.plist")
      # kickstart reuses launchd's loaded environment. Reload the managed
      # plist so changed PATH, plugins and context providers take effect.
      printf 'launchctl bootout %s %s 2>/dev/null || true; launchctl bootstrap %s %s\n' "$domain" "$plist" "$domain" "$plist"
      ;;
    local-manual)  echo "cd $SITE_PATH && $(_roadie_manual_command)" ;;
    vps)           echo "systemctl restart ${ROADIE_UNIT:-roadie.service}" ;;
    *)
      echo "bridge_restart_cmd: unknown env '$env'" >&2
      return 1 ;;
  esac
}

bridge_verify_cmd() {
  local env="$1" port="${ROADIE_LOCK_PORT:-29988}"
  case "$env" in
    local-launchd) echo "launchctl print gui/$(id -u)/com.wp.roadie | head -20" ;;
    local-manual)  echo "pgrep -fl roadie" ;;
    vps)           echo "systemctl status ${ROADIE_UNIT:-roadie.service} && curl -fsS http://127.0.0.1:$port/health" ;;
    *)
      echo "bridge_verify_cmd: unknown env '$env'" >&2
      return 1 ;;
  esac
}

bridge_logs_cmd() {
  if [ "${LOCAL_MODE:-false}" = true ]; then
    echo "tail -f $ROADIE_DATA_DIR/roadie.log"
  else
    echo "journalctl -u ${ROADIE_UNIT:-roadie.service} -f"
  fi
}

bridge_start_hint() {
  local env="$1"
  case "$env" in
    local-launchd) echo "launchctl kickstart gui/$(id -u)/com.wp.roadie" ;;
    local-manual)  bridge_restart_cmd local-manual ;;
    vps)           echo "systemctl start ${ROADIE_UNIT:-roadie.service}" ;;
    *)
      echo "bridge_start_hint: unknown env '$env'" >&2
      return 1 ;;
  esac
}

bridge_stop_hint() {
  local env="$1"
  case "$env" in
    local-launchd) echo "launchctl kill SIGTERM gui/$(id -u)/com.wp.roadie" ;;
    vps)           echo "systemctl stop ${ROADIE_UNIT:-roadie.service}" ;;
    local-manual)  ;;
    *)
      echo "bridge_stop_hint: unknown env '$env'" >&2
      return 1 ;;
  esac
}

# ============================================================================
# Summary blocks (lib/summary.sh next-steps prose)
# ============================================================================

bridge_vps_setup_block() {
  echo "  1. Set up the Discord bot token (create a bot at https://discord.com/developers/applications):"
  echo "       Rerun setup with ROADIE_BOT_TOKEN=<token>, or write it to $(_roadie_bot_token_file)"
  echo "       (mode 0600, owned by ${SERVICE_USER:-the service user})."
  echo ""
  echo "  2. Start the agent:  systemctl start ${ROADIE_UNIT:-roadie.service}"
}

bridge_launchd_setup_block() {
  echo "  Roadie setup:"
  echo "    1. Run onboarding:  cd $SITE_PATH && $(_roadie_manual_command)"
  echo "    2. Enable service:  launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.wp.roadie.plist"
}

bridge_vps_start_preamble() {
  echo "  Bot token configured ($(_roadie_bot_token_file) or saved Roadie credentials)."
}

bridge_verify_extra() {
  echo "test -f $(roadie_prompt_config_file)   # managed prompt config installed"
  echo "systemctl show ${ROADIE_UNIT:-roadie.service} --property=Environment | grep -Fq ROADIE_SHELL_ENV   # session attribution templates installed"
  echo "test -x $(roadie_bin)   # Roadie $(roadie_pinned_version) installed"
}
