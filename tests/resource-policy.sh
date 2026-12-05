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
    show) printf '%s\n' "${ceiling:-infinity}" ;;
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
if AGENT_MEMORY_MAX_PERCENT=infinity agent_systemd_slice_policy 2>/dev/null; then exit 1; fi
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
# Check all templates retain the shared rendering call.
for template in bridges/roadie.sh services/homeboy-daemon.sh services/datamachine-worker.sh; do
  assert_contains "$ROOT/$template" 'resource_policy="$(agent_systemd_resource_policy)"'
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
[ ! -e "$SYSTEMD_UNIT_DIR/ssh.service.d" ]
[ "$(grep -c '^daemon-reload$' "$calls")" -eq 1 ]
host_resource_policy_reconcile
[ "$(grep -c '^daemon-reload$' "$calls")" -eq 1 ]
# Repair drift, preserving unrelated operator drop-ins.
echo '# operator' > "$SYSTEMD_UNIT_DIR/mariadb.service.d/operator.conf"
echo 'stale' > "$SYSTEMD_UNIT_DIR/mariadb.service.d/wp-coding-agents-oom.conf"
host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/mariadb.service.d/operator.conf" '# operator'
assert_contains "$SYSTEMD_UNIT_DIR/mariadb.service.d/wp-coding-agents-oom.conf" 'OOMScoreAdjust=-600'
AGENT_MEMORY_HIGH_PERCENT=35 AGENT_MEMORY_MAX_PERCENT=50 host_resource_policy_reconcile
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryHigh=35%'
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryMax=50%'
# Invalid overrides must not write a partial slice.
if AGENT_MEMORY_MAX_PERCENT=100 host_resource_policy_reconcile 2>/dev/null; then exit 1; fi
assert_contains "$SYSTEMD_UNIT_DIR/wp-coding-agents.slice" 'MemoryMax=50%'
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
# Live cgroup usage above the configured allowance also reduces headroom.
current=4294967296 host_resource_policy_verify > "$tmp/live-usage"
assert_contains "$tmp/live-usage" 'FAIL: Combined agent ceiling'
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
echo 'PASS: resource policy'
