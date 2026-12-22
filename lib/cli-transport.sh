#!/bin/bash
# lib/cli-transport.sh — wp-coding-agents-owned CLI dispatch transport writer.

cli_transport_mu_plugin_path() {
  if [ -z "${SITE_PATH:-}" ]; then
    return 1
  fi
  printf '%s' "$SITE_PATH/wp-content/mu-plugins/wp-coding-agents-cli-transport.php"
}

cli_transport_install() {
  cli_transport_retire_onboarding_mu_plugin
  # The transport asks this probe whether the host can run processes, so it goes
  # first. The integration plugin's copy is the only source of those rules.
  _cli_transport_install_file \
    carried-plugins/wp-coding-agents-integration/src/HostProcessProbe.php \
    wp-coding-agents-host-process-probe.php "host process probe" || return 1
  _cli_transport_install_file \
    templates/wp-coding-agents-cli-transport.php \
    wp-coding-agents-cli-transport.php "CLI transport runtime"
}

# Personal onboarding moved into the wp-coding-agents-integration plugin.
cli_transport_retire_onboarding_mu_plugin() {
  local file
  file="$(cli_transport_mu_plugin_path)" || return 0
  file="${file%/*}/wp-coding-agents-onboarding.php"
  [ -f "$file" ] && grep -q 'Plugin Name: wp-coding-agents — personal onboarding' "$file" || return 0
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE:-}[dry-run]${NC:-} Would remove retired onboarding mu-plugin at $file"
    return 0
  fi
  rm -f "$file"
  log "  Removed retired onboarding mu-plugin: $file"
}

# _cli_transport_install_file <source relative to SCRIPT_DIR> <mu-plugin name> <label>
_cli_transport_install_file() {
  local file template dir label="$3"
  file="$(cli_transport_mu_plugin_path)" || {
    warn "  cli_transport_install: SITE_PATH not set — skipping"
    return 1
  }
  file="${file%/*}/$2"
  template="$SCRIPT_DIR/$1"
  if [ ! -f "$template" ]; then
    warn "  cli_transport_install: missing source $template"
    return 1
  fi

  dir="${file%/*}"
  if [ "${DRY_RUN:-false}" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} Would mkdir -p $dir"
    echo -e "${BLUE}[dry-run]${NC} Would sync $label mu-plugin to $file"
    return 0
  fi

  mkdir -p "$dir"
  if [ -f "$file" ] && cmp -s "$template" "$file"; then
    service_file_normalize_perms "$file"
    return 0
  fi

  cp "$template" "$file"
  service_file_normalize_perms "$file"
  log "  Synced $label mu-plugin: $file"
  if [ -n "${UPDATED_ITEMS+x}" ]; then
    UPDATED_ITEMS+=("$label")
  fi
}
