#!/bin/bash
# Supervised Homeboy daemon (systemd, managed non-root installs).
#
# Without this unit the daemon is spawned on demand by whichever Homeboy
# command first needs it. On a VPS that is almost always an agent shell inside
# the chat bridge's systemd unit, so the daemon lives in the bridge's cgroup
# and dies, with any in-flight cook, on every bridge restart, upgrade, or
# migration (#659).
#
# The unit runs `homeboy daemon serve` in its own cgroup. Homeboy's exclusive
# daemon-owner lock keeps it the single owner: commands find the live daemon
# instead of spawning one, and if some other launcher holds the lock (an older
# on-demand daemon, or one started during a Homeboy self-upgrade), the unit
# retries until that daemon exits and then takes ownership. Installs converge
# into the unit rather than racing it.

homeboy_daemon_unit_name() { echo "homeboy-daemon.service"; }
homeboy_daemon_jobs_unit_name() { echo "homeboy-daemon-jobs.service"; }
homeboy_daemon_systemd_dir() { printf '%s' "${HOMEBOY_DAEMON_SYSTEMD_DIR:-/etc/systemd/system}"; }
homeboy_daemon_unit_path() { printf '%s/%s' "$(homeboy_daemon_systemd_dir)" "$(homeboy_daemon_unit_name)"; }
homeboy_daemon_jobs_unit_path() { printf '%s/%s' "$(homeboy_daemon_systemd_dir)" "$(homeboy_daemon_jobs_unit_name)"; }

# The unit only applies where wp-coding-agents owns a service-owned Homeboy
# binary under systemd: managed VPS installs, not local or external-WordPress
# installs, and only once that binary exists.
homeboy_daemon_service_applicable() {
  [ "${LOCAL_MODE:-false}" = true ] && return 1
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] && return 1
  homeboy_uses_service_owned_bin || return 1
  [ -x "$(homeboy_service_bin)" ] || return 1
}

homeboy_daemon_render_systemd_jobs_service() {
  local resource_policy
  resource_policy="${1-$(agent_systemd_resource_policy)}" || return $?
  cat <<EOF
[Unit]
Description=Homeboy daemon job cgroups (wp-coding-agents)

[Service]
$resource_policy
Type=exec
User=$SERVICE_USER
ExecStart=/bin/sleep infinity
Restart=always
Delegate=yes
DelegateSubgroup=holder

[Install]
WantedBy=multi-user.target
EOF
}

homeboy_daemon_render_systemd_service() {
  local resource_policy jobs_unit
  resource_policy="${1-$(agent_systemd_resource_policy)}" || return $?
  jobs_unit="$(homeboy_daemon_jobs_unit_name)"
  local bin sender sender_env sender_dir path
  bin="$(homeboy_service_bin)"
  sender=""
  sender_env=""
  sender_dir=""
  if declare -F bridge_session_sender_command >/dev/null 2>&1; then
    sender="$(bridge_session_sender_command)"
    if [ -n "$sender" ]; then
      sender_dir="$(dirname "${sender%% *}")"
      declare -F bridge_session_sender_env >/dev/null 2>&1 && sender_env="$(bridge_session_sender_env)"
    fi
  fi
  path="$(_service_path_value "$(dirname "$bin")" "$sender_dir" "$(_resolve_node_bin_dir "${sender%% *}")")"
# HOME, PATH, and the session sender can all carry whitespace (operator-set
# paths, or a sender command like "<roadie> send"), so systemd's quoting wraps
# them; assignments that cannot contain whitespace stay simple. The sender's
# own extra Environment= lines arrive pre-formatted from the bridge.
  cat <<EOF
[Unit]
Description=Homeboy daemon (wp-coding-agents)
After=network-online.target $jobs_unit
Wants=network-online.target $jobs_unit
# Keep retrying while another launcher still owns the daemon lock.
StartLimitIntervalSec=0

[Service]
$resource_policy
Type=simple
User=$SERVICE_USER
WorkingDirectory=$SERVICE_HOME
Environment=$(systemd_quote "HOME=$SERVICE_HOME")$(homeboy_data_dir_systemd_env)
Environment=$(systemd_quote "PATH=$path")
Environment=HOMEBOY_JOB_CGROUP_UNIT=$jobs_unit
${sender:+Environment=$(systemd_quote "HOMEBOY_SESSION_SEND_COMMAND=$sender")
}${sender_env:+$sender_env
}
ExecStart=$bin daemon serve
Restart=always
RestartSec=10
# Workloads outlive a daemon restart and the successor re-adopts them.
KillMode=process
TimeoutStopSec=60

[Install]
WantedBy=multi-user.target
EOF
}

# Run Homeboy as the service user and print `homeboy daemon status` JSON.
_homeboy_daemon_status_json() {
  local bin output status=0
  bin="$(homeboy_service_bin)"
  output="$(mktemp)"
  if [ "$(id -u)" -eq 0 ]; then
    sudo -n -H -u "$SERVICE_USER" env HOME="$SERVICE_HOME" "$bin" daemon status --output "$output" >/dev/null 2>&1 || status=$?
    # The service user writes the file; root reads it back.
  else
    HOME="$SERVICE_HOME" "$bin" daemon status --output "$output" >/dev/null 2>&1 || status=$?
  fi
  if [ -s "$output" ]; then
    cat "$output"
  fi
  rm -f "$output"
  return "$status"
}

# Field from daemon status: active-jobs count, or running/fresh flags.
_homeboy_daemon_status_field() {
  local field="$1"
  _homeboy_daemon_status_json 2>/dev/null | python3 -c '
import json, sys
field = sys.argv[1]
try:
    data = json.load(sys.stdin).get("data", {})
except Exception:
    print("unknown"); sys.exit(0)
if field == "active_jobs":
    jobs = data.get("active_jobs")
    print(len(jobs) if isinstance(jobs, list) else "unknown")
elif field == "pid":
    print((data.get("daemon") or {}).get("pid") or "")
else:
    value = data.get(field)
    print("unknown" if value is None else str(value).lower())
' "$field"
}

# Check for in-flight work before migrating the data store or stopping an
# unsupervised daemon. Unknown status is treated as busy.
homeboy_daemon_idle() {
  [ "$(_homeboy_daemon_status_field active_jobs)" = 0 ]
}

# True when the systemd unit's main process is the daemon that owns the lease.
_homeboy_daemon_owned_by_unit() {
  local unit_pid daemon_pid
  unit_pid="$(systemctl show -p MainPID --value "$(homeboy_daemon_unit_name)" 2>/dev/null || true)"
  daemon_pid="$(_homeboy_daemon_status_field pid)"
  [ -n "$unit_pid" ] && [ "$unit_pid" != 0 ] && [ "$unit_pid" = "$daemon_pid" ]
}

_homeboy_daemon_as_service_user() {
  local bin
  bin="$(homeboy_service_bin)"
  if [ "$(id -u)" -eq 0 ]; then
    sudo -n -H -u "$SERVICE_USER" env HOME="$SERVICE_HOME" "$bin" "$@"
  else
    HOME="$SERVICE_HOME" "$bin" "$@"
  fi
}

# Hand an idle daemon started outside the unit over to the unit. A busy one is
# left alone: the unit keeps retrying and takes over when that daemon exits.
homeboy_daemon_adopt_unsupervised() {
  _homeboy_daemon_owned_by_unit && return 0
  [ "$(_homeboy_daemon_status_field running)" = true ] || return 0
  if homeboy_daemon_idle; then
    log "  Homeboy daemon: stopping idle unsupervised daemon so homeboy-daemon.service owns it"
    _homeboy_daemon_as_service_user daemon stop >/dev/null 2>&1 \
      || warn "  Homeboy daemon: could not stop the unsupervised daemon; homeboy-daemon.service will take over when it exits"
  else
    warn "  Homeboy daemon: an unsupervised daemon has jobs in flight; homeboy-daemon.service will take over when it exits"
  fi
}

# Restart onto the new binary so the successor can re-adopt in-flight work.
homeboy_daemon_converge_binary() {
  _homeboy_daemon_owned_by_unit || return 0
  [ "$(_homeboy_daemon_status_field fresh)" = false ] || return 0
  log "  Homeboy daemon: restarting onto the installed binary"
  systemctl restart "$(homeboy_daemon_unit_name)"
}

# Move Homeboy's data root from the service user's home onto HOMEBOY_DATA_DIR
# before any unit renders it (#710). The legacy path is left as a symlink so
# processes that did not inherit the variable resolve the same store. When the
# move cannot run safely, HOMEBOY_DATA_DIR is cleared for this run so no unit
# is pointed at an empty store; the next upgrade retries.
_homeboy_data_dir_is_root() { [ "${EUID:-$(id -u)}" -eq 0 ]; }

homeboy_data_dir_migrate() {
  [ -n "${HOMEBOY_DATA_DIR:-}" ] || return 0
  local legacy="${SERVICE_HOME:-}/.local/share/homeboy" target="$HOMEBOY_DATA_DIR" unit
  unit="$(homeboy_daemon_unit_name)"

  [ -n "${SERVICE_HOME:-}" ] || return 0
  if [ -L "$legacy" ] || [ ! -e "$legacy" ]; then
    return 0
  fi
  if [ -e "$target" ] && [ -n "$(ls -A "$target" 2>/dev/null)" ]; then
    warn "  Homeboy data: both $legacy and $target exist; leaving Homeboy on $legacy"
    HOMEBOY_DATA_DIR=""
    return 0
  fi
  if [ "${DRY_RUN:-false}" = true ]; then
    log "  Homeboy data: would move $legacy to $target"
    HOMEBOY_DATA_DIR=""
    return 0
  fi
  if ! _homeboy_data_dir_is_root; then
    warn "  Homeboy data: moving $legacy to $target requires root; deferred"
    HOMEBOY_DATA_DIR=""
    return 0
  fi
  if [ "$(_homeboy_daemon_status_field running)" = true ] && ! homeboy_daemon_idle; then
    warn "  Homeboy data: daemon has jobs in flight; moving $legacy to $target deferred"
    HOMEBOY_DATA_DIR=""
    return 0
  fi

  systemctl stop "$unit" >/dev/null 2>&1 || true
  if [ -e "$legacy/homeboy.sqlite" ] && fuser "$legacy/homeboy.sqlite" >/dev/null 2>&1; then
    warn "  Homeboy data: $legacy/homeboy.sqlite is still open; move deferred"
    HOMEBOY_DATA_DIR=""
    return 0
  fi

  mkdir -p "$target"
  if ! rsync -aHAX "$legacy/" "$target/"; then
    warn "  Homeboy data: copy to $target failed; leaving Homeboy on $legacy"
    HOMEBOY_DATA_DIR=""
    return 0
  fi
  if [ -e "$target/homeboy.sqlite" ] && \
     [ "$(sqlite3 "$target/homeboy.sqlite" 'PRAGMA integrity_check;' 2>/dev/null)" != ok ]; then
    warn "  Homeboy data: copied store failed integrity_check; leaving Homeboy on $legacy"
    HOMEBOY_DATA_DIR=""
    return 0
  fi
  chown -R "$SERVICE_USER:$(id -gn "$SERVICE_USER" 2>/dev/null || echo "$SERVICE_USER")" "$target" 2>/dev/null || true
  rm -rf "$legacy"
  ln -s "$target" "$legacy"
  chown -h "$SERVICE_USER" "$legacy" 2>/dev/null || true
  log "  Homeboy data: moved $legacy to $target"
}

homeboy_daemon_service_reconcile() {
  homeboy_daemon_service_applicable || return 0
  local unit unit_path jobs_unit jobs_path resource_policy rendered jobs_rendered
  local changed=false new_unit=false new_jobs_unit=false
  unit="$(homeboy_daemon_unit_name)"
  unit_path="$(homeboy_daemon_unit_path)"
  jobs_unit="$(homeboy_daemon_jobs_unit_name)"
  jobs_path="$(homeboy_daemon_jobs_unit_path)"
  # Homeboy resolves the job-tree unit as a sibling of the daemon's cgroup.
  resource_policy="$(agent_systemd_resource_policy)" || return $?
  rendered="$(homeboy_daemon_render_systemd_service "$resource_policy")" || return $?
  jobs_rendered="$(homeboy_daemon_render_systemd_jobs_service "$resource_policy")" || return $?

  if [ -f "$jobs_path" ]; then
    # Reload the definition without restarting the job tree. Delegate= and
    # DelegateSubgroup= changes take effect on its next natural start.
    _smart_update_systemd_unit "$jobs_path" "$jobs_rendered" "$jobs_unit" \
      "$jobs_unit left running to preserve jobs; startup settings apply on its next start" || return $?
  else
    write_file "$jobs_path" "$jobs_rendered" || return $?
    new_jobs_unit=true
  fi

  if [ -f "$unit_path" ]; then
    cmp -s <(printf '%s\n' "$rendered") "$unit_path" || changed=true
    _smart_update_systemd_unit "$unit_path" "$rendered" "$unit" || return $?
  else
    write_file "$unit_path" "$rendered" || return $?
    new_unit=true
  fi

  [ "${DRY_RUN:-false}" = true ] && return 0
  if [ "$new_jobs_unit" = true ] || [ "$new_unit" = true ]; then
    systemctl daemon-reload || return $?
  fi
  # Starting an already-active unit is a no-op and leaves its jobs alone.
  systemctl enable --now "$jobs_unit" || return $?
  if [ "$new_unit" = true ]; then
    homeboy_daemon_adopt_unsupervised
    systemctl enable --now "$unit" || return $?
    log "Homeboy daemon: supervised by $unit"
    return 0
  fi

  systemctl enable "$unit" >/dev/null 2>&1 || true
  if ! systemctl is-active --quiet "$unit"; then
    homeboy_daemon_adopt_unsupervised
    systemctl start "$unit"
  elif [ "$changed" = true ]; then
    log "  Homeboy daemon: restarting onto the updated unit"
    systemctl restart "$unit"
  else
    homeboy_daemon_converge_binary
  fi
}

homeboy_daemon_service_verify() {
  homeboy_daemon_service_applicable || return 0
  [ -f "$(homeboy_daemon_unit_path)" ] && [ -f "$(homeboy_daemon_jobs_unit_path)" ]
}
