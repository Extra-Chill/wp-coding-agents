#!/bin/bash
# Durable, opt-in host policy for managed VPS installs.

SYSTEMS_CAPABILITIES_PROFILE_ROOT="${SYSTEMS_CAPABILITIES_PROFILE_ROOT:-/etc/wp-coding-agents/systems-capabilities}"
SYSTEMS_CAPABILITIES_BIN_DIR="${SYSTEMS_CAPABILITIES_BIN_DIR:-/usr/local/bin}"
SYSTEMS_CAPABILITIES_LIB_DIR="${SYSTEMS_CAPABILITIES_LIB_DIR:-/usr/local/lib/wp-coding-agents}"
SYSTEMS_CAPABILITIES_JOURNALD_FILE="${SYSTEMS_CAPABILITIES_JOURNALD_FILE:-/etc/systemd/journald.conf.d/wp-coding-agents.conf}"
SYSTEMS_CAPABILITIES_LOGROTATE_DIR="${SYSTEMS_CAPABILITIES_LOGROTATE_DIR:-/etc/logrotate.d}"
SYSTEMS_CAPABILITIES_SYSTEMD_DIR="${SYSTEMS_CAPABILITIES_SYSTEMD_DIR:-/etc/systemd/system}"
SYSTEMS_CAPABILITIES_SUDOERS_DIR="${SYSTEMS_CAPABILITIES_SUDOERS_DIR:-/etc/sudoers.d}"
SYSTEMS_CAPABILITIES_PHP_ETC_DIR="${SYSTEMS_CAPABILITIES_PHP_ETC_DIR:-/etc/php}"

systems_capabilities_profile_name() { printf '%s' "$(basename "$SITE_PATH")"; }
systems_capabilities_profile_key() {
  local name canonical digest
  name="$(systems_capabilities_profile_name | tr -c 'A-Za-z0-9_-' '-')"
  canonical="$(cd "$SITE_PATH" 2>/dev/null && pwd -P || printf '%s' "$SITE_PATH")"
  digest="$(printf '%s' "$canonical" | sha256sum | cut -c1-12)"
  printf '%s-%s' "$name" "$digest"
}
systems_capabilities_profile_file() { printf '%s/%s.json' "$SYSTEMS_CAPABILITIES_PROFILE_ROOT" "$(systems_capabilities_profile_key)"; }
systems_capabilities_logrotate_file() { printf '%s/wp-coding-agents-%s-debug-log' "$SYSTEMS_CAPABILITIES_LOGROTATE_DIR" "$(systems_capabilities_profile_key)"; }
systems_capabilities_logrotate_timer_file() { printf '%s/logrotate.timer.d/wp-coding-agents.conf' "$SYSTEMS_CAPABILITIES_SYSTEMD_DIR"; }
# Host-wide sampler: several site profiles on one VPS must not duplicate the
# timer, log writer, or logrotate stanza.
SYSTEMS_CAPABILITIES_SAMPLER_UNIT=wp-coding-agents-resource-sampler
systems_capabilities_sampler_script() { printf '%s/resource-sampler.py' "$SYSTEMS_CAPABILITIES_LIB_DIR"; }
systems_capabilities_sampler_log() { printf '/var/log/%s/samples.jsonl' "$SYSTEMS_CAPABILITIES_SAMPLER_UNIT"; }
systems_capabilities_sampler_unit_file() { printf '%s/%s.%s' "$SYSTEMS_CAPABILITIES_SYSTEMD_DIR" "$SYSTEMS_CAPABILITIES_SAMPLER_UNIT" "$1"; }
systems_capabilities_sampler_logrotate_file() { printf '%s/%s' "$SYSTEMS_CAPABILITIES_LOGROTATE_DIR" "$SYSTEMS_CAPABILITIES_SAMPLER_UNIT"; }

systems_capabilities_retired_sudoers_file() { printf '%s/wp-coding-agents-dmc-process-inspect-%s' "$SYSTEMS_CAPABILITIES_SUDOERS_DIR" "$(systems_capabilities_profile_key)"; }

systems_capabilities_workspace_roots() {
  local roots="${SYSTEMS_CAPABILITIES_WORKSPACE_ROOTS:-${DM_WORKSPACE_DIR:-}}"
  printf '%s' "$roots" | tr ':' '\n' | sed '/^$/d'
}

systems_capabilities_enabled() { [ "${SYSTEMS_CAPABILITIES_PROFILE:-}" = "managed-vps" ]; }

systems_capabilities_validate_profile() {
  case "${SYSTEMS_CAPABILITIES_PROFILE:-}" in
    ""|managed-vps) ;;
    *) error "Unknown systems capability profile: $SYSTEMS_CAPABILITIES_PROFILE (supported: managed-vps)" ;;
  esac
  if [ "${SYSTEMS_CAPABILITIES_PROFILE:-}" = "managed-vps" ] && [ "${LOCAL_MODE:-false}" = true ]; then
    error "The managed-vps systems capability profile requires a colocated VPS install"
  fi
}

systems_capabilities_resolve_profile() {
  [ -n "${SYSTEMS_CAPABILITIES_PROFILE:-}" ] && return 0
  if [ -f "$(systems_capabilities_profile_file)" ] && \
    grep -q '"profile":"managed-vps"' "$(systems_capabilities_profile_file)" 2>/dev/null; then
    SYSTEMS_CAPABILITIES_PROFILE="managed-vps"
  fi
}

systems_capabilities_profile_content() {
  local log="$SITE_PATH/wp-content/debug.log" roots_json logrotate timer_dropin grants_json logs_json
  roots_json="$(systems_capabilities_workspace_roots | python3 -c 'import json,sys; print(json.dumps([line.rstrip("\n") for line in sys.stdin if line.strip()]))')"
  logs_json="$(systems_capabilities_declared_log_paths | python3 -c 'import json,sys; print(json.dumps([line.rstrip("\n") for line in sys.stdin if line.strip()]))')"
  logrotate="$(systems_capabilities_logrotate_file)"
  timer_dropin="$(systems_capabilities_logrotate_timer_file)"
  grants_json="$(systems_capabilities_declared_grants_json)"
  python3 -c 'import json,sys; print(json.dumps({"profile":"managed-vps","debug_log":sys.argv[1],"log_paths":json.loads(sys.argv[2]),"workspace_roots":json.loads(sys.argv[3]),"logrotate":{"config":sys.argv[4],"timer":"logrotate.timer","timer_dropin":sys.argv[5],"schedule":"*:0/5"},"grants":json.loads(sys.argv[6])}, separators=(",",":")))' "$log" "$logs_json" "$roots_json" "$logrotate" "$timer_dropin" "$grants_json"
}

systems_capabilities_declared_log_paths() {
  printf '%s\n' "$SITE_PATH/wp-content/debug.log" "$(systems_capabilities_sampler_log)"
  declare -F source_policy_log_paths >/dev/null 2>&1 && source_policy_log_paths || true
}

# /etc/sudoers.d is not readable by the agent user (#624), but this profile
# file is — it is written 0640 root:$SERVICE_USER. Mirroring the grants this
# harness declared for the host into it, by name and full policy line, lets an
# agent discover what it is allowed to run before trying it, without changing
# what it is allowed to run. Read-only metadata: this grants nothing that
# lib/grants.sh did not already install.
systems_capabilities_declared_grants_json() {
  local dir="${GRANTS_SUDOERS_DIR:-/etc/sudoers.d}" file name
  if [ ! -d "$dir" ] || [ ! -r "$dir" ]; then
    printf '[]'
    return 0
  fi
  {
    for file in "$dir"/*; do
      [ -f "$file" ] && [ -r "$file" ] || continue
      name="$(basename "$file")"
      case "$name" in
        wp-coding-agents-*) ;;
        *) continue ;;
      esac
      printf '%s\t%s\n' "$name" "$(cat "$file")"
    done
  } | python3 -c '
import json, sys
grants = []
for line in sys.stdin:
    line = line.rstrip("\n")
    if not line:
        continue
    name, _, policy = line.partition("\t")
    grants.append({"name": name, "policy": policy})
print(json.dumps(grants, separators=(",", ":")))
'
}

systems_capabilities_logrotate_content() {
  cat <<EOF
$SITE_PATH/wp-content/debug.log {
    daily
    maxsize 100M
    rotate 7
    compress
    missingok
    notifempty
    copytruncate
    su www-data www-data
    create 0640 www-data www-data
}
EOF
}

systems_capabilities_service_group() {
  if [ -n "${SERVICE_GROUP:-}" ]; then
    printf '%s' "$SERVICE_GROUP"
  elif id -gn "$SERVICE_USER" 2>/dev/null; then
    :
  else
    printf '%s' "$SERVICE_USER"
  fi
}

systems_capabilities_declared_php_fpm_log_paths() {
  local declared config path
  declare -F source_policy_log_paths >/dev/null 2>&1 || return 0
  declared="$(source_policy_log_paths | awk '!seen[$0]++')"
  for config in "$SYSTEMS_CAPABILITIES_LOGROTATE_DIR"/php*-fpm; do
    [ -f "$config" ] && [ ! -L "$config" ] || continue
    while IFS= read -r path; do
      [ -n "$path" ] || continue
      printf '%s\n' "$declared" | grep -F -x -- "$path" >/dev/null || continue
      [ -f "$path" ] && [ ! -L "$path" ] || continue
      printf '%s\n' "$path"
    done < <(awk '/^[[:space:]]*[^[:space:]]+[[:space:]]*\{[[:space:]]*$/ { print $1 }' "$config")
  done | awk '!seen[$0]++'
}

systems_capabilities_repair_log_permissions() {
  local path candidate group
  group="$(systems_capabilities_service_group)"
  declare -F source_policy_log_paths >/dev/null 2>&1 || return 0
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    [ -f "$path" ] && [ ! -L "$path" ] || continue
    for candidate in "$path" "$path".*; do
      [ -f "$candidate" ] && [ ! -L "$candidate" ] || continue
      chown "root:$group" "$candidate"
      chmod 0640 "$candidate"
    done
  done < <(systems_capabilities_declared_php_fpm_log_paths)
}

systems_capabilities_repair_php_fpm_logrotate() {
  local paths group
  declare -F source_policy_log_paths >/dev/null 2>&1 || return 0
  paths="$(source_policy_log_paths | awk '!seen[$0]++' | while IFS= read -r path; do [ -f "$path" ] && [ ! -L "$path" ] && printf '%s\n' "$path" || true; done)"
  [ -n "$paths" ] || return 0
  group="$(systems_capabilities_service_group)"
  python3 - "$SYSTEMS_CAPABILITIES_LOGROTATE_DIR" "$paths" "$group" <<'PY'
import pathlib
import re
import sys

directory = pathlib.Path(sys.argv[1])
paths = {line for line in sys.argv[2].splitlines() if line}
group = sys.argv[3]
if not directory.is_dir():
    raise SystemExit(0)

for config in directory.glob("php*-fpm"):
    if not config.is_file() or config.is_symlink():
        continue
    original = config.read_text()
    lines = original.splitlines(keepends=True)
    changed = False
    index = 0
    while index < len(lines):
        match = re.match(r"^\s*(\S+)\s*\{\s*$", lines[index])
        if not match or match.group(1) not in paths:
            index += 1
            continue
        end = index + 1
        depth = 1
        while end < len(lines) and depth:
            depth += lines[end].count("{") - lines[end].count("}")
            end += 1
        block = lines[index:end]
        saw_su = saw_create = False
        for offset, line in enumerate(block):
            if re.match(r"^\s*su\s+", line):
                block[offset] = "    su root root\n"
                saw_su = changed = True
            elif re.match(r"^\s*create\s+", line):
                block[offset] = f"    create 0640 root {group}\n"
                saw_create = changed = True
        insert_at = next((i for i, line in enumerate(block) if re.match(r"^\s*(postrotate|endscript)\b", line)), len(block) - 1)
        if not saw_su:
            block.insert(insert_at, "    su root root\n")
            insert_at += 1
            changed = True
        if not saw_create:
            block.insert(insert_at, f"    create 0640 root {group}\n")
            changed = True
        lines[index:end] = block
        index = index + len(block)
    final = "".join(lines)
    if changed and final != original:
        config.write_text(final)
PY
}

systems_capabilities_journald_content() {
  cat <<'EOF'
[Journal]
SystemMaxUse=1G
EOF
}

systems_capabilities_logrotate_timer_content() {
  cat <<'EOF'
[Timer]
OnCalendar=
OnCalendar=*:0/5
AccuracySec=1min
RandomizedDelaySec=0
Persistent=true
EOF
}

systems_capabilities_sampler_service_content() {
  cat <<EOF
[Unit]
Description=Sample host and per-service cgroup v2 resources

[Service]
Type=oneshot
ExecStart=/usr/bin/python3 "$(systems_capabilities_sampler_script)" --log $(systems_capabilities_sampler_log) --state %t/$SYSTEMS_CAPABILITIES_SAMPLER_UNIT/previous.json
RuntimeDirectory=$SYSTEMS_CAPABILITIES_SAMPLER_UNIT
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
LogsDirectory=$SYSTEMS_CAPABILITIES_SAMPLER_UNIT
LogsDirectoryMode=0750
UMask=0027
NoNewPrivileges=yes
ProtectSystem=strict
ProtectControlGroups=yes
TimeoutStartSec=30s
EOF
}

systems_capabilities_sampler_timer_content() {
  cat <<EOF
[Unit]
Description=Sample managed VPS resources every minute

[Timer]
OnCalendar=minutely
AccuracySec=1s
Unit=$SYSTEMS_CAPABILITIES_SAMPLER_UNIT.service

[Install]
WantedBy=timers.target
EOF
}

systems_capabilities_sampler_logrotate_content() {
  cat <<EOF
$(systems_capabilities_sampler_log) {
    daily
    maxsize 100M
    rotate 7
    maxage 7
    compress
    delaycompress
    missingok
    notifempty
    nocopytruncate
    su root root
    create 0640 root root
}
EOF
}

systems_capabilities_sampler_write() {
  systems_capabilities_write_exact "$(systems_capabilities_sampler_script)" "$(< "$SCRIPT_DIR/scripts/resource-sampler.py")" 0644
  systems_capabilities_write_exact "$(systems_capabilities_sampler_unit_file service)" "$(systems_capabilities_sampler_service_content)" 0644
  systems_capabilities_write_exact "$(systems_capabilities_sampler_unit_file timer)" "$(systems_capabilities_sampler_timer_content)" 0644
  systems_capabilities_write_exact "$(systems_capabilities_sampler_logrotate_file)" "$(systems_capabilities_sampler_logrotate_content)" 0644
}

systems_capabilities_sampler_drift() {
  local timer="$SYSTEMS_CAPABILITIES_SAMPLER_UNIT.timer"
  systems_capabilities_drift "$(systems_capabilities_sampler_script)" "$(< "$SCRIPT_DIR/scripts/resource-sampler.py")" 0644 || printf '%s\n' sampler_script
  systems_capabilities_drift "$(systems_capabilities_sampler_unit_file service)" "$(systems_capabilities_sampler_service_content)" 0644 || printf '%s\n' sampler_service
  systems_capabilities_drift "$(systems_capabilities_sampler_unit_file timer)" "$(systems_capabilities_sampler_timer_content)" 0644 || printf '%s\n' sampler_timer
  systems_capabilities_drift "$(systems_capabilities_sampler_logrotate_file)" "$(systems_capabilities_sampler_logrotate_content)" 0644 || printf '%s\n' sampler_logrotate
  systemctl is-enabled --quiet "$timer" >/dev/null 2>&1 || printf '%s\n' sampler_timer_not_enabled
  systemctl is-active --quiet "$timer" >/dev/null 2>&1 || printf '%s\n' sampler_timer_not_active
}

systems_capabilities_cleanup_retired_process_probe() {
  local paths=("$SYSTEMS_CAPABILITIES_LIB_DIR/dmc-process-inspect" "$SYSTEMS_CAPABILITIES_LIB_DIR/process-inspect" "$(systems_capabilities_retired_sudoers_file)" "$SYSTEMS_CAPABILITIES_SUDOERS_DIR/wp-coding-agents-process-inspect-$(systems_capabilities_profile_key)") path
  for path in "${paths[@]}"; do
    [ -e "$path" ] || continue
    if [ "${DRY_RUN:-false}" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} rm -f $path"
    else
      rm -f "$path"
    fi
  done
}

systems_capabilities_write_exact() {
  local file="$1" content="$2" mode="$3" group="${4:-root}"
  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would install managed systems capability artifact: $file"
    return 0
  fi
  mkdir -p "$(dirname "$file")"
  if [ ! -f "$file" ] || ! cmp -s <(printf '%s' "$content") "$file"; then
    printf '%s' "$content" > "$file"
  fi
  chown "root:$group" "$file"
  chmod "$mode" "$file"
}

# WP Codebox's native MariaDB provider needs mariadbd, mariadb-install-db,
# mariadb, prlimit, truncate, mkfs.ext4, fuse2fs, fusermount3. Everything but
# fuse2fs already ships from mariadb-server or the base OS
# (install_system_deps installs mariadb-server; Codebox finds mariadbd and
# mkfs.ext4 in /sbin itself even though that is not on the agent's PATH).
# fuse2fs is the one gap: Debian/Ubuntu split it into its own package rather
# than bundling it with e2fsprogs' other tools.
SYSTEMS_CAPABILITIES_NATIVE_PACKAGES="${SYSTEMS_CAPABILITIES_NATIVE_PACKAGES:-fuse2fs}"

systems_capabilities_install_native_packages() {
  systems_capabilities_enabled || return 0
  [ "$LOCAL_MODE" = false ] || return 0
  command -v dpkg >/dev/null 2>&1 || return 0

  local missing=() pkg
  for pkg in $SYSTEMS_CAPABILITIES_NATIVE_PACKAGES; do
    dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
  done
  [ "${#missing[@]}" -gt 0 ] || return 0

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would install Codebox native provider packages: ${missing[*]}"
    return 0
  fi
  if [ "${SYSTEMS_CAPABILITIES_EUID:-${EUID:-$(id -u)}}" -ne 0 ]; then
    warn "Codebox native provider packages require root to install: ${missing[*]}"
    return 0
  fi

  log "Installing Codebox native provider packages: ${missing[*]}"
  if apt install -y "${missing[@]}"; then
    UPDATED_ITEMS+=("Codebox native provider packages installed: ${missing[*]}")
  else
    warn "Could not install Codebox native provider packages: ${missing[*]}"
  fi
  return 0
}

# Privilege grants are installed through lib/grants.sh — the validate-then-move
# implementation that used to live here, extracted once a second component
# needed it and wrote a weaker copy instead of finding this one.

# Homeboy deploys WordPress plugins and themes into versioned release
# directories behind an atomic symlink flip, so requests already in flight
# finish on the release they started with. Homeboy only selects that layout
# when every PHP-FPM pool runs with opcache.revalidate_path=1; with the PHP
# default (0) opcache keys bytecode by the unresolved symlink path and would
# keep serving the old release. When the precondition fails, Homeboy falls back
# to an in-place directory exchange, and an in-flight request can load an old
# file whose dependency the new release deleted (a production fatal). The
# managed host owns FPM configuration, so it owns this setting.
systems_capabilities_php_fpm_conf_dirs() {
  local dir
  for dir in "$SYSTEMS_CAPABILITIES_PHP_ETC_DIR"/*/fpm/conf.d; do
    [ -d "$dir" ] && [ ! -L "$dir" ] || continue
    printf '%s\n' "$dir"
  done
}
systems_capabilities_php_fpm_opcache_file() { printf '%s/99-wp-coding-agents-opcache.ini' "$1"; }
systems_capabilities_php_fpm_opcache_content() {
  printf '; Managed by wp-coding-agents (managed-vps systems capability profile).\n; Lets Homeboy publish plugin/theme releases by atomic symlink flip.\nopcache.revalidate_path=1'
}
# /etc/php/<version>/fpm/conf.d -> <version>
systems_capabilities_php_fpm_version() { basename "$(dirname "$(dirname "$1")")"; }

systems_capabilities_apply_php_fpm_opcache() {
  local dir file content version
  local -a reload=()
  content="$(systems_capabilities_php_fpm_opcache_content)"
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    file="$(systems_capabilities_php_fpm_opcache_file "$dir")"
    if [ "$DRY_RUN" != true ] && ! systems_capabilities_drift "$file" "$content" 0644; then
      reload+=("$(systems_capabilities_php_fpm_version "$dir")")
    fi
    systems_capabilities_write_exact "$file" "$content" 0644
  done < <(systems_capabilities_php_fpm_conf_dirs)
  for version in "${reload[@]}"; do
    # Reload, not restart: FPM finishes in-flight requests on the old workers.
    systemctl reload "php${version}-fpm" || warn "Could not reload php${version}-fpm; opcache.revalidate_path applies after its next restart"
  done
}

systems_capabilities_drift() {
  local file="$1" content="$2" mode="${3#0}" group="${4:-root}"
  [ -f "$file" ] && [ "$(cat "$file")" = "$content" ] && \
    [ "$(file_owner "$file" 2>/dev/null || true):$(file_group "$file" 2>/dev/null || true):$(file_mode "$file" 2>/dev/null || true)" = "root:$group:$mode" ]
}

systems_capabilities_report_root_repair() {
  printf '{"status":"root_repair_required","profile":"managed-vps","repair_command":"sudo ./upgrade.sh --systems-capabilities managed-vps --wp-path %s"}\n' "$SITE_PATH"
}

systems_capabilities_status() {
  local profile logrotate logrotate_timer journal
  profile="$(systems_capabilities_profile_file)"
  logrotate="$(systems_capabilities_logrotate_file)"
  logrotate_timer="$(systems_capabilities_logrotate_timer_file)"
  journal="$SYSTEMS_CAPABILITIES_JOURNALD_FILE"
  local missing=()
  systems_capabilities_drift "$profile" "$(systems_capabilities_profile_content)" 0640 "$(systems_capabilities_service_group)" || missing+=(profile)
  systems_capabilities_drift "$logrotate" "$(systems_capabilities_logrotate_content)" 0644 || missing+=(logrotate)
  systems_capabilities_drift "$logrotate_timer" "$(systems_capabilities_logrotate_timer_content)" 0644 || missing+=(logrotate_timer)
  systems_capabilities_drift "$journal" "$(systems_capabilities_journald_content)" 0644 || missing+=(journald)
  local artifact fpm_dir
  while IFS= read -r artifact; do
    missing+=("$artifact")
  done < <(systems_capabilities_sampler_drift)
  while IFS= read -r fpm_dir; do
    [ -n "$fpm_dir" ] || continue
    systems_capabilities_drift "$(systems_capabilities_php_fpm_opcache_file "$fpm_dir")" "$(systems_capabilities_php_fpm_opcache_content)" 0644 || missing+=("php_fpm_opcache_$(systems_capabilities_php_fpm_version "$fpm_dir")")
  done < <(systems_capabilities_php_fpm_conf_dirs)
  if [ ${#missing[@]} -eq 0 ]; then
    printf '{"status":"healthy","profile":"managed-vps"}\n'
  else
    printf '{"status":"drift","profile":"managed-vps","missing_or_drifted":['
    printf '"%s",' "${missing[@]}" | sed 's/,$//'
    printf ']}\n'
    return 1
  fi
}

systems_capabilities_apply() {
  systems_capabilities_validate_profile
  [ "$LOCAL_MODE" = false ] || return 0
  systems_capabilities_enabled || return 0
  systems_capabilities_cleanup_retired_process_probe
  systems_capabilities_install_native_packages
  codebox_database_apply
  composer_provision_apply
  if [ "$DRY_RUN" = true ]; then
    log "Dry-run: provisioning managed VPS systems capabilities..."
    systems_capabilities_write_exact "$(systems_capabilities_profile_file)" "$(systems_capabilities_profile_content)" 0640 "$(systems_capabilities_service_group)"
    systems_capabilities_write_exact "$SYSTEMS_CAPABILITIES_JOURNALD_FILE" "$(systems_capabilities_journald_content)" 0644
    systems_capabilities_write_exact "$(systems_capabilities_logrotate_file)" "$(systems_capabilities_logrotate_content)" 0644
    systems_capabilities_write_exact "$(systems_capabilities_logrotate_timer_file)" "$(systems_capabilities_logrotate_timer_content)" 0644
    systems_capabilities_write_exact "$SYSTEMS_CAPABILITIES_BIN_DIR/wp-coding-agents-systems-capabilities" "$(cat "$SCRIPT_DIR/scripts/systems-capabilities-status.py")" 0755
    systems_capabilities_sampler_write
    systems_capabilities_apply_php_fpm_opcache
    return 0
  fi
  if [ "${SYSTEMS_CAPABILITIES_EUID:-${EUID:-$(id -u)}}" -ne 0 ]; then
    systems_capabilities_report_root_repair
    return 0
  fi
  log "Provisioning managed VPS systems capabilities..."
  local journald_changed=false logrotate_timer_changed=false sampler_timer_changed=false sampler_service_changed=false
  local sampler_timer="$SYSTEMS_CAPABILITIES_SAMPLER_UNIT.timer"
  systems_capabilities_drift "$(systems_capabilities_sampler_unit_file timer)" "$(systems_capabilities_sampler_timer_content)" 0644 || sampler_timer_changed=true
  systems_capabilities_drift "$(systems_capabilities_sampler_unit_file service)" "$(systems_capabilities_sampler_service_content)" 0644 || sampler_service_changed=true
  systems_capabilities_drift "$SYSTEMS_CAPABILITIES_JOURNALD_FILE" "$(systems_capabilities_journald_content)" 0644 || journald_changed=true
  systems_capabilities_drift "$(systems_capabilities_logrotate_timer_file)" "$(systems_capabilities_logrotate_timer_content)" 0644 || logrotate_timer_changed=true
  systems_capabilities_write_exact "$(systems_capabilities_profile_file)" "$(systems_capabilities_profile_content)" 0640 "$(systems_capabilities_service_group)"
  systems_capabilities_repair_log_permissions
  systems_capabilities_repair_php_fpm_logrotate
  systems_capabilities_write_exact "$SYSTEMS_CAPABILITIES_JOURNALD_FILE" "$(systems_capabilities_journald_content)" 0644
  systems_capabilities_write_exact "$(systems_capabilities_logrotate_file)" "$(systems_capabilities_logrotate_content)" 0644
  systems_capabilities_write_exact "$(systems_capabilities_logrotate_timer_file)" "$(systems_capabilities_logrotate_timer_content)" 0644
  systems_capabilities_write_exact "$SYSTEMS_CAPABILITIES_BIN_DIR/wp-coding-agents-systems-capabilities" "$(cat "$SCRIPT_DIR/scripts/systems-capabilities-status.py")" 0755
  systems_capabilities_sampler_write
  systems_capabilities_apply_php_fpm_opcache
  if [ "$journald_changed" = true ]; then
    systemctl restart systemd-journald
  fi
  if [ "$logrotate_timer_changed" = true ] || [ "$sampler_timer_changed" = true ] || [ "$sampler_service_changed" = true ]; then
    systemctl daemon-reload
  fi
  systemctl enable --now logrotate.timer
  if [ "$logrotate_timer_changed" = true ]; then
    systemctl restart logrotate.timer
  fi
  systemctl enable --now "$sampler_timer"
  if [ "$sampler_timer_changed" = true ]; then
    systemctl restart "$sampler_timer"
  fi
  systems_capabilities_status
}
