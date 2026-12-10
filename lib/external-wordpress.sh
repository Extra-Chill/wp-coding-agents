#!/bin/bash
# External WordPress control transport for runtimes attached to a site they do not host.

runtime_project_root() {
  printf '%s' "${RUNTIME_PROJECT_ROOT:-$SITE_PATH}"
}

external_wordpress_control_command() {
  printf '%s' "$(runtime_project_root)/.wp-coding-agents/bin/wp-control"
}

external_wordpress_site_exec_command() {
  printf '%s' "$(runtime_project_root)/.wp-coding-agents/bin/site-exec"
}

# Launcher that starts the chat bridge with the external site mapping. The bot
# token is read from ROADIE_BOT_TOKEN_FILE, so no credential seeding helper.
external_wordpress_bridge_command() {
  printf '%s' "$(runtime_project_root)/.wp-coding-agents/bin/roadie"
}

external_wordpress_prepare_transport() {
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] || return 0
  [ -n "${RUNTIME_PROJECT_ROOT:-}" ] || error "--external-wordpress requires --runtime-project-root or RUNTIME_PROJECT_ROOT"
  [ -n "${WORDPRESS_PATH:-}" ] || error "--external-wordpress requires --wordpress-path or WORDPRESS_PATH"
  [ -n "${WP_CONTROL_TRANSPORT_JSON:-}" ] || error "--external-wordpress requires WP_CONTROL_TRANSPORT_JSON, a JSON argv array"
  [ -z "${WORDPRESS_MOUNT:-}" ] || [[ "$WORDPRESS_MOUNT" == /* ]] || error "--wordpress-mount must be an absolute path"
  if [ -n "${HOST_GUIDANCE_FILE:-}" ]; then
    [[ "$HOST_GUIDANCE_FILE" == /* ]] || error "--host-guidance must be an absolute path: $HOST_GUIDANCE_FILE"
    [ -f "$HOST_GUIDANCE_FILE" ] && [ -r "$HOST_GUIDANCE_FILE" ] || error "--host-guidance file is missing or unreadable: $HOST_GUIDANCE_FILE"
  fi
  if [ -n "${SITE_EXEC_TRANSPORT_JSON:-}" ]; then
    wp_cli_transport_parse_json "$SITE_EXEC_TRANSPORT_JSON" || error "SITE_EXEC_TRANSPORT_JSON must be a non-empty JSON array of non-empty strings without NUL bytes"
  fi
  wp_cli_transport_set_json "$WP_CONTROL_TRANSPORT_JSON"
  WP_CONTROL_TRANSPORT=("${WP_CLI_TRANSPORT[@]}")

  if [ "${DRY_RUN:-false}" != true ]; then
    mkdir -p "$RUNTIME_PROJECT_ROOT"
    RUNTIME_PROJECT_ROOT=$(cd "$RUNTIME_PROJECT_ROOT" && pwd)
    local control_dir control_command bridge_command profile_file
    control_command="$(external_wordpress_control_command)"
    bridge_command="$(external_wordpress_bridge_command)"
    control_dir="${control_command%/*}"
    profile_file="$(runtime_project_root)/.wp-coding-agents/wordpress.json"
    if [ -L "$(runtime_project_root)/.wp-coding-agents" ]; then
      error "Refusing external runtime state through a symlink: $(runtime_project_root)/.wp-coding-agents"
    fi
    mkdir -p "$control_dir"
    cp "$SCRIPT_DIR/scripts/wp-control-transport.py" "$control_command"
    # The wrapper exists only when the runtime supplies a transport, so AGENTS.md never names a
    # command that cannot run.
    if [ -n "${SITE_EXEC_TRANSPORT_JSON:-}" ]; then
      cp "$SCRIPT_DIR/scripts/site-exec-transport.py" "$(external_wordpress_site_exec_command)"
      chmod 0755 "$(external_wordpress_site_exec_command)"
    else
      rm -f "$(external_wordpress_site_exec_command)"
    fi
    # Commands under their usual names that reach the site the fast way; a runtime opts in by
    # putting this directory first on the agent's PATH. `wp` is wp-control. The searches need both
    # the mount and site-exec: they run mounted-site searches on the host.
    local tools_dir name
    tools_dir="$(runtime_project_root)/.wp-coding-agents/site-tools"
    rm -rf "$tools_dir"
    mkdir -p "$tools_dir"
    ln -s ../bin/wp-control "$tools_dir/wp"
    if [ -n "${WORDPRESS_MOUNT:-}" ] && [ -n "${SITE_EXEC_TRANSPORT_JSON:-}" ]; then
      cp "$SCRIPT_DIR/scripts/site-search.py" "$tools_dir/grep"
      chmod 0755 "$tools_dir/grep"
      for name in egrep fgrep find rg; do
        ln -s grep "$tools_dir/$name"
      done
    fi
    rm -f "$control_dir/kimaki" "$control_dir/kimaki-seed-credential"
    chmod 0755 "$control_command"
    # The bridge launcher exists only when this install runs the Roadie chat bridge.
    if [ "${INSTALL_CHAT:-false}" = true ] && [ "${CHAT_BRIDGE:-}" = roadie ]; then
      cp "$SCRIPT_DIR/scripts/external-wordpress-roadie.py" "$bridge_command"
      chmod 0755 "$bridge_command"
    else
      rm -f "$bridge_command"
    fi
    python3 - "$profile_file" "$WORDPRESS_PATH" "${WORDPRESS_USER:-}" "${WORDPRESS_MOUNT:-}" <<'PY'
import json, sys
path, wordpress_path, wordpress_user, wordpress_mount = sys.argv[1:]
with open(path, "w", encoding="utf-8") as stream:
    json.dump(
        {"wordpress_path": wordpress_path, "wordpress_user": wordpress_user, "wordpress_mount": wordpress_mount},
        stream,
        indent=2,
    )
    stream.write("\n")
PY
  fi
}

external_wordpress_wp_cmd() {
  local attempt=1 delay=1
  while [ "$attempt" -le 5 ]; do
    if wp_cmd "$@" </dev/null; then
      return 0
    fi
    [ "$attempt" -lt 5 ] || return 1
    sleep "$delay"
    attempt=$((attempt + 1))
    delay=$((delay * 2))
  done
}

# Materialize remote Data Machine files locally. Validated paths cannot escape
# the runtime project, and the transport value is never rendered into files.
external_wordpress_project_context() {
  [ "${EXTERNAL_WORDPRESS:-false}" = true ] || return 0
  [ "${DRY_RUN:-false}" = true ] && return 0
  local root parent generations lock lock_owner attempts staging generation raw paths filename layer needs_read content
  local with_content=true agent_args=()
  [ -z "${AGENT_SLUG:-}" ] || agent_args=("--agent=$AGENT_SLUG")
  root="$(runtime_project_root)/.wp-coding-agents/context"
  parent="${root%/*}"
  generations="$parent/context-generations"
  lock="$parent/context.lock"
  if [ -L "$parent" ] || [ -L "$generations" ]; then
    error "Refusing projected context through a symlinked runtime state directory"
  fi
  if [ -e "$root" ] && [ ! -L "$root" ]; then
    error "Refusing to replace non-managed projected context: $root"
  fi
  mkdir -p "$parent"
  lock_owner="${BASHPID:-$$}"
  attempts=0
  while ! mkdir "$lock" 2>/dev/null; do
    if [ -L "$lock" ]; then
      error "Refusing projected context lock through a symlink: $lock"
    fi
    local recorded_owner=""
    [ ! -f "$lock/pid" ] || recorded_owner=$(<"$lock/pid")
    if [ -n "$recorded_owner" ] && ! kill -0 "$recorded_owner" 2>/dev/null; then
      rm -f "$lock/pid"
      rmdir "$lock" 2>/dev/null || true
      continue
    fi
    attempts=$((attempts + 1))
    [ "$attempts" -lt 200 ] || error "Timed out waiting for projected context lock"
    sleep 0.05
  done
  printf '%s\n' "$lock_owner" > "$lock/pid"

  # A caller that already fetched the context, such as a control plane that
  # reads it over REST, passes it in and spares a WordPress boot here.
  # Otherwise the listing also validates the external WordPress connection.
  # Remove the plain listing and per-file reads once the minimum Data Machine
  # supports --with-content. Older releases may reject the flag or omit the
  # content key.
  if [ -n "${EXTERNAL_WORDPRESS_CONTEXT_FILE:-}" ]; then
    raw="$(<"$EXTERNAL_WORDPRESS_CONTEXT_FILE")" || error "Could not read the supplied Data Machine context file: $EXTERNAL_WORDPRESS_CONTEXT_FILE"
  elif ! raw="$(wp_cmd datamachine memory injectable-files --with-content --format=json "${agent_args[@]}" </dev/null 2>/dev/null)"; then
    with_content=false
    raw="$(external_wordpress_wp_cmd datamachine memory injectable-files --format=json "${agent_args[@]}" 2>/dev/null)" || error "Could not list injectable Data Machine context through the external control transport. Check that WordPress is reachable and installed and Data Machine is active."
  fi
  mkdir -p "$generations"
  staging=$(mktemp -d "$generations/.tmp.XXXXXX") || error "Could not create projected context staging directory"
  paths=$(python3 - "$staging" "$with_content" 3<<<"$raw" <<'PY'
import json
import os
from pathlib import Path
import re
import sys

staging = Path(sys.argv[1])
with_content = sys.argv[2] == "true"
with os.fdopen(3, encoding="utf-8") as stream:
    raw = stream.read()
# Ignore transport notices around the JSON array, including on compact output.
start = re.search(r"^\[", raw, re.MULTILINE)
if not start:
    raise SystemExit("External Data Machine context listing returned no JSON")
entries, _ = json.JSONDecoder().raw_decode(raw, start.start())

# Only validated path metadata goes back to Bash, never embedded content.
for item in entries:
    if not isinstance(item, dict):
        continue
    filename, layer = item.get("filename"), item.get("layer")
    if not isinstance(filename, str) or not isinstance(layer, str):
        continue
    if filename in ("", ".") or ".." in filename or any(c in filename for c in "/\0\t\n"):
        raise SystemExit(f"Unsafe injectable context filename: {filename!r}")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", layer):
        raise SystemExit(f"Unsafe injectable context layer: {layer!r}")
    destination = staging / layer / filename
    destination.parent.mkdir(exist_ok=True)
    needs_read = not with_content or "content" not in item
    if not needs_read:
        # Match the per-file read, which ends the file with exactly one newline.
        destination.write_bytes((item["content"].rstrip("\n") + "\n").encode("utf-8"))
    print(filename, layer, int(needs_read), sep="\t")
PY
  ) || error "Could not materialize injectable Data Machine context"
  DM_AGENT_FILES=""
  while IFS=$'\t' read -r filename layer needs_read; do
    [ -n "$filename" ] || continue
    if [ "$needs_read" = 1 ]; then
      content="$(external_wordpress_wp_cmd datamachine memory read "$filename" "${agent_args[@]}" 2>/dev/null)" || error "Could not read injectable Data Machine context '$filename' through the external control transport"
      printf '%s\n' "$content" > "$staging/$layer/$filename"
    fi
    DM_AGENT_FILES="${DM_AGENT_FILES}${DM_AGENT_FILES:+$'\n'}.wp-coding-agents/context/$layer/$filename"
  done <<< "$paths"
  [ -n "$DM_AGENT_FILES" ] || error "External Data Machine context listing contains no file paths"
  # Activate from a plainly named generation: the hidden staging directory is
  # renamed before the symlink switch, so the link never targets a .tmp path.
  generation="generation-${staging##*/.tmp.}"
  python3 - "$root" "$parent" "$generations" "$staging" "$generation" <<'PY' || error "Could not atomically activate projected Data Machine context"
import os
import shutil
import sys

root, parent, generations, staging, generation = sys.argv[1:]
if os.path.islink(parent) or os.path.islink(generations):
    raise SystemExit(1)
if os.path.lexists(root) and not os.path.islink(root):
    raise SystemExit(1)
target = os.path.join(generations, generation)
if os.path.lexists(target):
    raise SystemExit(1)
os.rename(staging, target)

temporary_link = os.path.join(parent, f".context-link.{os.getpid()}")
try:
    os.symlink(os.path.join("context-generations", generation), temporary_link)
    os.replace(temporary_link, root)
finally:
    if os.path.lexists(temporary_link):
        os.unlink(temporary_link)

for entry in os.scandir(generations):
    if entry.name == generation:
        continue
    if entry.is_symlink() or not entry.is_dir(follow_symlinks=False):
        os.unlink(entry.path)
    else:
        shutil.rmtree(entry.path)
PY
  rm -f "$lock/pid"
  rmdir "$lock"
}
