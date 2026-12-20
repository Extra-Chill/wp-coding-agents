#!/usr/bin/env python3
"""Append a managed VPS resource snapshot using only cgroup v2 and procfs."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path

MIN_BYTES = 50 * 1024 * 1024
SLICES = ("system.slice", "wp.slice", "user.slice")
EVENTS = ("high", "max", "oom_kill")


def read(path):
    try:
        return path.read_text()
    except OSError:
        # Controllers can be unavailable, or a cgroup can disappear mid-sample.
        return ""


def integer(value):
    try:
        return int(value)
    except (ValueError, TypeError):
        return None


def counters(text):
    return {fields[0].rstrip(":"): integer(fields[1])
            for line in text.splitlines() if len(fields := line.split()) >= 2}


def pressure(path):
    result = {}
    for line in read(path).splitlines():
        kind, _, fields = line.partition(" ")
        if kind not in ("some", "full"):
            continue
        values = dict(field.split("=", 1) for field in fields.split() if "=" in field)
        try:
            result[kind] = {key: float(values[key]) for key in ("avg10", "avg60")}
        except (KeyError, ValueError):
            continue
    return result or None


def group_samples(root, previous):
    groups, state = {}, {}
    for slice_name in SLICES:
        for parent, dirs, _ in os.walk(root / slice_name):
            for name in sorted(dirs):
                if not name.endswith((".service", ".scope")):
                    continue
                path = Path(parent) / name
                if path.is_symlink():
                    continue
                current = integer(read(path / "memory.current"))
                swap = integer(read(path / "memory.swap.current"))
                if current is None or current + (swap or 0) < MIN_BYTES:
                    continue
                try:
                    identity = path.stat().st_ino
                except FileNotFoundError:
                    continue
                key = str(path.relative_to(root))
                before = previous.get(key, {})
                events = counters(read(path / "memory.events"))
                deltas = dict.fromkeys(EVENTS)
                if before.get("inode") == identity:
                    for event in EVENTS:
                        old, new = before["events"].get(event), events.get(event)
                        if old is not None and new is not None and new >= old:
                            deltas[event] = new - old
                state[key] = {"inode": identity, "events": events}
                groups[key] = {
                    "memory_bytes": current,
                    "swap_bytes": swap,
                    "peak_bytes": integer(read(path / "memory.peak")),
                    "memory_events_delta": deltas,
                    "psi": {resource: pressure(path / f"{resource}.pressure")
                            for resource in ("memory", "cpu", "io")},
                    "pids": integer(read(path / "pids.current")),
                }
    return groups, state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cgroup-root", type=Path, default=Path("/sys/fs/cgroup"))
    parser.add_argument("--proc-root", type=Path, default=Path("/proc"))
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--state", type=Path, required=True)
    args = parser.parse_args()
    if not (args.cgroup_root / "cgroup.controllers").is_file():
        parser.exit(1, "Resource sampling requires cgroup v2\n")

    try:
        previous = json.loads(args.state.read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        previous = {}
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    groups, state = group_samples(args.cgroup_root, previous)
    meminfo = counters(read(args.proc_root / "meminfo"))
    loadavg = read(args.proc_root / "loadavg").split()[:3]
    records = [
        {"timestamp": timestamp, "services": groups},
        {"timestamp": timestamp, "host": {
            "mem_available_kib": meminfo.get("MemAvailable"),
            "swap_free_kib": meminfo.get("SwapFree"),
            "loadavg": [float(load) for load in loadavg] or None,
        }},
    ]
    with args.log.open("a") as log:
        log.write("".join(json.dumps(record, separators=(",", ":")) + "\n" for record in records))
    # Keep only the previous sample. The private runtime directory is cleared on reboot.
    temp_state = args.state.with_suffix(".tmp")
    temp_state.write_text(json.dumps(state))
    temp_state.replace(args.state)


if __name__ == "__main__":
    main()
