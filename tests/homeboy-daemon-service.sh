#!/bin/bash
# Supervised Homeboy daemon and delegated job tree (#659, #911): rendering,
# applicability, unsupervised adoption, and restart-safe reconciliation.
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

homeboy_daemon_service_applicable && fail "unit applies before the managed binary exists"
printf '#!/bin/sh\n' > "$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN"
chmod +x "$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN"

# --- Rendering ---------------------------------------------------------------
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
  command -v systemd-analyze >/dev/null 2>&1 || return 0
  local out
  printf '%s\n' "$1" > "$TMP/verify/homeboy-daemon.service"
  homeboy_daemon_render_systemd_jobs_service > "$TMP/verify/homeboy-daemon-jobs.service"
  out="$(systemd-analyze verify "$TMP/verify/homeboy-daemon.service" "$TMP/verify/homeboy-daemon-jobs.service" 2>&1)" \
    || fail "systemd rejected the daemon or job-tree unit: $out"
  case "$out" in *"Invalid environment assignment"*) fail "systemd rejects the rendered environment: $out" ;; esac
}
unit="$(homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"HOMEBOY_SESSION_SEND_COMMAND=$ROADIE_SYSTEM_PREFIX/bin/roadie send\"" <<< "$unit" || fail "unit does not carry the bridge session sender quoted for systemd"
grep -Fqx "Environment=\"ROADIE_SERVICE_TOKEN_FILE=/etc/wp-coding-agents/roadie/send-token\"" <<< "$unit" || fail "unit does not carry sender authentication"
expected_path="$TMP/prefix/wp-coding-agents/bin:$SERVICE_HOME/.local/bin:$SERVICE_HOME/.local/share/pnpm:$SERVICE_HOME/.bun/bin:$ROADIE_SYSTEM_PREFIX/bin:$TMP/node-bin:/usr/local/bin:/usr/bin:/bin"
grep -Fqx "Environment=\"PATH=$expected_path\"" <<< "$unit" || fail "PATH does not put managed Homeboy first, followed by service tools, sender, node, and system dirs"
roadie_path="$(ROADIE_BIN="$ROADIE_SYSTEM_PREFIX/bin/roadie" _roadie_path_value)"
[ "$roadie_path" = "$expected_path" ] || fail "Roadie and daemon tool PATHs differ"
unit_parses_without_assignment_warnings "$unit"
# A sender carrying quotes, backslashes, and spaces must survive systemd's quoting.
bridge_session_sender_command() { printf '%s/we ird\"bin\\path send\n' "$TMP"; }
unit="$(homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"HOMEBOY_SESSION_SEND_COMMAND=$TMP/we ird\\\"bin\\\\path send\"" <<< "$unit" || fail "unit does not escape the session sender for systemd"
unit_parses_without_assignment_warnings "$unit"
unset -f bridge_session_sender_command bridge_session_sender_env
unit="$(homeboy_daemon_render_systemd_service)"
! grep -q '^Environment=HOMEBOY_SESSION_SEND_COMMAND=' <<< "$unit" || fail "unit sets a sender without a bridge"
grep -qx "User=wpagent" <<< "$unit" || fail "unit does not run as the service user"
grep -qx "Environment=\"HOME=$SERVICE_HOME\"" <<< "$unit" || fail "unit HOME is not the service home"
grep -qx "ExecStart=$WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN daemon serve" <<< "$unit" || fail "unit does not serve the managed binary in the foreground"
grep -qx "Restart=always" <<< "$unit" || fail "unit is not always restarted"
grep -qx "StartLimitIntervalSec=0" <<< "$unit" || fail "unit can give up while another daemon owns the lock"
grep -qx "WantedBy=multi-user.target" <<< "$unit" || fail "unit is not enabled at boot"
grep -Fxq 'KillMode=process' <<< "$unit" || fail "daemon stop does not target only the main process"
! grep -Fq 'control-group' <<< "$unit" || fail "daemon unit still kills its cgroup"
grep -Fxq 'Environment=HOMEBOY_JOB_CGROUP_UNIT=homeboy-daemon-jobs.service' <<< "$unit" || fail "daemon does not use the job tree"
for directive in Wants After; do
  grep -Eq "^$directive=(.* )?homeboy-daemon-jobs\.service( |$)" <<< "$unit" || fail "missing $directive on the job tree"
done
! grep -Eq '^(Requires|BindsTo|PartOf)=.*homeboy-daemon-jobs' <<< "$unit" || fail "daemon uses a hard job-tree dependency"
jobs_unit="$(homeboy_daemon_render_systemd_jobs_service)"
for line in 'Type=exec' 'ExecStart=/bin/sleep infinity' 'Restart=always' 'Delegate=yes' 'DelegateSubgroup=holder' 'WantedBy=multi-user.target'; do
  grep -Fxq "$line" <<< "$jobs_unit" || fail "job-tree unit is missing $line"
done
! grep -Eq '^(Requires|BindsTo|PartOf)=.*homeboy-daemon\.service' <<< "$jobs_unit" || fail "job tree is tied to the daemon lifecycle"
for directive in User Slice; do
  expected="$(grep "^$directive=" <<< "$unit")" || fail "daemon unit is missing $directive"
  grep -Fxq "$expected" <<< "$jobs_unit" || fail "job tree does not share the daemon's $directive"
done
case "$unit" in *roadie*|*kimaki*) fail "daemon unit names a chat bridge" ;; esac
grep -q "HOMEBOY_DATA_DIR" <<< "$unit" && fail "unit sets HOMEBOY_DATA_DIR without a workspace root"
unit="$(HOMEBOY_DATA_DIR=/srv/workspace/.homeboy homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"HOMEBOY_DATA_DIR=/srv/workspace/.homeboy\"" <<< "$unit" || fail "unit does not carry the workspace Homeboy data root"
unit="$(AGENT_TMPDIR=/srv/workspace/.tmp homeboy_daemon_render_systemd_service)"
grep -Fqx "Environment=\"TMPDIR=/srv/workspace/.tmp\"" <<< "$unit" || fail "unit does not put agent scratch on the workspace volume"

# --- Applicability -------------------------------------------------------------
homeboy_daemon_service_applicable || fail "unit does not apply to a managed VPS install"
LOCAL_MODE=true homeboy_daemon_service_applicable && fail "unit applies to a local install"
EXTERNAL_WORDPRESS=true homeboy_daemon_service_applicable && fail "unit applies to external WordPress"
SERVICE_USER=root homeboy_daemon_service_applicable && fail "unit applies without a service-owned binary"

# --- Fakes: systemctl and daemon status ----------------------------------------
# The fake daemon is described by FAKE_RUNNING, FAKE_FRESH, FAKE_JOBS, and
# FAKE_DAEMON_PID; the unit by FAKE_UNIT_ACTIVE and FAKE_UNIT_PID.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/systemctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
case "$1" in
  show)
    case "$*" in
      *MainPID*) printf '%s\n' "${FAKE_UNIT_PID:-0}" ;;
      *ActiveState*) printf 'active\n' ;;
      *) printf '\n' ;;
    esac ;;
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

unit_path="$(homeboy_daemon_unit_path)"
jobs_path="$(homeboy_daemon_jobs_unit_path)"

# --- Fresh install: start the holder before handing over the daemon ------------
reset
DRY_RUN=true homeboy_daemon_service_reconcile >/dev/null
[ ! -e "$unit_path" ] && [ ! -e "$jobs_path" ] || fail "dry run wrote unit files"
[ ! -s "$SYSTEMCTL_LOG" ] && [ -z "$STOPPED" ] || fail "dry run changed service state"
homeboy_daemon_service_reconcile
homeboy_daemon_service_verify || fail "both unit files were not written"
[ "$STOPPED" = "daemon stop;" ] || fail "idle unsupervised daemon was not stopped for adoption (got '$STOPPED')"
expected_starts=$'enable --now homeboy-daemon-jobs.service\nenable --now homeboy-daemon.service'
[ "$(grep '^enable --now ' "$SYSTEMCTL_LOG")" = "$expected_starts" ] || fail "job tree was not enabled and started before the daemon"

# --- Missing job-tree file is detected and repaired without restarting ---------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
rm "$jobs_path"
! homeboy_daemon_service_verify || fail "verify passed without the job-tree unit"
homeboy_daemon_service_reconcile
homeboy_daemon_service_verify || fail "reconcile did not restore the missing job-tree unit"
! grep -q '^restart ' "$SYSTEMCTL_LOG" || fail "repair restarted a unit"

# --- A busy unsupervised daemon is never stopped --------------------------------
rm "$unit_path"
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

# --- Job-tree definition changes: reload while leaving the active units alone --
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_JOBS=2
printf '\n# stale job-tree unit\n' >> "$jobs_path"
DRY_RUN=true homeboy_daemon_service_reconcile >/dev/null
grep -Fxq '# stale job-tree unit' "$jobs_path" || fail "dry run rewrote the job-tree unit"
! grep -Eq '^(daemon-reload|enable|start|restart)' "$SYSTEMCTL_LOG" || fail "dry run changed service state"
homeboy_daemon_service_reconcile
! grep -Fxq '# stale job-tree unit' "$jobs_path" || fail "job-tree unit was not updated"
grep -Fxq 'daemon-reload' "$SYSTEMCTL_LOG" || fail "job-tree update did not reload systemd"
! grep -q '^restart ' "$SYSTEMCTL_LOG" || fail "job-tree update restarted a unit"

# --- Roll out the job tree to a busy legacy daemon, then reconcile again -------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_JOBS=2
rm "$jobs_path"
python3 - "$unit_path" "$TMP/prefix/wp-coding-agents/bin:/usr/local/bin:/usr/bin:/bin" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
lines = path.read_text().splitlines()
lines = [line.replace(' homeboy-daemon-jobs.service', '').replace('KillMode=process', 'KillMode=control-group')
         for line in lines if not line.startswith('Environment=HOMEBOY_JOB_CGROUP_UNIT=')]
path.write_text('\n'.join('Environment="PATH=' + sys.argv[2] + '"' if line.startswith('Environment="PATH=') else line for line in lines) + '\n')
PY
homeboy_daemon_service_reconcile
grep -Fqx "Environment=\"PATH=$TMP/prefix/wp-coding-agents/bin:$SERVICE_HOME/.local/bin:$SERVICE_HOME/.local/share/pnpm:$SERVICE_HOME/.bun/bin:$TMP/node-bin:/usr/local/bin:/usr/bin:/bin\"" "$unit_path" || fail "upgrade did not replace the legacy PATH"
grep -qx "daemon-reload" "$SYSTEMCTL_LOG" || fail "PATH upgrade did not reload systemd"
expected_rollout=$'enable --now homeboy-daemon-jobs.service\nrestart homeboy-daemon.service'
[ "$(grep -E '^(enable --now|restart) ' "$SYSTEMCTL_LOG")" = "$expected_rollout" ] || fail "legacy upgrade did not start the job tree before restarting only the daemon"
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242
homeboy_daemon_service_reconcile
grep -qE '^(restart|daemon-reload)' "$SYSTEMCTL_LOG" && fail "unchanged PATH upgrade was not a no-op"

# --- Supervised, replaced binary, idle: restarted onto the new binary -----------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false
homeboy_daemon_service_reconcile
grep -qx "restart homeboy-daemon.service" "$SYSTEMCTL_LOG" || fail "idle stale daemon was not restarted"

# --- Supervised, replaced binary, busy: restarted for re-adoption --------------
reset; FAKE_UNIT_ACTIVE=true FAKE_UNIT_PID=4242 FAKE_FRESH=false FAKE_JOBS=2
homeboy_daemon_service_reconcile
[ "$(grep '^restart ' "$SYSTEMCTL_LOG")" = 'restart homeboy-daemon.service' ] || fail "binary upgrade did not restart only the busy daemon"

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
