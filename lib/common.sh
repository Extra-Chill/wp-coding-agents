#!/bin/bash
# Common utilities: colors, logging, command helpers
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/resource-policy.sh"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log() { echo -e "${GREEN}[wp-coding-agents]${NC} $1"; }
warn() { echo -e "${YELLOW}[wp-coding-agents]${NC} $1"; }
error() { echo -e "${RED}[wp-coding-agents]${NC} $1"; exit 1; }
info() { echo -e "${BLUE}[wp-coding-agents]${NC} $1"; }


run_cmd() {
  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} $*"
  else
    "$@"
  fi
}

# GNU and BSD/macOS stat use incompatible format flags. Detect the available
# dialect once so callers do not need host-specific fallbacks of their own.
file_metadata_stat_dialect() {
  case "${WP_CODING_AGENTS_STAT_DIALECT:-}" in
    gnu|bsd) return 0 ;;
    unavailable) return 69 ;;
  esac

  if stat -c '%a' / >/dev/null 2>&1; then
    WP_CODING_AGENTS_STAT_DIALECT=gnu
  elif stat -f '%Lp' / >/dev/null 2>&1; then
    WP_CODING_AGENTS_STAT_DIALECT=bsd
  else
    WP_CODING_AGENTS_STAT_DIALECT=unavailable
    printf '%s\n' 'wp-coding-agents: required capability unavailable: stat with GNU (-c) or BSD/macOS (-f) format support' >&2
    return 69
  fi
}

# Escaping helpers.
#
# These were each written three times — once per module that rendered JSON or a
# launchd plist. Three copies is not three times the code, it is three chances
# to disagree, and they already had: two JSON escapers handled backslash, quote
# AND newline, while lib/agent-state-ownership.sh's handled only backslash and
# quote. A value containing a newline produced a literal newline inside a JSON
# string, which is invalid JSON — in the one copy whose output is machine-read.
#
# Escaping is exactly the kind of code that must exist once. It is short enough
# to feel harmless to re-type and consequential enough that a divergence is a
# correctness bug rather than a style difference.

# json_escape <value> — escape for embedding in a JSON string literal.
json_escape() {
  local value="$1"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//$'\n'/\\n}
  printf '%s' "$value"
}

# plist_document — wrap a plist body in the launchd document frame.
#
# Every launchd plist this repo renders opens with the same five lines and
# closes with the same two. That frame was copy-pasted into five renderers, and
# the copies had already started to disagree about escaping: the two services
# ran their values through xml_escape, the three bridges interpolated them raw.
#
# Only the frame is shared. The bodies genuinely differ — the worker schedules
# with StartInterval where the bridges use KeepAlive, and the WordPress service
# renders no EnvironmentVariables at all — so they stay as readable heredocs in
# their own files. A single renderer taking seven parameters and three optional
# blocks to absorb that variation would be harder to read than the duplication
# it removed.
#
# Usage:
#   plist_document <<EOF
#       <key>Label</key>
#       <string>$(xml_escape "$label")</string>
#   EOF
plist_document() {
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>'
  printf '%s\n' '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  printf '%s\n' '<plist version="1.0">'
  printf '%s\n' '<dict>'
  cat
  printf '%s\n' '</dict>'
  printf '%s\n' '</plist>'
}

# xml_escape <value> — escape for an XML/plist text node.
#
# Text nodes need & < > only; quotes are significant in attribute values, which
# nothing here renders. Keep it that way rather than over-escaping: `&quot;` in
# a plist <string> is a literal six characters, not a quote.
xml_escape() {
  local value="$1"
  value=${value//&/\&amp;}
  value=${value//</\&lt;}
  value=${value//>/\&gt;}
  printf '%s' "$value"
}

# systemd_quote <assignment> — quote a whole KEY=VALUE assignment for an
# Environment= line in a systemd unit.
#
# systemd splits an unquoted Environment= value on whitespace, so a value like
# "/path/to/roadie send" reaches the process as two assignments and the
# subcommand is silently dropped (#838). Values that can carry whitespace —
# paths and command lines — are therefore written double-quoted, with " and \\
# escaped per systemd's syntax. Numeric or fixed values that cannot contain
# whitespace stay unquoted so the common lines remain unchanged.
systemd_quote() {
  local value="$1"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  printf '"%s"' "$value"
}

file_mode() {
  file_metadata_stat_dialect || return
  case "$WP_CODING_AGENTS_STAT_DIALECT" in
    gnu) stat -c '%a' "$1" ;;
    bsd) stat -f '%Lp' "$1" ;;
  esac
}

file_owner() {
  file_metadata_stat_dialect || return
  case "$WP_CODING_AGENTS_STAT_DIALECT" in
    gnu) stat -c '%U' "$1" ;;
    bsd) stat -f '%Su' "$1" ;;
  esac
}

file_owner_id() {
  file_metadata_stat_dialect || return
  case "$WP_CODING_AGENTS_STAT_DIALECT" in
    gnu) stat -c '%u' "$1" ;;
    bsd) stat -f '%u' "$1" ;;
  esac
}

file_group() {
  file_metadata_stat_dialect || return
  case "$WP_CODING_AGENTS_STAT_DIALECT" in
    gnu) stat -c '%G' "$1" ;;
    bsd) stat -f '%Sg' "$1" ;;
  esac
}

WP_CLI_TRANSPORT=()
WP_CLI_TRANSPORT_CANDIDATE_NAMES=()
WP_CLI_TRANSPORT_CANDIDATE_JSON=()

wp_cli_transport_parse_json() {
  local json="$1" argument
  WP_CLI_TRANSPORT=()
  while IFS= read -r -d '' argument; do
    WP_CLI_TRANSPORT+=("$argument")
  done < <(python3 - "$json" <<'PY'
import json, sys
value = json.loads(sys.argv[1])
if not isinstance(value, list) or not value or any(not isinstance(item, str) or not item or "\0" in item for item in value):
    raise SystemExit(1)
for item in value:
    sys.stdout.buffer.write(item.encode() + b"\0")
PY
  ) || return 1
  [ "${#WP_CLI_TRANSPORT[@]}" -gt 0 ]
}

wp_cli_transport_set() {
  [ "$#" -gt 0 ] || error "WordPress CLI transport requires at least one argv item"
  WP_CLI_TRANSPORT=("$@")
}

wp_cli_transport_set_json() {
  wp_cli_transport_parse_json "$1" || error "WP_CLI_TRANSPORT_JSON must be a non-empty JSON array of non-empty strings without NUL bytes"
}

wp_cli_transport_set_legacy_command() {
  local command="$1" argument json
  json="$(python3 - "$command" <<'PY'
import json, shlex, sys
parts = shlex.split(sys.argv[1])
if not parts:
    raise SystemExit(1)
print(json.dumps(parts, separators=(",", ":")))
PY
)" || error "WP_CMD must contain a valid command"
  wp_cli_transport_set_json "$json"
}

wp_cli_transport_ensure() {
  [ "${#WP_CLI_TRANSPORT[@]}" -eq 0 ] || return 0
  if [ -n "${WP_CLI_TRANSPORT_JSON:-}" ]; then
    wp_cli_transport_set_json "$WP_CLI_TRANSPORT_JSON"
  elif [ -n "${WP_CMD:-}" ]; then
    wp_cli_transport_set_legacy_command "$WP_CMD"
  else
    wp_cli_transport_set wp
  fi
}

wp_cli_transport_display() {
  local output="" argument quoted
  wp_cli_transport_ensure
  for argument in "${WP_CLI_TRANSPORT[@]}"; do
    printf -v quoted '%q' "$argument"
    output="${output:+$output }$quoted"
  done
  printf '%s' "$output"
}

wp_cli_transport_json() {
  wp_cli_transport_ensure
  python3 - "${WP_CLI_TRANSPORT[@]}" <<'PY'
import json, sys
print(json.dumps(sys.argv[1:], separators=(",", ":")))
PY
}

wp_cli_transport_register_candidate() {
  local name="$1"
  shift
  [ "$#" -gt 0 ] || error "WordPress CLI transport candidate '$name' has no argv"
  WP_CLI_TRANSPORT_CANDIDATE_NAMES+=("$name")
  WP_CLI_TRANSPORT_CANDIDATE_JSON+=("$(python3 - "$@" <<'PY'
import json, sys
print(json.dumps(sys.argv[1:], separators=(",", ":")))
PY
)")
}

wp_cli_transport_resolve_candidates() {
  local index name json executable probe_output
  local failures=()
  if [ -n "${WP_CLI_TRANSPORT_JSON:-}" ]; then
    wp_cli_transport_set_json "$WP_CLI_TRANSPORT_JSON"
    log "Using configured WordPress CLI transport: $(wp_cli_transport_display)"
    return
  fi
  if [ -n "${WP_CMD:-}" ]; then
    wp_cli_transport_set_legacy_command "$WP_CMD"
    log "Using configured WordPress CLI transport: $(wp_cli_transport_display)"
    return
  fi

  index=0
  while [ "$index" -lt "${#WP_CLI_TRANSPORT_CANDIDATE_JSON[@]}" ]; do
    name="${WP_CLI_TRANSPORT_CANDIDATE_NAMES[$index]}"
    json="${WP_CLI_TRANSPORT_CANDIDATE_JSON[$index]}"
    wp_cli_transport_parse_json "$json" || error "Invalid registered WordPress CLI transport candidate: $name"
    executable="${WP_CLI_TRANSPORT[0]}"
    if ! command -v "$executable" >/dev/null 2>&1; then
      failures+=("$name: executable '$executable' not found")
    elif [ "${DRY_RUN:-false}" = true ]; then
      wp_cli_transport_set "${WP_CLI_TRANSPORT[@]}"
      log "Using WordPress CLI transport candidate '$name': $(wp_cli_transport_display)"
      return
    elif probe_output="$(cd "$SITE_PATH" && "${WP_CLI_TRANSPORT[@]}" eval 'return;' ${WP_ROOT_FLAG:-} --path="$SITE_PATH" 2>&1)"; then
      wp_cli_transport_set "${WP_CLI_TRANSPORT[@]}"
      log "Using WordPress CLI transport candidate '$name': $(wp_cli_transport_display)"
      return
    else
      probe_output="${probe_output//$'\n'/ }"
      failures+=("$name: runtime probe failed${probe_output:+: ${probe_output:0:500}}")
    fi
    WP_CLI_TRANSPORT=()
    index=$((index + 1))
  done

  error "No usable WordPress CLI transport found. ${failures[*]:-No candidates were registered.} Set WP_CLI_TRANSPORT_JSON to an executable argv array."
}

wp_cli() {
  wp_cli_transport_ensure
  "${WP_CLI_TRANSPORT[@]}" "$@"
}

wp_cli_strip_php_diagnostics() {
  python3 -c '
import re
import sys

lines = sys.stdin.read().splitlines()
while lines and not lines[0].strip():
    lines.pop(0)
while lines and re.match(r"^(?:PHP )?(?:Deprecated|Warning|Notice):\s", lines[0].lstrip()):
    lines.pop(0)
    while lines and not lines[0].strip():
        lines.pop(0)
sys.stdout.write("\n".join(lines))
if lines:
    sys.stdout.write("\n")
'
}

write_file() {
  local file_path="$1"
  local content="$2"
  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would write to $file_path"
  else
    echo "$content" > "$file_path"
  fi
}

# mu_plugin_template_sync <template-file-name> <label> [<wordpress-root>]
#
# Copy templates/<template-file-name> into <wordpress-root>/wp-content/mu-plugins
# (default $SITE_PATH) when it is missing or differs, then normalize its
# permissions. External WordPress mounts belong to the remote host, so their
# ownership and mode are left alone.
mu_plugin_template_sync() {
  local name="$1" label="$2" root="${3:-${SITE_PATH:-}}" template file
  [ -n "$root" ] || { warn "  $label: SITE_PATH not set — skipping"; return 1; }
  template="$SCRIPT_DIR/templates/$name"
  file="$root/wp-content/mu-plugins/$name"
  [ -f "$template" ] || { warn "  $label: missing template $template"; return 1; }
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would sync $label mu-plugin to $file"
    return 0
  fi
  mkdir -p "${file%/*}"
  if [ ! -f "$file" ] || ! cmp -s "$template" "$file"; then
    cp "$template" "$file"
    log "  Synced $label mu-plugin: $file"
    [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("$label")
  fi
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] || service_file_normalize_perms "$file"
}

# runtime_mu_plugin_install <template-file-name> <label>
#
# Install a mu-plugin a runtime needs on its site. External WordPress runtimes
# install into the site only through --wordpress-mount; without a mount the host
# installs the mu-plugin itself.
runtime_mu_plugin_install() {
  local name="$1" label="$2"
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    if [ -z "${WORDPRESS_MOUNT:-}" ]; then
      log "  $label: no --wordpress-mount — the host installs the mu-plugin"
      return 0
    fi
    mu_plugin_template_sync "$name" "$label" "$WORDPRESS_MOUNT"
    return
  fi
  mu_plugin_template_sync "$name" "$label"
}

# service_file_normalize_perms <file>
#
# Normalize ownership/mode of a service file wp-coding-agents just wrote
# under the web tree (mu-plugins, AGENTS.md + backups, runtime plugins,
# installed skills). These files are written by whichever identity ran
# setup/upgrade — root (cron/systemd, VPS upgrades), the service user
# be *rewritten* by a different one of those identities on the next sync.
# Forcing 0644 (see issue #133) fixed the world-read bit PHP-FPM needs, but
# left files non-group-writable, so the next writer (a different uid than
# the last one) hits EACCES instead of relying on group membership.
#
# Fix: force 0664 (rw for owner+group, r for other) and chgrp to the
# webroot group, derived from the file's parent directory rather than
# hardcoded — sites vary in which group owns the web tree, and this stays
# correct without wp-coding-agents needing to know or assume "www-data".
# Failures are swallowed (non-root callers who aren't in the target group
# can't chgrp; that's fine, the mode fix alone still helps).
service_file_normalize_perms() {
  local file="$1"
  [ -n "$file" ] && [ -e "$file" ] || return 0

  local dir group
  dir="$(dirname -- "$file")"
  group="$(file_group "$dir" 2>/dev/null || true)"

  chmod 0664 "$file" 2>/dev/null || true
  if [ -n "$group" ]; then
    chgrp "$group" "$file" 2>/dev/null || true
  fi
}

# service_dir_normalize_perms <dir>
#
# Recursive counterpart to service_file_normalize_perms, for directory
# trees wp-coding-agents copies into the web tree wholesale (installed
# skills). Normalizes every file and dir under <dir> to the group owning
# <dir>'s parent, with dirs getting the execute bit (0775) files 0664.
service_dir_normalize_perms() {
  local target="$1"
  [ -n "$target" ] && [ -d "$target" ] || return 0

  local parent group
  parent="$(dirname -- "$target")"
  group="$(file_group "$parent" 2>/dev/null || true)"

  find "$target" -type d -exec chmod 0775 {} + 2>/dev/null || true
  find "$target" -type f -exec chmod 0664 {} + 2>/dev/null || true
  if [ -n "$group" ]; then
    chgrp -R "$group" "$target" 2>/dev/null || true
  fi
}

# Robust git clone for setup-time plugin/skill deps:
#   - Pins HTTP/1.1 to dodge intermittent GitHub HTTP/2 500s seen during
#     fresh setup runs.
#   - Rewrites SSH-style URLs (git@github.com:…) to HTTPS so users with
#     `gh auth status` reporting `Git operations protocol: ssh` but no SSH
#     key registered don't hit cryptic `Permission denied (publickey)`.
#   - Retries with exponential backoff (default 3 attempts: 2s, 4s, 8s)
#     and cleans up partial directories between attempts.
#
# Usage: git_clone_with_retry <url> <dir> [extra git-clone args…]
git_clone_with_retry() {
  local url="$1"
  local dir="$2"
  shift 2 || true
  local max_attempts=3
  local delay=2
  local attempt

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} git clone $url $dir $* (with HTTPS rewrite + HTTP/1.1 + retry)"
    return 0
  fi

  for attempt in $(seq 1 "$max_attempts"); do
    if git \
        -c http.version=HTTP/1.1 \
        -c "url.https://github.com/.insteadOf=git@github.com:" \
        clone "$@" "$url" "$dir"; then
      return 0
    fi
    if [ "$attempt" -lt "$max_attempts" ]; then
      warn "Clone of $url failed (attempt $attempt/$max_attempts); retrying in ${delay}s..."
      rm -rf "$dir"
      sleep "$delay"
      delay=$((delay * 2))
    fi
  done
  warn "Clone of $url failed after $max_attempts attempts."
  return 1
}
# Keep these checks in sync with the standalone self-upgrade wrapper's
# host_config_parse. The rule alphabet is safe in systemd Environment= lines.
roadie_report_channel_valid() {
  local LC_ALL=C
  [[ "$1" =~ ^[0-9]+$ ]]
}

roadie_report_permissions_valid() {
  local LC_ALL=C rule='[a-zA-Z0-9_.*?-]+(:[a-zA-Z0-9_.*?/-]+)?:(allow|deny|ask)'
  [[ "$1" = inherit || "$1" =~ ^${rule}(,${rule})*$ ]]
}

roadie_report_set_option() {
  case "$1" in
    --roadie-report-channel)
      roadie_report_channel_valid "$2" || error "Invalid $1 (expected a Discord channel ID containing only digits)"
      ROADIE_REPORT_CHANNEL_ID="$2" ROADIE_REPORT_CHANNEL_ID_EXPLICIT=true
      ;;
    --roadie-report-permissions)
      roadie_report_permissions_valid "$2" || error "Invalid $1 (expected inherit or comma-separated tool[:pattern]:allow|deny|ask rules using safe characters)"
      ROADIE_REPORT_PERMISSIONS="$2" ROADIE_REPORT_PERMISSIONS_EXPLICIT=true
      ;;
    --no-roadie-report-permissions)
      ROADIE_REPORT_PERMISSIONS= ROADIE_REPORT_PERMISSIONS_EXPLICIT=true
      ;;
    --no-roadie-report)
      ROADIE_REPORT_CHANNEL_ID= ROADIE_REPORT_CHANNEL_ID_EXPLICIT=true
      ROADIE_REPORT_PERMISSIONS= ROADIE_REPORT_PERMISSIONS_EXPLICIT=true
      ;;
  esac
}

initialize_roadie_overrides() {
  ROADIE_UNIT_EXPLICIT=false
  ROADIE_DATA_DIR_EXPLICIT=false
  ROADIE_LOCK_PORT_EXPLICIT=false
  ROADIE_POOL_URL_EXPLICIT=false
  ROADIE_SEND_LISTEN_EXPLICIT=false
  ROADIE_REPORT_CHANNEL_ID_EXPLICIT=false
  ROADIE_REPORT_PERMISSIONS_EXPLICIT=false
  ROADIE_PI_MODEL_EXPLICIT=false
  ROADIE_PI_TITLE_MODEL_EXPLICIT=false
  AGENT_SLUG_EXPLICIT=false

  if [ "${ROADIE_UNIT+x}" = x ]; then
    ROADIE_UNIT_EXPLICIT=true
  else
    ROADIE_UNIT="roadie.service"
  fi
  ROADIE_LOCK_PORT="${ROADIE_LOCK_PORT:-}"
  if [ -n "${ROADIE_DATA_DIR:-}" ]; then
    ROADIE_DATA_DIR_EXPLICIT=true
  fi
  if [ -n "$ROADIE_LOCK_PORT" ]; then
    ROADIE_LOCK_PORT_EXPLICIT=true
  fi
  ROADIE_POOL_URL="${ROADIE_POOL_URL:-}"
  if [ -n "$ROADIE_POOL_URL" ]; then
    ROADIE_POOL_URL_EXPLICIT=true
  fi
  ROADIE_SEND_LISTEN="${ROADIE_SEND_LISTEN:-}"
  if [ -n "$ROADIE_SEND_LISTEN" ]; then
    ROADIE_SEND_LISTEN_EXPLICIT=true
  fi
  ROADIE_REPORT_CHANNEL_ID="${ROADIE_REPORT_CHANNEL_ID:-}"
  if [ -n "$ROADIE_REPORT_CHANNEL_ID" ]; then
    ROADIE_REPORT_CHANNEL_ID_EXPLICIT=true
  fi
  ROADIE_REPORT_PERMISSIONS="${ROADIE_REPORT_PERMISSIONS:-}"
  if [ -n "$ROADIE_REPORT_PERMISSIONS" ]; then
    ROADIE_REPORT_PERMISSIONS_EXPLICIT=true
  fi
  ROADIE_PI_MODEL="${ROADIE_PI_MODEL:-}"
  if [ -n "$ROADIE_PI_MODEL" ]; then
    ROADIE_PI_MODEL_EXPLICIT=true
  fi
  ROADIE_PI_TITLE_MODEL="${ROADIE_PI_TITLE_MODEL:-}"
  if [ -n "$ROADIE_PI_TITLE_MODEL" ]; then
    ROADIE_PI_TITLE_MODEL_EXPLICIT=true
  fi
  if [ -n "${AGENT_SLUG:-}" ]; then
    AGENT_SLUG_EXPLICIT=true
  fi
}

# Service-section scratch policy: literal /tmp and TMPDIR share the volume.
agent_tmpdir_systemd_env() {
  agent_cache_systemd_env
  if [ -n "${AGENT_TMPDIR:-}" ]; then
    local bind_source="$AGENT_TMPDIR"
    # systemd splits BindPaths on unquoted colons, then unquotes each operand.
    # Quoting the entire source:destination pair turns it into one source path.
    case "$bind_source" in
      *[[:space:]:\'\"\\]*) bind_source="$(systemd_quote "$bind_source")" ;;
    esac
    printf 'Environment=%s\nBindPaths=%s:/tmp\n' \
      "$(systemd_quote "TMPDIR=$AGENT_TMPDIR")" "$bind_source"
  fi
}

# Cache placement is deliberately separate from durable runtime/session data.
# DM_WORKSPACE_DIR is the existing explicit workspace configuration; never infer
# a volume from the agent's home or change XDG_DATA_HOME (live SQLite stores).
agent_cache_root() {
  [ "${LOCAL_MODE:-false}" = false ] && [ "${PLATFORM:-}" != mac ] || return 0
  [ -n "${DM_WORKSPACE_DIR:-}" ] || return 0
  printf '%s/.agent-cache' "${DM_WORKSPACE_DIR%/}"
}

agent_cache_paths() {
  local root
  root="$(agent_cache_root)"
  [ -n "$root" ] || return 0
  printf '%s\n' "XDG_CACHE_HOME=$root/xdg" "PNPM_STORE_DIR=$root/pnpm" \
    "PLAYWRIGHT_BROWSERS_PATH=$root/playwright" "npm_config_cache=$root/npm" \
    "COMPOSER_CACHE_DIR=$root/composer" "CARGO_HOME=$root/cargo" "RUSTUP_HOME=$root/rustup"
}

# Read-only doctor probes kept separate for hermetic filesystem tests.
agent_state_filesystem() {
  stat -c %d -- "$1" 2>/dev/null
}

agent_state_size_kb() {
  du -skx -- "$1" 2>/dev/null | awk '{print $1}'
}

agent_state_doctor() {
  local home="$1" site="$2" site_fs path size total=0
  [ -n "$(agent_cache_root)" ] || return 0
  site_fs="$(agent_state_filesystem "$site")" || return 0
  [ -n "$site_fs" ] || return 0
  # du does not follow symlinks: already redirected state is not counted.
  for path in .cache .local/share .config/homeboy .roadie .opencode .npm .composer .cargo .rustup repos; do
    [ -d "$home/$path" ] && [ ! -L "$home/$path" ] || continue
    [ "$(agent_state_filesystem "$home/$path")" = "$site_fs" ] || continue
    size="$(agent_state_size_kb "$home/$path")"
    total=$((total + ${size:-0}))
  done
  if [ "$total" -ge "${AGENT_STATE_WARNING_KB:-1048576}" ]; then
    printf 'Agent state under %s occupies %s KiB on the site-data filesystem (%s), despite workspace %s; existing state migration requires a separate maintenance operation.\n' "$home" "$total" "$site" "$DM_WORKSPACE_DIR"
  fi
}

agent_cache_systemd_env() {
  local assignment
  while IFS= read -r assignment; do
    [ -n "$assignment" ] || continue
    printf 'Environment=%s\n' "$(systemd_quote "$assignment")"
  done < <(agent_cache_paths)
}

# Appended to a unit's HOME line: a newline plus the Homeboy data-root
# Environment= line, or nothing when unset so units without it stay unchanged.
# The workspace root is an operator-set path, so the assignment is quoted to
# survive systemd's whitespace splitting.
homeboy_data_dir_systemd_env() {
  if [ -n "${HOMEBOY_DATA_DIR:-}" ]; then
    printf '\nEnvironment=%s' "$(systemd_quote "HOMEBOY_DATA_DIR=$HOMEBOY_DATA_DIR")"
  fi
  local scratch_env
  scratch_env="$(agent_tmpdir_systemd_env)"
  [ -z "$scratch_env" ] || printf '\n%s' "$scratch_env"
}
