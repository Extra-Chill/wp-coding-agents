#!/bin/bash
# Reject language-toolchain names in rendered AGENTS.md guidance.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/source-policy.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/agents-md-guidance.sh"

# Homeboy uses a live PHP callback instead of a static guidance_render hook.
# Render the callback without needing Homeboy installed or running any binary.
render_homeboy() {
  _guidance_homeboy_resolve_bin() { printf '%s\n' "$BASH"; }
  cat > "$TMP/homeboy.php" <<'PHP'
<?php
namespace DataMachine\Engine\AI;

class SectionRegistry {
    public static function register($filename, $slug, $priority, $callback, $metadata): void {
        echo $callback();
    }
}
PHP
  _guidance_homeboy_live_block >> "$TMP/homeboy.php"
  php "$TMP/homeboy.php"
}

# Match complete words, including any variable with a CARGO_ prefix.
toolchains='cargo|rustc|cargo_[[:alnum:]_]*|npm|composer|pip|go[[:blank:]]+build'
failed=0

for unit in guidance/*.sh; do
  case "$unit" in
    guidance/_*) continue ;; # Dispatcher/support files do not render sections.
  esac

  (
    # shellcheck disable=SC1090
    source "$unit"
    AGENT_TMPDIR=/tmp
    SOURCE_MODE=workspace
    WORKSPACE_REPOSITORIES=
    OWNED_SOURCES=
    OWNED_WRITABLE=
    case "$unit" in
      guidance/homeboy.sh) render_homeboy ;;
      guidance/*.owned.sh)
        SOURCE_MODE=owned
        guidance_render
        OWNED_SOURCES=wp-content/plugins/example
        OWNED_WRITABLE=wp-config.php
        guidance_render
        ;;
      *) guidance_render ;;
    esac
  ) > "$TMP/rendered"

  if [ ! -s "$TMP/rendered" ]; then
    echo "  FAIL $unit rendered no guidance" >&2
    failed=1
  elif LC_ALL=C grep -Einw -- "$toolchains" "$TMP/rendered" > "$TMP/matches"; then
    echo "  FAIL $unit rendered toolchain-specific guidance:" >&2
    cat "$TMP/matches" >&2
    failed=1
  else
    status=$?
    [ "$status" -eq 1 ] || exit "$status"
    echo "  ok   $unit"
  fi
done

exit "$failed"
