#!/bin/bash
# Homeboy project registration plus optional WordPress extension readiness.

HOMEBOY_EXTENSIONS_SOURCE_DEFAULT="https://github.com/Extra-Chill/homeboy-extensions.git"
HOMEBOY_WORDPRESS_READY=false

homeboy_slugify() {
  printf '%s' "$1" | sed 's|https\?://||; s|/.*$||; s|\..*$||' | \
    tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9-]/-/g; s/--*/-/g; s/^-//; s/-$//'
}

# Managed non-root installs must not depend on a root-owned Homeboy binary. The
# system binary is only a seed; all managed operations and guidance use this
# service-owned path after provisioning.
homeboy_uses_service_owned_bin() {
  [ "${LOCAL_MODE:-false}" != true ] \
    && [ "${EXTERNAL_WORDPRESS:-false}" != true ] \
    && [ -n "${SERVICE_USER:-}" ] \
    && [ "$SERVICE_USER" != root ] \
    && [ -n "${SERVICE_HOME:-}" ]
}

homeboy_service_bin() {
  printf '%s' "${WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN:-/usr/local/lib/wp-coding-agents/bin/homeboy}"
}

# Provisioning may mutate only the dedicated wp-coding-agents prefix. In
# particular, a full-path override must never turn SERVICE_HOME/.local or an
# arbitrary operator-owned directory into a root-chowned prefix.
homeboy_path_has_no_symlink_components() {
  local path="$1" current="" component
  [[ "$path" = /* ]] || return 1
  local -a components=()
  IFS='/' read -r -a components <<< "${path#/}"
  for component in "${components[@]}"; do
    [ -n "$component" ] || continue
    current="$current/$component"
    [ ! -L "$current" ] || return 1
  done
}

homeboy_managed_prefix_safe() {
  local target="$1" service_home target_dir prefix parent owner mode mode_value
  [[ "$target" = /* ]] || return 1
  target="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$target")" || return 1
  homeboy_path_has_no_symlink_components "$target" || return 1
  [ "$(basename "$target")" = homeboy ] || return 1
  target_dir="$(dirname "$target")"
  [ "$(basename "$target_dir")" = bin ] || return 1
  prefix="$(dirname "$target_dir")"
  [ "$(basename "$prefix")" = wp-coding-agents ] || return 1
  [ ! -L "$target" ] && [ ! -L "$target_dir" ] && [ ! -L "$prefix" ] || return 1

  service_home="${SERVICE_HOME:-}"
  if [ -n "$service_home" ]; then
    service_home="$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$service_home")" || return 1
    case "$target" in "$service_home"/*) return 1 ;; esac
  fi

  parent="$(dirname "$prefix")"
  [ -d "$parent" ] || return 1
  owner="$(file_owner "$parent" 2>/dev/null)" || return 1
  [ "$owner" = root ] || return 1
  mode="$(file_mode "$parent" 2>/dev/null)" || return 1
  mode_value="$(python3 -c 'import sys; print(int(sys.argv[1], 8))' "$mode" 2>/dev/null)" || return 1
  if (( mode_value & 0022 )); then
    # A root-owned sticky parent such as /tmp is safe for a root-created child;
    # writable non-sticky parents are not trusted for managed prefix creation.
    (( mode_value & 01000 )) || return 1
  fi
  if [ -e "$prefix" ]; then
    [ -d "$prefix" ] || return 1
    owner="$(file_owner "$prefix" 2>/dev/null)" || return 1
    [ "$owner" = root ] || return 1
    mode="$(file_mode "$prefix" 2>/dev/null)" || return 1
    mode_value="$(python3 -c 'import sys; print(int(sys.argv[1], 8))' "$mode" 2>/dev/null)" || return 1
    (( (mode_value & 0022) == 0 )) || return 1
  fi
}

# Search a service PATH without changing the caller's PATH or interpreting
# relative/empty entries against the upgrade's working directory.
homeboy_path_bin() {
  local path="$1" dir candidate
  while [ -n "$path" ]; do
    dir="${path%%:*}"
    case "$path" in
      *:*) path="${path#*:}" ;;
      *) path="" ;;
    esac
    case "$dir" in
      /*) candidate="${dir%/}/homeboy" ;;
      *) continue ;;
    esac
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 0
}

# Read the installed LaunchAgent, not launchd or the upgrade job's environment.
homeboy_launchd_bin() {
  [ -n "${HOME:-}" ] || return 0
  local plist="$HOME/Library/LaunchAgents/com.wp.roadie.plist" service_path
  [ -f "$plist" ] && [ -r "$plist" ] || return 0
  service_path="$(python3 - "$plist" 2>/dev/null <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    path = plistlib.load(file)["EnvironmentVariables"]["PATH"]
if isinstance(path, str):
    print(path)
PY
  )" || return 0
  homeboy_path_bin "$service_path"
}

homeboy_system_bin() {
  local candidate
  candidate="${WP_CODING_AGENTS_HOMEBOY_SYSTEM_BIN:-}"
  if [ -f "$candidate" ] && [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  candidate="$(command -v homeboy 2>/dev/null || true)"
  if [ -f "$candidate" ] && [ -x "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  candidate="$(homeboy_launchd_bin)"
  if [ -n "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  if [ -n "${HOME:-}" ]; then
    homeboy_path_bin "$HOME/.cargo/bin"
  fi
}

homeboy_service_bin_ready() {
  local target target_dir target_owner dir_owner dir_mode dir_mode_value
  target="$(homeboy_service_bin)"
  target_dir="$(dirname "$target")"
  [ -f "$target" ] && [ ! -L "$target" ] && [ -x "$target" ] || return 1
  target_owner="$(file_owner "$target" 2>/dev/null)" || return 1
  [ "$target_owner" = "$SERVICE_USER" ] || return 1
  dir_owner="$(file_owner "$target_dir" 2>/dev/null)" || return 1
  [ "$dir_owner" = "$SERVICE_USER" ] || return 1
  dir_mode="$(file_mode "$target_dir" 2>/dev/null)" || return 1
  dir_mode_value="$(python3 -c 'import sys; print(int(sys.argv[1], 8))' "$dir_mode" 2>/dev/null)" || return 1
  (( (dir_mode_value & 0300) == 0300 ))
}

homeboy_bin() {
  if homeboy_uses_service_owned_bin && homeboy_service_bin_ready; then
    homeboy_service_bin
  else
    homeboy_system_bin
  fi
}

homeboy_service_install_managed_binary() {
  local target_dir="$1" target="$2" seed="$3" target_mode="$4" target_owner="$5"
  local service_script='set -eu
directory=$1 target=$2 seed=$3 target_mode=$4
service_user=$5 target_owner=$6
chmod 0755 "$directory"
if [ -f "$target" ] && [ ! -L "$target" ] && [ -x "$target" ] && [ "$target_mode" = 755 ] && [ "$target_owner" = "$service_user" ]; then
  exit 0
fi
source=$seed
if [ -f "$target" ] && [ ! -L "$target" ] && [ -x "$target" ] && [ "$target_owner" != "$service_user" ]; then
  [ -r "$target" ] || { echo "Existing Homeboy is not readable by $service_user: $target" >&2; exit 1; }
  source=$target
elif [ -f "$target" ] && [ ! -L "$target" ] && [ -x "$target" ] && [ -r "$target" ] && [ "$target_mode" != 755 ]; then
  source=$target
fi
[ -n "$source" ] && [ -r "$source" ] || exit 0
temporary=$(mktemp "$directory/.homeboy.XXXXXX")
trap '\''rm -f "$temporary"'\'' EXIT
install -m 0755 "$source" "$temporary"
mv -f "$temporary" "$target"
'
  local service_path="$target_dir:$PATH"

  if [ "$(id -u)" -eq 0 ]; then
    command -v sudo >/dev/null 2>&1 || error "Cannot converge Homeboy as '$SERVICE_USER': sudo is unavailable."
    sudo -n -H -u "$SERVICE_USER" env HOME="$SERVICE_HOME" PATH="$service_path" \
      /bin/bash -c "$service_script" homeboy-service-install "$target_dir" "$target" "$seed" "$target_mode" "$SERVICE_USER" "$target_owner"
  else
    [ "$(id -un)" = "$SERVICE_USER" ] || error "Cannot converge Homeboy as $(id -un): expected '$SERVICE_USER'."
    HOME="$SERVICE_HOME" PATH="$service_path" /bin/bash -c "$service_script" homeboy-service-install "$target_dir" "$target" "$seed" "$target_mode" "$SERVICE_USER" "$target_owner"
  fi
}

homeboy_provision_service_bin() {
  homeboy_uses_service_owned_bin || return 0

  local target source target_dir managed_prefix owner group target_mode target_owner prefix_mode
  target="$(homeboy_service_bin)"
  target_dir="$(dirname "$target")"
  managed_prefix="$(dirname "$target_dir")"
  homeboy_managed_prefix_safe "$target" || error "Refusing unsafe managed Homeboy path '$target'; expected a non-symlinked bin/homeboy under a root-owned wp-coding-agents prefix outside SERVICE_HOME."

  if [ -e "$managed_prefix" ]; then
    prefix_mode="$(file_mode "$managed_prefix" 2>/dev/null || true)"
    [ "$prefix_mode" = 755 ] || error "Refusing existing managed Homeboy prefix '$managed_prefix' with mode ${prefix_mode:-unknown}; inspect its contents and have an administrator set this dedicated prefix to root:root 0755 before retrying."
  fi

  source=""
  local legacy="$SERVICE_HOME/.local/bin/homeboy"
  if [ -x "$legacy" ] && [ "$legacy" != "$target" ]; then source="$legacy"; else source="$(homeboy_system_bin)"; fi
  [ -n "$source" ] || [ -x "$target" ] || return 0
  if [ "${DRY_RUN:-false}" = true ]; then
    [ -x "$target" ] || [ -n "$source" ] || return 0
    [ -x "$target" ] || echo -e "${BLUE}[dry-run]${NC} seed managed Homeboy from '$source' into '$target' as '$SERVICE_USER'"
    echo -e "${BLUE}[dry-run]${NC} validate/create root-owned prefix '$managed_prefix'; create or hand off '$target_dir' to '$SERVICE_USER'"
    return 0
  fi

  if [ "$(id -u)" -ne 0 ] && [ "$(id -un)" != "$SERVICE_USER" ]; then
    error "Cannot provision service-owned Homeboy as $(id -un): expected '$SERVICE_USER' or root."
  fi

  if [ "$(id -u)" -eq 0 ]; then
    if [ ! -e "$managed_prefix" ]; then
      run_cmd mkdir -m 0700 "$managed_prefix" || error "Could not exclusively create fresh managed Homeboy prefix '$managed_prefix'; inspect the path and retry."
      owner="$(file_owner "$managed_prefix" 2>/dev/null || true)"
      [ "$owner" = root ] || error "New managed Homeboy prefix is not root-owned: $managed_prefix"
      run_cmd chmod 0700 "$managed_prefix"
      [ "$(file_mode "$managed_prefix" 2>/dev/null || true)" = 700 ] || error "Fresh managed Homeboy prefix did not retain restrictive creation mode before setup: $managed_prefix"
      run_cmd chmod 0755 "$managed_prefix"
    fi

    if [ ! -e "$target_dir" ]; then
      run_cmd mkdir -m 0700 "$target_dir"
      owner="root"
    else
      [ -d "$target_dir" ] && [ ! -L "$target_dir" ] || error "Managed Homeboy bin is not a real directory: $target_dir"
      owner="$(file_owner "$target_dir" 2>/dev/null || true)"
    fi
    group="$(id -gn "$SERVICE_USER" 2>/dev/null || printf '%s' "$SERVICE_USER")"
    case "$owner" in
      "$SERVICE_USER") ;;
      root) run_cmd chown "$SERVICE_USER:$group" "$target_dir" ;;
      *) error "Managed Homeboy bin has unexpected owner '$owner': $target_dir" ;;
    esac
  else
    [ -d "$managed_prefix" ] && [ -d "$target_dir" ] || error "Managed Homeboy prefix/bin must be provisioned by root before service-user setup."
    [ "$(file_mode "$managed_prefix" 2>/dev/null || true)" = 755 ] || error "Managed Homeboy prefix is not mode 755: $managed_prefix"
    owner="$(file_owner "$target_dir" 2>/dev/null || true)"
    [ "$owner" = "$SERVICE_USER" ] || error "Managed Homeboy bin is not service-owned: $target_dir"
  fi

  [ -n "$source" ] || source="$target"
  target_mode="$(file_mode "$target" 2>/dev/null || true)"
  target_owner="$(file_owner "$target" 2>/dev/null || true)"
  homeboy_service_install_managed_binary "$target_dir" "$target" "$source" "$target_mode" "$target_owner" || error "Could not install or repair managed Homeboy as '$SERVICE_USER': $target"
  [ "$(file_owner "$target" 2>/dev/null || true)" = "$SERVICE_USER" ] || error "Managed Homeboy is not owned by '$SERVICE_USER' after provisioning: $target"
  homeboy_service_bin_ready || error "Managed Homeboy is not executable or its service-owned bin is not replaceable by '$SERVICE_USER': $target"
  log "Provisioned service-owned Homeboy: $target"
}

# The Homeboy release this install pins, like bridges/roadie/roadie-version.
# Refreshed by the release run's dependency_stack refresh (homeboy.json), so a
# Homeboy release reaches managed hosts through a reviewed wp-coding-agents
# release rather than whenever someone happens to run `homeboy upgrade`.
homeboy_pinned_version() {
  local file="${HOMEBOY_VERSION_FILE:-$SCRIPT_DIR/services/homeboy-version}" version
  version="$(tr -d '[:space:]' 2>/dev/null < "$file" || true)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s\n' "$version"
}

# Installed semver of the binary homeboy_run executes, without the +build part.
homeboy_installed_version() {
  local line
  line="$(homeboy_run --version 2>/dev/null | head -1)" || return 1
  line="${line#homeboy }"
  line="${line%%+*}"
  [[ "$line" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s\n' "$line"
}

# Converge the service-owned binary on the pin with Homeboy's own upgrader.
# Never fatal: a Homeboy that cannot move this run keeps working, and the next
# upgrade retries. Homeboy refuses to replace a daemon that is still serving a
# lease, so an in-flight cook is never killed for this; that outcome is a
# deferral, reported as such, and is never forced.
# Which Homeboy binary this install owns, and so may move to the pin. A
# non-root managed install owns its service bin (once provisioned). A root
# managed install has no service bin: it runs the system binary directly as
# root, and that binary is the one to converge (#928). Local and external
# WordPress installs run an operator-owned binary that is not ours to move.
homeboy_pin_converge_scope() {
  if homeboy_uses_service_owned_bin; then
    homeboy_service_bin_ready && { printf 'service\n'; return 0; }
    printf 'unprovisioned\n'; return 0
  fi
  if [ "${LOCAL_MODE:-false}" = true ] || [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    printf 'operator\n'; return 0
  fi
  [ -n "$(homeboy_system_bin)" ] && { printf 'system\n'; return 0; }
  printf 'missing\n'
}

# Surface why `homeboy upgrade` failed. Its output is otherwise discarded, so
# a failing pin converge left only an exit code in the upgrade journal.
homeboy_upgrade_failure_detail() {
  local output="$1" summary
  [ -n "$output" ] || return 0
  summary="$(sed -n 's/^ *"summary": *"\(.*\)",\{0,1\}$/\1/p' <<< "$output" | head -1)"
  if [ -n "$summary" ]; then
    warn "  homeboy upgrade: $summary"
  else
    tail -n 5 <<< "$output" | while IFS= read -r line; do warn "  homeboy upgrade: $line"; done
  fi
}

# True when DIR sits on a noexec mount. Without findmnt, assume it executes.
homeboy_dir_is_noexec() {
  command -v findmnt >/dev/null 2>&1 || return 1
  findmnt -no OPTIONS -T "$1" 2>/dev/null | tr ',' '\n' | grep -qx noexec
}

# `homeboy upgrade` executes the downloaded candidate to verify it, from
# TMPDIR. A noexec /tmp makes that check fail ("verified archive candidate
# reports unverifiable") and the pin never lands. Pick an executable scratch
# directory: the current TMPDIR, the agent TMPDIR, then /var/tmp.
homeboy_upgrade_tmpdir() {
  local dir
  local -a candidates=("${TMPDIR:-/tmp}" "${AGENT_TMPDIR:-}" /var/tmp)
  # A service-owned Homeboy runs as the service user, which cannot write the
  # root caller's TMPDIR. Use its own agent TMPDIR, then sticky /var/tmp.
  homeboy_uses_service_owned_bin && candidates=("${AGENT_TMPDIR:-}" /var/tmp)
  for dir in "${candidates[@]}"; do
    [ -n "$dir" ] && [ -d "$dir" ] && [ -w "$dir" ] || continue
    homeboy_dir_is_noexec "$dir" && continue
    printf '%s\n' "$dir"; return 0
  done
  printf '%s\n' "${TMPDIR:-/tmp}"
}

homeboy_converge_pinned_version() {
  local scope
  scope="$(homeboy_pin_converge_scope)"
  case "$scope" in
    service|system) ;;
    unprovisioned)
      warn "Homeboy pin not applied: the managed binary $(homeboy_service_bin) is not provisioned"
      return 0 ;;
    operator)
      log "Homeboy pin not applied: $(homeboy_system_bin || true) is operator-owned in local/external mode"
      return 0 ;;
    *)
      warn "Homeboy pin not applied: no Homeboy binary found on PATH"
      return 0 ;;
  esac

  local pinned installed output rc=0
  if ! pinned="$(homeboy_pinned_version)"; then
    warn "Homeboy pin is missing or invalid (services/homeboy-version); leaving Homeboy as installed"
    return 0
  fi
  installed="$(homeboy_installed_version || true)"
  if [ "$installed" = "$pinned" ]; then
    log "Homeboy is at the pinned $pinned"
    return 0
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would upgrade Homeboy ${installed:-unknown} -> $pinned (homeboy upgrade --version v$pinned)"
    return 0
  fi

  log "Upgrading Homeboy ${installed:-unknown} -> $pinned"
  local upgrade_tmpdir
  upgrade_tmpdir="$(homeboy_upgrade_tmpdir)"
  output="$(TMPDIR="$upgrade_tmpdir" homeboy_run upgrade --version "v$pinned" 2>&1)" || rc=$?
  installed="$(homeboy_installed_version || true)"

  if [ "$installed" != "$pinned" ]; then
    warn "Homeboy upgrade to $pinned did not land (installed: ${installed:-unknown}, exit $rc); the next upgrade retries"
    homeboy_upgrade_failure_detail "$output"
    return 0
  fi
  if grep -q 'daemon_pending_restart' <<< "$output"; then
    warn "Homeboy $pinned installed; daemon restart deferred while it serves active work (see: homeboy upgrade status)"
    return 0
  fi
  if [ "$rc" -ne 0 ]; then
    warn "Homeboy $pinned installed but its upgrade exited $rc"
    homeboy_upgrade_failure_detail "$output"
    return 0
  fi
  log "Homeboy upgraded to $pinned"
}

homeboy_project_json() {
  local domain base_path server_id
  domain="$(json_escape "$1")"
  base_path="$(json_escape "$2")"
  server_id="$(json_escape "${3:-}")"

  printf '{"domain":"%s","base_path":"%s"' "$domain" "$base_path"
  if [ -n "$server_id" ]; then
    printf ',"server_id":"%s"' "$server_id"
  fi
  printf '}'
}

homeboy_run() {
  local bin run_path
  bin="$(homeboy_bin)"
  [ -n "$bin" ] || return 127
  run_path="$PATH"
  if homeboy_uses_service_owned_bin; then
    run_path="$(dirname "$(homeboy_service_bin)"):$run_path"
  fi
  if [ "${LOCAL_MODE:-false}" != true ] && \
     [ -n "${SERVICE_USER:-}" ] && \
     [ "$SERVICE_USER" != "root" ] && \
     [ -n "${SERVICE_HOME:-}" ] && \
     { [ "${WP_CODING_AGENTS_TEST_ASSUME_ROOT:-false}" = true ] || [ "$(id -u)" -eq 0 ]; } && \
     command -v sudo >/dev/null 2>&1; then
    # sudo resets the environment; forward only what Homeboy needs. TMPDIR
    # matters because `homeboy upgrade` executes its candidate from there.
    local -a child_env=(HOME="$SERVICE_HOME" PATH="$run_path")
    [ -z "${HOMEBOY_DATA_DIR:-}" ] || child_env+=(HOMEBOY_DATA_DIR="$HOMEBOY_DATA_DIR")
    [ -z "${TMPDIR:-}" ] || child_env+=(TMPDIR="$TMPDIR")
    sudo -n -H -u "$SERVICE_USER" env "${child_env[@]}" "$bin" "$@"
    return $?
  fi

  PATH="$run_path" "$bin" "$@"
}

homeboy_server_json() {
  local user port
  user="$(json_escape "$1")"
  port="$2"
  printf '{"host":"localhost","user":"%s","port":%s}' "$user" "$port"
}

homeboy_project_id() {
  # 1. Explicit override.
  if [ -n "${HOMEBOY_PROJECT_ID:-}" ]; then
    printf '%s\n' "$HOMEBOY_PROJECT_ID"
    return 0
  fi

  # 2. Project config at the site root.
  if [ -n "${SITE_PATH:-}" ] && [ -f "$SITE_PATH/homeboy.json" ]; then
    local id
    id="$(python3 - "$SITE_PATH/homeboy.json" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    project_id = json.load(handle).get("id", "")

if project_id:
    print(project_id)
PY
)"
    if [ -n "$id" ]; then
      printf '%s\n' "$id"
      return 0
    fi
    return 1
  fi

  # 3. Resolve from Homeboy's own registered projects by matching the project
  # domain to the WordPress site domain. This is the id that `homeboy project
  # show` / `attach-path` actually resolve from the site, so the resolver stays
  # consistent with what the attach loop targets — even with no homeboy.json at
  # the site root. Critically, this returns the REAL registered id (e.g.
  # "extrachill-site"), not a domain-slug guess.
  if [ -n "${SITE_DOMAIN:-}" ] && [ -n "$(homeboy_bin)" ]; then
    local project_list resolved
    project_list="$(homeboy_run project list 2>/dev/null)"
    if [ -n "$project_list" ]; then
      # Pass the JSON via env var (not stdin) so it does not collide with the
      # heredoc that supplies the python source on stdin.
      resolved="$(HOMEBOY_PROJECT_LIST="$project_list" HOMEBOY_SITE_DOMAIN="$SITE_DOMAIN" python3 <<'PY'
import json
import os

site_domain = os.environ.get("HOMEBOY_SITE_DOMAIN", "").strip().lower()

try:
    payload = json.loads(os.environ.get("HOMEBOY_PROJECT_LIST", ""))
except Exception:
    payload = {}

projects = payload.get("data", {}).get("entities", [])
for project in projects:
    domain = (project.get("domain") or "").strip().lower()
    if domain and domain == site_domain and project.get("id"):
        print(project["id"])
        break
PY
)"
      if [ -n "$resolved" ]; then
        printf '%s\n' "$resolved"
        return 0
      fi

      # Local Studio installs can surface a transient localhost URL while the
      # registered Homeboy project keeps the stable Studio project id/domain.
      # Path-based resolution happens via the per-id loop over `project show`
      # payloads below, since `project list` rows only carry `id` and `domain`.
      if [ -n "${SITE_PATH:-}" ]; then
          local project_id project_ids project_json
          project_ids="$(HOMEBOY_PROJECT_LIST="$project_list" python3 <<'PY'
import json
import os

try:
    payload = json.loads(os.environ.get("HOMEBOY_PROJECT_LIST", ""))
except Exception:
    payload = {}

for project in payload.get("data", {}).get("entities", []):
    project_id = project.get("id") or ""
    if project_id:
        print(project_id)
PY
)"
          while IFS= read -r project_id; do
            [ -n "$project_id" ] || continue
            project_json="$(homeboy_run project show "$project_id" 2>/dev/null || true)"
            [ -n "$project_json" ] || continue
            resolved="$(HOMEBOY_PROJECT_JSON="$project_json" HOMEBOY_SITE_PATH="$SITE_PATH" python3 <<'PY'
import json
import os
from pathlib import Path

site_path = Path(os.environ.get("HOMEBOY_SITE_PATH", "")).expanduser()
try:
    site_path = site_path.resolve()
except Exception:
    site_path = site_path.absolute()

try:
    payload = json.loads(os.environ.get("HOMEBOY_PROJECT_JSON", ""))
except Exception:
    payload = {}

entity = payload.get("data", {}).get("entity", {})
base_path = entity.get("base_path") or ""
project_id = entity.get("id") or payload.get("data", {}).get("id") or ""
if base_path and project_id:
    candidate = Path(base_path).expanduser()
    try:
        candidate = candidate.resolve()
    except Exception:
        candidate = candidate.absolute()
    if candidate == site_path:
        print(project_id)
PY
)"
            if [ -n "$resolved" ]; then
              break
            fi
          done <<< "$project_ids"
        if [ -n "$resolved" ]; then
          printf '%s\n' "$resolved"
          return 0
        fi
      fi
    fi
  fi

  # 4. Last-ditch fallbacks for setup-time (project not yet registered): an
  # explicit agent slug, then a domain slug. These only ever produce an id to
  # CREATE a project with — they must never win over a real registered project
  # lookup above, which is why they run last.
  if [ -n "${AGENT_SLUG:-}" ]; then
    printf '%s\n' "$AGENT_SLUG"
    return 0
  fi

  if [ -n "${SITE_DOMAIN:-}" ]; then
    homeboy_slugify "$SITE_DOMAIN"
  elif [ -n "${SITE_PATH:-}" ]; then
    homeboy_slugify "$(basename "$SITE_PATH")"
  fi
}

homeboy_server_id() {
  if [ "$LOCAL_MODE" = true ]; then
    printf 'local'
    return 0
  fi

  if [ -n "${HOMEBOY_SERVER_ID:-}" ]; then
    printf '%s' "$HOMEBOY_SERVER_ID"
    return 0
  fi

  if [ "$DRY_RUN" = false ] && homeboy_run server show "$SITE_DOMAIN" >/dev/null 2>&1; then
    printf '%s' "$SITE_DOMAIN"
  fi

  return 0
}

ensure_homeboy_local_server() {
  if [ "$LOCAL_MODE" != true ]; then
    return 0
  fi

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} homeboy server set local --json '{\"host\":\"localhost\",\"user\":\"$(whoami)\",\"port\":22}'"
    return 0
  fi

  if homeboy_run server show local >/dev/null 2>&1; then
    homeboy_run server set local --json "$(homeboy_server_json "$(whoami)" 22)" >/dev/null
  else
    homeboy_run server create local --host localhost --user "$(whoami)" --port 22 >/dev/null
  fi
}

homeboy_wordpress_extension_ready() {
  [ -n "$(homeboy_bin)" ] || return 1

  # Default inspection is metadata-only. Reconciliation needs the dependency
  # probe, including any changes since the last cached readiness result.
  local show_json
  show_json=$(homeboy_run extension show wordpress --live-readiness 2>/dev/null) || return 1

  printf '%s' "$show_json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
extension = data.get("data", {}).get("extension", {})
sys.exit(0 if data.get("success") is True and extension.get("id") == "wordpress" and extension.get("ready") is True and extension.get("compatible") is not False else 1)
' >/dev/null 2>&1
}

homeboy_wordpress_extension_linked() {
  [ -n "$(homeboy_bin)" ] || return 1

  local show_json
  show_json=$(homeboy_run extension show wordpress 2>/dev/null) || return 1

  printf '%s' "$show_json" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if data.get("data", {}).get("extension", {}).get("linked") is True else 1)
' >/dev/null 2>&1
}

homeboy_required() {
  [ "${HOMEBOY_MODE:-auto}" = "enabled" ] || [ "${WITH_HOMEBOY:-false}" = true ]
}

homeboy_handle_failure() {
  local message="$1"
  if homeboy_required; then
    error "$message"
  fi
  warn "$message"
  return 0
}

sync_homeboy_agents_md_guidance() {
  # The Homeboy CLI command map is presence-gated on `command -v homeboy`.
  # Since #254 the section is registered as a LIVE-enumeration block: its
  # mu-plugin callback shells out to `homeboy --help` at AGENTS.md compose
  # time and parses the Commands: block in PHP (cached briefly on the binary
  # mtime + version). A `homeboy upgrade` therefore converges on the next
  # compose WITHOUT a wp-coding-agents sync — this function just keeps the
  # section block registered (or removes it when homeboy is absent, which
  # is itself the signal that homeboy is not callable on this host).
  if declare -F guidance_sync_unit >/dev/null; then
    guidance_sync_unit homeboy
  fi

  homeboy_retired_codebox_agents_md_guidance_remove
}

# The homeboy-codebox-agent-tasks section (#254-era) was retired by #246
# ("keep Homeboy AGENTS guidance lean"): eefb2c0 deleted the sync function
# that produced it (agents_md_guidance_sync_homeboy_codebox) so no install
# would register it again, but never unregistered it from installs that had
# already synced it. Nothing in this codebase renders that section anymore —
# there is no live producer to edit — so any install that synced before #246
# is stuck re-emitting four paragraphs of WP Codebox provider detail
# (Codebox executor / WP Codebox agent mode / Codex provider / Claude Code
# provider) that duplicate the codebox-owned `## WP Codebox` section, plus
# the Agent tasks / Workspace shape / Operator verbs / Chat bridges paragraphs
# that were removed for the same "keep it lean" reason (#609). This
# unregister is unconditional and idempotent: it is a no-op on installs that
# never had the section, and converges the ones that do without requiring a
# fresh AGENTS.md bootstrap.
homeboy_retired_codebox_agents_md_guidance_remove() {
  if declare -F agents_md_guidance_unregister >/dev/null; then
    agents_md_guidance_unregister "homeboy-codebox-agent-tasks"
  fi
}

setup_homeboy_project() {
  if [ "${HOMEBOY_MODE:-auto}" = "disabled" ]; then
    log "Skipping Homeboy project setup (--no-homeboy)"
    return 0
  fi

  if [ -z "$(homeboy_bin)" ]; then
    if homeboy_required; then
      error "Homeboy project setup requested, but the 'homeboy' command was not found"
    fi
    log "Skipping Homeboy project setup (homeboy not installed)"
    return 0
  fi

  local project_id server_id spec
  project_id="$(homeboy_project_id)"
  # Only cache a non-empty id. Caching an empty string here would otherwise
  # satisfy a later `[ -n "$HOMEBOY_PROJECT_ID" ]` check is false, but more
  # importantly it must never shadow the resolver's homeboy.json / registered-
  # project fallbacks with a blank value.
  if [ -n "$project_id" ]; then
    HOMEBOY_PROJECT_ID="$project_id"
  fi
  server_id="$(homeboy_server_id)"
  HOMEBOY_SERVER_ID_RESOLVED="$server_id"
  spec="$(homeboy_project_json "$SITE_DOMAIN" "$SITE_PATH" "$server_id")"

  log "Phase 4.6: Creating/updating Homeboy project '$project_id' for WordPress site"
  log "Homeboy project target: domain=$SITE_DOMAIN path=$SITE_PATH${server_id:+ server=$server_id}"

  ensure_homeboy_local_server

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} homeboy project set $project_id --json '$spec' || homeboy project create $project_id $SITE_DOMAIN --base-path '$SITE_PATH'${server_id:+ --server-id $server_id}"
    return 0
  fi

  if homeboy_run project show "$project_id" >/dev/null 2>&1; then
    homeboy_run project set "$project_id" --json "$spec" >/dev/null
    log "Updated Homeboy project '$project_id'"
  else
    if [ -n "$server_id" ]; then
      homeboy_run project create "$project_id" "$SITE_DOMAIN" --base-path "$SITE_PATH" --server-id "$server_id" >/dev/null
    else
      homeboy_run project create "$project_id" "$SITE_DOMAIN" --base-path "$SITE_PATH" >/dev/null
    fi
    log "Created Homeboy project '$project_id'"
  fi
}

# Attach only repositories explicitly declared by the source policy. This keeps
# Homeboy component discovery independent of WordPress plugins and DMC state.
sync_homeboy_project_components() {
  [ -n "$(homeboy_bin)" ] || return 0

  local project_id
  project_id="$(homeboy_project_id)" || return 0
  [ -n "$project_id" ] || return 0

  local repository name
  while IFS= read -r repository; do
    [ -n "$repository" ] || continue
    name="$(basename "$repository")"
    if [ ! -d "$repository" ]; then
      warn "  skipped $name: declared repository does not exist"
      continue
    fi
    if [ "$repository" = "${SITE_PATH:-}" ]; then
      warn "  skipped $name: site project root"
      continue
    fi
    if [[ "$name" == *"@"* ]]; then
      warn "  skipped $name: worktree skipped"
      continue
    fi
    if [ "${DRY_RUN:-false}" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} homeboy project components attach-path $project_id $repository"
      continue
    fi
    if homeboy_run project components attach-path "$project_id" "$repository" >/dev/null; then
      log "  attached $name"
    else
      warn "  failed $name: homeboy attach-path failed"
    fi
  done < <(source_policy_workspace_repositories)
}

homeboy_retired_worktree_adapter_file() {
  printf '%s' "$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-homeboy-worktrees.php"
}

homeboy_retired_worktree_adapter_remove() {
  local file
  file="$(homeboy_retired_worktree_adapter_file)"
  [ -e "$file" ] || return 0

  if ! grep -q "Route DMC's canonical worktree abilities through Homeboy's native lifecycle" "$file" || \
     ! grep -q 'Generated by wp-coding-agents. Local edits will be overwritten.' "$file"; then
    if [ "${DRY_RUN:-false}" = true ]; then warn "Would preserve unknown Homeboy worktree adapter at $file (installer provenance is not confirmed)"; else warn "Preserving unknown Homeboy worktree adapter at $file (installer provenance is not confirmed)"; fi
    return 1
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would remove installer-owned retired Homeboy worktree adapter at $file"
    return 0
  fi

  if rm -f "$file"; then
    [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed stale Homeboy worktree ability adapter")
  else
    homeboy_handle_failure "Could not remove stale Homeboy worktree ability adapter."
  fi
}

configure_homeboy_worktree_ownership() {
  local status=0
  # This retired adapter projected DMC ability callbacks into Homeboy. Homeboy
  # now owns its native lifecycle directly, so only bounded stale-file cleanup remains.
  homeboy_retired_worktree_adapter_remove || return $?

  if [ -z "$(homeboy_bin)" ]; then
    [ "${HOMEBOY_MODE:-auto}" = "disabled" ] && return 0
    homeboy_handle_failure "Homeboy is not callable from this setup/runtime PATH; worktree ownership cannot be reconciled."
    return 0
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} homeboy config remove /worktree_providers/dmc"
    echo -e "${BLUE}[dry-run]${NC} homeboy config remove /settings/worktree_provider_lifecycle/dmc"
    return 0
  fi

  log "Configuring Homeboy as the sole worktree lifecycle owner."
  if homeboy_run config show /worktree_providers/dmc >/dev/null 2>&1; then
    if homeboy_run config remove /worktree_providers/dmc >/dev/null; then
      [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed retired worktree provider")
    else
      homeboy_handle_failure "Could not remove the retired worktree provider."
      status=1
    fi
  fi
  if homeboy_run config show /settings/worktree_provider_lifecycle/dmc >/dev/null 2>&1; then
    if homeboy_run config remove /settings/worktree_provider_lifecycle/dmc >/dev/null; then
      [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed retired worktree finalizer")
    else
      homeboy_handle_failure "Could not remove the retired worktree finalizer."
      status=1
    fi
  fi
  if homeboy_run config show /worktree_providers/dmc >/dev/null 2>&1; then homeboy_handle_failure "Circular /worktree_providers/dmc configuration remains authoritative."; status=1; fi
  if homeboy_run config show /settings/worktree_provider_lifecycle/dmc >/dev/null 2>&1; then homeboy_handle_failure "Retired /settings/worktree_provider_lifecycle/dmc configuration remains authoritative."; status=1; fi
  if [ "${HOMEBOY_MODE:-auto}" = "disabled" ]; then
    log "Removed retired Homeboy worktree state (--no-homeboy)"
  fi
  return "$status"
}

configure_homeboy_wordpress_extension() {
  HOMEBOY_WORDPRESS_READY=false

  if [ "${HOMEBOY_MODE:-auto}" = "disabled" ]; then
    sync_homeboy_agents_md_guidance
    recompose_agents_md_for_homeboy
    return 0
  fi

  if [ -z "$(homeboy_bin)" ]; then
    homeboy_handle_failure "Homeboy is not callable from this setup/runtime PATH; skipping Homeboy WordPress extension setup."
    sync_homeboy_agents_md_guidance
    recompose_agents_md_for_homeboy
    return 0
  fi

  log "Detected Homeboy: $(homeboy_bin)"

  if ! homeboy_required; then
    if homeboy_wordpress_extension_ready; then
      HOMEBOY_WORDPRESS_READY=true
      log "Homeboy WordPress extension is installed and ready."
    else
      warn "Homeboy is callable, but the WordPress extension is not ready. Run setup with --with-homeboy to install and verify it."
    fi
    sync_homeboy_agents_md_guidance
    recompose_agents_md_for_homeboy
    return 0
  fi

  local source="${HOMEBOY_EXTENSIONS_SOURCE:-$HOMEBOY_EXTENSIONS_SOURCE_DEFAULT}"

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} homeboy extension install $source --id wordpress"
    echo -e "${BLUE}[dry-run]${NC} homeboy extension update wordpress  # if already installed and not linked"
    echo -e "${BLUE}[dry-run]${NC} homeboy extension setup wordpress"
    echo -e "${BLUE}[dry-run]${NC} homeboy extension list"
    echo -e "${BLUE}[dry-run]${NC} Would sync Homeboy AGENTS.md CLI guidance mu-plugin"
    print_homeboy_verification_commands
    return 0
  fi

  if homeboy_run extension show wordpress >/dev/null 2>&1; then
    if homeboy_wordpress_extension_linked; then
      log "Homeboy WordPress extension is linked locally — skipping git update."
    else
      log "Updating Homeboy WordPress extension..."
      homeboy_run extension update wordpress >/dev/null || homeboy_handle_failure "Homeboy WordPress extension update failed."
    fi
  else
    log "Installing Homeboy WordPress extension from $source..."
    homeboy_run extension install "$source" --id wordpress >/dev/null || homeboy_handle_failure "Homeboy WordPress extension install failed from $source."
  fi

  log "Running Homeboy WordPress extension setup..."
  homeboy_run extension setup wordpress >/dev/null || homeboy_handle_failure "Homeboy WordPress extension setup failed."

  if homeboy_wordpress_extension_ready; then
    HOMEBOY_WORDPRESS_READY=true
    log "Homeboy WordPress extension is ready."
  else
    homeboy_handle_failure "Homeboy WordPress extension did not pass readiness verification."
  fi

  sync_homeboy_agents_md_guidance
  recompose_agents_md_for_homeboy
  print_homeboy_verification_commands
}

recompose_agents_md_for_homeboy() {
  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} (as ${SERVICE_USER:-caller}) $(wp_cli_transport_display) datamachine memory compose AGENTS.md"
    return 0
  fi

  if [ ! -f "$SITE_PATH/wp-config.php" ] && [ ! -f "$SITE_PATH/wp-load.php" ]; then
    return 0
  fi

  # As the site owner — see wp_run_as_site_owner(). A recompose that runs as
  # root re-bakes `wp --allow-root` into the examples and would silently undo the
  # correct file the main compose phase just wrote.
  if (cd "$SITE_PATH" && wp_run_as_site_owner datamachine memory compose AGENTS.md >/dev/null); then
    log "AGENTS.md recomposed after Homeboy reconciliation."
  else
    homeboy_handle_failure "Cannot recompose AGENTS.md after Homeboy reconciliation: wp_run_as_site_owner printed the redacted compose stderr above (#628)."
  fi
}

print_homeboy_verification_commands() {
  local verification_wp_flags=""
  [ -n "${SITE_PATH:-}" ] && verification_wp_flags=" --path=$SITE_PATH"
  [ -n "${WP_ROOT_FLAG:-}" ] && verification_wp_flags="$verification_wp_flags $WP_ROOT_FLAG"

  log "Homeboy verification commands:"
  echo "  homeboy --version"
  echo "  homeboy extension list"
  echo "  homeboy extension show wordpress --live-readiness"
  echo "  homeboy config show --format=json | jq -e '.data.config.worktree_providers.dmc == null and .data.config.settings.worktree_provider_lifecycle.dmc == null'"
  echo "  homeboy project show <project-id>"
  echo "  homeboy project components list <project-id>"
  echo "  $(wp_cli_transport_display) datamachine memory compose AGENTS.md$verification_wp_flags"
  echo "  ./scripts/verify-homeboy-codebox-canary.sh --workspace <repo-or-worktree> --secret-env <ENV_NAME> --agents-api <path> --agent-runtime <path> --agent-runtime-tools <path> --provider-plugin-path <path>  # opt-in model-backed Codebox canary; add --run to execute"
}
