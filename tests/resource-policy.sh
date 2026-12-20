#!/bin/bash
# Resource policy tests: no host writes or real systemctl calls.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/lib/common.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export SYSTEMD_UNIT_DIR="$tmp/units" PLATFORM=linux LOCAL_MODE=false DRY_RUN=false
export PROC_ROOT="$tmp/proc" PHP_FPM_CONFIG_ROOT="$tmp/php"
mkdir -p "$PROC_ROOT" "$PHP_FPM_CONFIG_ROOT"
printf 'MemTotal: 16777216 kB\n' > "$PROC_ROOT/meminfo"
calls="$tmp/calls"
systemctl() {
  echo "$*" >> "$calls"
  case "$1" in
    list-unit-files) printf '%s\n' "${services:-}" ;;
    show)
      case "$2" in
        --property=Version) printf '%s\n' "${systemd_version:-253}" ;;
        *) printf '%s\n' "${ceiling:-infinity}" ;;
      esac ;;
    daemon-reload) ;;
    *) return 1 ;;
  esac
}
assert_contains() { grep -Fq -- "$2" "$1" || { echo "Missing $2 in $1"; exit 1; }; }
agent_systemd_slice_policy > "$tmp/default"
assert_contains "$tmp/default" 'MemoryHigh=6871947673'
assert_contains "$tmp/default" 'MemoryMax=15805479650'
AGENT_MEMORY_HIGH_PERCENT=40 AGENT_MEMORY_MAX_PERCENT=55 agent_systemd_slice_policy > "$tmp/override"
assert_contains "$tmp/override" 'MemoryHigh=40%'
assert_contains "$tmp/override" 'MemoryMax=55%'
# CPU policy (#986): agents yield to host services by default; no quota.
assert_contains "$tmp/default" 'CPUWeight=20'
if grep -q '^CPUQuota=' "$tmp/default"; then exit 1; fi
AGENT_CPU_WEIGHT=50 AGENT_CPU_QUOTA_PERCENT=400 agent_systemd_slice_policy > "$tmp/cpu-override"
assert_contains "$tmp/cpu-override" 'CPUWeight=50'
assert_contains "$tmp/cpu-override" 'CPUQuota=400%'
AGENT_CPU_WEIGHT=10000 agent_systemd_slice_policy > "$tmp/cpu-max"
assert_contains "$tmp/cpu-max" 'CPUWeight=10000'
for bad in 0 10001 -5 abc 20% '20;id' 123456; do
  if AGENT_CPU_WEIGHT="$bad" agent_systemd_slice_policy >/dev/null 2>&1; then echo "Accepted weight: $bad"; exit 1; fi
done
for bad in 0 abc 400% 1234567 '4;id'; do
  if AGENT_CPU_QUOTA_PERCENT="$bad" agent_systemd_slice_policy >/dev/null 2>&1; then echo "Accepted quota: $bad"; exit 1; fi
done
if AGENT_MEMORY_MAX_PERCENT=infinity agent_systemd_slice_policy 2>/dev/null; then exit 1; fi
# Per-service memory (#989): the Cook daemon is throttled at its own share of
# the slice MemoryHigh (no MemoryMax), and the chat bridge's working set is
# protected with MemoryLow, so daemon bursts no longer stall the bridge.
agent_systemd_resource_policy daemon > "$tmp/svc-daemon"
assert_contains "$tmp/svc-daemon" 'Slice=wp-coding-agents.slice'
assert_contains "$tmp/svc-daemon" 'MemoryHigh=3092376452'
if grep -q '^Memory\(Max\|Low\)=' "$tmp/svc-daemon"; then exit 1; fi
agent_systemd_resource_policy bridge > "$tmp/svc-bridge"
assert_contains "$tmp/svc-bridge" 'MemoryLow=3435973836'
if grep -q '^Memory\(Max\|High\)=' "$tmp/svc-bridge"; then exit 1; fi
agent_systemd_resource_policy > "$tmp/svc-plain"
[ "$(<"$tmp/svc-plain")" = 'Slice=wp-coding-agents.slice' ]
AGENT_DAEMON_MEMORY_HIGH_PERCENT=30 agent_systemd_resource_policy daemon > "$tmp/svc-daemon-override"
assert_contains "$tmp/svc-daemon-override" 'MemoryHigh=2061584301'
AGENT_DAEMON_MEMORY_HIGH_PERCENT=30 agent_systemd_resource_policy bridge > "$tmp/svc-bridge-override"
assert_contains "$tmp/svc-bridge-override" 'MemoryLow=3435973836'
# A percent slice override is resolved against MemTotal (40% of 16 GiB).
AGENT_MEMORY_HIGH_PERCENT=20 AGENT_MEMORY_MAX_PERCENT=55 agent_systemd_resource_policy daemon > "$tmp/svc-daemon-pct"
assert_contains "$tmp/svc-daemon-pct" 'MemoryHigh=1546188226'
for bad in 0 100 -5 abc 45% '45;id' 123; do
  if AGENT_DAEMON_MEMORY_HIGH_PERCENT="$bad" agent_systemd_resource_policy daemon >/dev/null 2>&1; then echo "Accepted daemon percent: $bad"; exit 1; fi
  if AGENT_DAEMON_MEMORY_HIGH_PERCENT="$bad" agent_systemd_resource_policy bridge >/dev/null 2>&1; then echo "Accepted daemon percent (bridge): $bad"; exit 1; fi
done
# An invalid slice policy fails the service renderers instead of dropping limits.
if AGENT_MEMORY_MAX_PERCENT=100 agent_systemd_resource_policy daemon >/dev/null 2>&1; then exit 1; fi
if AGENT_MEMORY_HIGH_PERCENT=80 AGENT_MEMORY_MAX_PERCENT=50 agent_systemd_slice_policy 2>/dev/null; then exit 1; fi
# Real service renderers consume the shared helper.
source "$ROOT/services/homeboy-daemon.sh"
source "$ROOT/services/datamachine-worker.sh"
# Existing dependencies are irrelevant to the resource lines.
SERVICE_USER=agent SERVICE_HOME=/home/agent SITE_PATH=/srv/wp
homeboy_data_dir_systemd_env() { :; }
homeboy_service_bin() { echo /usr/local/bin/homeboy; }
_service_path_value() { echo /usr/local/bin:/usr/bin:/bin; }
_resolve_node_bin_dir() { :; }
_datamachine_worker_command() { echo 'wp datamachine worker run --once'; }
homeboy_daemon_render_systemd_service > "$tmp/daemon"
datamachine_worker_render_systemd_service > "$tmp/worker"
for rendered in daemon worker; do
  assert_contains "$tmp/$rendered" 'Slice=wp-coding-agents.slice'
  if grep -q '^MemoryMax=' "$tmp/$rendered"; then exit 1; fi
done
assert_contains "$tmp/daemon" 'MemoryHigh=3092376452'
if grep -q '^Memory\(High\|Low\)=' "$tmp/worker"; then exit 1; fi
if AGENT_DAEMON_MEMORY_HIGH_PERCENT=0 homeboy_daemon_render_systemd_service >/dev/null 2>&1; then exit 1; fi
# Check all templates retain the shared rendering call with their role.
for entry in 'bridges/roadie.sh bridge' 'services/homeboy-daemon.sh daemon' 'services/datamachine-worker.sh'; do
  read -r template role <<< "$entry"
  assert_contains "$ROOT/$template" "resource_policy=\"\$(agent_systemd_resource_policy${role:+ $role})\""
  assert_contains "$ROOT/$template" '$resource_policy'
done
services=$'mariadb.service enabled\nmysql.service alias\nphp8.4-fpm.service enabled\nredis-server.service enabled\nredis.service alias\nvalkey.service enabled\nvalkey-server.service enabled\nssh.service enabled'
host_has_local_database
host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/mariadb.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-600'
assert_contains "$SYSTEMD_UNIT_DIR/mysql.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-600'
assert_contains "$SYSTEMD_UNIT_DIR/php8.4-fpm.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-300'
for cache in redis-server redis valkey valkey-server; do
  assert_contains "$SYSTEMD_UNIT_DIR/$cache.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-500'
done
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" '[Slice]'
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryMax=6356551600'
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'CPUWeight=20'
# The leaf competes with nothing under wp.slice; the ancestor carries the weight.
assert_contains "$SYSTEMD_UNIT_DIR/wp.slice.d/wp-coding-agents-cpu.conf" 'CPUWeight=20'
[ ! -e "$SYSTEMD_UNIT_DIR/ssh.service.d" ]
[ "$(grep -c '^daemon-reload$' "$calls")" -eq 1 ]
host_resource_policy_reconcile
[ "$(grep -c '^daemon-reload$' "$calls")" -eq 1 ]
# The daemon and bridge allocations fit under MemoryLow at every ancestor.
AGENT_MEMORY_HIGH_PERCENT=40 AGENT_MEMORY_MAX_PERCENT=55 systemd_version=254 host_resource_policy_reconcile
for slice in wp.slice wp-coding.slice; do
  assert_contains "$SYSTEMD_UNIT_DIR/$slice.d/wp-coding-agents-memory.conf" 'MemoryLow=4466765986'
done
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryLow=4466765986'
host_resource_policy_reconcile
[ ! -e "$SYSTEMD_UNIT_DIR/wp.slice.d/wp-coding-agents-memory.conf" ]
[ ! -e "$SYSTEMD_UNIT_DIR/wp-coding.slice.d/wp-coding-agents-memory.conf" ]
if grep -q '^MemoryLow=' "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice"; then exit 1; fi
# Repair drift, preserving unrelated operator drop-ins.
echo '# operator' > "$SYSTEMD_UNIT_DIR/mariadb.service.d/operator.conf"
echo 'stale' > "$SYSTEMD_UNIT_DIR/mariadb.service.d/wp-coding-agents-oom.conf"
host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/mariadb.service.d/operator.conf" '# operator'
assert_contains "$SYSTEMD_UNIT_DIR/mariadb.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-600'
AGENT_MEMORY_HIGH_PERCENT=35 AGENT_MEMORY_MAX_PERCENT=50 host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryHigh=35%'
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryMax=50%'
AGENT_CPU_WEIGHT=10 AGENT_CPU_QUOTA_PERCENT=200 host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'CPUQuota=200%'
assert_contains "$SYSTEMD_UNIT_DIR/wp.slice.d/wp-coding-agents-cpu.conf" 'CPUWeight=10'
if grep -q CPUQuota "$SYSTEMD_UNIT_DIR/wp.slice.d/wp-coding-agents-cpu.conf"; then exit 1; fi
AGENT_MEMORY_HIGH_PERCENT=35 AGENT_MEMORY_MAX_PERCENT=50 host_resource_policy_reconcile
# Invalid overrides must not write a partial slice.
if AGENT_MEMORY_MAX_PERCENT=100 host_resource_policy_reconcile 2>/dev/null; then exit 1; fi
if AGENT_CPU_WEIGHT=0 host_resource_policy_reconcile 2>/dev/null; then exit 1; fi
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryMax=50%'
assert_contains "$SYSTEMD_UNIT_DIR/wp.slice.d/wp-coding-agents-cpu.conf" 'CPUWeight=20'
SYSTEMD_UNIT_DIR="$tmp/skipped"
DRY_RUN=true host_resource_policy_reconcile >/dev/null
[ ! -e "$SYSTEMD_UNIT_DIR" ]
PLATFORM=mac host_resource_policy_reconcile
LOCAL_MODE=true host_resource_policy_reconcile
# A host without data services still gets the combined slice.
services='' host_resource_policy_reconcile
[ -e "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" ]
if services='' host_has_local_database; then exit 1; fi
for ceiling in infinity 0 18446744073709551615 ''; do
  if agent_systemd_memory_ceiling_present agent.service; then exit 1; fi
done
ceiling=1073741824 agent_systemd_memory_ceiling_present agent.service
# Verifier probes: byte-valued systemd properties and a synthetic procfs.
mkdir -p "$PROC_ROOT/123"
printf 'MemTotal: 10485760 kB\n' > "$PROC_ROOT/meminfo"
echo 0 > "$PROC_ROOT/123/oom_score_adj"
services=$'mysql.service alias\nmariadb.service enabled\nredis.service enabled\nphp-fpm.service enabled'
systemctl() {
  case "$1:$*" in
    list-unit-files:*) printf '%s\n' "$services" ;;
    *--property=MainPID*) case "$2" in php*-fpm.service) echo "${fpm_pid:-0}" ;; *) echo 123 ;; esac ;;
    *--property=OOMScoreAdjust*) echo -500 ;;
    *--property=MemoryCurrent*) echo "${current:-0}" ;;
    *--property=MemoryMax*) echo "${ceiling:-3758096384}" ;;
    *) return 1 ;;
  esac
}
warn() { echo "WARN: $*"; }
fail() { echo "FAIL: $*"; }
# DB aliases and cache aliases must not multiply allowances.
[ "$(host_resource_policy_reserved_bytes 10737418240)" -eq 6979321856 ]
HOST_DB_RESERVED_MB=4096 HOST_CACHE_RESERVED_MB=2048 HOST_FPM_RESERVED_MB=3072 \
  host_resource_policy_verify > "$tmp/warnings"
assert_contains "$tmp/warnings" 'restart pending'
assert_contains "$tmp/warnings" 'FAIL: Combined agent ceiling'
assert_contains "$tmp/warnings" 'exceeds MemTotal'
echo -500 > "$PROC_ROOT/123/oom_score_adj"
host_resource_policy_verify > "$tmp/healthy"
[ ! -s "$tmp/healthy" ]
# Live cgroup usage (page cache, load spikes) never changes the reservations.
[ "$(current=4294967296 host_resource_policy_reserved_bytes 10737418240)" -eq 6979321856 ]
current=4294967296 host_resource_policy_verify > "$tmp/live-usage"
[ ! -s "$tmp/live-usage" ]
ceiling=infinity host_resource_policy_verify > "$tmp/unbounded"
assert_contains "$tmp/unbounded" 'no effective memory ceiling'
# Regression: a 16 GiB host, 60 children, and a roughly 5.2 GiB saturated pool.
# Two sampled workers average 88 MiB; do not count the much larger master.
printf 'MemTotal: 16777216 kB\n' > "$PROC_ROOT/meminfo"
services=$'mariadb.service enabled\nredis.service enabled\nphp8.4-fpm.service enabled\nphp-fpm.service alias'
pool_dir="$PHP_FPM_CONFIG_ROOT/8.4/fpm/pool.d"
mkdir -p "$pool_dir"
printf '[www]\npm.max_children = 60 ; production\nphp_admin_value[memory_limit] = 256M\n' > "$pool_dir/www.conf"
for entry in '200 1 524288' '201 200 81920' '202 200 98304' '203 1 524288'; do
  read -r pid parent rss <<< "$entry"
  mkdir -p "$PROC_ROOT/$pid"
  printf 'PPid:\t%s\nVmRSS:\t%s kB\n' "$parent" "$rss" > "$PROC_ROOT/$pid/status"
  printf 'php-fpm: pool www\0' > "$PROC_ROOT/$pid/cmdline"
done
printf 'php-fpm: master process\0' > "$PROC_ROOT/200/cmdline"
fpm_pid=200
ram=17179869184
[ "$(host_resource_policy_fpm_bytes php8.4-fpm.service)" -eq $((60 * 88 * 1048576)) ]
[ "$(host_resource_policy_reserved_bytes "$ram")" -eq 12923825028 ]
agent_systemd_slice_policy > "$tmp/production"
assert_contains "$tmp/production" 'MemoryMax=4256044156'
assert_contains "$tmp/production" 'MemoryHigh=3830439740'
# A saturated host at upgrade time produces the same slice as an idle one.
current=8589934592 agent_systemd_slice_policy > "$tmp/production-busy"
cmp -s "$tmp/production" "$tmp/production-busy"
current=17179869184 agent_systemd_slice_policy > "$tmp/production-busy"
cmp -s "$tmp/production" "$tmp/production-busy"
ceiling=7730941132 host_resource_policy_verify > "$tmp/old-ceiling"
assert_contains "$tmp/old-ceiling" 'FAIL: Combined agent ceiling'
ceiling=4256044156 host_resource_policy_verify > "$tmp/new-ceiling"
[ ! -s "$tmp/new-ceiling" ]
# Unsampled pools use their own limits, then php.ini, then 128 MiB.
printf '[other]\npm.max_children = 3\n' > "$pool_dir/other.conf"
printf 'memory_limit = 96M\n' > "$pool_dir/../php.ini"
[ "$(fpm_pid=0 host_resource_policy_fpm_bytes php8.4-fpm.service)" -eq $(((60 * 256 + 3 * 96) * 1048576)) ]
printf 'memory_limit = -1\n' > "$pool_dir/../php.ini"
[ "$(fpm_pid=0 host_resource_policy_fpm_bytes php8.4-fpm.service)" -eq $(((60 * 256 + 3 * 128) * 1048576)) ]
HOST_DB_RESERVED_MB=1024 HOST_CACHE_RESERVED_MB=512 HOST_FPM_RESERVED_MB=2048 HOST_OS_RESERVED_MB=2048 \
  agent_systemd_slice_policy > "$tmp/reservation-overrides"
assert_contains "$tmp/reservation-overrides" 'MemoryMax=11274289152'
AGENT_MEMORY_MAX_PERCENT=20 agent_systemd_slice_policy > "$tmp/max-override"
assert_contains "$tmp/max-override" 'MemoryMax=20%'
AGENT_MEMORY_HIGH_PERCENT=10 agent_systemd_slice_policy > "$tmp/high-override"
assert_contains "$tmp/high-override" 'MemoryHigh=10%'
HOST_FPM_RESERVED_MB=16384 agent_systemd_slice_policy > "$tmp/floor"
assert_contains "$tmp/floor" 'MemoryMax=536870912'
assert_contains "$tmp/floor" 'MemoryHigh=483183820'
HOST_FPM_RESERVED_MB=16384 ceiling=536870912 host_resource_policy_verify > "$tmp/floor-warning"
assert_contains "$tmp/floor-warning" 'FAIL: Combined agent ceiling'
# Live reconciliation uses the effective unit value, without restarting anything.
services=$'redis.service enabled\nphp-fpm.service enabled\nvalkey.service enabled'
systemctl() {
  echo "$*" >> "$calls"
  case "$1:$*" in
    list-unit-files:*) printf '%s\n' "$services" ;;
    *--property=MainPID*)
      case "$2" in redis.service) echo 123 ;; php-fpm.service) echo 200 ;; *) echo 0 ;; esac ;;
    *--property=OOMScoreAdjust*)
      case "$2" in redis.service) echo -550 ;; *) echo -300 ;; esac ;;
    daemon-reload:*) echo reload >> "$tmp/order" ;;
    *) return 1 ;;
  esac
}
for entry in '123 1' '200 1' '201 200' '202 201' '300 1'; do
  read -r pid parent <<< "$entry"
  mkdir -p "$PROC_ROOT/$pid"
  printf 'PPid:\t%s\n' "$parent" > "$PROC_ROOT/$pid/status"
  echo 0 > "$PROC_ROOT/$pid/oom_score_adj"
done
choom() {
  echo "$*" >> "$tmp/choom"
  echo apply >> "$tmp/order"
  # Simulate an installed but failing choom for one worker (procfs fallback).
  [ "$4" != 201 ] || return 1
  printf '%s\n' "$2" > "$PROC_ROOT/$4/oom_score_adj"
}
SYSTEMD_UNIT_DIR="$tmp/live-units"
host_resource_policy_reconcile > "$tmp/applied"
[ "$(head -n 1 "$tmp/order")" = reload ]
[ "$(<"$PROC_ROOT/123/oom_score_adj")" = -550 ]
for pid in 200 201 202; do
  [ "$(<"$PROC_ROOT/$pid/oom_score_adj")" = -300 ]
done
[ "$(<"$PROC_ROOT/300/oom_score_adj")" = 0 ]
assert_contains "$tmp/applied" 'PID 201 oom_score_adj: 0 -> -300'
[ "$(wc -l < "$tmp/choom")" -eq 4 ]
reloads="$(grep -c '^daemon-reload$' "$calls")"
host_resource_policy_reconcile
[ "$(wc -l < "$tmp/choom")" -eq 4 ]
# Existing drop-ins must not prevent repairing live drift; dry-run must not act.
echo 0 > "$PROC_ROOT/202/oom_score_adj"
DRY_RUN=true host_resource_policy_reconcile
[ "$(<"$PROC_ROOT/202/oom_score_adj")" = 0 ]
host_resource_policy_verify > "$tmp/worker-warning"
assert_contains "$tmp/worker-warning" '(PID 202); restart pending'
host_resource_policy_reconcile > /dev/null
[ "$(<"$PROC_ROOT/202/oom_score_adj")" = -300 ]
[ "$(grep -c '^daemon-reload$' "$calls")" -eq "$reloads" ]
if grep -Eq '^(restart|try-restart|stop|start) ' "$calls"; then exit 1; fi
# Missing choom also falls back to procfs, and exited processes are harmless.
unset -f choom
choom() { return 127; }
echo 0 > "$PROC_ROOT/123/oom_score_adj"
rm "$PROC_ROOT/201/oom_score_adj"
host_resource_policy_apply_live > /dev/null
[ "$(<"$PROC_ROOT/123/oom_score_adj")" = -550 ]
# Every reconcile logs the computed limits and the inputs they came from.
host_resource_policy_reconcile > "$tmp/reconcile-log"
assert_contains "$tmp/reconcile-log" 'agent slice: MemoryHigh='
assert_contains "$tmp/reconcile-log" 'MemoryMax='
assert_contains "$tmp/reconcile-log" 'MemTotal=17179869184'
assert_contains "$tmp/reconcile-log" 'reserved='
assert_contains "$tmp/reconcile-log" 'AGENT_MEMORY_MAX_PERCENT=default'
assert_contains "$tmp/reconcile-log" 'CPUWeight=20'
assert_contains "$tmp/reconcile-log" 'AGENT_CPU_WEIGHT=default AGENT_CPU_QUOTA_PERCENT=none'
assert_contains "$tmp/reconcile-log" 'agent services: homeboy-daemon MemoryHigh='
assert_contains "$tmp/reconcile-log" 'AGENT_DAEMON_MEMORY_HIGH_PERCENT=default 45'
assert_contains "$tmp/reconcile-log" 'chat bridge MemoryLow='
AGENT_DAEMON_MEMORY_HIGH_PERCENT=30 host_resource_policy_reconcile > "$tmp/reconcile-log"
assert_contains "$tmp/reconcile-log" 'AGENT_DAEMON_MEMORY_HIGH_PERCENT=30'
if AGENT_DAEMON_MEMORY_HIGH_PERCENT=100 host_resource_policy_reconcile >/dev/null 2>&1; then exit 1; fi
AGENT_CPU_WEIGHT=30 AGENT_CPU_QUOTA_PERCENT=400 host_resource_policy_reconcile > "$tmp/reconcile-log"
assert_contains "$tmp/reconcile-log" 'CPUWeight=30 CPUQuota=400%'
assert_contains "$tmp/reconcile-log" 'AGENT_CPU_WEIGHT=30 AGENT_CPU_QUOTA_PERCENT=400'
AGENT_MEMORY_MAX_PERCENT=18 host_resource_policy_reconcile > "$tmp/reconcile-log"
assert_contains "$tmp/reconcile-log" 'MemoryMax=18%'
assert_contains "$tmp/reconcile-log" 'AGENT_MEMORY_MAX_PERCENT=18'
# Host config pins (#976): the reviewed file parses into upgrade.sh flags,
# upgrade.sh routes them to host_resource_policy_flag, and the slice uses them.
W="$ROOT/scripts/wp-coding-agents-upgrade"
eval "$(sed -n '/^host_config_account_valid() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_parse() {/,/^}/p' "$W")"
grep -Fq -- '--agent-memory-max-percent|' "$ROOT/upgrade.sh"
grep -Fq -- '|--agent-cpu-weight|--agent-cpu-quota-percent|' "$ROOT/upgrade.sh"
grep -Fq -- '|--agent-daemon-memory-high-percent|' "$ROOT/upgrade.sh"
grep -Fq 'host_resource_policy_flag "$1" "${2:-}" || exit 1; shift 2' "$ROOT/upgrade.sh"
# Mirror upgrade.sh's argument loop for the resource flags.
apply_host_config() {
  local -a args
  host_config_parse "$1" || return 1
  args=("${HOST_CONFIG_FLAGS[@]}")
  while [ "${#args[@]}" -gt 0 ]; do
    case "${args[0]}" in
      --agent-memory-*|--agent-daemon-*|--agent-cpu-*|--host-*-reserved-mb)
        host_resource_policy_flag "${args[0]}" "${args[1]:-}" || return 1
        args=("${args[@]:2}") ;;
      --self-upgrade-users|--wordpress-chat-agent) args=("${args[@]:2}") ;;
      *) args=("${args[@]:1}") ;;
    esac
  done
}
(
  unset AGENT_MEMORY_HIGH_PERCENT AGENT_MEMORY_MAX_PERCENT
  apply_host_config $'# pinned budget\nAGENT_MEMORY_MAX_PERCENT=18' > /dev/null
  printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" > "$tmp/host-flags"
  assert_contains "$tmp/host-flags" '--agent-memory-max-percent'
  [ "$AGENT_MEMORY_MAX_PERCENT" = 18 ]
  agent_systemd_slice_policy > "$tmp/host-pinned"
  assert_contains "$tmp/host-pinned" 'MemoryMax=18%'
  assert_contains "$tmp/host-pinned" 'MemoryHigh=18%'
)
(
  apply_host_config $'AGENT_MEMORY_HIGH_PERCENT=12\nAGENT_MEMORY_MAX_PERCENT=18\nHOST_DB_RESERVED_MB=2048\nHOST_CACHE_RESERVED_MB=512\nHOST_FPM_RESERVED_MB=3072\nHOST_OS_RESERVED_MB=1024' > /dev/null
  [ "$AGENT_MEMORY_HIGH_PERCENT" = 12 ] && [ "$HOST_DB_RESERVED_MB" = 2048 ]
  [ "$HOST_CACHE_RESERVED_MB" = 512 ] && [ "$HOST_FPM_RESERVED_MB" = 3072 ] && [ "$HOST_OS_RESERVED_MB" = 1024 ]
  agent_systemd_slice_policy > "$tmp/host-pinned"
  assert_contains "$tmp/host-pinned" 'MemoryHigh=12%'
)
(
  unset AGENT_CPU_WEIGHT AGENT_CPU_QUOTA_PERCENT
  apply_host_config $'AGENT_CPU_WEIGHT=15\nAGENT_CPU_QUOTA_PERCENT=400' > /dev/null
  [ "$AGENT_CPU_WEIGHT" = 15 ] && [ "$AGENT_CPU_QUOTA_PERCENT" = 400 ]
  agent_systemd_slice_policy > "$tmp/host-cpu"
  assert_contains "$tmp/host-cpu" 'CPUWeight=15'
  assert_contains "$tmp/host-cpu" 'CPUQuota=400%'
)
(
  unset AGENT_DAEMON_MEMORY_HIGH_PERCENT
  apply_host_config 'AGENT_DAEMON_MEMORY_HIGH_PERCENT=30' > /dev/null
  printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" > "$tmp/host-flags"
  assert_contains "$tmp/host-flags" '--agent-daemon-memory-high-percent'
  [ "$AGENT_DAEMON_MEMORY_HIGH_PERCENT" = 30 ]
  agent_systemd_resource_policy daemon > "$tmp/host-daemon"
  assert_contains "$tmp/host-daemon" 'MemoryHigh=2061584301'
)
# Absent keys pass no resource flags, so the computed default returns.
( host_config_parse '# nothing pinned' > /dev/null; ! printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" | grep -q -- '--agent-memory\|--agent-daemon\|--agent-cpu\|reserved-mb' )
for bad in AGENT_MEMORY_MAX_PERCENT=100 AGENT_MEMORY_MAX_PERCENT=0 AGENT_MEMORY_MAX_PERCENT=18% \
  AGENT_MEMORY_MAX_PERCENT= AGENT_MEMORY_HIGH_PERCENT=abc 'AGENT_MEMORY_MAX_PERCENT=18;id' \
  HOST_DB_RESERVED_MB=-1 HOST_OS_RESERVED_MB=1G HOST_FPM_RESERVED_MB=1234567890 \
  AGENT_MEMORY_LOW_PERCENT=10 $'AGENT_MEMORY_HIGH_PERCENT=50\nAGENT_MEMORY_MAX_PERCENT=18' \
  AGENT_CPU_WEIGHT=0 AGENT_CPU_WEIGHT=10001 AGENT_CPU_WEIGHT= 'AGENT_CPU_WEIGHT=20;id' \
  AGENT_CPU_QUOTA_PERCENT=0 AGENT_CPU_QUOTA_PERCENT=400% AGENT_CPU_QUOTA_PERCENT=1234567 AGENT_CPU_SHARES=10 \
  AGENT_DAEMON_MEMORY_HIGH_PERCENT=0 AGENT_DAEMON_MEMORY_HIGH_PERCENT=100 AGENT_DAEMON_MEMORY_HIGH_PERCENT=45% \
  AGENT_DAEMON_MEMORY_HIGH_PERCENT= 'AGENT_DAEMON_MEMORY_HIGH_PERCENT=45;id' AGENT_DAEMON_MEMORY_MAX_PERCENT=45; do
  if ( host_config_parse "$bad" ) > /dev/null 2>&1; then echo "Accepted host config: $bad"; exit 1; fi
done
for bad in '--agent-memory-max-percent 100' '--agent-memory-high-percent x' '--agent-cpu-weight 0' \
  '--agent-daemon-memory-high-percent 0' '--agent-daemon-memory-high-percent 100' '--agent-daemon-memory-high-percent' \
  '--agent-cpu-weight 10001' '--agent-cpu-quota-percent 0' '--agent-cpu-quota-percent 4x' '--host-db-reserved-mb 1G' '--host-os-reserved-mb'; do
  read -r flag value <<< "$bad"
  if ( host_resource_policy_flag "$flag" "${value:-}" ) 2>/dev/null; then echo "Accepted flag: $bad"; exit 1; fi
done
# Bootstrap (#986): apply validates host config with the freshly fetched
# wrapper, so a key the installed copy does not know rolls out in one upgrade.
grep -Fq 'host_config_collect_flags "$CHECKOUT/scripts/wp-coding-agents-upgrade"' "$W"
apply_body="$(sed -n '/^cmd_apply() {/,/^}/p' "$W")"
printf '%s\n' "$apply_body" | grep -n 'checkout --quiet\|host_config_collect_flags' | head -1 | grep -q 'checkout --quiet'
(
  eval "$(sed -n '/^host_config_parse_with() {/,/^}/p' "$W")"
  log() { :; }
  root_locked() { return 0; }
  SELF=/usr/local/sbin/wp-coding-agents-upgrade
  # The installed parser predates the CPU keys.
  host_config_parse() { case "$1" in *AGENT_CPU_*) return 1 ;; esac; HOST_CONFIG_FLAGS=(--installed); }
  conf=$'AGENT_CPU_WEIGHT=20\nAGENT_CPU_QUOTA_PERCENT=400'
  if host_config_parse_with "$SELF" "$conf"; then echo 'installed parser accepted CPU keys'; exit 1; fi
  host_config_parse_with "$W" "$conf"
  printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" > "$tmp/fetched-flags"
  assert_contains "$tmp/fetched-flags" '--agent-cpu-weight'
  assert_contains "$tmp/fetched-flags" '--agent-cpu-quota-percent'
  grep -qx 400 "$tmp/fetched-flags"
  # Empty arguments (no extra self-upgrade users) survive the round trip.
  [ "${HOST_CONFIG_FLAGS[2]}" = --self-upgrade-users ] && [ -z "${HOST_CONFIG_FLAGS[3]}" ]
  # The fetched wrapper still fails closed on invalid content.
  if host_config_parse_with "$W" 'AGENT_CPU_WEIGHT=0'; then echo 'fetched parser accepted bad weight'; exit 1; fi
  # A fetched wrapper without the subcommand falls back to the installed parser.
  printf '#!/bin/bash\nexit 2\n' > "$tmp/old-wrapper"
  host_config_parse_with "$tmp/old-wrapper" 'DATAMACHINE_WORKER=enabled'
  [ "${HOST_CONFIG_FLAGS[*]}" = --installed ]
)
echo 'PASS: resource policy'
