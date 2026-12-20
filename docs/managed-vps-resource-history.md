# Managed VPS resource history

The opt-in `managed-vps` profile installs one host-wide
`wp-coding-agents-resource-sampler.timer`. It runs a one-shot Python process
once a minute on cgroup v2 hosts. It reads cgroup and `/proc` files directly;
there is no resident sampler. To install or repair it on an existing managed VPS:

```bash
sudo ./upgrade.sh --systems-capabilities managed-vps --systems-capabilities-only --wp-path /path/to/wordpress
```

Each run appends two JSONL records with the same UTC timestamp to
`/var/log/wp-coding-agents-resource-sampler/samples.jsonl`: one with a `services`
map keyed by full cgroup path, and one with `host` MemAvailable and SwapFree
(in KiB) and 1/5/15-minute load averages. The sampler walks `system.slice`,
`wp.slice`, and `user.slice` recursively and records `.service` and `.scope`
cgroups using at least 50 MiB of memory plus swap. A parent cgroup can include
a sampled descendant's usage; don't sum the rows to get a host total.

Each service row includes current, swap and peak memory in bytes, task count,
memory event deltas (`high`, `max`, `oom_kill`), and memory, CPU and I/O PSI
(`avg10` and `avg60` for `some` and `full` where available). Unavailable metrics
are `null`. Deltas are also `null` when there is no comparable previous sample
(e.g. after reboot, cgroup recreation, or a gap below the cutoff) or a counter
decreases. No missed samples are backfilled.

The log is root-readable and listed in the profile's `log_paths`. The existing
logrotate timer checks it every five minutes; rotation is daily or when the
log exceeds 100 MiB at a check, with up to seven archives and archives older
than seven days pruned on rotation. Frequent size-based rotations can shorten
history. The sampler opens the log anew on each run, so rotation doesn't need
to stop it.

## Who grew between two samples?

Use `sudo` (or run as root) and set `t1` and `t2` to the desired UTC times.
This command picks the last service sample at or before each time, then ranks
cgroups observed in both by their memory-plus-swap change in bytes:

```bash
sudo sh -c 'zcat -f /var/log/wp-coding-agents-resource-sampler/samples.jsonl*' | jq -s --arg t1 '2026-12-20T16:10:00Z' --arg t2 '2026-12-20T16:20:00Z' 'def at($t): map(select(has("services") and .timestamp <= $t)) | max_by(.timestamp).services; def bytes: .memory_bytes + (.swap_bytes // 0); at($t1) as $a | at($t2) as $b | [$b // {} | to_entries[] | .key as $k | select($a[$k] != null) | {cgroup: $k, growth_bytes: ((.value | bytes) - ($a[$k] | bytes))}] | sort_by(-.growth_bytes)'
```

Missing cgroups are not assumed to have been at zero: they may have existed
below the cutoff or outside the sampled slices. Use `./verify.sh --site-path
/path/to/wordpress` to check installed artifacts and the timer state, and
`journalctl -u wp-coding-agents-resource-sampler.service` to investigate runtime
failures.
