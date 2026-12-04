#!/usr/bin/env python3
"""Run one command on the WordPress host through the environment-supplied site-exec transport."""

import json
import os
import sys


def fail(message: str) -> None:
    print(f"site-exec: {message}", file=sys.stderr)
    raise SystemExit(2)


try:
    transport = json.loads(os.environ.get("SITE_EXEC_TRANSPORT_JSON", ""))
except json.JSONDecodeError:
    fail("SITE_EXEC_TRANSPORT_JSON is not valid JSON")

if not isinstance(transport, list) or not transport or any(not isinstance(value, str) or not value for value in transport):
    fail("SITE_EXEC_TRANSPORT_JSON must be a non-empty argv array")

if len(sys.argv) < 2:
    fail("usage: site-exec <command> [args...]")

command = [*transport, *sys.argv[1:]]
os.execvpe(command[0], command, os.environ)
