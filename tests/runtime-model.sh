#!/bin/bash
# Setup and upgrade remove the retired runtime model mu-plugin from the site,
# colocated or through an external runtime's mount, and leave a file of the
# same name that wp-coding-agents did not write.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/runtime-model.sh"
log() { :; }

check() {
  local label="$1" header="$2" want="$3" external="$4" mu="$TMP/site/wp-content/mu-plugins"
  mkdir -p "$mu"
  printf '<?php\n/**\n * Plugin Name: %s\n */\n' "$header" > "$mu/wp-coding-agents-runtime-model.php"
  if [ "$external" = true ]; then
    EXTERNAL_WORDPRESS=true WORDPRESS_MOUNT="$TMP/site" runtime_model_retire
  else
    SITE_PATH="$TMP/site" runtime_model_retire
  fi
  if [ -e "$mu/wp-coding-agents-runtime-model.php" ]; then got=kept; else got=removed; fi
  [ "$got" = "$want" ] || { printf 'FAIL: %s: %s, want %s\n' "$label" "$got" "$want"; exit 1; }
  printf 'ok   %s\n' "$label"
  rm -rf "$TMP/site"
}

check 'colocated site' 'wp-coding-agents - runtime model' removed false
check 'external runtime mount' 'wp-coding-agents - runtime model' removed true
check "a file wp-coding-agents didn't write" 'Something else' kept false
echo 'PASS: runtime model retired'
