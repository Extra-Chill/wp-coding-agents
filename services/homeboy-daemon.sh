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
homeboy_daemon_systemd_dir() { printf '%s' "${HOMEBOY_DAEMON_SYSTEMD_DIR:-/etc/systemd/system}"; }
homeboy_daemon_unit_path() { printf '%s/%s' "$(homeboy_daemon_systemd_dir)" "$(homeboy_daemon_unit_name)"; }

# The unit only applies where wp-coding-agents owns a service-owned Homeboy
# binary under systemd: managed VPS installs, not local or external-WordPress
# installs, and only once that binary exists.
homeboy_daemon_service_applicable() {
  [ "${LOCAL_MODE:-false}" = true ] && return 1
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] && return 1
  homeboy_uses_service_owned_bin || return 1
  [ -x "$(homeboy_service_bin)" ] || return 1
}

homeboy_daemon_render_systemd_service() {
  local resource_policy delegated='' daemon_memory memory_low leaf_setup
  resource_policy="$(agent_systemd_resource_policy daemon)" || return $?
  if agent_systemd_supports_delegate_subgroup; then
    daemon_memory="$(agent_systemd_delegated_daemon_memory_policy "${resource_policy##*MemoryHigh=}")" || return $?
    memory_low="${daemon_memory%%$'\n'*}"
    # systemd puts ExecStartPre in .control, even after jobs/ is populated.
    # The memory controller must be enabled at the unit root before writing
    # the leaf's memory.low. This is best effort so a host without usable
    # cgroup v2 still starts Homeboy and gets its fallback delegation probe.
    leaf_setup='IFS=: read -r id controllers path < /proc/self/cgroup && [[ "$id:$controllers:$path" == 0::*/homeboy-daemon.service/.control ]] && cd -- "/sys/fs/cgroup${path%/.control}" && /usr/bin/mkdir -p daemon && echo +memory > cgroup.subtree_control && echo "$1" > daemon/memory.low'
    # Escape systemd's percent specifier before quoting the shell script.
    leaf_setup="${leaf_setup//%/%%}"
    resource_policy="${resource_policy%%$'\n'MemoryHigh=*}"
    delegated="$(cat <<DELEGATED
Delegate=yes
DelegateSubgroup=daemon
OOMPolicy=continue
Environment=HOMEBOY_JOB_CGROUP_UNIT=$(homeboy_daemon_unit_name)
Environment=HOMEBOY_STATUS=1
$daemon_memory
ExecStartPre=-+:/bin/bash -p -c $(systemd_quote "$leaf_setup") -- ${memory_low#MemoryLow=}
DELEGATED
)"
  fi
  local bin bridge_bin='' bridge_dir='' sender_env='' path previous command url token_file
  bin="$(homeboy_service_bin)"
  if declare -F bridge_runtime_bin >/dev/null 2>&1; then
    bridge_bin="$(bridge_runtime_bin)"
    bridge_dir="$(dirname "$bridge_bin")"
  fi
  previous="$(homeboy_daemon_unit_path)"
  if declare -F bridge_session_sender_env >/dev/null 2>&1; then
    sender_env="$(bridge_session_sender_env)"
  fi
  if [ -f "$previous" ]; then
    command="$(grep -E '^Environment="?HOMEBOY_SESSION_SEND_COMMAND=' "$previous" | tail -1 || true)"
    url="$(grep -E '^Environment="?HOMEBOY_SESSION_SEND_URL=' "$previous" | tail -1 || true)"
    token_file="$(grep -E '^Environment="?HOMEBOY_SESSION_SEND_TOKEN_FILE=' "$previous" | tail -1 || true)"
    # Keep explicit senders in the installed unit, not the retired Roadie CLI
    # command or a previously rendered loopback sender with the managed token.
    if [ -n "$command" ] && [ "$command" != "Environment=$(systemd_quote "HOMEBOY_SESSION_SEND_COMMAND=$bridge_bin send")" ]; then
      sender_env="$command"
    elif [ -n "$url" ] && { ! [[ "$url" =~ ^Environment=\"?HOMEBOY_SESSION_SEND_URL=http://127\.0\.0\.1:[0-9]+/roadie/send\"?$ ]] ||
      [ -z "$token_file" ] || ! grep -Fxq -- "$token_file" <<< "$sender_env"; }; then
      sender_env="$url${token_file:+$'\n'$token_file}"
    fi
  fi
  path="$(_service_path_value "$(dirname "$bin")" "$bridge_dir" "$(_resolve_node_bin_dir "$bridge_bin")")"
  cat <<EOF
[Unit]
Description=Homeboy daemon (wp-coding-agents)
After=network-online.target
Wants=network-online.target
# Keep retrying while another launcher still owns the daemon lock.
StartLimitIntervalSec=0

[Service]
$resource_policy
${delegated:+$delegated
}Type=simple
User=$SERVICE_USER
WorkingDirectory=$SERVICE_HOME
Environment=$(systemd_quote "HOME=$SERVICE_HOME")$(homeboy_data_dir_systemd_env)
Environment=$(systemd_quote "PATH=$path")
${sender_env:+$sender_env
}
ExecStart=$bin daemon serve
Restart=always
RestartSec=10
# Intentionally use process despite systemd's warning: Homeboy successors
# re-adopt live Cook workers (homeboy#17975). Stop only the daemon, leaving
# workers and their git/ssh/gate children alive in this cgroup for adoption.
# mixed would still SIGKILL those children on exit/timeout; do not use it.
KillMode=process
# Allow Homeboy's bounded shutdown/drain to finish before killing the main PID.
# Keep SIGKILL enabled so a wedged old daemon cannot block its replacement.
TimeoutStopSec=90

[Install]
WantedBy=multi-user.target
EOF
}

# Run Homeboy as the service user and print `homeboy daemon status` JSON.
_homeboy_daemon_status_json() {
  # Piped status is JSON; don't make the service user write a root-owned
  # tempfile. The same data root as the unit is required for a useful status.
  local output
  output="$(_homeboy_daemon_as_service_user daemon status 2>/dev/null)" || return $?
  printf '%s\n' "$output"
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

# True when no daemon job is in flight, so stopping or restarting the daemon
# cannot interrupt work. Unknown status is treated as busy.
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
    sudo -n -H -u "$SERVICE_USER" env HOME="$SERVICE_HOME" HOMEBOY_DATA_DIR="${HOMEBOY_DATA_DIR:-}" "$bin" "$@"
  else
    HOME="$SERVICE_HOME" HOMEBOY_DATA_DIR="${HOMEBOY_DATA_DIR:-}" "$bin" "$@"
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

# After the Homeboy binary changes, restart the supervised daemon onto it.
# Reconciliation reloads KillMode=process first: live workers survive for the
# successor to re-adopt. Use systemctl, not `homeboy daemon restart`, so only
# the unit launches the replacement (Homeboy's owner lock remains authoritative).
homeboy_daemon_converge_binary() {
  _homeboy_daemon_owned_by_unit || return 0
  [ "$(_homeboy_daemon_status_field fresh)" = false ] || return 0
  log "  Homeboy daemon: restarting onto the installed binary; live workers will be re-adopted"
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
  local unit unit_path rendered changed=false old_jobs_budget new_jobs_budget
  unit="$(homeboy_daemon_unit_name)"
  unit_path="$(homeboy_daemon_unit_path)"

  if [ ! -f "$unit_path" ]; then
    rendered="$(homeboy_daemon_render_systemd_service)" || return $?
    write_file "$unit_path" "$rendered" || return $?
    [ "${DRY_RUN:-false}" = true ] && return 0
    systemctl daemon-reload || return $?
    homeboy_daemon_adopt_unsupervised
    systemctl enable --now "$unit"
    log "Homeboy daemon: supervised by $unit"
    return 0
  fi

  rendered="$(homeboy_daemon_render_systemd_service)" || return $?
  # Legacy workers live directly in the unit root. Restarting preserves them,
  # but while they are there Homeboy's one-shot startup probe cannot enable
  # controllers. Defer the first delegated render until existing work drains.
  if [ "${DRY_RUN:-false}" != true ] &&
     grep -qx 'DelegateSubgroup=daemon' <<< "$rendered" &&
     ! grep -qx 'DelegateSubgroup=daemon' "$unit_path" &&
     systemctl is-active --quiet "$unit" && ! homeboy_daemon_idle; then
    warn "  Homeboy daemon: delegation upgrade deferred while legacy jobs are active or status is unknown; rerun upgrade after they drain"
    return 0
  fi
  # Lowering an existing jobs/memory.max can synchronously reclaim or OOM
  # live jobs when the successor applies it. Wait to apply reductions.
  if [ "${DRY_RUN:-false}" != true ] && grep -qx 'DelegateSubgroup=daemon' "$unit_path"; then
    old_jobs_budget="$(sed -n 's/^Environment=HOMEBOY_RUNNER_RESOURCE_GUARD_RSS_BYTES=//p' "$unit_path")"
    new_jobs_budget="$(sed -n 's/^Environment=HOMEBOY_RUNNER_RESOURCE_GUARD_RSS_BYTES=//p' <<< "$rendered")"
    if [[ "$old_jobs_budget" =~ ^[1-9][0-9]*$ && "$new_jobs_budget" =~ ^[1-9][0-9]*$ ]] &&
       [ "$new_jobs_budget" -lt "$old_jobs_budget" ] && ! homeboy_daemon_idle; then
      warn "  Homeboy daemon: job memory budget reduction deferred while jobs are active or status is unknown; rerun upgrade after they drain"
      return 0
    fi
  fi
  cmp -s <(printf '%s\n' "$rendered") "$unit_path" || changed=true
  _smart_update_systemd_unit "$unit_path" "$rendered" "$unit" || return $?
  [ "${DRY_RUN:-false}" = true ] && return 0
  systemctl enable "$unit" >/dev/null 2>&1 || true
  if ! systemctl is-active --quiet "$unit"; then
    homeboy_daemon_adopt_unsupervised
    systemctl start "$unit"
    return 0
  fi
  if [ "$changed" = true ]; then
    # daemon-reload above applies the safe stop policy before this first restart,
    # including upgrades from the legacy control-group unit with busy workers.
    log "  Homeboy daemon: restarting onto the updated unit; live workers will be re-adopted"
    systemctl restart "$unit"
    return 0
  fi
  homeboy_daemon_converge_binary
}

# Report only the running invocation: an old success cannot mask a fallback
# after restart. No journal access or no startup evidence is not a success.
_homeboy_daemon_delegation_probe_message() {
  local unit="$1" invocation journal
  invocation="$(systemctl show "$unit" --property=InvocationID --value 2>/dev/null)" || return 1
  [[ "$invocation" =~ ^[[:xdigit:]]{32}$ ]] && [ "$invocation" != 00000000000000000000000000000000 ] || return 1
  journal="$(journalctl --no-pager -o cat -u "$unit" "_SYSTEMD_INVOCATION_ID=$invocation" 2>/dev/null)" || return 1
  awk '/^\[daemon\] (Jobs run in kernel-enforced cgroups under |Job cgroups unavailable \()/ { line=$0 }
       END { if (line == "") exit 1; print line }' <<< "$journal"
}

homeboy_daemon_verify_delegation() {
  local unit_path="$1" message name
  name="$(basename "$unit_path")"
  if ! grep -qx 'DelegateSubgroup=daemon' "$unit_path"; then
    if agent_systemd_supports_delegate_subgroup; then
      skip "$name: job cgroup delegation not configured; rerun upgrade after legacy jobs drain"
    else
      skip "$name: job cgroup delegation requires systemd >= 254"
    fi
  elif message="$(_homeboy_daemon_delegation_probe_message "$name")"; then
    case "$message" in
      '[daemon] Jobs run in kernel-enforced cgroups under '*) pass "$name: ${message#*] }" ;;
      *) verification_warning "$name: ${message#*] }" ;;
    esac
  else
    skip "$name: no job cgroup probe result in the current invocation journal"
  fi
}

homeboy_daemon_service_verify() {
  homeboy_daemon_service_applicable || return 0
  [ -f "$(homeboy_daemon_unit_path)" ]
}
