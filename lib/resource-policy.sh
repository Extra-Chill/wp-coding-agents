#!/bin/bash
# Generic host resource policy. systemd percentages are relative to MemTotal.
# Keep these finite: infinity/zero would defeat the production-host boundary.
# Per-service lines for units in the agent slice. $1 is the service role:
#   daemon  Cook execution (homeboy-daemon): its own MemoryHigh, a share of the
#           slice's, so its bursts are throttled alone. Throttle only: no
#           MemoryMax, so a Cook step slows down instead of being OOM-killed.
#   bridge  chat bridge (roadie): MemoryLow, a share of the slice's MemoryHigh,
#           so reclaim under slice pressure spares its working set.
# Anything else (or no role) only joins the slice.
agent_systemd_resource_policy() {
  local role="${1:-}" line
  printf 'Slice=wp-coding-agents.slice\n'
  case "$role" in
    daemon|bridge)
      line="$(agent_systemd_service_memory_policy "$role")" || return $?
      printf '%s\n' "$line" ;;
  esac
}

# Default shares of the slice MemoryHigh. Together they stay under 100%, so the
# bridge's protected working set fits beside a throttled daemon.
AGENT_DAEMON_MEMORY_HIGH_DEFAULT_PERCENT=45
AGENT_BRIDGE_MEMORY_LOW_PERCENT=50
# Reserve one third of the existing Cook allocation for the daemon (15% of
# slice MemoryHigh by default); the rest goes to jobs.
agent_systemd_daemon_memory_low_bytes() {
  local cook_budget="$1"
  printf '%s\n' "$((cook_budget / 3))"
}

# Homeboy uses this RSS override for jobs/memory.max at startup and for the
# sampled runner guard if delegation fails. Never set it to zero (unlimited).
agent_systemd_delegated_daemon_memory_policy() {
  local cook_budget="$1" low
  low="$(agent_systemd_daemon_memory_low_bytes "$cook_budget")"
  [ "$low" -gt 0 ] || { echo 'Cannot split the Cook memory budget' >&2; return 1; }
  printf 'MemoryLow=%s\nEnvironment=HOMEBOY_RUNNER_RESOURCE_GUARD_RSS_BYTES=%s\n' \
    "$low" "$((cook_budget - low))"
}

agent_systemd_supports_delegate_subgroup() {
  local version
  # Query PID 1, not the client binary (a package upgrade can leave them skewed).
  version="$(systemctl show --property=Version --value 2>/dev/null)" || return 1
  [[ "$version" =~ ^([0-9]{1,5})([.~-]|$) ]] && [ "$((10#${BASH_REMATCH[1]}))" -ge 254 ]
}

# Effective slice MemoryHigh in bytes (a percent override is relative to RAM).
agent_systemd_slice_high_bytes() {
  local policy high ram
  policy="$(agent_systemd_slice_policy)" || return $?
  high="$(sed -n 's/^MemoryHigh=//p' <<< "$policy")"
  if [[ "$high" =~ ^([0-9]+)%$ ]]; then
    ram="$(host_resource_policy_memtotal)" || {
      echo 'Cannot size agent services: MemTotal unavailable' >&2
      return 1
    }
    high=$((ram * 10#${BASH_REMATCH[1]} / 100))
  fi
  [[ "$high" =~ ^[1-9][0-9]*$ ]] || { echo 'Cannot size agent services: no slice MemoryHigh' >&2; return 1; }
  printf '%s\n' "$high"
}

agent_systemd_service_memory_policy() {
  local role="$1" percent high
  percent="${AGENT_DAEMON_MEMORY_HIGH_PERCENT:-}"
  if [ -n "$percent" ] && ! host_resource_policy_valid_percent "$percent"; then
    echo 'Invalid AGENT_DAEMON_MEMORY_HIGH_PERCENT: expected an integer from 1 to 99 (percent of the slice MemoryHigh)' >&2
    return 1
  fi
  high="$(agent_systemd_slice_high_bytes)" || return $?
  case "$role" in
    daemon)
      percent="${percent:-$AGENT_DAEMON_MEMORY_HIGH_DEFAULT_PERCENT}"
      printf 'MemoryHigh=%s\n' "$((high * 10#$percent / 100))" ;;
    bridge)
      printf 'MemoryLow=%s\n' "$((high * AGENT_BRIDGE_MEMORY_LOW_PERCENT / 100))" ;;
    *) echo "Unknown agent service role: $role" >&2; return 1 ;;
  esac
}

agent_systemd_slice_policy() {
  local high="${AGENT_MEMORY_HIGH_PERCENT:-}" max="${AGENT_MEMORY_MAX_PERCENT:-}"
  local ram reserved floor ceiling throttle default_high
  if { [ -n "$high" ] && ! host_resource_policy_valid_percent "$high"; } ||
     { [ -n "$max" ] && ! host_resource_policy_valid_percent "$max"; }; then
    echo 'Invalid agent memory percentages: expected integers from 1 to 99' >&2
    return 1
  fi
  if [ -n "$max" ]; then
    max=$((10#$max))
    high="${high:-$((max < 40 ? max : 40))}"
    ceiling=$max throttle=$((10#$high))
    high="$throttle%" max="$max%"
  else
    ram="$(host_resource_policy_memtotal)" || {
      echo 'Cannot size agent slice: MemTotal unavailable' >&2
      return 1
    }
    reserved="$(host_resource_policy_reserved_bytes "$ram")" || return $?
    # Keep some room for maintenance even on overcommitted hosts. Verify
    # still fails if that floor (or an override) overcommits physical RAM.
    floor=$((ram / 10 < 536870912 ? ram / 10 : 536870912))
    ceiling=$((ram - reserved > floor ? ram - reserved : floor))
    if [ -n "$high" ]; then
      throttle=$((ram * 10#$high / 100))
      high="$((10#$high))%"
    else
      default_high=$((ram * 40 / 100))
      throttle=$((default_high < ceiling * 9 / 10 ? default_high : ceiling * 9 / 10))
      high=$throttle
    fi
    max=$ceiling
  fi
  if [ "$throttle" -gt "$ceiling" ]; then
    echo 'Invalid agent memory policy: MemoryHigh exceeds MemoryMax' >&2
    return 1
  fi
  printf 'MemoryHigh=%s\nMemoryMax=%s\n' "$high" "$max"
  agent_systemd_cpu_policy
}

# Agents yield CPU to host services (default weight 100) under contention but
# still use idle CPU. An optional quota hard-caps the slice, in percent of one
# CPU (400 = four cores).
agent_systemd_cpu_policy() {
  local weight="${AGENT_CPU_WEIGHT:-20}" quota="${AGENT_CPU_QUOTA_PERCENT:-}"
  if ! host_resource_policy_valid_cpu_weight "$weight"; then
    echo 'Invalid AGENT_CPU_WEIGHT: expected an integer from 1 to 10000' >&2
    return 1
  fi
  if [ -n "$quota" ] && ! host_resource_policy_valid_cpu_quota "$quota"; then
    echo 'Invalid AGENT_CPU_QUOTA_PERCENT: expected a positive integer percent of one CPU' >&2
    return 1
  fi
  printf 'CPUWeight=%s\n' "$((10#$weight))"
  [ -z "$quota" ] || printf 'CPUQuota=%s%%\n' "$((10#$quota))"
}

host_resource_policy_valid_cpu_weight() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] && [ "$((10#$1))" -ge 1 ] && [ "$((10#$1))" -le 10000 ]
}

host_resource_policy_valid_cpu_quota() {
  [[ "$1" =~ ^[0-9]{1,6}$ ]] && [ "$((10#$1))" -gt 0 ]
}

host_resource_policy_valid_percent() {
  [[ "$1" =~ ^[0-9]{1,2}$ ]] && [ "$((10#$1))" -gt 0 ]
}

host_resource_policy_memtotal() {
  local ram
  ram="$(awk '/^MemTotal:/ {printf "%.0f", $2 * 1024; exit}' "${PROC_ROOT:-/proc}/meminfo" 2>/dev/null)" || return 1
  [[ "$ram" =~ ^[1-9][0-9]*$ ]] || return 1
  printf '%s\n' "$ram"
}

host_resource_policy_services() {
  [ "${PLATFORM:-linux}" != mac ] || return 0
  command -v systemctl >/dev/null 2>&1 || return 0
  systemctl list-unit-files --type=service --no-legend --no-pager 2>/dev/null |
    awk '$1 ~ /^(mariadb|mysql|mysqld|redis-server|redis|valkey|valkey-server|php-fpm|php[0-9.]+-fpm)\.service$/ {
      if ($1 ~ /^php/ && $2 == "alias") next
      print $1
    }'
}

host_has_local_database() {
  host_resource_policy_services | grep -Eq '^(mariadb|mysql|mysqld)\.service$'
}

host_resource_policy_reconcile() {
  [ "${PLATFORM:-linux}" != mac ] && [ "${LOCAL_MODE:-false}" != true ] || return 0
  local unit score file content changed=false policy daemon bridge protection='' ancestor daemon_policy daemon_low
  policy="$(agent_systemd_slice_policy)" || return $?
  daemon="$(agent_systemd_service_memory_policy daemon)" || return $?
  bridge="$(agent_systemd_service_memory_policy bridge)" || return $?
  log "agent slice: ${policy//$'\n'/ } from $(agent_systemd_slice_inputs)"
  daemon_policy="$daemon"
  if agent_systemd_supports_delegate_subgroup; then
    daemon_policy="$(agent_systemd_delegated_daemon_memory_policy "${daemon#MemoryHigh=}")" || return $?
    daemon_low="${daemon_policy%%$'\n'*}"
    daemon_low="${daemon_low#MemoryLow=}"
    # memory.low is hierarchical: carry the sum of the daemon and bridge
    # allocations through each ancestor, not just the leaf slice.
    protection="MemoryLow=$((daemon_low + ${bridge#MemoryLow=}))"
  fi
  log "agent services: homeboy-daemon ${daemon_policy//$'\n'/ } (AGENT_DAEMON_MEMORY_HIGH_PERCENT=${AGENT_DAEMON_MEMORY_HIGH_PERCENT:-default $AGENT_DAEMON_MEMORY_HIGH_DEFAULT_PERCENT}); chat bridge $bridge ($AGENT_BRIDGE_MEMORY_LOW_PERCENT% of slice MemoryHigh)"
  file="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/wp-coding-agents.slice"
  content="$(printf '[Unit]\nDescription=Combined managed agent resource budget\n[Slice]\n%s\n' "$policy"; [ -z "$protection" ] || printf '%s\n' "$protection")"
  if [ ! -f "$file" ] || [ "$(<"$file")" != "$content" ]; then
    run_cmd mkdir -p "$(dirname "$file")" || return $?
    write_file "$file" "$content" || return $?
    changed=true
  fi
  # systemd nests wp-coding-agents.slice as wp.slice/wp-coding.slice/..., and
  # CPUWeight only competes among siblings. The weight that reaches host
  # services in system.slice is wp.slice's, so pin it there too. CPUQuota
  # caps correctly on the leaf.
  file="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/wp.slice.d/wp-coding-agents-cpu.conf"
  content="$(printf '[Slice]\n%s\n' "$(grep '^CPUWeight=' <<< "$policy")")"
  if [ ! -f "$file" ] || [ "$(<"$file")" != "$content" ]; then
    run_cmd mkdir -p "$(dirname "$file")" || return $?
    write_file "$file" "$content" || return $?
    changed=true
  fi
  for ancestor in wp.slice wp-coding.slice; do
    file="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/$ancestor.d/wp-coding-agents-memory.conf"
    if [ -z "$protection" ]; then
      if [ -f "$file" ]; then
        run_cmd rm -f "$file" || return $?
        changed=true
      fi
      continue
    fi
    content="$(printf '[Slice]\n%s\n' "$protection")"
    if [ ! -f "$file" ] || [ "$(<"$file")" != "$content" ]; then
      run_cmd mkdir -p "$(dirname "$file")" || return $?
      write_file "$file" "$content" || return $?
      changed=true
    fi
  done
  while IFS= read -r unit; do
    [ -n "$unit" ] || continue
    case "$unit" in
      mariadb.service|mysql.service|mysqld.service) score=-600 ;;
      redis*.service|valkey*.service) score=-500 ;;
      *) score=-300 ;;
    esac
    file="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}/$unit.d/wp-coding-agents-oom.conf"
    content="$(printf '[Service]\nOOMScoreAdjust=%s\n' "$score")"
    if [ -f "$file" ] && [ "$(<"$file")" = "$content" ]; then continue; fi
    run_cmd mkdir -p "$(dirname "$file")" || return $?
    write_file "$file" "$content" || return $?
    changed=true
  done < <(host_resource_policy_services)
  if [ "$changed" = true ]; then run_cmd systemctl daemon-reload || return $?; fi
  # Also repair running processes when the drop-ins were already up to date.
  host_resource_policy_apply_live
}

# Snapshot descendants from procfs, including children spawned by worker threads.
# Always include the main PID even if it exits during the snapshot.
host_resource_policy_pids() {
  printf '%s\n' "$1"
  awk -v root="$1" '
    $1 == "PPid:" {
      split(FILENAME, path, "/")
      parent[path[length(path) - 1]] = $2
    }
    END {
      seen[root] = 1
      do {
        changed = 0
        for (pid in parent) {
          if (!seen[pid] && seen[parent[pid]]) {
            seen[pid] = 1
            print pid
            changed = 1
          }
        }
      } while (changed)
    }
  ' "${PROC_ROOT:-/proc}"/[0-9]*/status 2>/dev/null
}

host_resource_policy_apply_live() {
  [ "${PLATFORM:-linux}" != mac ] && [ "${LOCAL_MODE:-false}" != true ] || return 0
  # Do not invoke choom or open procfs for writing in dry-run mode.
  [ "${DRY_RUN:-false}" != true ] || return 0
  local unit main pid configured live file
  while IFS= read -r unit; do
    main="$(systemctl show "$unit" --property=MainPID --value 2>/dev/null)" || continue
    [[ "$main" =~ ^[1-9][0-9]*$ ]] || continue
    configured="$(systemctl show "$unit" --property=OOMScoreAdjust --value 2>/dev/null)" || continue
    [[ "$configured" =~ ^-?[0-9]+$ ]] || continue
    while IFS= read -r pid; do
      file="${PROC_ROOT:-/proc}/$pid/oom_score_adj"
      [ -r "$file" ] || continue
      live="$(<"$file")"
      [ "$live" != "$configured" ] || continue
      if choom -n "$configured" -p "$pid" 2>/dev/null ||
         { printf '%s\n' "$configured" > "$file"; } 2>/dev/null; then
        log "$unit PID $pid oom_score_adj: $live -> $configured (live, no restart)"
      elif [ -e "$file" ]; then
        log "WARNING: $unit PID $pid could not apply oom_score_adj=$configured"
      fi
    done < <(host_resource_policy_pids "$main")
  done < <(host_resource_policy_services)
}

# Output each configured pool's max workers and its optional PHP memory limit.
# Later assignments to a pool win, and admin values override ordinary values.
host_resource_policy_fpm_pools() {
  awk '
    { sub(/[;#].*$/, ""); gsub(/^[[:space:]]+|[[:space:]]+$/, "") }
    /^\[.*\]$/ { pool = substr($0, 2, length($0) - 2); next }
    pool != "" && pool != "global" && /=/ {
      key = value = $0
      sub(/[[:space:]]*=.*/, "", key)
      sub(/^[^=]*=[[:space:]]*/, "", value)
      if (key == "pm.max_children") children[pool] = value
      if (key == "php_value[memory_limit]") limit[pool] = value
      if (key == "php_admin_value[memory_limit]") admin[pool] = value
    }
    END {
      for (pool in children)
        if (children[pool] ~ /^[0-9]+$/ && length(children[pool]) <= 6 && children[pool]+0 > 0)
          printf "%d\t%s\t%s\n", children[pool], pool, (pool in admin ? admin[pool] : limit[pool])
    }
  ' "$@"
}

host_resource_policy_php_size() {
  local value="${1//\"/}" factor=1
  [[ "$value" =~ ^([0-9]{1,9})([kKmMgG]?)$ ]] || return 1
  case "${BASH_REMATCH[2]}" in
    [kK]) factor=1024 ;;
    [mM]) factor=1048576 ;;
    [gG]) factor=1073741824 ;;
  esac
  local bytes=$((10#${BASH_REMATCH[1]} * factor))
  [ "$bytes" -gt 0 ] && [ "$bytes" -le 1099511627776 ] || return 1
  printf '%s\n' "$bytes"
}

host_resource_policy_fpm_bytes() {
  local unit="$1" version="${1#php}" dir="${PHP_FPM_CONFIG_ROOT:-/etc/php}" conf
  local main pid title pool rss children limit worker workers ini_limit='' total=0
  local -a configs=()
  local -A samples=() count=()
  version="${version%-fpm.service}"
  [ "$unit" = php-fpm.service ] || dir="$dir/$version"
  dir="$dir/fpm"
  for conf in "$dir"/pool.d/*.conf; do
    [ ! -r "$conf" ] || configs+=("$conf")
  done
  [ "${#configs[@]}" -gt 0 ] || return 1
  main="$(systemctl show "$unit" --property=MainPID --value 2>/dev/null)" || main=0
  if [[ "$main" =~ ^[1-9][0-9]*$ ]]; then
    while IFS= read -r pid; do
      [ "$pid" != "$main" ] || continue
      IFS= read -r -d '' title 2>/dev/null < "${PROC_ROOT:-/proc}/$pid/cmdline" || continue
      [[ "$title" == 'php-fpm: pool '?* ]] || continue
      pool="${title#php-fpm: pool }"
      rss="$(awk '$1 == "VmRSS:" && $2 ~ /^[0-9]+$/ {print $2; exit}' "${PROC_ROOT:-/proc}/$pid/status" 2>/dev/null)" || continue
      [[ "$rss" =~ ^[1-9][0-9]*$ ]] || continue
      samples["$pool"]=$(( ${samples[$pool]:-0} + rss * 1024 ))
      count["$pool"]=$(( ${count[$pool]:-0} + 1 ))
    done < <(host_resource_policy_pids "$main")
  fi
  if [ -r "$dir/php.ini" ]; then
    ini_limit="$(awk '/^[[:space:]]*memory_limit[[:space:]]*=/ {
      sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:];#].*$/, ""); value=$0
    } END {print value}' "$dir/php.ini")"
  fi
  while IFS=$'\t' read -r children pool limit; do
    workers="${count[$pool]:-0}"
    if [ "$workers" -gt 0 ]; then
      worker=$(( (${samples[$pool]} + workers - 1) / workers ))
    else
      worker="$(host_resource_policy_php_size "${limit:-$ini_limit}")" || worker=134217728
    fi
    total=$((total + children * worker))
  done < <(host_resource_policy_fpm_pools "${configs[@]}")
  [ "$total" -gt 0 ] || return 1
  printf '%s\n' "$total"
}

host_resource_policy_mib_bytes() {
  if [ -z "$1" ]; then
    printf '%s\n' "$2"
    return 0
  fi
  if ! [[ "$1" =~ ^[0-9]{1,9}$ ]]; then
    echo 'Invalid host memory reservation (expected MiB)' >&2
    return 1
  fi
  printf '%s\n' "$((10#$1 * 1048576))"
}

# Conservative co-tenant allowances plus OS/daemon headroom, one
# "<name>\t<bytes>" line each. DB/cache aliases count once. Sized only from
# configured inputs (defaults, FPM pool math, HOST_*_RESERVED_MB), never from
# live cgroup usage, so the same host config always yields the same slice.
host_resource_policy_reservations() {
  local ram="$1" unit class reserve seen=' ' headroom
  headroom=$((ram * 8 / 100 > 1073741824 ? ram * 8 / 100 : 1073741824))
  reserve="$(host_resource_policy_mib_bytes "${HOST_OS_RESERVED_MB:-}" "$headroom")" || return $?
  printf 'os\t%s\n' "$reserve"
  while IFS= read -r unit; do
    case "$unit" in
      mariadb.service|mysql.service|mysqld.service) class=db ;;
      redis*.service|valkey*.service) class=cache ;;
      *) class="$unit" ;;
    esac
    [[ "$seen" != *" $class "* ]] || continue
    seen+="$class "
    case "$class" in
      db) reserve="$(host_resource_policy_mib_bytes "${HOST_DB_RESERVED_MB:-}" "$((ram * 25 / 100))")" || return $? ;;
      cache) reserve="$(host_resource_policy_mib_bytes "${HOST_CACHE_RESERVED_MB:-}" "$((ram * 10 / 100))")" || return $? ;;
      *)
        if [ -n "${HOST_FPM_RESERVED_MB:-}" ]; then
          reserve="$(host_resource_policy_mib_bytes "$HOST_FPM_RESERVED_MB")" || return $?
        else
          # Retain the legacy allowance for nonstandard/missing pool configs.
          reserve="$(host_resource_policy_fpm_bytes "$unit")" || reserve=$((ram * 20 / 100))
        fi ;;
    esac
    printf '%s\t%s\n' "${class%.service}" "$reserve"
  done < <(host_resource_policy_services)
}

host_resource_policy_reserved_bytes() {
  local lines name bytes total=0
  lines="$(host_resource_policy_reservations "$1")" || return $?
  while IFS=$'\t' read -r name bytes; do
    [ -n "$name" ] || continue
    total=$((total + bytes))
  done <<< "$lines"
  echo "$total"
}

# One line describing what the slice was sized from, for the reconcile log.
agent_systemd_slice_inputs() {
  local ram lines name bytes out
  out="AGENT_MEMORY_HIGH_PERCENT=${AGENT_MEMORY_HIGH_PERCENT:-default} AGENT_MEMORY_MAX_PERCENT=${AGENT_MEMORY_MAX_PERCENT:-default}"
  out+=" AGENT_CPU_WEIGHT=${AGENT_CPU_WEIGHT:-default} AGENT_CPU_QUOTA_PERCENT=${AGENT_CPU_QUOTA_PERCENT:-none}"
  ram="$(host_resource_policy_memtotal)" || { printf '%s MemTotal=unavailable\n' "$out"; return 0; }
  out+=" MemTotal=$ram"
  if [ -z "${AGENT_MEMORY_MAX_PERCENT:-}" ]; then
    lines="$(host_resource_policy_reservations "$ram" 2>/dev/null)" || lines=''
    out+=" reserved=$(host_resource_policy_reserved_bytes "$ram" 2>/dev/null || echo invalid)"
    while IFS=$'\t' read -r name bytes; do
      [ -n "$name" ] && out+=" $name=$bytes"
    done <<< "$lines"
  fi
  printf '%s\n' "$out"
}

# Map an upgrade.sh resource flag to its environment variable. Host config
# (scripts/wp-coding-agents-upgrade) pins the slice budget through these.
host_resource_policy_flag() {
  local flag="$1" value="$2" var
  case "$flag" in
    --agent-memory-high-percent) var=AGENT_MEMORY_HIGH_PERCENT ;;
    --agent-memory-max-percent) var=AGENT_MEMORY_MAX_PERCENT ;;
    --agent-daemon-memory-high-percent) var=AGENT_DAEMON_MEMORY_HIGH_PERCENT ;;
    --agent-cpu-weight) var=AGENT_CPU_WEIGHT ;;
    --agent-cpu-quota-percent) var=AGENT_CPU_QUOTA_PERCENT ;;
    --host-db-reserved-mb) var=HOST_DB_RESERVED_MB ;;
    --host-cache-reserved-mb) var=HOST_CACHE_RESERVED_MB ;;
    --host-fpm-reserved-mb) var=HOST_FPM_RESERVED_MB ;;
    --host-os-reserved-mb) var=HOST_OS_RESERVED_MB ;;
    *) echo "Unknown resource policy flag: $flag" >&2; return 1 ;;
  esac
  case "$var" in
    AGENT_MEMORY_*|AGENT_DAEMON_MEMORY_HIGH_PERCENT) host_resource_policy_valid_percent "$value" || {
      echo "Invalid $flag: expected an integer from 1 to 99" >&2; return 1; } ;;
    AGENT_CPU_WEIGHT) host_resource_policy_valid_cpu_weight "$value" || {
      echo "Invalid $flag: expected an integer from 1 to 10000" >&2; return 1; } ;;
    AGENT_CPU_QUOTA_PERCENT) host_resource_policy_valid_cpu_quota "$value" || {
      echo "Invalid $flag: expected a positive integer percent of one CPU" >&2; return 1; } ;;
    *) [[ "$value" =~ ^[0-9]{1,9}$ ]] || {
      echo "Invalid $flag: expected MiB" >&2; return 1; } ;;
  esac
  printf -v "$var" '%s' "$value"
  export "${var?}"
}

# warn() and fail() belong to the verifier; these probes are testable with
# synthetic procfs and systemctl, without touching running data services.
host_resource_policy_verify() {
  [ "${PLATFORM:-linux}" != mac ] || return 0
  command -v systemctl >/dev/null 2>&1 || return 0
  local unit main pid configured live ram reserved ceiling
  while IFS= read -r unit; do
    main="$(systemctl show "$unit" --property=MainPID --value 2>/dev/null)" || continue
    [[ "$main" =~ ^[1-9][0-9]*$ ]] || continue
    configured="$(systemctl show "$unit" --property=OOMScoreAdjust --value 2>/dev/null)" || continue
    while IFS= read -r pid; do
      [ -r "${PROC_ROOT:-/proc}/$pid/oom_score_adj" ] || continue
      live="$(<"${PROC_ROOT:-/proc}/$pid/oom_score_adj")"
      if [ -n "$configured" ] && [ "$live" != "$configured" ]; then
        warn "$unit live oom_score_adj=$live differs from unit OOMScoreAdjust=$configured (PID $pid); restart pending"
      fi
    done < <(host_resource_policy_pids "$main")
  done < <(host_resource_policy_services)
  ram="$(host_resource_policy_memtotal)" || return 0
  reserved="$(host_resource_policy_reserved_bytes "$ram")" || { warn 'Invalid host memory reservations'; return 0; }
  ceiling="$(systemctl show wp-coding-agents.slice --property=MemoryMax --value 2>/dev/null)" || ceiling=infinity
  case "$ceiling" in
    ''|infinity|0|18446744073709551615) warn 'Combined agent slice has no effective memory ceiling; run upgrade.sh' ;;
    *)
      if [[ "$ceiling" =~ ^[0-9]+$ ]] && [ "$ceiling" -gt "$((ram - reserved))" ]; then
        fail "Combined agent ceiling ($ceiling bytes) plus host reservations ($reserved bytes, including OS headroom) exceeds MemTotal ($ram bytes)"
      fi ;;
  esac
}

# Read the effective property, including operator drop-ins, not just our file.
agent_systemd_memory_ceiling_present() {
  local ceiling
  ceiling="$(systemctl show "$1" --property=MemoryMax --value 2>/dev/null)" || return 1
  case "$ceiling" in ''|infinity|0|18446744073709551615) return 1 ;; esac
  return 0
}
