#!/bin/bash
# lib/roadie-pool-host.sh — the Roadie credential pool host role (#1007).
#
# A pool host runs only `roadie credentials serve` (roadie#226): the shared
# credential pool, its OAuth refresh, rotations and registered clients, with no
# chat platform, no agent backend and no WordPress install. Bots reach it with
# --roadie-pool-url. Like the bots, it runs the pinned Roadie release
# (bridges/roadie/roadie-version), so a pin bump plus `upgrade.sh` moves the
# whole fleet and the pool host together.
#
#   ./setup.sh   --roadie-pool-host --roadie-pool-listen <host>:<port>
#   ./upgrade.sh --roadie-pool-host     # re-provision to the pin, restart
#   ./verify.sh  --roadie-pool-host     # version == pin, active, listening
#
# Layout (defaults; an existing unit's values win, see _roadie_pool_adopt):
#
#   scope    user (systemd --user)        system (root)                 launchd (macOS)
#   unit     ~/.config/systemd/user/      /etc/systemd/system/          ~/Library/LaunchAgents/
#            roadie-pool.service          roadie-pool.service           com.wp.roadie-pool.plist
#   prefix   ~/.local/lib/roadie-pool     /usr/local/lib/wp-coding-agents/roadie-pool
#   data     ~/.local/share/roadie-pool   /var/lib/roadie-pool          ~/.local/share/roadie-pool
#
# The data dir holds accounts, rotations and registered clients. This role only
# creates it when it is missing; it never writes, moves or chmods its contents.
# A hand-installed pool host is adopted in place: the unit's data dir, listen
# address and install prefix are read back and kept.

ROADIE_POOL_HOST_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_DIR="${SCRIPT_DIR:-$(dirname "$ROADIE_POOL_HOST_LIB_DIR")}"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/_dispatch.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/roadie.sh"

# The bot's root repair re-runs --roadie-only against a site; the pool host
# repairs through its own role.
_roadie_root_repair_command() {
  local command
  printf -v command 'sudo -- %q --roadie-pool-host --roadie-pool-scope system --roadie-pool-prefix %q' \
    "$SCRIPT_DIR/upgrade.sh" "${ROADIE_POOL_PREFIX:-}"
  printf '%s\n' "$command"
}

ROADIE_POOL_LAUNCHD_LABEL='com.wp.roadie-pool'
# Environment keys this role renders; every other Environment= line in an
# adopted unit is the operator's and is carried over verbatim.
ROADIE_POOL_OWNED_ENV_KEYS='HOME PATH ROADIE_DATA_DIR ROADIE_MANAGED ROADIE_POOL_PROXY_HOST ROADIE_POOL_PROXY_PORT'

roadie_pool_host_usage() {
  cat <<'USAGE'
Roadie credential pool host (roadie credentials serve), a host role with no
WordPress agent install:

  ./setup.sh   --roadie-pool-host --roadie-pool-listen <host>:<port> [options]
  ./upgrade.sh --roadie-pool-host [options]   re-provision to the pin, restart
  ./verify.sh  --roadie-pool-host [options]   version == pin, active, listening

Options (an existing pool unit supplies any value not given):
  --roadie-pool-listen <host>:<port>   address `credentials serve` binds
  --roadie-pool-scope user|system|launchd
                                       service manager (default: launchd on
                                       macOS, system as root, user otherwise)
  --roadie-pool-unit <unit>            systemd unit (default: roadie-pool.service)
  --roadie-pool-prefix <path>          npm prefix for the pinned Roadie
  --roadie-pool-data-dir <path>        ROADIE_DATA_DIR (accounts, clients)
  --roadie-pool-user <user>            system scope only: User= of the unit
  --dry-run                            print what would change
USAGE
}

_roadie_pool_init() {
  ROADIE_POOL_LISTEN="${ROADIE_POOL_LISTEN:-}"
  ROADIE_POOL_SCOPE="${ROADIE_POOL_SCOPE:-}"
  ROADIE_POOL_UNIT="${ROADIE_POOL_UNIT:-roadie-pool.service}"
  ROADIE_POOL_PREFIX="${ROADIE_POOL_PREFIX:-}"
  ROADIE_POOL_DATA_DIR="${ROADIE_POOL_DATA_DIR:-}"
  ROADIE_POOL_USER="${ROADIE_POOL_USER:-}"
  ROADIE_POOL_EXTRA_ENV=""
  DRY_RUN="${DRY_RUN:-false}"
  TIMESTAMP="${TIMESTAMP:-$(date +%Y%m%d-%H%M%S)}"
  UPDATED_ITEMS=()
  PENDING_ITEMS=()
}

_roadie_pool_parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --roadie-pool-host) shift ;;
      --roadie-pool-listen) ROADIE_POOL_LISTEN="${2:-}"; shift 2 ;;
      --roadie-pool-scope) ROADIE_POOL_SCOPE="${2:-}"; shift 2 ;;
      --roadie-pool-unit) ROADIE_POOL_UNIT="${2:-}"; shift 2 ;;
      --roadie-pool-prefix) ROADIE_POOL_PREFIX="${2:-}"; shift 2 ;;
      --roadie-pool-data-dir) ROADIE_POOL_DATA_DIR="${2:-}"; shift 2 ;;
      --roadie-pool-user) ROADIE_POOL_USER="${2:-}"; shift 2 ;;
      --dry-run) DRY_RUN=true; shift ;;
      --quiet|--json) shift ;;
      --help|-h) roadie_pool_host_usage; exit 0 ;;
      *) error "$1 does not apply to the credential pool host role (--roadie-pool-host runs only roadie credentials serve)" ;;
    esac
  done
}

_roadie_pool_platform() {
  case "${ROADIE_POOL_PLATFORM:-$(uname -s)}" in
    Darwin|mac) echo mac ;;
    *) echo linux ;;
  esac
}

_roadie_pool_user_unit_dir() {
  printf '%s/systemd/user\n' "${XDG_CONFIG_HOME:-$HOME/.config}"
}

_roadie_pool_unit_dir() {
  case "$ROADIE_POOL_SCOPE" in
    user)    _roadie_pool_user_unit_dir ;;
    system)  _roadie_unit_dir ;;
    launchd) printf '%s/Library/LaunchAgents\n' "$HOME" ;;
  esac
}

_roadie_pool_unit_file() {
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    printf '%s/%s.plist\n' "$(_roadie_pool_unit_dir)" "$ROADIE_POOL_LAUNCHD_LABEL"
  else
    printf '%s/%s\n' "$(_roadie_pool_unit_dir)" "$ROADIE_POOL_UNIT"
  fi
}

# Scope: explicit, else whichever scope already holds the unit, else the
# platform default (launchd on macOS, system as root, user otherwise).
_roadie_pool_resolve_scope() {
  case "$ROADIE_POOL_UNIT" in
    */*|*..*|*[!A-Za-z0-9_.@-]*|'') error "Invalid --roadie-pool-unit '$ROADIE_POOL_UNIT'" ;;
    *.service) ;;
    *) ROADIE_POOL_UNIT="$ROADIE_POOL_UNIT.service" ;;
  esac
  if [ -n "$ROADIE_POOL_SCOPE" ]; then
    case "$ROADIE_POOL_SCOPE" in
      user|system|launchd) return 0 ;;
      *) error "Invalid --roadie-pool-scope '$ROADIE_POOL_SCOPE' (expected user, system or launchd)" ;;
    esac
  fi
  if [ "$(_roadie_pool_platform)" = mac ]; then
    ROADIE_POOL_SCOPE=launchd
  elif [ -f "$(_roadie_pool_user_unit_dir)/$ROADIE_POOL_UNIT" ]; then
    ROADIE_POOL_SCOPE=user
  elif [ -f "$(_roadie_unit_dir)/$ROADIE_POOL_UNIT" ]; then
    ROADIE_POOL_SCOPE=system
  elif [ "$(_roadie_effective_uid)" -eq 0 ]; then
    ROADIE_POOL_SCOPE=system
  else
    ROADIE_POOL_SCOPE=user
  fi
}

# Print the ExecStart (or ProgramArguments) argv of the existing unit, one
# token per line, with systemd's %h expanded.
_roadie_pool_unit_argv() {
  local unit_file="$1" line
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    awk '/<key>ProgramArguments<\/key>/ { found = 1; next }
         found && /<\/array>/ { exit }
         found && /<string>/ { sub(/.*<string>/, ""); sub(/<\/string>.*/, ""); print }' "$unit_file"
    return 0
  fi
  line="$(sed -n 's/^ExecStart=//p' "$unit_file" | head -1)"
  line="${line#[-@+!:]}"
  line="${line//%h/$HOME}"
  local argv=()
  read -r -a argv <<< "$line"
  [ "${#argv[@]}" -eq 0 ] || printf '%s\n' "${argv[@]}"
}

_roadie_pool_unit_env() {
  local unit_file="$1" key="$2" value
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    _plist_string_after_key "$unit_file" "$key"
    return 0
  fi
  value="$(sed -n "s/^Environment=\"\{0,1\}${key}=//p" "$unit_file" | head -1)"
  value="${value%\"}"
  printf '%s\n' "${value//%h/$HOME}"
}

# Adopt an installed pool host (hand-written or rendered here): its data dir,
# listen address, install prefix, service user and operator environment are
# kept unless the operator passed a new value.
_roadie_pool_adopt() {
  local unit_file="$1" token prev="" host="" port="" data_dir="" prefix="" user=""
  [ -f "$unit_file" ] || return 0
  while IFS= read -r token; do
    case "$prev" in
      --host) host="$token" ;;
      --port) port="$token" ;;
      --data-dir) data_dir="$token" ;;
    esac
    case "$token" in
      --host=*) host="${token#--host=}" ;;
      --port=*) port="${token#--port=}" ;;
      --data-dir=*) data_dir="${token#--data-dir=}" ;;
      */lib/node_modules/@extrachill/roadie/*) [ -n "$prefix" ] || prefix="${token%%/lib/node_modules/*}" ;;
      */bin/roadie) [ -n "$prefix" ] || prefix="${token%/bin/roadie}" ;;
    esac
    prev="$token"
  done < <(_roadie_pool_unit_argv "$unit_file")

  [ -n "$data_dir" ] || data_dir="$(_roadie_pool_unit_env "$unit_file" ROADIE_DATA_DIR)"
  [ -n "$host" ] || host="$(_roadie_pool_unit_env "$unit_file" ROADIE_POOL_PROXY_HOST)"
  [ -n "$port" ] || port="$(_roadie_pool_unit_env "$unit_file" ROADIE_POOL_PROXY_PORT)"
  case "$host" in *:*) host="[${host#[}"; host="${host%]}]" ;; esac

  [ -n "$ROADIE_POOL_DATA_DIR" ] || ROADIE_POOL_DATA_DIR="$data_dir"
  [ -n "$ROADIE_POOL_PREFIX" ] || ROADIE_POOL_PREFIX="$prefix"
  if [ -z "$ROADIE_POOL_LISTEN" ] && [ -n "$port" ]; then
    ROADIE_POOL_LISTEN="${host:-127.0.0.1}:$port"
  fi

  if [ "$ROADIE_POOL_SCOPE" != launchd ]; then
    user="$(sed -n 's/^User=//p' "$unit_file" | head -1)"
    [ -n "$ROADIE_POOL_USER" ] || ROADIE_POOL_USER="$user"
    local line key
    while IFS= read -r line; do
      case "$line" in
        EnvironmentFile=*) ROADIE_POOL_EXTRA_ENV="${ROADIE_POOL_EXTRA_ENV}${line}"$'\n'; continue ;;
        Environment=*) ;;
        *) continue ;;
      esac
      key="${line#Environment=}"; key="${key#\"}"; key="${key%%=*}"
      case " $ROADIE_POOL_OWNED_ENV_KEYS " in
        *" $key "*) ;;
        *) ROADIE_POOL_EXTRA_ENV="${ROADIE_POOL_EXTRA_ENV}${line}"$'\n' ;;
      esac
    done < "$unit_file"
  fi
}

_roadie_pool_service_home() {
  if [ "$ROADIE_POOL_SCOPE" = system ] && [ -n "$ROADIE_POOL_USER" ] && [ "$ROADIE_POOL_USER" != "$(id -un 2>/dev/null)" ]; then
    local home
    home="$(getent passwd "$ROADIE_POOL_USER" 2>/dev/null | cut -d: -f6)"
    [ -n "$home" ] || { [ "$ROADIE_POOL_USER" = root ] && home=/root || home="/home/$ROADIE_POOL_USER"; }
    printf '%s\n' "$home"
  else
    printf '%s\n' "$HOME"
  fi
}

# Resolve the whole pool host configuration: scope, adoption, defaults.
roadie_pool_resolve() {
  _roadie_pool_resolve_scope
  ROADIE_POOL_UNIT_FILE="$(_roadie_pool_unit_file)"
  _roadie_pool_adopt "$ROADIE_POOL_UNIT_FILE"

  if [ "$ROADIE_POOL_SCOPE" = system ]; then
    [ -n "$ROADIE_POOL_USER" ] || ROADIE_POOL_USER="${SUDO_USER:-root}"
  fi
  ROADIE_POOL_HOME="$(_roadie_pool_service_home)"
  if [ -z "$ROADIE_POOL_PREFIX" ]; then
    if [ "$ROADIE_POOL_SCOPE" = system ]; then
      ROADIE_POOL_PREFIX=/usr/local/lib/wp-coding-agents/roadie-pool
    else
      ROADIE_POOL_PREFIX="$HOME/.local/lib/roadie-pool"
    fi
  fi
  if [ -z "$ROADIE_POOL_DATA_DIR" ]; then
    if [ "$ROADIE_POOL_SCOPE" = system ]; then
      ROADIE_POOL_DATA_DIR=/var/lib/roadie-pool
    else
      ROADIE_POOL_DATA_DIR="$HOME/.local/share/roadie-pool"
    fi
  fi

  [ -n "$ROADIE_POOL_LISTEN" ] || \
    error "The credential pool host needs --roadie-pool-listen <host>:<port> (no existing $ROADIE_POOL_UNIT_FILE to adopt)"
  _roadie_validate_listen "$ROADIE_POOL_LISTEN" --roadie-pool-listen
  ROADIE_POOL_PORT="${ROADIE_POOL_LISTEN##*:}"
  ROADIE_POOL_HOST="${ROADIE_POOL_LISTEN%:*}"
  ROADIE_POOL_HOST="${ROADIE_POOL_HOST#[}"
  ROADIE_POOL_HOST="${ROADIE_POOL_HOST%]}"
  ROADIE_POOL_BIN="$ROADIE_POOL_PREFIX/bin/roadie"

  # _roadie_provision_package and _roadie_installed_version read these.
  LOCAL_MODE=false
  ROADIE_SYSTEM_PREFIX="$ROADIE_POOL_PREFIX"
  if [ "$ROADIE_POOL_SCOPE" = system ]; then
    ROADIE_PREFIX_USER_OWNED=false
  else
    ROADIE_PREFIX_USER_OWNED=true
  fi
}

_roadie_pool_path_value() {
  _compose_path_value "$ROADIE_POOL_PREFIX/bin" "$(_resolve_node_bin_dir "$ROADIE_POOL_BIN")" \
    /usr/local/bin /usr/bin /bin
}

roadie_pool_render_systemd() {
  local user_line="" wanted_by=default.target
  if [ "$ROADIE_POOL_SCOPE" = system ]; then
    user_line="User=$ROADIE_POOL_USER"$'\n'
    wanted_by=multi-user.target
  fi
  cat <<EOF
[Unit]
Description=Roadie credential pool host (wp-coding-agents)
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
${user_line}Environment=HOME=$ROADIE_POOL_HOME
Environment=PATH=$(_roadie_pool_path_value)
Environment=ROADIE_DATA_DIR=$ROADIE_POOL_DATA_DIR
Environment=ROADIE_MANAGED=1
${ROADIE_POOL_EXTRA_ENV}# Pinned Roadie (bridges/roadie/roadie-version); upgrade.sh --roadie-pool-host
# re-provisions it. A listen address that is not up yet (tailnet) is retried.
ExecStart=$ROADIE_POOL_BIN credentials serve --host $ROADIE_POOL_HOST --port $ROADIE_POOL_PORT
Restart=always
RestartSec=5

[Install]
WantedBy=$wanted_by
EOF
}

roadie_pool_render_launchd() {
  plist_document <<EOF
    <key>Label</key>
    <string>$ROADIE_POOL_LAUNCHD_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$(xml_escape "$ROADIE_POOL_BIN")</string>
        <string>credentials</string>
        <string>serve</string>
        <string>--host</string>
        <string>$(xml_escape "$ROADIE_POOL_HOST")</string>
        <string>--port</string>
        <string>$(xml_escape "$ROADIE_POOL_PORT")</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>$(xml_escape "$ROADIE_POOL_DATA_DIR/roadie-pool.stdout.log")</string>
    <key>StandardErrorPath</key>
    <string>$(xml_escape "$ROADIE_POOL_DATA_DIR/roadie-pool.stderr.log")</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$(xml_escape "$ROADIE_POOL_HOME")</string>
        <key>PATH</key>
        <string>$(xml_escape "$(_roadie_pool_path_value)")</string>
        <key>ROADIE_DATA_DIR</key>
        <string>$(xml_escape "$ROADIE_POOL_DATA_DIR")</string>
        <key>ROADIE_MANAGED</key>
        <string>1</string>
    </dict>
EOF
}

roadie_pool_render() {
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    roadie_pool_render_launchd
  else
    roadie_pool_render_systemd
  fi
}

_roadie_pool_systemctl() {
  if [ "$ROADIE_POOL_SCOPE" = user ]; then
    systemctl --user "$@"
  else
    systemctl "$@"
  fi
}

roadie_pool_is_active() {
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    launchctl print "gui/$(id -u)/$ROADIE_POOL_LAUNCHD_LABEL" >/dev/null 2>&1
  else
    _roadie_pool_systemctl is-active --quiet "$ROADIE_POOL_UNIT" 2>/dev/null
  fi
}

# A TCP connect to the listen address. A wildcard bind is probed on loopback.
roadie_pool_is_listening() {
  local host="$ROADIE_POOL_HOST"
  case "$host" in 0.0.0.0) host=127.0.0.1 ;; ::|0:0:0:0:0:0:0:0) host=::1 ;; esac
  # shellcheck disable=SC2016  # $1/$2 expand in the child shell.
  if command -v timeout >/dev/null 2>&1; then
    timeout 3 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$ROADIE_POOL_PORT" 2>/dev/null
  else
    bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$ROADIE_POOL_PORT" 2>/dev/null
  fi
}

_roadie_pool_restart() {
  if [ "$ROADIE_POOL_SCOPE" = launchd ]; then
    run_cmd launchctl bootout "gui/$(id -u)" "$ROADIE_POOL_UNIT_FILE" 2>/dev/null || true
    run_cmd launchctl bootstrap "gui/$(id -u)" "$ROADIE_POOL_UNIT_FILE"
  else
    run_cmd _roadie_pool_systemctl restart "$ROADIE_POOL_UNIT"
  fi
}

roadie_pool_restart_cmd() {
  case "$ROADIE_POOL_SCOPE" in
    launchd) printf 'launchctl kickstart -k gui/%s/%s\n' "$(id -u)" "$ROADIE_POOL_LAUNCHD_LABEL" ;;
    user)    printf 'systemctl --user restart %s\n' "$ROADIE_POOL_UNIT" ;;
    system)  printf 'systemctl restart %s\n' "$ROADIE_POOL_UNIT" ;;
  esac
}

# A user unit stops at logout unless lingering is enabled for the user.
_roadie_pool_check_linger() {
  [ "$ROADIE_POOL_SCOPE" = user ] || return 0
  command -v loginctl >/dev/null 2>&1 || return 0
  local linger
  linger="$(loginctl show-user "$(id -un)" -p Linger --value 2>/dev/null || true)"
  if [ "$linger" = no ]; then
    warn "  Lingering is off for $(id -un): $ROADIE_POOL_UNIT stops at logout. Run: sudo loginctl enable-linger $(id -un)"
    PENDING_ITEMS+=("enable lingering for $(id -un) (loginctl enable-linger)")
  fi
}

# Setup and upgrade share one convergence: provision the pin, keep the data
# dir, render the unit, and restart when the version or unit changed or the
# service is down. Re-running at the pin with nothing changed is a no-op.
roadie_pool_converge() {
  roadie_pool_resolve
  local want before after rendered candidates unit_changed=false restart=false
  # shellcheck source=lib/roadie-releases.sh
  source "$SCRIPT_DIR/lib/roadie-releases.sh"
  candidates="$(_roadie_release_prune_candidates "$ROADIE_POOL_PREFIX" roadie)"
  want="$(roadie_pinned_version)"
  before="$(_roadie_installed_version)"
  log "Roadie credential pool host ($ROADIE_POOL_SCOPE scope)"
  log "  Unit:   $ROADIE_POOL_UNIT_FILE"
  log "  Prefix: $ROADIE_POOL_PREFIX"
  log "  Data:   $ROADIE_POOL_DATA_DIR"
  log "  Listen: $ROADIE_POOL_LISTEN"

  if ! _roadie_provision_package; then
    warn "  Credential pool host left on ${before:-no Roadie}; $ROADIE_POOL_UNIT not restarted."
    return 1
  fi
  after="$(_roadie_installed_version)"
  if [ "$DRY_RUN" != true ] && [ "$after" != "$want" ]; then
    warn "  Roadie $want is not installed in $ROADIE_POOL_PREFIX (found ${after:-nothing}); $ROADIE_POOL_UNIT not restarted."
    return 1
  fi
  [ "$before" = "$after" ] || restart=true

  if [ ! -d "$ROADIE_POOL_DATA_DIR" ]; then
    run_cmd mkdir -p "$ROADIE_POOL_DATA_DIR" || return 1
    run_cmd chmod 0700 "$ROADIE_POOL_DATA_DIR"
    [ "$ROADIE_POOL_SCOPE" != system ] || run_cmd chown "$ROADIE_POOL_USER" "$ROADIE_POOL_DATA_DIR"
  else
    log "  Keeping existing data dir $ROADIE_POOL_DATA_DIR (accounts, rotations, clients)"
  fi

  rendered="$(roadie_pool_render)"
  if [ -f "$ROADIE_POOL_UNIT_FILE" ] && printf '%s\n' "$rendered" | cmp -s - "$ROADIE_POOL_UNIT_FILE"; then
    log "  $(basename "$ROADIE_POOL_UNIT_FILE"): unchanged"
  elif [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would write $ROADIE_POOL_UNIT_FILE"
    unit_changed=true
  else
    mkdir -p "$(dirname "$ROADIE_POOL_UNIT_FILE")"
    if [ -f "$ROADIE_POOL_UNIT_FILE" ]; then
      cp "$ROADIE_POOL_UNIT_FILE" "$ROADIE_POOL_UNIT_FILE.backup.$TIMESTAMP"
      log "  Adopted $ROADIE_POOL_UNIT_FILE (backup: $ROADIE_POOL_UNIT_FILE.backup.$TIMESTAMP)"
    fi
    printf '%s\n' "$rendered" > "$ROADIE_POOL_UNIT_FILE"
    unit_changed=true
    UPDATED_ITEMS+=("$(basename "$ROADIE_POOL_UNIT_FILE")")
  fi

  if [ "$ROADIE_POOL_SCOPE" != launchd ]; then
    [ "$unit_changed" != true ] || run_cmd _roadie_pool_systemctl daemon-reload
    run_cmd _roadie_pool_systemctl enable "$ROADIE_POOL_UNIT" >/dev/null 2>&1 || true
  fi
  [ "$unit_changed" != true ] || restart=true
  roadie_pool_is_active || restart=true

  if [ "$restart" = true ]; then
    if ! _roadie_pool_restart; then
      warn "  Restarting $ROADIE_POOL_UNIT failed; check: $(roadie_pool_restart_cmd)"
      return 1
    fi
    if [ "$DRY_RUN" != true ]; then
      log "  Restarted $ROADIE_POOL_UNIT on Roadie $want"
      UPDATED_ITEMS+=("$ROADIE_POOL_UNIT restarted on Roadie $want")
      if [ -n "$candidates" ]; then
        local pruned=false
        for _ in {1..10}; do
          if roadie_pool_is_active && roadie_pool_is_listening; then
            _roadie_prune_releases "$ROADIE_POOL_PREFIX" roadie "$candidates"
            pruned=true
            break
          fi
          sleep 2
        done
        [ "$pruned" = true ] || log "  Pool listener not confirmed healthy; keeping older releases"
      fi
    fi
  else
    log "  $ROADIE_POOL_UNIT already running Roadie $want"
  fi
  _roadie_pool_check_linger

  echo ""
  log "Credential pool host: $ROADIE_POOL_LISTEN (Roadie $want)"
  log "  Register a client:  ROADIE_DATA_DIR=$ROADIE_POOL_DATA_DIR $ROADIE_POOL_BIN credentials client add <name>"
  log "  Point a bot at it:  ./upgrade.sh --roadie-pool-url http://$ROADIE_POOL_LISTEN (key: ROADIE_POOL_KEY)"
  local item
  for item in "${UPDATED_ITEMS[@]}"; do log "  updated: $item"; done
  for item in "${PENDING_ITEMS[@]}"; do warn "  pending: $item"; done
  return 0
}

# Measure, never repair: installed version == pin, unit points at the prefix,
# service active and listening, data dir present. Exit 1 on any disagreement.
roadie_pool_verify() {
  roadie_pool_resolve
  local failed=0 want have
  want="$(roadie_pinned_version)"
  _pool_ok()   { printf '  ok    %s\n' "$1"; }
  _pool_fail() { printf '  FAIL  %s\n' "$1"; failed=$((failed + 1)); }

  echo "Roadie credential pool host"
  if [ -f "$ROADIE_POOL_UNIT_FILE" ]; then
    _pool_ok "$ROADIE_POOL_UNIT_FILE exists"
  else
    _pool_fail "$ROADIE_POOL_UNIT_FILE is missing — run ./setup.sh --roadie-pool-host"
  fi
  have="$(_roadie_installed_version)"
  if [ "$have" = "$want" ]; then
    _pool_ok "installed Roadie $have in $ROADIE_POOL_PREFIX matches the pin"
  else
    _pool_fail "installed Roadie ${have:-<none>} in $ROADIE_POOL_PREFIX, pin is $want — run ./upgrade.sh --roadie-pool-host"
  fi
  if [ -f "$ROADIE_POOL_UNIT_FILE" ] && _roadie_pool_unit_argv "$ROADIE_POOL_UNIT_FILE" | grep -qxF "$ROADIE_POOL_BIN"; then
    _pool_ok "service runs $ROADIE_POOL_BIN"
  else
    _pool_fail "service does not run $ROADIE_POOL_BIN"
  fi
  if [ -d "$ROADIE_POOL_DATA_DIR" ]; then
    _pool_ok "data dir $ROADIE_POOL_DATA_DIR present"
  else
    _pool_fail "data dir $ROADIE_POOL_DATA_DIR is missing"
  fi
  if roadie_pool_is_active; then
    _pool_ok "$ROADIE_POOL_UNIT is active"
  else
    _pool_fail "$ROADIE_POOL_UNIT is not active — $(roadie_pool_restart_cmd)"
  fi
  if roadie_pool_is_listening; then
    _pool_ok "listening on $ROADIE_POOL_LISTEN"
  else
    _pool_fail "nothing accepts connections on $ROADIE_POOL_LISTEN"
  fi
  [ "$failed" -eq 0 ] || { echo "  $failed check(s) failed"; return 1; }
  return 0
}

# Entry point for setup.sh / upgrade.sh / verify.sh --roadie-pool-host.
roadie_pool_host_main() {
  local action="$1"; shift
  _roadie_pool_init
  _roadie_pool_parse_args "$@"
  case "$action" in
    setup|upgrade) roadie_pool_converge ;;
    verify)        roadie_pool_verify ;;
    *) error "roadie_pool_host_main: unknown action '$action'" ;;
  esac
}
