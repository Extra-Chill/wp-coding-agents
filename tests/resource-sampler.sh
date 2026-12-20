#!/bin/bash
# Exercise managed VPS convergence and sample the installed script against procfs fixtures.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/systems-capabilities.sh"

SYSTEMS_CAPABILITIES_PROFILE=managed-vps
SYSTEMS_CAPABILITIES_PROFILE_ROOT="$TMP/profiles"
SYSTEMS_CAPABILITIES_LIB_DIR="$TMP/lib with spaces"
SYSTEMS_CAPABILITIES_BIN_DIR="$TMP/bin"
SYSTEMS_CAPABILITIES_JOURNALD_FILE="$TMP/journald.conf"
SYSTEMS_CAPABILITIES_LOGROTATE_DIR="$TMP/logrotate"
SYSTEMS_CAPABILITIES_SYSTEMD_DIR="$TMP/systemd"
SYSTEMS_CAPABILITIES_SUDOERS_DIR="$TMP/sudoers"
SYSTEMS_CAPABILITIES_PHP_ETC_DIR="$TMP/php"
SYSTEMS_CAPABILITIES_NATIVE_PACKAGES=""
SYSTEMS_CAPABILITIES_EUID=0
SITE_PATH="$TMP/site"
SERVICE_GROUP=root
LOCAL_MODE=false
DRY_RUN=true
codebox_database_apply() { :; }
composer_provision_apply() { :; }
chown() { :; }
file_owner() { echo root; }
file_group() { echo root; }
systemctl() {
  printf '%s\n' "$*" >> "$TMP/systemctl"
  case "$1" in is-enabled|is-active) [ ! -f "$TMP/timer-disabled" ] ;; esac
}
fail() { echo "  FAIL $*" >&2; exit 1; }

sampler="$(systems_capabilities_sampler_script)"
service="$(systems_capabilities_sampler_unit_file service)"
timer="$(systems_capabilities_sampler_unit_file timer)"
rotation="$(systems_capabilities_sampler_logrotate_file)"
unit="$SYSTEMS_CAPABILITIES_SAMPLER_UNIT"
log="$(systems_capabilities_sampler_log)"
systems_capabilities_apply > "$TMP/apply"
[ ! -e "$service" ] && [ ! -e "$TMP/systemctl" ] || fail "dry-run changed host state"
DRY_RUN=false
systems_capabilities_apply > "$TMP/apply"
grep -Fxq 'OnCalendar=minutely' "$timer"
grep -Fxq 'AccuracySec=1s' "$timer"
grep -Fxq "Unit=$unit.service" "$timer"
grep -Fxq 'WantedBy=timers.target' "$timer"
grep -Fxq 'Type=oneshot' "$service"
grep -Fxq "ExecStart=/usr/bin/python3 \"$sampler\" --log $log --state %t/$unit/previous.json" "$service"
grep -Fxq 'RuntimeDirectoryPreserve=yes' "$service"
grep -Fxq "$log {" "$rotation"
for rule in daily 'rotate 7' 'maxage 7' 'create 0640 root root' 'maxsize 100M'; do
  grep -Fxq "    $rule" "$rotation"
done
python3 - "$(systems_capabilities_profile_file)" "$log" <<'PY'
import json, sys
with open(sys.argv[1]) as profile:
    assert json.load(profile)["log_paths"].count(sys.argv[2]) == 1
PY
grep -Fxq "enable --now $unit.timer" "$TMP/systemctl"
grep -Fxq daemon-reload "$TMP/systemctl"
grep -Fq '"status":"healthy"' "$TMP/apply"
: > "$TMP/systemctl"
systems_capabilities_apply > "$TMP/apply"
if grep -Eq 'daemon-reload|restart' "$TMP/systemctl"; then fail "converged apply reloads units"; fi
printf '\nOnCalendar=hourly\n' >> "$timer"
touch "$TMP/timer-disabled"
if drift="$(systems_capabilities_status)"; then fail "sampler drift reported healthy"; fi
for label in sampler_timer sampler_timer_not_enabled sampler_timer_not_active; do
  grep -Fq "\"$label\"" <<< "$drift"
done
rm "$TMP/timer-disabled"
systems_capabilities_apply > "$TMP/apply"
grep -Fxq "restart $unit.timer" "$TMP/systemctl"
grep -Fq '"status":"healthy"' "$TMP/apply"
echo "  ok   managed VPS convergence installs, checks and repairs the sampler"

cg="$TMP/cgroup"
mkdir -p "$TMP/proc" "$cg"
touch "$cg/cgroup.controllers"
printf 'MemAvailable: 123456 kB\nSwapFree: 65432 kB\n' > "$TMP/proc/meminfo"
printf '0.12 0.34 0.56 1/33 1222\n' > "$TMP/proc/loadavg"
db=system.slice/db.service
worker=wp.slice/wp-site.slice/worker.service
session=user.slice/user-1000.slice/session-1.scope
for group in "$db" "$worker" "$session" user.slice/tiny.scope system.slice/not-a-unit; do
  mkdir -p "$cg/$group"
  printf '52428800\n' > "$cg/$group/memory.current"
done
printf '31457280\n' > "$cg/$worker/memory.current"
printf '25165824\n' > "$cg/$worker/memory.swap.current"
printf '52428799\n' > "$cg/user.slice/tiny.scope/memory.current"
printf '62914560\n' > "$cg/$db/memory.peak"
printf '12\n' > "$cg/$db/pids.current"
printf 'high 7\nmax 3\noom_kill 0\n' > "$cg/$db/memory.events"
printf 'high 10\n' > "$cg/$session/memory.events"
for resource in memory cpu io; do
  printf 'some avg10=0.12 avg60=0.34 avg300=1.00 total=123\nfull avg10=0.01 avg60=0.02 avg300=0.10 total=2\n' > "$cg/$db/$resource.pressure"
done
sample() {
  python3 "$sampler" --cgroup-root "$cg" --proc-root "$TMP/proc" --log "$TMP/samples.jsonl" --state "$TMP/previous.json"
}
sample
printf 'high 9\nmax 1\noom_kill 1\n' > "$cg/$db/memory.events"
# Keep the old directory around to ensure the recreated scope has a new inode.
mv "$cg/$session" "$TMP/old-session"
mkdir "$cg/$session"
printf '52428800\n' > "$cg/$session/memory.current"
printf 'high 99\n' > "$cg/$session/memory.events"
rm -r "$cg/$worker"
mv "$TMP/samples.jsonl" "$TMP/samples.jsonl.1"
sample
python3 - "$TMP" "$db" "$worker" "$session" <<'PY'
import json, re, sys
from pathlib import Path
root, db, worker, session = sys.argv[1:]

def records(file):
    services, host = [json.loads(line) for line in (Path(root) / file).read_text().splitlines()]
    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", services["timestamp"])
    assert host["timestamp"] == services["timestamp"]
    assert host["host"] == {"mem_available_kib": 123456, "swap_free_kib": 65432, "loadavg": [0.12, 0.34, 0.56]}
    return services["services"]

first = records("samples.jsonl.1")
assert set(first) == {db, worker, session}
assert first[worker]["memory_bytes"] == 31457280 and first[worker]["swap_bytes"] == 25165824
assert first[db] == {
    "memory_bytes": 52428800, "swap_bytes": None, "peak_bytes": 62914560, "pids": 12,
    "memory_events_delta": {"high": None, "max": None, "oom_kill": None},
    "psi": dict.fromkeys(("memory", "cpu", "io"), {
        "some": {"avg10": 0.12, "avg60": 0.34}, "full": {"avg10": 0.01, "avg60": 0.02},
    }),
}
second = records("samples.jsonl")
assert set(second) == {db, session}
assert second[db]["memory_events_delta"] == {"high": 2, "max": None, "oom_kill": 1}
assert second[session]["memory_events_delta"]["high"] is None
assert set(json.loads((Path(root) / "previous.json").read_text())) == {db, session}
PY
sample
[ "$(wc -l < "$TMP/samples.jsonl")" -eq 4 ] || fail "sampler did not append both records"
echo "  ok   samples include recursive groups, host totals and reset-safe deltas across log rotation"
echo "resource-sampler: all assertions passed"
