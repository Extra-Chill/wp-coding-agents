#!/bin/bash
# Removes the retired runtime model mu-plugin. Data Machine 0.236.4 reports the
# agent's model with its injectable memory files itself, so a runtime learns it
# from the context it reads at start, before setup runs.

runtime_model_retire() {
  local root file
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then root="${WORDPRESS_MOUNT:-}"; else root="${SITE_PATH:-}"; fi
  [ -n "$root" ] || return 0
  file="$root/wp-content/mu-plugins/wp-coding-agents-runtime-model.php"
  [ -f "$file" ] && grep -q 'Plugin Name: wp-coding-agents - runtime model' "$file" || return 0
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would remove retired runtime model mu-plugin at $file"
    return 0
  fi
  rm -f "$file"
  log "  Removed retired runtime model mu-plugin: $file"
  [ -z "${UPDATED_ITEMS+x}" ] || UPDATED_ITEMS+=("removed retired runtime model mu-plugin")
}
