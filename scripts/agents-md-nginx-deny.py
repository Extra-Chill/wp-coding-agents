#!/usr/bin/env python3
"""Converge the agent Markdown deny in conventional nginx vhost directories."""

import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from typing import NamedTuple


INCLUDE_MARKER = "# Managed by wp-coding-agents: deny root-level agent Markdown"
SNIPPET_NAME = "wp-coding-agents-deny-agent-md.conf"
# Nginx structural delimiters are significant only outside quotes, escapes,
# comments and ${variable} expansions. Retain offsets to avoid reformatting.
TOKEN = re.compile(r'''\s+|\#[^\n]*|[{};]|(?:\\.|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\$\{[^}]*\}|\$(?!\{)|[^\s{};\\"'$])+''')


class Directive(NamedTuple):
    words: list
    start: int
    end: int
    body: object = None
    opening: int = 0


def directives(text):
    stack = [[]]
    pending = []
    offset = 0
    while offset < len(text):
        match = TOKEN.match(text, offset)
        if not match:
            raise ValueError("could not parse nginx directives")
        raw = match[0]
        if raw in ("{", ";"):
            if not pending:
                raise ValueError("empty nginx directive")
            words = [word[1:-1] if word.startswith(('"', "'")) else word
                     for word, _ in pending]
            body = [] if raw == "{" else None
            stack[-1].append(Directive(words, pending[0][1], match.end(), body, match.end()))
            pending.clear()
            if body is not None:
                stack.append(body)
        elif raw == "}":
            if pending or len(stack) == 1:
                raise ValueError("unbalanced nginx block")
            stack.pop()
            stack[-1][-1] = stack[-1][-1]._replace(end=match.end())
        elif not raw[0].isspace() and not raw.startswith("#"):
            pending.append((raw, offset))
        offset = match.end()
    if pending or len(stack) != 1:
        raise ValueError("incomplete nginx directive or block")
    return stack[0]


def values(block, name):
    return [d.words[1:] for d in block.body if d.words[0] == name]


def sockets(server):
    # Treat wildcard and address-specific listeners on the same port as
    # potentially overlapping; separate HTTP and HTTPS blocks are expected.
    result = set()
    for listen in values(server, "listen"):
        if not listen:
            raise ValueError("empty listen directive")
        address = listen[0]
        if address.startswith("unix:"):
            result.add(address)
        else:
            port = address.rsplit(":", 1)[-1] if not address.endswith("]") else ""
            result.add(int(port) if port.isdigit() else 80)
    return result or {80}


def redirect_only(server):
    # Certbot may produce a rootless port 80 companion. It cannot serve
    # files: it redirects the host in an if and has an unconditional return.
    return (not values(server, "include") and not values(server, "location")
            and any(args and args[0] in {"301", "302", "307", "308", "404", "410", "444"}
                    for args in values(server, "return")))


def config_changes(paths, domain, webroot, snippet, config_dir, rule):
    changes = {}
    seen_sockets = set()
    matched = False
    for path in paths:
        # Round-trip all bytes, including CRLF and non-UTF-8 comments.
        text = path.read_bytes().decode("utf-8", "surrogateescape")
        edits = []
        for server in directives(text):
            if server.words != ["server"] or server.body is None:
                continue
            names = values(server, "server_name")
            if not any(name.lower() == domain for entry in names for name in entry):
                continue
            listeners = sockets(server)
            if listeners & seen_sockets:
                raise ValueError(f"ambiguous server_name {domain}: overlapping listeners")
            seen_sockets.update(listeners)
            roots = values(server, "root")
            if not roots and redirect_only(server):
                continue
            if (len(roots) != 1 or len(roots[0]) != 1 or not Path(roots[0][0]).is_absolute()
                    or Path(roots[0][0]).resolve() != webroot):
                raise ValueError(f"ambiguous server_name {domain}: root missing or different in {path}")
            matched = True
            includes = [args for args in values(server, "include") if len(args) == 1
                        and (config_dir / args[0]).resolve() == snippet.resolve()]
            if len(includes) > 1:
                raise ValueError(f"duplicate managed include in {path}")
            if includes:
                continue
            # Migrate the exact inline rule shipped by previous setup releases.
            # Don't remove custom locations, even if they use the same pattern.
            for d in server.body:
                if (d.words == rule.words and d.body is not None
                        and [child.words for child in d.body] == [["return", "404"]]):
                    start = text.rfind("\n", 0, d.start) + 1
                    end = text.find("\n", d.end)
                    if end != -1 and not text[start:d.start].strip() and not text[d.end:end].strip():
                        edits.append((start, end + 1, ""))
                    else:
                        edits.append((d.start, d.end, ""))
            newline = "\r\n" if "\r\n" in text else "\n"
            insert = newline.join(("", "    " + INCLUDE_MARKER, f"    include {snippet};"))
            if not text[server.opening:].startswith(("\n", "\r\n")):
                insert += newline
            edits.append((server.opening, server.opening, insert))
        for start, end, content in sorted(edits, reverse=True):
            text = text[:start] + content + text[end:]
        if edits:
            changes[path] = text.encode("utf-8", "surrogateescape")
    if not matched:
        raise ValueError(f"no server block matches {domain} and {webroot}")
    return changes


def replace(path, data, metadata=None):
    """Replace the real file, not its sites-enabled symlink."""
    fd, name = tempfile.mkstemp(prefix=".wpca-md-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
        if metadata:
            info = metadata.stat()
            os.chown(name, info.st_uid, info.st_gid)
            shutil.copystat(metadata, name)
        else:
            os.chmod(name, 0o644)
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def inside(path, directory):
    return path == directory or directory in path.parents


def converge(domain, site_path, dry_run):
    nginx = os.environ.get("NGINX_BIN") or "nginx"
    systemctl = os.environ.get("SYSTEMCTL_BIN") or "systemctl"
    service = os.environ.get("NGINX_SERVICE") or "nginx"
    test_command = [nginx, "-t"]
    config_file = os.environ.get("NGINX_CONFIG_FILE")
    if config_file:
        test_command.extend(["-c", config_file])
    reload_command = [systemctl, "reload", service]
    base = Path(os.environ.get("NGINX_DIR") or "/etc/nginx")
    config_dir = Path(config_file).parent if config_file else base
    snippet = Path(os.environ.get("NGINX_AGENTS_MD_SNIPPET") or base / "snippets" / SNIPPET_NAME)
    backup_dir = Path(os.environ.get("NGINX_AGENTS_MD_BACKUP_DIR") or "/var/backups/wp-coding-agents/nginx").resolve()
    directories = [Path(os.environ.get("NGINX_SITES_ENABLED_DIR") or base / "sites-enabled"),
                   Path(os.environ.get("NGINX_CONF_D_DIR") or base / "conf.d")]
    if not domain or not site_path:
        raise ValueError("SITE_DOMAIN and SITE_PATH are required")
    if not snippet.is_absolute() or not re.fullmatch(r"/[a-zA-Z0-9_./+-]+", str(snippet)):
        raise ValueError("managed snippet requires a literal absolute nginx include path")
    webroot = Path(site_path).resolve()
    paths = sorted({p.resolve(strict=True) for directory, pattern in zip(directories, ("*", "*.conf"))
                    for p in directory.glob(pattern) if not p.name.startswith(".") and not p.is_dir()})
    if snippet.is_symlink():
        raise ValueError("managed snippet must not be a symlink")
    target = snippet.resolve()
    if any(not p.is_file() for p in paths) or (target.exists() and not target.is_file()):
        raise ValueError("nginx config and snippet must be regular files")
    if (any(inside(p, webroot) for p in [target, backup_dir, *paths])
            or any(inside(backup_dir, d.resolve()) for d in directories) or target in paths):
        raise ValueError("unsafe nginx config, snippet, or backup path")
    snippet_data = (Path(__file__).resolve().parents[1] / "templates" / SNIPPET_NAME).read_bytes()
    rule = directives(snippet_data.decode())[0]
    changes = config_changes(paths, domain.lower(), webroot, snippet, config_dir, rule)
    if not target.exists() or target.read_bytes() != snippet_data:
        changes = {target: snippet_data, **changes}
    if not changes:
        if dry_run:
            print("[dry-run] nginx Markdown deny already in place")
        return
    if dry_run:
        print(f"[dry-run] Would ensure {snippet} and add its include to matching nginx server blocks")
        for path in changes:
            print(f"[dry-run] Would update {path} (backups in {backup_dir})")
        print(f"[dry-run] Would run {shlex.join(test_command)}; restore on failure or run "
              f"{shlex.join(reload_command)} and re-probe")
        return
    if not shutil.which(nginx) or not shutil.which(systemctl) or subprocess.run(
            [systemctl, "is-active", "--quiet", service]).returncode:
        raise ValueError("nginx is not available and active")
    backup_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    backup = Path(tempfile.mkdtemp(prefix="agent-md-", dir=backup_dir))
    originals = {}
    for index, path in enumerate(changes):
        if path.exists():
            saved = backup / str(index) / path.name
            saved.parent.mkdir()
            shutil.copy2(path, saved)
            info = path.stat()
            os.chown(saved, info.st_uid, info.st_gid)
            originals[path] = saved
    (backup / "paths").write_text("".join(f"{saved.relative_to(backup)}\t{path}\n"
                                         for path, saved in originals.items()))
    applied = []
    snippet_directory_created = False
    try:
        if not target.parent.exists():
            target.parent.mkdir()
            snippet_directory_created = True
        for path, data in changes.items():
            replace(path, data, originals.get(path))
            applied.append(path)
        subprocess.run(test_command, check=True)
        subprocess.run(reload_command, check=True)
    except (OSError, subprocess.SubprocessError, KeyboardInterrupt):
        for path in reversed(applied):
            try:
                if path in originals:
                    replace(path, originals[path].read_bytes(), originals[path])
                else:
                    path.unlink()
            except OSError as exc:
                print(f"Could not restore {path}: {exc}", file=sys.stderr)
        if snippet_directory_created:
            target.parent.rmdir()
        print(f"nginx Markdown deny did not converge; backups: {backup}", file=sys.stderr)
        raise
    print(f"Applied nginx Markdown deny for {domain}; backups: {backup}")


if __name__ == "__main__":
    dry_run = sys.argv[3] == "true"
    try:
        converge(sys.argv[1], sys.argv[2], dry_run)
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError, KeyboardInterrupt) as exc:
        prefix = "[dry-run] " if dry_run else ""
        print(f"{prefix}nginx Markdown deny skipped: {exc}", file=sys.stderr)
        sys.exit(1)
