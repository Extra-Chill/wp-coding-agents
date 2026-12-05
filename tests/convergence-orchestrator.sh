#!/bin/bash
# End-to-end fixture for the shared setup/upgrade convergence graph.
set -eu

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

source "$ROOT_DIR/lib/desired-state-reconciler.sh"
source "$ROOT_DIR/lib/convergence-orchestrator.sh"
source "$ROOT_DIR/lib/integration-adapters.sh"
source "$ROOT_DIR/lib/runtime-guidance-desired-state.sh"
source "$ROOT_DIR/lib/bridge-service-adapters.sh"

log() { :; }
warn() { :; }
error() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
guidance_sync_all() { printf 'guidance\n' >> "$TRACE"; }
runtime_install() { printf 'runtime-install\n' >> "$TRACE"; }
runtime_discover_dm_paths() { printf 'runtime-paths\n' >> "$TRACE"; }
runtime_generate_config() { printf 'runtime-config\n' >> "$TRACE"; }
runtime_install_hooks() { printf 'runtime-hooks\n' >> "$TRACE"; }
runtime_generate_instructions() { printf 'runtime-instructions\n' >> "$TRACE"; }
runtime_merge_mcp_servers() { printf 'runtime-mcp\n' >> "$TRACE"; }
runtime_guard_sync() { printf 'runtime-guard\n' >> "$TRACE"; }
external_wordpress_project_context() { printf 'runtime-context\n' >> "$TRACE"; }
bridge_detect_local() { printf 'kimaki\n'; }
bridge_detect_vps() { printf 'kimaki\n'; }
bridge_file() { return 0; }
bridge_load() { :; }
bridge_has_hook() { return 0; }
bridge_install() { printf 'bridge\n' >> "$TRACE"; }
bridge_sync_config() { printf 'bridge\n' >> "$TRACE"; }
bridge_update_launchd() { :; }
bridge_update_systemd() { :; }
wordpress_service_state_file() { printf '%s/wordpress-state' "$TMP"; }
datamachine_worker_state_file() { printf '%s/worker-state' "$TMP"; }
wordpress_service_launchd_dir() { printf '%s/LaunchAgents' "$TMP"; }
datamachine_worker_launchd_dir() { printf '%s/LaunchAgents' "$TMP"; }
wordpress_service_label() { printf wordpress; }
datamachine_worker_launchd_label() { printf worker; }
datamachine_worker_systemd_dir() { printf '%s/units' "$TMP"; }
wordpress_service_reconcile() { printf 'wordpress-service\n' >> "$TRACE"; }
datamachine_worker_reconcile() { printf 'worker-service\n' >> "$TRACE"; }
wordpress_service_desired_state() { :; }
datamachine_worker_desired_state() { :; }
setup_homeboy_project() { :; }
configure_homeboy_worktree_ownership() { :; }
configure_homeboy_wordpress_extension() { :; }
homeboy_required() { return 1; }
wp_cmd() {
  case "$1 $2" in
    eval*) return 0 ;;
    *) return 1 ;;
  esac
}

graph_for() {
  local operation="$1"
  installation_profile_normalize "$operation"
  convergence_plan "$operation"
  printf '%s\n' "${RECONCILER_PLAN_RECORDS[@]:-}"
}

for mode in local vps workspace owned; do
  SITE_PATH="$TMP/$mode"; mkdir -p "$SITE_PATH"
  LOCAL_MODE=false; EXTERNAL_WORDPRESS=false; IS_STUDIO=false; SOURCE_MODE=workspace
  [ "$mode" = local ] && LOCAL_MODE=true
  [ "$mode" = workspace ] && IS_STUDIO=true
  [ "$mode" = owned ] && SOURCE_MODE=owned
  RUNTIME=pi; CHAT_BRIDGE=kimaki; HOMEBOY_MODE=disabled; INSTALL_CHAT=true
  WORDPRESS_SERVICE_REQUEST=""; DATAMACHINE_WORKER_REQUEST=""; TRACE="$TMP/$mode.trace"
  setup_graph="$(graph_for "$INSTALLATION_OPERATION_SETUP")"
  upgrade_graph="$(graph_for "$INSTALLATION_OPERATION_UPGRADE")"
  [ "$setup_graph" = "$upgrade_graph" ] || error "$mode setup and upgrade graphs differ"
done

# External mode retains only runtime-local records and never creates optional
# local integration/service records.
SITE_PATH="$TMP/external"; mkdir -p "$SITE_PATH"; LOCAL_MODE=true; EXTERNAL_WORDPRESS=true
IS_STUDIO=false; SOURCE_MODE=workspace; RUNTIME=pi; CHAT_BRIDGE=kimaki; HOMEBOY_MODE=auto
INSTALL_CHAT=true; TRACE="$TMP/external.trace"
external_graph="$(graph_for "$INSTALLATION_OPERATION_SETUP")"
case "$external_graph" in *"services."*|*"integrations."*) error "external graph included local optional effect" ;; esac

# A complete run has one record and one effect per runtime capability; optional
# integrations absent from the profile do not manufacture work.
EXTERNAL_WORDPRESS=false; HOMEBOY_MODE=disabled; INSTALL_CHAT=false
TRACE="$TMP/local.trace"
installation_profile_normalize "$INSTALLATION_OPERATION_SETUP"
convergence_run "$INSTALLATION_OPERATION_SETUP"
for effect in guidance runtime-install runtime-paths runtime-config runtime-hooks runtime-instructions runtime-mcp runtime-guard; do
  [ "$(grep -c "^$effect$" "$TRACE")" -eq 1 ] || error "$effect did not execute exactly once"
done
[ ! -s "$TMP/external.trace" ] || error "external fixture unexpectedly executed local effects"

echo "PASS: shared convergence derives equivalent graphs and executes no duplicate optional effects"

# Narrow scopes execute only their declared component families.
for scope in runtime agents-md bridge services; do
  TRACE="$TMP/$scope.trace"
  INSTALL_CHAT=true; CHAT_BRIDGE=kimaki; WORDPRESS_SERVICE_REQUEST=enabled; DATAMACHINE_WORKER_REQUEST=enabled
  HOMEBOY_MODE=disabled; EXTERNAL_WORDPRESS=false; LOCAL_MODE=true; PLATFORM=mac
  installation_profile_normalize "$INSTALLATION_OPERATION_UPGRADE"
  CONVERGENCE_SCOPE="$scope" convergence_run "$INSTALLATION_OPERATION_UPGRADE"
done
runtime_trace="$(<"$TMP/runtime.trace")"
case "$runtime_trace" in *bridge*|*service*) error "runtime scope crossed into bridge or services" ;; esac
case "$runtime_trace" in *runtime-install*|*guidance*) ;; *) error "runtime scope omitted runtime/guidance" ;; esac
agents_trace="$(<"$TMP/agents-md.trace")"
[ "$agents_trace" = $'guidance\nruntime-paths\nruntime-instructions' ] || error "agents-md scope was not bounded: $agents_trace"
[ "$(<"$TMP/bridge.trace")" = bridge ] || error "bridge scope executed unrelated effects"
services_trace="$(<"$TMP/services.trace")"
case "$services_trace" in *runtime-*|*guidance*) error "services scope installed runtime/guidance" ;; esac
case "$services_trace" in *bridge*wordpress-service*worker-service*) ;; *) error "services scope omitted bridge/service effects" ;; esac

# A failed verifier preserves its real status in the warning and yields partial.
VERIFY_LOG="$TMP/verify.log"
warn() { printf '%s\n' "$*" >> "$VERIFY_LOG"; }
verify_42() { return 42; }
apply_ok() { :; }
reconciler_plan_reset
reconciler_plan_add fixture.verify fixture apply_ok verify_42
if reconciler_apply_plan; then error "verify failure unexpectedly passed"; fi
grep -q 'verify=failed status=42' "$VERIFY_LOG" || error "verify status was not preserved"

# A quick step is noticed as soon as it exits and leaves no watchdog behind.
quick_step() { sleep 0.05; }
RECONCILER_STARTED_AT="$(date +%s)"
quick_started="$(date +%s%N)"
reconciler_run_bounded fixture fixture.quick 30 quick_step apply || error "quick step failed"
[ $(( $(date +%s%N) - quick_started )) -lt 250000000 ] || error "quick step completion was not noticed promptly"
kill -0 "$RECONCILER_WATCHDOG_PID" 2>/dev/null && error "watchdog survived the quick step"

# A hanging step is terminated, including its process group, at the deadline.
HANG_PID_FILE="$TMP/hang.pid"
hang_step() { sleep 30 & printf '%s\n' "$!" > "$HANG_PID_FILE"; wait; }
DESIRED_STATE_STEP_TIMEOUT_SECONDS=1
DESIRED_STATE_TOTAL_TIMEOUT_SECONDS=2
reconciler_plan_reset
reconciler_plan_add fixture.hang fixture hang_step
started="$(date +%s)"
if reconciler_apply_plan; then error "hanging step unexpectedly passed"; fi
[ $(( $(date +%s) - started )) -lt 5 ] || error "hanging step was not interrupted by deadline"
sleep 1
kill -0 "$(<"$HANG_PID_FILE")" 2>/dev/null && error "hanging child survived deadline"

# A group member that ignores TERM is still KILLed once the grace runs out.
STUBBORN_PID_FILE="$TMP/stubborn.pid"
stubborn_step() { sh -c 'trap "" TERM; sleep 30' & printf '%s\n' "$!" > "$STUBBORN_PID_FILE"; wait; }
RECONCILER_STARTED_AT="$(date +%s)"
stubborn_status=0
PLUGIN_UPDATE_KILL_GRACE_SECONDS=1 reconciler_run_bounded fixture fixture.stubborn 1 stubborn_step apply || stubborn_status=$?
[ "$stubborn_status" -eq 124 ] || error "TERM-ignoring step returned $stubborn_status, expected 124"
sleep 0.2
kill -0 "$(<"$STUBBORN_PID_FILE")" 2>/dev/null && error "TERM-ignoring child survived deadline"

# Verification shares the interrupting aggregate deadline with apply.
verify_hang() { sleep 30; }
reconciler_plan_reset
reconciler_plan_add fixture.verify-hang fixture apply_ok verify_hang 1
started="$(date +%s)"
if reconciler_apply_plan; then error "hanging verifier unexpectedly passed"; fi
[ $(( $(date +%s) - started )) -lt 5 ] || error "hanging verifier was not interrupted by deadline"

# Only apply-and-verify successes are terminal completed records.
verify_fail() { return 41; }
reconciler_plan_reset
reconciler_plan_add fixture.incomplete fixture apply_ok verify_fail
if reconciler_apply_plan; then error "failed verifier unexpectedly completed"; fi
[ "${#RECONCILER_COMPLETED_RECORDS[@]}" -eq 0 ] || error "failed verification was classified as completed"

# Adapter wrappers must expose component failure to the reconciler.
runtime_generate_config() { return 37; }
RUNTIME_GUIDANCE_DESIRED_RUNTIME_FUNCTIONS=(runtime_generate_config)
if runtime_guidance_desired_state_apply_runtime; then error "runtime wrapper swallowed failure"; fi
bridge_sync_config() { return 38; }
BRIDGE_SERVICE_ADAPTER_OPERATION="$INSTALLATION_OPERATION_UPGRADE"
if bridge_service_adapter_apply_bridge; then error "bridge wrapper swallowed failure"; fi
sync_carried_plugins() { return 39; }
if _integration_adapter_sync_carried_plugins; then error "integration wrapper swallowed failure"; fi

# Planning failures stop orchestration before apply/verify can mask them.
convergence_plan() { return 44; }
plan_status=0
convergence_run "$INSTALLATION_OPERATION_UPGRADE" || plan_status=$?
[ "$plan_status" -eq 44 ] || error "planning failure status was not preserved"

echo "PASS: convergence scopes, verification status, and deadlines are behavioral"
