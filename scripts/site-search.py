#!/usr/bin/env python3
"""Run grep, egrep, fgrep, find or rg on the WordPress host when it searches only the mounted site.

Installed as .wp-coding-agents/site-search/<name>; the name it is invoked as is the command it runs.
Searches of the mount run through the site-exec transport, where the files are, with the mount
translated to the host path and back. Everything else execs the real local binary unchanged.
"""

import json
import os
import re
import signal
import subprocess
import sys
import threading

NAME = os.path.basename(sys.argv[0])
ARGS = sys.argv[1:]
OWN_DIR = os.path.dirname(os.path.realpath(__file__))
NULL_FLAGS = {"-Z", "--null", "-print0"}
SH_CD = 'cd "$1" && shift && exec "$@"'


def run_locally() -> None:
    own = os.path.realpath(os.path.dirname(os.path.abspath(sys.argv[0])))
    for entry in os.environ.get("PATH", os.defpath).split(os.pathsep):
        entry = entry or "."
        if os.path.realpath(entry) in (own, OWN_DIR):
            continue
        candidate = os.path.join(entry, NAME)
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            os.execv(candidate, [NAME, *ARGS])
    print(f"{NAME}: command not found", file=sys.stderr)
    raise SystemExit(127)


def load_settings():
    try:
        with open(os.path.join(os.path.dirname(OWN_DIR), "wordpress.json"), encoding="utf-8") as stream:
            profile = json.load(stream)
        transport = json.loads(os.environ.get("SITE_EXEC_TRANSPORT_JSON", ""))
    except (OSError, ValueError):
        return None
    wordpress_path = str(profile.get("wordpress_path") or "").rstrip("/")
    mount = str(profile.get("wordpress_mount") or "").rstrip("/")
    if not wordpress_path or not mount:
        return None
    if not isinstance(transport, list) or not transport or any(not isinstance(v, str) or not v for v in transport):
        return None
    return wordpress_path, mount, transport


def working_directory() -> str:
    cwd = os.getcwd()
    logical = os.environ.get("PWD", "")
    try:
        if logical.startswith("/") and os.path.samefile(logical, cwd):
            return os.path.normpath(logical)
    except OSError:
        pass
    return cwd


def under(path: str, root: str) -> bool:
    return path == root or path.startswith(root + "/")


def searches_only_mount(mount: str, cwd: str) -> bool:
    touches_mount = under(cwd, mount)
    for arg in ARGS:
        if under(arg, mount):
            touches_mount = True
            continue
        if not arg:
            continue
        resolved = os.path.normpath(os.path.join(cwd, arg))
        if not under(resolved, mount) and os.path.lexists(resolved):
            return False
    return touches_mount


def uses_null_records() -> bool:
    for arg in ARGS:
        if arg in NULL_FLAGS:
            return True
        if NAME != "find" and arg.startswith("-") and not arg.startswith("--") and "Z" in arg[1:]:
            return True
    return False


def rewrite_stdout(stream, out, wordpress_path: bytes, mount: bytes, separators: bytes) -> None:
    def translate(record: bytes) -> bytes:
        if record.startswith(wordpress_path):
            rest = record[len(wordpress_path):]
            if rest[:1] in (b"", b"/", b":", b"\n", b"\0"):
                return mount + rest
        return record

    other = b"[^" + re.escape(separators) + b"]"
    records = re.compile(other + b"*[" + re.escape(separators) + b"]")
    pending = b""
    while True:
        chunk = os.read(stream.fileno(), 65536)
        if not chunk:
            break
        pending += chunk
        cut = max(pending.rfind(bytes([separator])) for separator in separators)
        if cut < 0:
            continue
        complete, pending = pending[:cut + 1], pending[cut + 1:]
        out.write(b"".join(translate(record) for record in records.findall(complete)))
        out.flush()
    if pending:
        out.write(translate(pending))
        out.flush()


def rewrite_stderr(stream, out, old: bytes, new: bytes) -> None:
    for line in iter(stream.readline, b""):
        out.write(line.replace(old, new))
        out.flush()


def run_on_host(wordpress_path: str, mount: str, transport: list, cwd: str) -> int:
    args = [wordpress_path + arg[len(mount):] if under(arg, mount) else arg for arg in ARGS]
    if under(cwd, mount):
        command = [*transport, "sh", "-c", SH_CD, "sh", wordpress_path + cwd[len(mount):], NAME, *args]
    else:
        command = [*transport, NAME, *args]
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        return 255
    errors = threading.Thread(
        target=rewrite_stderr,
        args=(process.stderr, sys.stderr.buffer, (wordpress_path + "/").encode(), (mount + "/").encode()),
    )
    errors.start()
    separators = b"\n\0" if uses_null_records() else b"\n"
    rewrite_stdout(process.stdout, sys.stdout.buffer, wordpress_path.encode(), mount.encode(), separators)
    errors.join()
    status = process.wait()
    return 128 - status if status < 0 else status


def main() -> None:
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
    settings = load_settings()
    if settings is None:
        run_locally()
    wordpress_path, mount, transport = settings
    cwd = working_directory()
    if not searches_only_mount(mount, cwd):
        run_locally()
    if NAME == "rg":
        print("rg: the mounted site is searched on its host, which has no rg; use grep -r, which runs there", file=sys.stderr)
        raise SystemExit(2)
    status = run_on_host(wordpress_path, mount, transport, cwd)
    if status == 255:
        print(f"{NAME}: the site-exec transport failed; searching the mount locally instead", file=sys.stderr)
        sys.stderr.flush()
        run_locally()
    raise SystemExit(status)


if __name__ == "__main__":
    main()
