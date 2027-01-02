#!/bin/bash
# Supervised Homeboy daemon unit (#659): rendering, applicability, adoption of
# an unsupervised daemon, and binary convergence that never interrupts work.
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# shellcheck disable=SC1091
source "$ROOT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$ROOT_DIR/bridges/_dispatch.sh"
# shellcheck disable=SC1091
source "$ROOT_DIR/lib/homeboy.sh"
# shellcheck disable=SC1091
source "$ROOT_DIR/services/homeboy-daemon.sh"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
LOGGED=""
log() { LOGGED="$LOGGED$1
"; }
warn() { LOGGED="$LOGGED$1
"; }

unset HOMEBOY_DATA_DIR
SERVICE_USER=wpagent
SERVICE_HOME="$TMP/home"
LOCAL_MODE=false
EXTERNAL_WORDPRESS=false
DRY_RUN=false
TIMESTAMP=test
UPDATED_ITEMS=()
HOMEBOY_DAEMON_SYSTEMD_DIR="$TMP/systemd"
WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN="$TMP/prefix/wp-coding-agents/bin/homeboy"
mkdir -p "$SERVICE_HOME" "$HOMEBOY_DAEMON_SYSTEMD_DIR" "$(dirname "$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN")"

# --- Rendering ---------------------------------------------------------------
# Pin RAM, the slice policy, and PID 1's version independently of the test host.
PROC_ROOT="$TMP/proc"
mkdir -p "$PROC_ROOT"
printf 'MemTotal: 16777216 kB\n' > "$PROC_ROOT/meminfo"
export AGENT_MEMORY_HIGH_PERCENT=40 AGENT_MEMORY_MAX_PERCENT=55 AGENT_DAEMON_MEMORY_HIGH_PERCENT=45
systemctl() {
  case "$1" in show) printf '%s\n' "${FAKE_SYSTEMD_VERSION:-253.9}" ;; *) return 1 ;; esac
}
bridge_load roadie
ROADIE_SYSTEM_PREFIX="$TMP/roadie-prefix"
ROADIE_LOCK_PORT=29988
# Pin node resolution independently of the test host's system PATH.
mkdir -p "$TMP/node-bin" "$TMP/verify"
printf '#!/bin/sh\n' > "$TMP/node-bin/node"
chmod +x "$TMP/node-bin/node"
PATH="$TMP/node-bin:$PATH"
# When systemd-analyze is available (#838), the rendered unit must parse with
# every Environment= assignment intact — no "Invalid environment assignment".
unit_parses_without_assignment_warnings() {
  command -v systemd-analyze >/dev/null 2>&1 || { echo 'SKIP: systemd-analyze not installed'; return 0; }
  local out
  printf '%s\n' "$1" > "$TMP/verify/homeboy-daemon.service"
  out="$(systemd-analyze verify "$TMP/verify/homeboy-daemon.service" 2>&1 || true)"
  case "$out" in
    *'Invalid environment assignment'*|*'Failed to resolve unit specifiers'*|*'Executable name contains special characters'*)
      fail "systemd rejects the rendered directives: $out" ;;
  esac
}
unit="$(homeboy_daemon_render_systemd_service)"
grep -Fqx 'Environment="HOMEBOY_SESSION_SEND_URL=http://127.0.0.1:29988/roadie/send"' <<< "$unit" || fail "unit does not carry the loopback sender"
grep -Fqx 'Environment="HOMEBOY_SESSION_SEND_TOKEN_FILE=/etc/wp-coding-agents/roadie/send-token"' <<< "$unit" || fail "unit does not carry sender authentication"
if grep -q 'HOMEBOY_SESSION_SEND_COMMAND=' <<< "$unit"; then fail "unit still carries the CLI sender"; fi
expected_path="$TMP/prefix/wp-coding-agents/bin:$SERVICE_HOME/.local/bin:$SERVICE_HOME/.local/share/pnpm:$SERVICE_HOME/.bun/bin:$ROADIE_SYSTEM_PREFIX/bin:$TMP/node-bin:/usr/local/bin:/usr/bin:/bin"
grep -Fqx "Environment=\"PATH=$expected_path\"" <<< "$unit" || fail "PATH does not put managed Homeboy first, followed by service tools, sender, node, and system dirs"
roadie_path="$(ROADIE_BIN="$ROADIE_SYSTEM_PREFIX/bin/roadie" _roadie_path_value)"
[ "$roadie_path" = "$expected_path" ] || fail "Roadie and daemon tool PATHs differ"
unit_parses_without_assignment_warnings "$unit"
# Re-render the legacy daemon with the managed command, then with a custom one.
printf 'Environment="HOMEBOY_SESSION_SEND_COMMAND=%s/bin/roadie send"\n' "$ROADIE_SYSTEM_PREFIX" > "$(homeboy_daemon_unit_path)"
unit="$(homeboy_daemon_render_systemd_service)"
grep -q 'HOMEBOY_SESSION_SEND_URL=' <<< "$unit" || fail "upgrade did not install the HTTP sender"
if grep -q 'HOMEBOY_SESSION_SEND_COMMAND=' <<< "$unit"; then fail "upgrade kept the managed CLI sender"; fi
operator_sender='Environment="HOMEBOY_SESSION_SEND_COMMAND=/srv/we ird\"bin\\path send"'
printf '%s\n' "$operator_sender" > "$(homeboy_daemon_unit_path)"
unit="$(homeboy_daemon_render_systemd_service)"
grep -Fqx "$operator_sender" <<< "$unit" || fail "upgrade lost the operator CLI sender"
if grep -q 'HOMEBOY_SESSION_SEND_URL=' <<< "$unit"; then fail "upgrade added HTTP alongside the operator CLI sender"; fi
unit_parses_without_assignment_warnings "$unit"
rm "$(homeboy_daemon_unit_path)"
unset -f bridge_runtime_bin bridge_session_sender_env
unit="$(homeboy_daemon_render_systemd_service)"
if grep -q 'HOMEBOY_SESSION_SEND_' <<< "$unit"; then fail "unit sets a sender without a bridge"; fi
grep -qx "User=wpagent" <<< "$unit" || fail "unit does not run as the service user"
grep -qx "Environment=\"HOME=$SERVICE_HOME\"" <<< "$unit" || fail "unit HOME is not the service home"
grep -qx "ExecStart=$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN daemon serve" <<< "$unit" || fail "unit does not serve the managed binary in the foreground"
grep -qx "Restart=always" <<< "$unit" || fail "unit is not always restarted"
grep -qx "KillMode=process" <<< "$unit" || fail "daemon stop can kill in-flight workers"
grep -qx "TimeoutStopSec=90" <<< "$unit" || fail "daemon stop window does not allow bounded shutdown"
! grep -qx "SendSIGKILL=no" <<< "$unit" || fail "wedged main process can block replacement"
grep -qx "StartLimitIntervalSec=0" <<< "$unit" || fail "unit can give up while another daemon owns the lock"
grep -qx "WantedBy=multi-user.target" <<< "$unit" || fail "unit is not enabled at boot"
case "$unit" in *roadie*|*kimaki*) fail "daemon unit names a chat bridge" ;; esac
grep -q "HOMEBOY_DATA_DIR" <<< "$unit" && fail "unit sets HOMEBOY_DATA_DIR without a workspace root"
unit="$(HOMEBOY_DATA_DIR=/srv/workspace/.homeboy homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"HOMEBOY_DATA_DIR=/srv/workspace/.homeboy\"" <<< "$unit" || fail "unit does not carry the workspace Homeboy data root"
unit="$(AGENT_TMPDIR=/srv/workspace/.tmp homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"TMPDIR=/srv/workspace/.tmp\"" <<< "$unit" || fail "unit does not put agent scratch on the workspace volume"

# --- Delegation and budget split -----------------------------------------------
for version in 253.9 unknown; do
  legacy_unit="$(FAKE_SYSTEMD_VERSION="$version" homeboy_daemon_render_systemd_service)"
  grep -qx 'MemoryHigh=3092376452' <<< "$legacy_unit" || fail "legacy throttle missing on $version"
  grep -Eq '^(Delegate|MemoryLow|ExecStartPre)|^Environment=HOMEBOY_(JOB_CGROUP_UNIT|RUNNER_RESOURCE_GUARD_RSS_BYTES|STATUS)=' <<< "$legacy_unit" && fail "delegation leaked onto $version"
done
unit="$(FAKE_SYSTEMD_VERSION=254 homeboy_daemon_render_systemd_service)"
for line in 'Delegate=yes' 'DelegateSubgroup=daemon' 'KillMode=process' 'OOMPolicy=continue' \
    'Environment=HOMEBOY_JOB_CGROUP_UNIT=homeboy-daemon.service' 'Environment=HOMEBOY_STATUS=1' \
    'MemoryLow=1030792150' 'Environment=HOMEBOY_RUNNER_RESOURCE_GUARD_RSS_BYTES=2061584302'; do
  grep -Fqx "$line" <<< "$unit" || fail "delegated unit missing $line"
done
! grep -Eq '^Memory(High|Max)=' <<< "$unit" || fail "delegated unit throttles or caps daemon and jobs together"
grep -Eq '^ExecStartPre=.*daemon/memory.low.*1030792150$' <<< "$unit" || fail 'daemon leaf has no memory protection'
unit_parses_without_assignment_warnings "$unit"
unit="$(FAKE_SYSTEMD_VERSION=255.4-1 AGENT_DAEMON_MEMORY_HIGH_PERCENT=30 homeboy_daemon_render_systemd_service)"
grep -Fqx 'Environment=HOMEBOY_RUNNER_RESOURCE_GUARD_RSS_BYTES=1374389534' <<< "$unit" || fail 'job cap ignored configured Cook share'

# --- Applicability -------------------------------------------------------------
homeboy_daemon_service_applicable && fail "unit applies before the managed binary exists"
printf '#!/bin/sh\n' > "$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN"
chmod +x "$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN"
homeboy_daemon_service_applicable || fail "unit does not apply to a managed VPS install"
LOCAL_MODE=true homeboy_daemon_service_applicable && fail "unit applies to a local install"
EXTERNAL_WORDPRESS=true homeboy_daemon_service_applicable && fail "unit applies to external WordPress"
SERVICE_USER=root homeboy_daemon_service_applicable && fail "unit applies without a service-owned binary"

# --- Fakes: systemctl and daemon status ----------------------------------------
unset -f systemctl
# The fake daemon is described by FAKE_RUNNING, FAKE_FRESH, FAKE_JOBS, and
# FAKE_DAEMON_PID; the unit by FAKE_UNIT_ACTIVE and FAKE_UNIT_PID.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/systemctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
case "$1" in
  show)
    case "$*" in
      *Version*) printf '%s\n' "${FAKE_SYSTEMD_VERSION:-253.9}" ;;
      *InvocationID*) printf '%s\n' "${FAKE_INVOCATION:-}" ;;
      *MainPID*) printf '%s\n' "${FAKE_UNIT_PID:-0}" ;;
      *ActiveState*) printf 'active\n' ;;
      *) printf '\n' ;;
    esac ;;
  daemon-reload) [ "${FAKE_RELOAD_FAILS:-false}" != true ] ;;
  is-active) [ "${FAKE_UNIT_ACTIVE:-false}" = true ] ;;
  is-enabled) printf 'enabled\n' ;;
  *) exit 0 ;;
esac
SH
chmod +x "$TMP/bin/systemctl"
PATH="$TMP/bin:$PATH"
export PATH SYSTEMCTL_LOG="$TMP/systemctl.log"

_homeboy_daemon_status_json() {
  python3 - <<'PY'
import json, os
jobs = [{"job_id": str(i)} for i in range(int(os.environ.get("FAKE_JOBS", "0")))]
print(json.dumps({"data": {
    "active_jobs": jobs,
    "running": os.environ.get("FAKE_RUNNING", "true") == "true",
    "fresh": os.environ.get("FAKE_FRESH", "true") == "true",
    "daemon": {"pid": int(os.environ.get("FAKE_DAEMON_PID", "4242"))},
}}))
PY
}
STOPPED=""
_homeboy_daemon_as_service_user() { STOPPED="$STOPPED$*;"; }
export FAKE_RUNNING FAKE_FRESH FAKE_JOBS FAKE_DAEMON_PID FAKE_UNIT_ACTIVE FAKE_UNIT_PID

reset() {
  : > "$SYSTEMCTL_LOG"; STOPPED=""; LOGGED=""
  FAKE_RUNNING=true FAKE_FRESH=true FAKE_JOBS=0 FAKE_DAEMON_PID=4242 FAKE_UNIT_ACTIVE=false FAKE_UNIT_PID=0
}

# --- Fresh install: an idle unsupervised daemon is handed over -----------------
reset
homeboy_daemon_service_reconcile
[ -f "$HOMEBOY_DAEMON_SYSTEMD_DIR/homeboy-daemon.service" ] || fail "unit file was not written"
[ "$STOPPED" = "daemon stop;" ] || fail "idle unsupervised daemon was not stopped for adoption (got '$STOPPED')"
grep -qx "enable --now homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "unit was not enabled and started"

# --- A busy unsupervised daemon is never stopped --------------------------------
rm -f "$HOMEBOY_DAEMON_SYSTEMD_DIR/homeboy-daemon.service"
reset; FAKE_JOBS=1
homeboy_daemon_service_reconcile
[ -z "$STOPPED" ] || fail "busy unsupervised daemon was stopped"
grep -qx "enable --now homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "unit was not enabled while waiting for the busy daemon"
case "$LOGGED" in *"take over when it exits"*) : ;; *) fail "busy handover was not reported" ;; esac

# --- Supervised, fresh binary: nothing to do ------------------------------------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
homeboy_daemon_service_reconcile
grep -q "^restart" "$SYSTEMCTL_LOG" && fail "fresh supervised daemon was restarted"
[ -z "$STOPPED" ] || fail "supervised daemon was stopped"

# --- Upgrade from the old PATH: re-render, reload, restart, then no-op ----------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
unit_path="$(homeboy_daemon_unit_path)"
python3 - "$unit_path" "$TMP/prefix/wp-coding-agents/bin:/usr/local/bin:/usr/bin:/bin" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
lines = path.read_text().splitlines()
path.write_text('\n'.join('Environment="PATH=' + sys.argv[2] + '"' if line.startswith('Environment="PATH=') else line for line in lines) + '\n')
PY
homeboy_daemon_service_reconcile
grep -Fqx "Environment=\"PATH=$TMP/prefix/wp-coding-agents/bin:$SERVICE_HOME/.local/bin:$SERVICE_HOME/.local/share/pnpm:$SERVICE_HOME/.bun/bin:$TMP/node-bin:/usr/local/bin:/usr/bin:/bin\"" "$unit_path" || fail "upgrade did not replace the legacy PATH"
grep -qx "daemon-reload" "$SYSTEMCTL_LOG" || fail "PATH upgrade did not reload systemd"
grep -qx "restart homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "PATH upgrade did not restart the idle daemon"
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
homeboy_daemon_service_reconcile
grep -qE '^(restart|daemon-reload)' "$SYSTEMCTL_LOG" && fail "unchanged PATH upgrade was not a no-op"

# --- Supervised, replaced binary, idle: restarted onto the new binary -----------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false
homeboy_daemon_service_reconcile
grep -qx "restart homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "idle stale daemon was not restarted"

# --- Supervised, replaced binary, busy: successor adopts surviving workers -----
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false FAKE_JOBS=2
homeboy_daemon_service_reconcile
[ "$(grep -cx 'restart homeboy-daemon.service' "$SYSTEMCTL_LOG")" = 1 ] || fail "busy stale daemon did not converge with exactly one restart"
[ -z "$STOPPED" ] || fail "binary convergence launched an unsupervised replacement"

# --- Legacy kill policy is replaced and reloaded BEFORE stopping a busy daemon --
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false FAKE_JOBS=2
python3 - "$unit_path" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
path.write_text(path.read_text().replace('KillMode=process', 'KillMode=control-group').replace('TimeoutStopSec=90', 'TimeoutStopSec=60'))
PY
homeboy_daemon_service_reconcile
grep -qx 'KillMode=process' "$unit_path" || fail "upgrade did not replace legacy kill policy"
grep -qx 'TimeoutStopSec=90' "$unit_path" || fail "upgrade did not replace legacy stop window"
python3 - "$SYSTEMCTL_LOG" <<'PY'
import pathlib, sys
calls = pathlib.Path(sys.argv[1]).read_text().splitlines()
assert calls.count('restart homeboy-daemon.service') == 1, calls
assert calls.index('daemon-reload') < calls.index('restart homeboy-daemon.service'), calls
PY
[ -z "$STOPPED" ] || fail "unit upgrade used daemon stop/restart outside systemd"
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_JOBS=2
homeboy_daemon_service_reconcile
grep -qE '^(restart|daemon-reload)' "$SYSTEMCTL_LOG" && fail "converged busy daemon was restarted again"

# --- Legacy delegation migration is deferred until workers drain --------------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_JOBS=2
export FAKE_SYSTEMD_VERSION=255
homeboy_daemon_service_reconcile
! grep -q '^DelegateSubgroup=' "$unit_path" || fail 'busy legacy unit was converted'
grep -qE '^(restart|daemon-reload|stop)' "$SYSTEMCTL_LOG" && fail 'busy legacy unit was interrupted'
case "$LOGGED" in *'delegation upgrade deferred'*) : ;; *) fail 'missing migration deferral notice' ;; esac
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
if FAKE_RELOAD_FAILS=true homeboy_daemon_service_reconcile; then
  fail 'migration did not propagate daemon-reload failure'
fi
grep -qE '^(restart|stop)' "$SYSTEMCTL_LOG" && fail 'migration interrupted the daemon after a failed reload'
! grep -q '^DelegateSubgroup=' "$unit_path" || fail 'failed reload left the delegated unit on disk'
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
homeboy_daemon_service_reconcile
grep -qx 'DelegateSubgroup=daemon' "$unit_path" || fail 'idle legacy unit was not converted'
python3 - "$SYSTEMCTL_LOG" <<'PY'
import pathlib, sys
calls = pathlib.Path(sys.argv[1]).read_text().splitlines()
assert calls.count('restart homeboy-daemon.service') == 1, calls
assert calls.index('daemon-reload') < calls.index('restart homeboy-daemon.service'), calls
PY
[ -z "$STOPPED" ] || fail 'delegation migration stopped the daemon outside systemd'
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false FAKE_JOBS=2
homeboy_daemon_service_reconcile
[ "$(grep -cx 'restart homeboy-daemon.service' "$SYSTEMCTL_LOG")" = 1 ] || fail 'delegated busy daemon did not converge onto the new binary'
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_JOBS=2
AGENT_DAEMON_MEMORY_HIGH_PERCENT=30 homeboy_daemon_service_reconcile
! grep -qE '^(restart|daemon-reload|stop)' "$SYSTEMCTL_LOG" || fail 'reduced cap was applied to live jobs'
case "$LOGGED" in *'budget reduction deferred'*) : ;; *) fail 'missing budget deferral notice' ;; esac

# --- Verify: trust only the current invocation's explicit probe ---------------
FAKE_INVOCATION=1234567890abcdef1234567890abcdef
export FAKE_INVOCATION
pass() { log "PASS $1"; }
verification_warning() { log "WARN $1"; }
skip() { log "SKIP $1"; }
journalctl() {
  [ "$*" = "--no-pager -o cat -u homeboy-daemon.service _SYSTEMD_INVOCATION_ID=$FAKE_INVOCATION" ] || return 1
  printf '%s\n' "$PROBE_JOURNAL"
}
LOGGED="" PROBE_JOURNAL='[daemon] Jobs run in kernel-enforced cgroups under /sys/fs/cgroup/jobs'
homeboy_daemon_verify_delegation "$unit_path"
case "$LOGGED" in 'PASS '*'/sys/fs/cgroup/jobs'*) : ;; *) fail 'successful probe was not reported' ;; esac
LOGGED="" PROBE_JOURNAL='[daemon] Job cgroups unavailable (permission denied); using the sampled process-tree guard'
homeboy_daemon_verify_delegation "$unit_path"
case "$LOGGED" in 'WARN '*permission\ denied*) : ;; *) fail 'fallback reason was not reported' ;; esac
LOGGED="" PROBE_JOURNAL='[daemon] unrelated startup line'
homeboy_daemon_verify_delegation "$unit_path"
case "$LOGGED" in 'SKIP '*current\ invocation*) : ;; *) fail 'missing probe result was not skipped' ;; esac

# --- Unknown daemon status is treated as busy -----------------------------------
reset
_homeboy_daemon_status_json() { return 1; }
homeboy_daemon_idle && fail "unknown daemon status was treated as idle"


# --- Homeboy data root migration (#710) -----------------------------------------
_homeboy_daemon_status_json() {
  python3 - <<'PY'
import json, os
jobs = [{"job_id": str(i)} for i in range(int(os.environ.get("FAKE_JOBS", "0")))]
print(json.dumps({"data": {"active_jobs": jobs, "running": os.environ.get("FAKE_RUNNING", "true") == "true", "fresh": True, "daemon": {"pid": 0}}}))
PY
}
legacy="$SERVICE_HOME/.local/share/homeboy"
new_root="$TMP/workspace/.homeboy"
seed_legacy() {
  rm -rf "$legacy" "$TMP/workspace"; mkdir -p "$legacy/runtime"
  sqlite3 "$legacy/homeboy.sqlite" 'CREATE TABLE t (x); INSERT INTO t VALUES (1);'
  echo kept > "$legacy/runtime/marker"
}

# No variable: nothing happens.
seed_legacy; reset; HOMEBOY_DATA_DIR=""
homeboy_data_dir_migrate
[ -d "$legacy" ] && [ ! -L "$legacy" ] || fail "migration ran without HOMEBOY_DATA_DIR"

# Non-root: deferred and the variable cleared so no unit points at an empty store.
seed_legacy; reset; HOMEBOY_DATA_DIR="$new_root"
_homeboy_data_dir_is_root() { return 1; }
homeboy_data_dir_migrate
[ -z "$HOMEBOY_DATA_DIR" ] || fail "deferred migration left HOMEBOY_DATA_DIR set"
[ ! -L "$legacy" ] || fail "non-root migration moved the store"

# Dry run: reported, nothing moved, variable cleared.
seed_legacy; reset; HOMEBOY_DATA_DIR="$new_root"
_homeboy_data_dir_is_root() { return 0; }
DRY_RUN=true homeboy_data_dir_migrate
[ -z "$HOMEBOY_DATA_DIR" ] && [ ! -L "$legacy" ] || fail "dry run moved the store or kept the variable"

# Busy daemon: deferred.
seed_legacy; reset; HOMEBOY_DATA_DIR="$new_root"; FAKE_RUNNING=true FAKE_JOBS=1
homeboy_data_dir_migrate
[ -z "$HOMEBOY_DATA_DIR" ] && [ ! -L "$legacy" ] || fail "migration ran under in-flight daemon work"

# Root, idle: store moved, legacy path becomes a symlink, data intact.
seed_legacy; reset; HOMEBOY_DATA_DIR="$new_root"
fuser() { return 1; }
homeboy_data_dir_migrate
[ "$HOMEBOY_DATA_DIR" = "$new_root" ] || fail "successful migration cleared HOMEBOY_DATA_DIR"
[ -L "$legacy" ] && [ "$(readlink "$legacy")" = "$new_root" ] || fail "legacy path is not a symlink to the new root"
[ "$(cat "$new_root/runtime/marker")" = kept ] || fail "store contents were not carried over"
[ "$(sqlite3 "$new_root/homeboy.sqlite" 'SELECT x FROM t;')" = 1 ] || fail "sqlite store was not carried over"
grep -qx "stop homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "daemon was not stopped before the move"

# Already migrated: idempotent no-op.
reset; HOMEBOY_DATA_DIR="$new_root"
homeboy_data_dir_migrate
[ "$HOMEBOY_DATA_DIR" = "$new_root" ] && [ -L "$legacy" ] || fail "rerun on a migrated host was not a no-op"
grep -q "^stop" "$SYSTEMCTL_LOG" && fail "rerun on a migrated host stopped the daemon"

# Both locations populated: never clobber, stay on legacy.
seed_legacy; mkdir -p "$new_root"; echo other > "$new_root/x"; reset; HOMEBOY_DATA_DIR="$new_root"
homeboy_data_dir_migrate
[ -z "$HOMEBOY_DATA_DIR" ] && [ ! -L "$legacy" ] && [ -f "$new_root/x" ] || fail "migration clobbered an existing target"

# --- Data root resolution follows the configured workspace (#710) --------------
# shellcheck disable=SC1091
source "$ROOT_DIR/lib/source-policy.sh"
HOMEBOY_DATA_DIR="" DM_WORKSPACE_DIR=""
source_policy_resolve_homeboy_data_dir
[ -z "$HOMEBOY_DATA_DIR" ] || fail "data root resolved without a workspace"
HOMEBOY_DATA_DIR="" DM_WORKSPACE_DIR=/srv/ws
source_policy_resolve_homeboy_data_dir
[ "$HOMEBOY_DATA_DIR" = /srv/ws/.homeboy ] || fail "data root does not follow the workspace"
HOMEBOY_DATA_DIR=/data/hb DM_WORKSPACE_DIR=/srv/ws
source_policy_resolve_homeboy_data_dir
[ "$HOMEBOY_DATA_DIR" = /data/hb ] || fail "operator-set data root was overridden"

# --- Agent scratch: explicit flag, else the root-owned tmpfiles record -------
export AGENT_TMPDIR_TMPFILES_CONF="$TMP/agent-tmp.conf"
resolve_tmpdir() { AGENT_TMPDIR_REQUEST="$1" LOCAL_MODE="$2" source_policy_resolve_agent_tmpdir; printf '%s' "$AGENT_TMPDIR"; }
DM_WORKSPACE_DIR=/srv/repo
[ -z "$(resolve_tmpdir "" false)" ] || fail "scratch resolved without an explicit choice"
[ "$(resolve_tmpdir /mnt/ws/.tmp/ false)" = /mnt/ws/.tmp ] || fail "--agent-tmpdir was not honored"
[ -z "$(resolve_tmpdir /mnt/ws/.tmp true)" ] || fail "local install moved TMPDIR"
printf 'd /mnt/ws/.tmp 0700 wpagent wpagent 3d\n' > "$AGENT_TMPDIR_TMPFILES_CONF"
[ "$(resolve_tmpdir "" false)" = /mnt/ws/.tmp ] || fail "persisted scratch dir was not read back"
for bad in tmp /tmp /mnt/../etc "/mnt/a b"; do
  ( resolve_tmpdir "$bad" false ) >/dev/null 2>&1 && fail "--agent-tmpdir accepted '$bad'"
done

echo "PASS: tests/homeboy-daemon-service.sh"
