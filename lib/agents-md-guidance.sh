#!/bin/bash
# lib/agents-md-guidance.sh — AGENTS.md SectionRegistry guidance MECHANISM.
#
# wp-coding-agents owns integration-specific runtime guidance for the tools it
# installs and wires together. Data Machine owns the generic AGENTS.md
# composition substrate; this helper publishes wp-coding-agents' integration
# guidance into that substrate through Data Machine's SectionRegistry without
#
# This file is the mechanism ONLY: scaffold the mu-plugin, render a
# marker-delimited PHP block, rewrite it idempotently, remove it on request. It
# has no opinion about what any section says. The prose lives in guidance/*.sh,
# one self-contained unit per section, discovered and dispatched by
# guidance/_dispatch.sh — see that file for the hook contract and for how
# the source mode selects between section variants.
#
# Resolved file: $SITE_PATH/wp-content/mu-plugins/wp-coding-agents-agents-md.php
#
# Public surface:
#   agents_md_guidance_mu_plugin_path
#   agents_md_guidance_ensure_mu_plugin_file
#   agents_md_guidance_agent_wp_cli_path
#   agents_md_guidance_sync_wp_cli_transport
#   agents_md_guidance_sync_convention_files_dir
#   agents_md_guidance_sync_memory_file
#   agents_md_guidance_register <section_id> <priority> <label> <description> <content>
#   agents_md_guidance_unregister <section_id>
#
# Honors DRY_RUN (logs intent, makes no changes).

# Producer provenance is derived from content, never a build time or host path.
# Only a clean checkout can claim its commit identity. Dirty checkouts and
# packages instead identify the guidance producer surface deterministically.
agents_md_guidance_producer_version() {
  local version
  IFS= read -r version < "$SCRIPT_DIR/VERSION" || version="unknown"
  printf '%s' "${version:-unknown}"
}

_agents_md_guidance_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum
  else
    return 127
  fi
}

_agents_md_guidance_surface_digest() {
  command -v shasum >/dev/null 2>&1 || command -v sha256sum >/dev/null 2>&1 || return 1
  command -v awk >/dev/null 2>&1 || return 1
  (
    cd "$SCRIPT_DIR" || exit 1
    for file in VERSION lib/agents-md-guidance.sh guidance/*.sh; do
      [ -f "$file" ] || continue
      printf '%s\0' "$file"
      _agents_md_guidance_sha256 < "$file" | awk '{print $1}'
    done
  ) | _agents_md_guidance_sha256 | awk '{print $1}'
}

agents_md_guidance_producer_source() {
  local commit digest version state
  version="$(agents_md_guidance_producer_version)"
  if git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if [ -z "$(git -C "$SCRIPT_DIR" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
      commit="$(git -C "$SCRIPT_DIR" rev-parse HEAD 2>/dev/null || true)"
      if [ -n "$commit" ]; then
        printf 'commit:%s' "$commit"
        return 0
      fi
    fi
    state="dirty"
  else
    state="package"
  fi

  digest="$(_agents_md_guidance_surface_digest || true)"
  if [ -n "$digest" ]; then
    printf '%s-sha256:%s' "$state" "$digest"
  else
    # Minimal packaged environments may not ship either hashing utility. The
    # version fallback is explicit and remains deterministic for a release.
    printf '%s-version:%s' "$state" "$version"
  fi
}

agents_md_guidance_provenance_markdown() {
  printf '<!-- wp-coding-agents-provenance: version=%s source=%s -->' \
    "$(agents_md_guidance_producer_version)" \
    "$(agents_md_guidance_producer_source)"
}

agents_md_guidance_composed_producer() {
  [ -f "$1" ] || return 0
  sed -n 's/.*wp-coding-agents-provenance: version=\([^ ]*\) source=\([^ ]*\).*/version=\1 source=\2/p' "$1" | sort -u
}

# Returns 0 for current guidance and 1 for stale or missing provenance.
agents_md_guidance_verify_composed_provenance() {
  local composed expected
  composed="$(agents_md_guidance_composed_producer "$1")"
  [ -n "$composed" ] || return 1
  expected="version=$(agents_md_guidance_producer_version) source=$(agents_md_guidance_producer_source)"
  [ "$composed" = "$expected" ]
}

# Query Data Machine's actual runtime AGENTS.md gate. The supplied command is
# the WP-CLI runner (for example, wp_cli or wp_run_as_site_owner). Return 0
# for enabled, 1 for explicitly disabled, 2 when the gate is unavailable, and
# 3 when WordPress cannot authoritatively answer.
agents_md_guidance_composition_gate() {
  local state
  state="$("$@" eval 'if ( ! function_exists( "datamachine_agents_md_enabled" ) ) { echo "unavailable"; } elseif ( datamachine_agents_md_enabled() ) { echo "enabled"; } else { echo "disabled"; }' 2>/dev/null)" || return 3
  case "$state" in
    enabled) return 0 ;;
    disabled) return 1 ;;
    unavailable) return 2 ;;
    *) return 3 ;;
  esac
}

# Restore the file state recorded before a compose attempt. A failed compose may
# have created a partial file even where no AGENTS.md previously existed.
agents_md_guidance_restore_precompose_state() {
  local agents_md="$1" backup="$2" had_agents_md="$3"
  if [ "$had_agents_md" = true ]; then
    cp "$backup" "$agents_md"
    service_file_normalize_perms "$agents_md"
  else
    rm -f "$agents_md"
  fi
}

agents_md_guidance_mu_plugin_path() {
  if [ -z "${SITE_PATH:-}" ]; then
    return 1
  fi
  printf '%s' "$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-agents-md.php"
}

# Keep agent commands on a wrapper separate from setup's WP-CLI transport.
# Plugin command registration warnings are useful installation diagnostics, but
# obscure the result agents need from every composed command invocation.
agents_md_guidance_agent_wp_cli_path() {
  if [ -z "${SITE_PATH:-}" ]; then
    return 1
  fi
  printf '%s' "$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-agent-wp"
}

agents_md_guidance_ensure_mu_plugin_file() {
  local file
  file="$(agents_md_guidance_mu_plugin_path)" || {
    warn "  agents_md_guidance_ensure_mu_plugin_file: SITE_PATH not set — skipping"
    return 1
  }

  if [ -f "$file" ]; then
    _agents_md_guidance_normalize_action_priority "$file"
    return 0
  fi

  local dir="${file%/*}"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would mkdir -p $dir"
    echo -e "${BLUE}[dry-run]${NC} Would write AGENTS.md guidance mu-plugin to $file"
    return 0
  fi

  mkdir -p "$dir"
  cat > "$file" <<'PHP'
<?php
/**
 * Plugin Name: wp-coding-agents — AGENTS.md guidance registry
 * Description: Registers wp-coding-agents-owned integration guidance as
 *              composable AGENTS.md sections through Data Machine's
 *              SectionRegistry. Managed by wp-coding-agents setup/upgrade —
 *              do not edit by hand.
 *
 * Each integration contributes a marker-delimited PHP block of the form:
 *
 *   // BEGIN agents-md-guidance:<section_id>
 *   \DataMachine\Engine\AI\SectionRegistry::register( ... );
 *   // END agents-md-guidance:<section_id>
 *
 * @package wp-coding-agents
 */

defined( 'ABSPATH' ) || exit;

add_action( 'datamachine_sections', function () {
    if ( ! function_exists( 'datamachine_agents_md_enabled' ) || ! datamachine_agents_md_enabled() ) {
        return;
    }

    if ( ! class_exists( '\DataMachine\Engine\AI\SectionRegistry' ) ) {
        return;
    }

    // BEGIN agents-md-guidance-sections
    // END agents-md-guidance-sections
}, 100 );
PHP

  service_file_normalize_perms "$file"
  log "  Wrote AGENTS.md guidance mu-plugin scaffold: $file"
  if [ -n "${UPDATED_ITEMS+x}" ]; then
    UPDATED_ITEMS+=("created $file")
  fi
}

_agents_md_guidance_normalize_action_priority() {
  local file="$1"

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would normalize AGENTS.md guidance registration priority in $file"
    return 0
  fi

  local tmp
  tmp=$(mktemp "${file}.XXXXXX")
  python3 - "$file" > "$tmp" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
content = path.read_text(encoding="utf-8")
marker = "    // END agents-md-guidance-sections"
current = marker + "\n}, 100 );"
legacy = marker + "\n} );"
if content.count(current) == 1:
    sys.stdout.write(content)
    raise SystemExit(0)
if content.count(legacy) != 1:
    raise SystemExit("AGENTS.md guidance mu-plugin has an unexpected action wrapper")
sys.stdout.write(content.replace(legacy, current))
PY
  if cmp -s "$file" "$tmp"; then
    rm -f "$tmp"
    return 0
  fi
  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Normalized AGENTS.md guidance registration priority in $file"
  if [ -n "${UPDATED_ITEMS+x}" ]; then
    UPDATED_ITEMS+=("AGENTS.md guidance registration priority")
  fi
}

agents_md_guidance_register() {
  local section_id="$1" priority="$2" label="$3" description="$4" content="$5"

  if [ -z "$section_id" ] || [ -z "$priority" ] || [ -z "$label" ] || [ -z "$content" ]; then
    warn "  agents_md_guidance_register: missing required args (section_id=$section_id priority=$priority label=$label)"
    return 1
  fi

  _agents_md_guidance_validate_section_id "$section_id" || return 1
  _agents_md_guidance_validate_priority "$priority" || return 1

  local file
  file="$(agents_md_guidance_mu_plugin_path)" || {
    warn "  agents_md_guidance_register: SITE_PATH not set — skipping section '$section_id'"
    return 1
  }

  agents_md_guidance_ensure_mu_plugin_file || return 1

  local new_block
  new_block=$(_agents_md_guidance_render_block "$section_id" "$priority" "$label" "$description" "$content")

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would register AGENTS.md guidance section '$section_id' in $file"
    echo -e "${BLUE}[dry-run]${NC} Block:"
    echo "$new_block" | sed 's/^/    /'
    return 0
  fi

  if _agents_md_guidance_block_matches "$file" "$section_id" "$new_block"; then
    return 0
  fi

  local tmp
  tmp=$(mktemp "${file}.XXXXXX")
  _agents_md_guidance_rewrite "$file" "$section_id" "$new_block" > "$tmp"

  if cmp -s "$file" "$tmp"; then
    rm -f "$tmp"
    return 0
  fi

  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Registered AGENTS.md guidance section '$section_id' in $file"
  if [ -n "${UPDATED_ITEMS+x}" ]; then
    UPDATED_ITEMS+=("AGENTS.md guidance: $section_id")
  fi
}

# Keep all core and extension-provided AGENTS.md CLI examples replayable in the
# environment that setup detected. The filter is written at mu-plugin file scope
# so it exists before ordinary plugins register or render any sections.
agents_md_guidance_sync_wp_cli_transport() {
  local file transport agent_transport new_block
  file="$(agents_md_guidance_mu_plugin_path)" || return 1
  agents_md_guidance_ensure_mu_plugin_file || return 1
  transport="$(wp_cli_transport_display)"
  agent_transport="$(agents_md_guidance_agent_wp_cli_path)" || return 1

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would write agent WP-CLI transport at $agent_transport"
    echo -e "${BLUE}[dry-run]${NC} Would register AGENTS.md WP-CLI transport in $file"
    return 0
  fi

  _agents_md_guidance_write_agent_wp_cli_transport "$agent_transport" "${WP_CLI_TRANSPORT[@]}" || return 1
  new_block="$(_agents_md_guidance_render_wp_cli_transport_block "$agent_transport")" || return 1

  if _agents_md_guidance_block_matches "$file" "wp-cli-transport" "$new_block"; then
    return 0
  fi

  local tmp
  tmp=$(mktemp "${file}.XXXXXX")
  _agents_md_guidance_rewrite "$file" "wp-cli-transport" "$new_block" > "$tmp"
  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Registered AGENTS.md agent WP-CLI transport: $transport"
}

# Data Machine defaults to the private shared layer when the convention-files
# directory is unset. Keep composing AGENTS.md at the WordPress root where
# setup and upgrade expect it, without overriding an operator's directory.
agents_md_guidance_sync_convention_files_dir() {
  local file section_id="convention-files-dir" new_block tmp
  file="$(agents_md_guidance_mu_plugin_path)" || return 1
  agents_md_guidance_ensure_mu_plugin_file || return 1

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would register the AGENTS.md convention files directory in $file"
    return 0
  fi

  new_block=$(cat <<'PHP'
// BEGIN agents-md-guidance:convention-files-dir
add_filter(
    'datamachine_convention_files_dir',
    static function ( $dir ) {
        return null === $dir ? ABSPATH : $dir;
    },
    10
);
// END agents-md-guidance:convention-files-dir
PHP
)
  if _agents_md_guidance_block_matches "$file" "$section_id" "$new_block"; then
    return 0
  fi

  tmp=$(mktemp "${file}.XXXXXX")
  _agents_md_guidance_rewrite "$file" "$section_id" "$new_block" > "$tmp"
  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Registered the AGENTS.md convention files directory in $file"
}

# Own the AGENTS.md memory file registration while preserving Data Machine's
# opt-in for core and extension section registration.
agents_md_guidance_sync_memory_file() {
  local file section_id="memory-file" new_block tmp
  file="$(agents_md_guidance_mu_plugin_path)" || return 1
  agents_md_guidance_ensure_mu_plugin_file || return 1

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would register the AGENTS.md memory file in $file"
    return 0
  fi

  new_block=$(cat <<'PHP'
// BEGIN agents-md-guidance:memory-file
if ( ! defined( 'DATAMACHINE_COMPOSE_AGENTS_MD' ) ) {
    define( 'DATAMACHINE_COMPOSE_AGENTS_MD', true );
}

$wca_agents_md_registered = false;
$wca_register_agents_md = static function () use ( &$wca_agents_md_registered ) {
    if ( ! class_exists( \DataMachine\Engine\AI\MemoryFileRegistry::class ) ) {
        return;
    }

    \DataMachine\Engine\AI\MemoryFileRegistry::register(
        'AGENTS.md',
        5,
        array(
            'layer'           => \DataMachine\Engine\AI\MemoryFileRegistry::LAYER_SHARED,
            'protected'       => true,
            'composable'      => true,
            'convention_path' => 'AGENTS.md',
            'modes'           => array( \DataMachine\Engine\AI\MemoryFileRegistry::MODE_ALL ),
            'label'           => 'Agent Instructions',
            'description'     => 'Composed by wp-coding-agents from registered sections. Regenerate via: wp datamachine memory compose AGENTS.md',
        )
    );
    $wca_agents_md_registered = true;
};

// Run after Data Machine's deferred defaults. If it registered them directly
// (or the API action fired before the registry was available), retry on init.
add_action( 'agents_api_loaded', $wca_register_agents_md, 20 );
add_action( 'init', static function () use ( $wca_register_agents_md, &$wca_agents_md_registered ) {
    if ( ! $wca_agents_md_registered ) {
        $wca_register_agents_md();
    }
}, 20 );
// END agents-md-guidance:memory-file
PHP
)
  if _agents_md_guidance_block_matches "$file" "$section_id" "$new_block"; then
    return 0
  fi

  tmp=$(mktemp "${file}.XXXXXX")
  _agents_md_guidance_rewrite "$file" "$section_id" "$new_block" > "$tmp"
  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Registered the AGENTS.md memory file in $file"
}

# Strip trailing slashes from a filesystem path, keeping a bare "/".
_agents_md_guidance_trim_path() {
  local path="$1"
  while [ "${#path}" -gt 1 ] && [ "${path%/}" != "$path" ]; do
    path="${path%/}"
  done
  printf '%s' "$path"
}

# The generated wrapper runs as the current chat speaker when the caller did
# not choose a WordPress user. Roadie exports
# ROADIE_PERSON_ID=wordpress:<site_path>:<user_id> into agent shells; the
# wrapper injects --user=<user_id> only when <site_path> is this wrapper's site
# and <user_id> is a positive integer. An explicit --user always wins, and
# there is no fallback user: without a matching person the arguments pass
# through untouched. An ID the wrapper injected is unambiguous by construction,
# so WP-CLI's "Ambiguous user match" warning is dropped for that ID only.
_agents_md_guidance_write_agent_wp_cli_transport() {
  local file="$1"
  shift
  local dir tmp argument site_path
  dir="${file%/*}"
  site_path="$(_agents_md_guidance_trim_path "${SITE_PATH:-}")"
  mkdir -p "$dir"
  tmp=$(mktemp "${file}.XXXXXX")
  {
    printf '%s\n' '#!/bin/bash'
    printf '%s\n' 'set -o pipefail'
    printf 'site_path=%q\n' "$site_path"
    printf '%s\n' 'injected_user=""'
    printf '%s\n' 'explicit_user=false'
    printf '%s\n' 'for argument in "$@"; do'
    printf '%s\n' '  case "$argument" in'
    printf '%s\n' '    --user|--user=*) explicit_user=true; break ;;'
    printf '%s\n' '  esac'
    printf '%s\n' 'done'
    printf '%s\n' 'person="${ROADIE_PERSON_ID:-}"'
    printf '%s\n' 'if [ "$explicit_user" = false ] && [ -n "$site_path" ] && [ "${person#wordpress:}" != "$person" ]; then'
    printf '%s\n' '  person="${person#wordpress:}"'
    printf '%s\n' '  person_user="${person##*:}"'
    printf '%s\n' '  person_path="${person%:*}"'
    printf '%s\n' '  while [ "${#person_path}" -gt 1 ] && [ "${person_path%/}" != "$person_path" ]; do person_path="${person_path%/}"; done'
    printf '%s\n' '  if [ "$person_path" != "$person" ] && [ "$person_path" = "$site_path" ] && [[ "$person_user" =~ ^[1-9][0-9]{0,18}$ ]]; then'
    printf '%s\n' '    injected_user="$person_user"'
    printf '%s\n' '    set -- "--user=$injected_user" "$@"'
    printf '%s\n' '  fi'
    printf '%s\n' 'fi'
    printf '%s\n' 'stderr_file=$(mktemp "${TMPDIR:-/tmp}/wp-coding-agents-agent-wp.XXXXXX") || exit 1'
    printf '%s\n' "trap 'rm -f \"\$stderr_file\"' EXIT"
    for argument in "$@"; do
      printf '%q ' "$argument"
    done
    printf '%s\n' '"$@" 2>"$stderr_file"'
    printf '%s\n' 'status=$?'
    printf '%s\n' 'while IFS= read -r line || [ -n "$line" ]; do'
    printf '%s\n' '  if [[ "$line" =~ [Ww]arning ]] && [[ "$line" =~ --(context|user|path|quiet) ]] && [[ "$line" =~ (already[[:space:]]+(registered|exists)|collision|conflict) ]]; then'
    printf '%s\n' '    continue'
    printf '%s\n' '  fi'
    printf '%s\n' '  if [ -n "$injected_user" ] && [[ "$line" == *"Ambiguous user match detected (both ID and user_login exist for identifier '\''$injected_user'\'')"* ]]; then'
    printf '%s\n' '    continue'
    printf '%s\n' '  fi'
    printf '%s\n' '  printf "%s\\n" "$line" >&2'
    printf '%s\n' 'done < "$stderr_file"'
    printf '%s\n' 'exit "$status"'
  } > "$tmp"
  chmod 0755 "$tmp"
  if [ -f "$file" ] && cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi
  mv "$tmp" "$file"
  log "  Wrote agent WP-CLI transport: $file"
}

agents_md_guidance_unregister() {
  local section_id="$1"
  if [ -z "$section_id" ]; then
    warn "  agents_md_guidance_unregister: missing section_id"
    return 1
  fi

  _agents_md_guidance_validate_section_id "$section_id" || return 1

  local file
  file="$(agents_md_guidance_mu_plugin_path)" || return 0
  [ -f "$file" ] || return 0

  if ! grep -q "// BEGIN agents-md-guidance:${section_id}\$" "$file"; then
    return 0
  fi

  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would unregister AGENTS.md guidance section '$section_id' from $file"
    return 0
  fi

  local tmp
  tmp=$(mktemp "${file}.XXXXXX")
  _agents_md_guidance_rewrite "$file" "$section_id" "" > "$tmp"
  mv "$tmp" "$file"
  service_file_normalize_perms "$file"
  log "  Unregistered AGENTS.md guidance section '$section_id' from $file"
  if [ -n "${UPDATED_ITEMS+x}" ]; then
    UPDATED_ITEMS+=("AGENTS.md guidance removed: $section_id")
  fi
}

_agents_md_guidance_render_block() {
  local section_id="$1" priority="$2" label="$3" description="$4" content="$5"
  AGENTS_MD_GUIDANCE_SECTION_ID="$section_id" \
  AGENTS_MD_GUIDANCE_PRIORITY="$priority" \
  AGENTS_MD_GUIDANCE_LABEL="$label" \
  AGENTS_MD_GUIDANCE_DESCRIPTION="$description" \
  AGENTS_MD_GUIDANCE_CONTENT="$content" \
  AGENTS_MD_GUIDANCE_PRODUCER_VERSION="$(agents_md_guidance_producer_version)" \
  AGENTS_MD_GUIDANCE_PRODUCER_SOURCE="$(agents_md_guidance_producer_source)" \
  AGENTS_MD_GUIDANCE_FRESHNESS="${AGENTS_MD_GUIDANCE_FRESHNESS:-conditional}" \
  AGENTS_MD_GUIDANCE_CONDITIONS="${AGENTS_MD_GUIDANCE_CONDITIONS:-Registered by wp-coding-agents when the integration is available; removed when unavailable.}" \
  python3 <<'PY'
import os
import re
import sys

section_id = os.environ["AGENTS_MD_GUIDANCE_SECTION_ID"]
priority = os.environ["AGENTS_MD_GUIDANCE_PRIORITY"]
label = os.environ["AGENTS_MD_GUIDANCE_LABEL"]
description = os.environ.get("AGENTS_MD_GUIDANCE_DESCRIPTION", "")
content = os.environ["AGENTS_MD_GUIDANCE_CONTENT"].rstrip("\n")
producer_version = os.environ["AGENTS_MD_GUIDANCE_PRODUCER_VERSION"]
producer_source = os.environ["AGENTS_MD_GUIDANCE_PRODUCER_SOURCE"]
freshness = os.environ.get("AGENTS_MD_GUIDANCE_FRESHNESS", "conditional")
conditions = os.environ.get("AGENTS_MD_GUIDANCE_CONDITIONS", "")

if not re.fullmatch(r"[A-Za-z0-9_.-]+", section_id):
    sys.stderr.write("AGENTS.md guidance section id may only contain letters, numbers, dots, underscores, and hyphens\n")
    sys.exit(1)
try:
    priority_int = int(priority)
except ValueError:
    sys.stderr.write("AGENTS.md guidance priority must be an integer\n")
    sys.exit(1)

def esc(value):
    return value.replace("\\", "\\\\").replace("'", "\\'")

print(f"    // BEGIN agents-md-guidance:{section_id}")
print("    \\DataMachine\\Engine\\AI\\SectionRegistry::register(")
print("        'AGENTS.md',")
print(f"        '{esc(section_id)}',")
print(f"        {priority_int},")
print("        static function () {")
print("            return <<<'MD'")
print(f"<!-- wp-coding-agents-provenance: version={producer_version} source={producer_source} -->")
print(content)
print("MD;")
print("        },")
print("        array(")
print(f"            'label'       => '{esc(label)}',")
print(f"            'description' => '{esc(description)}',")
print("            'owner'       => 'wp-coding-agents',")
print(f"            'producer_version' => '{esc(producer_version)}',")
print(f"            'producer_source'  => '{esc(producer_source)}',")
print(f"            'freshness'   => '{esc(freshness)}',")
print(f"            'conditions'  => '{esc(conditions)}',")
print("        )")
print("    );")
print(f"    // END agents-md-guidance:{section_id}")
PY
}

_agents_md_guidance_render_wp_cli_transport_block() {
  AGENTS_MD_GUIDANCE_WP_CLI_TRANSPORT="$1" python3 <<'PY'
import os

transport = os.environ["AGENTS_MD_GUIDANCE_WP_CLI_TRANSPORT"]
escaped = transport.replace("\\", "\\\\").replace("'", "\\'")

print("// BEGIN agents-md-guidance:wp-cli-transport")
print("add_filter(")
print("    'datamachine_wp_cli_cmd',")
print("    static function ( $default ) {")
print("        if ( ! is_string( $default ) || 0 !== strpos( $default, 'wp' ) || ( isset( $default[2] ) && ! ctype_space( $default[2] ) ) ) {")
print("            return $default;")
print("        }")
print(f"        return '{escaped}' . substr( $default, 2 );")
print("    },")
print("    100")
print(");")
print("// END agents-md-guidance:wp-cli-transport")
PY
}

_agents_md_guidance_validate_section_id() {
  local section_id="$1"
  if printf '%s' "$section_id" | grep -Eq '^[A-Za-z0-9_.-]+$'; then
    return 0
  fi

  warn "  AGENTS.md guidance section id may only contain letters, numbers, dots, underscores, and hyphens: $section_id"
  return 1
}

_agents_md_guidance_validate_priority() {
  local priority="$1"
  if printf '%s' "$priority" | grep -Eq '^-?[0-9]+$'; then
    return 0
  fi

  warn "  AGENTS.md guidance priority must be an integer: $priority"
  return 1
}

_agents_md_guidance_block_matches() {
  local file="$1" section_id="$2" new_block="$3"
  local existing
  existing=$(awk -v sid="$section_id" '
    $0 ~ "^[[:space:]]*// BEGIN agents-md-guidance:" sid "$" { capturing=1 }
    capturing { print }
    $0 ~ "^[[:space:]]*// END agents-md-guidance:" sid "$" { exit }
  ' "$file")
  [ "$existing" = "$new_block" ]
}

_agents_md_guidance_rewrite() {
  local file="$1" section_id="$2" new_block="$3"
  AGENTS_MD_GUIDANCE_NEW_BLOCK="$new_block" python3 - "$file" "$section_id" <<'PY'
import os
import sys

file_path, section_id = sys.argv[1], sys.argv[2]
new_block = os.environ.get("AGENTS_MD_GUIDANCE_NEW_BLOCK", "")
begin_marker = f"// BEGIN agents-md-guidance:{section_id}"
end_marker = f"// END agents-md-guidance:{section_id}"
file_scope = section_id in {"wp-cli-transport", "convention-files-dir", "memory-file"}

with open(file_path, "r", encoding="utf-8") as fh:
    lines = fh.read().splitlines()

inserted = False
skipping = False
out = []

for line in lines:
    if line.strip() == begin_marker:
        skipping = True
        if new_block and not file_scope:
            out.extend(new_block.splitlines())
            inserted = True
        continue

    if skipping:
        if line.strip() == end_marker:
            skipping = False
        continue

    if not inserted and file_scope and line.startswith("add_action( 'datamachine_sections'"):
        if new_block:
            out.extend(new_block.splitlines())
            out.append("")
            inserted = True

    if not inserted and not file_scope and line == "    // END agents-md-guidance-sections":
        if new_block:
            out.extend(new_block.splitlines())
            inserted = True

    out.append(line)

sys.stdout.write("\n".join(out))
sys.stdout.write("\n")
PY
}

# Function hook for tests; do not follow redirects or use local curl credentials.
agents_md_web_http_status() {
  curl -q --silent --output /dev/null --write-out '%{http_code}' \
    --connect-timeout 3 --max-time 5 "$1"
}

warn_if_agents_md_public() {
  [ "${DRY_RUN:-false}" != true ] || return 0
  case "${SITE_DOMAIN:-}" in
    ''|localhost|*.local|127.0.0.1) return 0 ;;
  esac

  local url="https://$SITE_DOMAIN/AGENTS.md" status
  if ! status=$(agents_md_web_http_status "$url" 2>/dev/null); then
    url="http://$SITE_DOMAIN/AGENTS.md"
    status=$(agents_md_web_http_status "$url" 2>/dev/null) || return 0
  fi
  if [ "$status" = 200 ]; then
    warn "Agent guidance is publicly accessible at $url. Deny web access with nginx: location ~ ^/[^/]+\\.md$ { return 404; } or Apache: <FilesMatch \"^(AGENTS|CLAUDE)\\.md$\"> Require all denied </FilesMatch>" || true
  fi
  return 0
}

# Keep nginx convergence advisory: Apache, unmatched configs, and transaction
# failures still get the same anonymous exposure check as before.
converge_agents_md_nginx_deny() {
  "${PYTHON3_BIN:-python3}" "$SCRIPT_DIR/scripts/agents-md-nginx-deny.py" \
    "${SITE_DOMAIN:-}" "${SITE_PATH:-}" "${DRY_RUN:-false}"
}

protect_agents_md_web_access() {
  if [ "${1:-}" != warn-only ] && [ "${EXTERNAL_WORDPRESS:-false}" != true ]; then
    converge_agents_md_nginx_deny || true
  fi
  warn_if_agents_md_public
}

runtime_generate_instructions() {
  if [ "$DRY_RUN" = false ] && [ -f "$SITE_PATH/AGENTS.md" ]; then
    log "Phase 8: AGENTS.md already exists — skipping (delete to regenerate)"
    agents_md_symlink_claude_md
    return
  fi

  log "Phase 8: Generating AGENTS.md..."

  # Compose from Data Machine's SectionRegistry. DM is mandatory, and compose
  # handles WP-CLI prefix resolution, multisite detection, and plugin sections
  # (intelligence, etc.) automatically at runtime.
  if [ "$DRY_RUN" = false ] && [ "${EXTERNAL_WORDPRESS:-false}" != true ]; then
    sync_homeboy_availability
    if wp_run_as_site_owner datamachine memory compose AGENTS.md 2>/dev/null; then
      service_file_normalize_perms "$SITE_PATH/AGENTS.md"
      log "AGENTS.md composed from SectionRegistry"
      agents_md_symlink_claude_md
      return
    fi
    warn "Compose failed — falling back to static template"
  fi

  # Fallback for dry-run or compose failure: ship a minimal static template.
  local agents_tmpl="$SCRIPT_DIR/workspace/AGENTS.md"
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    agents_tmpl="$SCRIPT_DIR/workspace/AGENTS.external.md"
  fi
  if [ ! -f "$agents_tmpl" ]; then
    error "AGENTS.md template not found at $agents_tmpl"
  fi

  local wp_cli_display="wp"
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    # This checked-in wrapper reads the operator-owned transport from process
    # environment; no transport argv or credential is rendered into guidance.
    wp_cli_display="./.wp-coding-agents/bin/wp-control"
  elif [ "$IS_STUDIO" = true ]; then
    wp_cli_display="studio wp"
  elif [ "$LOCAL_MODE" = false ]; then
    wp_cli_display="wp $WP_ROOT_FLAG --path=$SITE_PATH"
  fi

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would generate AGENTS.md from template"
    echo -e "${BLUE}[dry-run]${NC} Would symlink CLAUDE.md → AGENTS.md (Claude-model context)"
  else
    sed "s|{{WP_CLI_CMD}}|$wp_cli_display|g" "$agents_tmpl" > "$SITE_PATH/AGENTS.md"
    if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
      agents_md_render_external_site "$SITE_PATH/AGENTS.md"
    fi
    service_file_normalize_perms "$SITE_PATH/AGENTS.md"
    agents_md_symlink_claude_md
  fi
}

# Describe how an external runtime reaches the site: always through the control command, and,
# when the runtime supplies them, through a mount of the site's files and a command that runs on
# the WordPress host. Only facts the runtime supplied are stated. Host guidance supplied with
# --host-guidance is opaque operator Markdown appended verbatim as its own "### Host" section.
agents_md_render_external_site() {
  local site_exec=""
  [ -z "${SITE_EXEC_TRANSPORT_JSON:-}" ] || site_exec="./.wp-coding-agents/bin/site-exec"
  python3 - "$1" "$WORDPRESS_PATH" "${WORDPRESS_MOUNT:-}" "$site_exec" "${HOST_GUIDANCE_FILE:-}" <<'PY' || error "Could not render the external WordPress site section into $1"
import sys
path, wordpress_path, mount, site_exec, host_guidance = sys.argv[1:]
lines = []
if mount:
    lines.append(f"The WordPress files at `{wordpress_path}` are mounted at `{mount}`. Edits there change the live site at once.")
else:
    lines.append("Treat the installed WordPress filesystem as remote in this runtime.")
if site_exec:
    lines.append(
        f"`{site_exec} <command> [args...]` runs a command on the WordPress host, where the site lives at "
        f"`{wordpress_path}`. Search the site there, for example `{site_exec} grep -rl <text> {wordpress_path}/wp-content`: "
        "it runs where the files are, so it is far faster than searching through a mount."
    )
lines.append("Use the control command for live WordPress state and abilities.")
if not mount:
    lines.append(
        "Confine code changes to the explicitly configured Git checkout roots. "
        "Use the runtime configuration as the source of truth for local paths and repository authority."
    )
with open(path, encoding="utf-8") as stream:
    content = stream.read().replace("{{WORDPRESS_SITE}}", "\n\n".join(lines))
if host_guidance:
    try:
        with open(host_guidance, encoding="utf-8") as stream:
            guidance = stream.read().strip()
    except (OSError, UnicodeDecodeError) as exc:
        sys.exit(f"Could not read --host-guidance file {host_guidance}: {exc}")
    if guidance:
        content = content.rstrip("\n") + "\n\n### Host\n\n" + guidance + "\n"
with open(path, "w", encoding="utf-8") as stream:
    stream.write(content)
PY
}

# cwd; Pi reads it too. Relative target survives directory moves.
# Skipped when CLAUDE.md is a regular file — it is user-owned.
# See: Extra-Chill/wp-coding-agents#108
agents_md_symlink_claude_md() {
  local agents_md="$SITE_PATH/AGENTS.md"
  local claude_md="$SITE_PATH/CLAUDE.md"
  [ -f "$agents_md" ] || return 0
  if [ -L "$claude_md" ] || [ ! -e "$claude_md" ]; then
    (cd "$SITE_PATH" && ln -sf AGENTS.md CLAUDE.md)
    log "Symlinked CLAUDE.md → AGENTS.md (covers Claude-model sessions)"
  fi
}
