#!/bin/bash
# tests/wp-codebox-subtree.sh — unit test for the WP Codebox subtree updater.
#
# Verifies the drift-prevention helper without touching the network: a stubbed
# `git ls-remote` provides the latest tag, and the test asserts the helper's
# decisions (skip when not installed, no-op when already current, sync when
# behind, delegate when it is a real git checkout).
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/wp-codebox.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# --- Minimal harness state + stubs the helper depends on. -------------------
BLUE=""
NC=""
DRY_RUN=false
INSTALL_DATA_MACHINE=true
declare -a UPDATED_ITEMS=()
declare -a LOG_LINES=()

log()  { LOG_LINES+=("$*"); }
warn() { LOG_LINES+=("WARN: $*"); }
fix_ownership() { :; }
activate_plugin() { :; }
update_plugin_to_latest_tag() { LOG_LINES+=("DELEGATED: $1"); }
plugin_update_run_phase() {
  local slug="$1" phase="$2"
  shift 2
  PLUGIN_PHASE_OUTPUT="$("$@")"
}

logged_contains() {
  local needle="$1"
  local line
  for line in "${LOG_LINES[@]}"; do
    case "$line" in
      *"$needle"*) return 0 ;;
    esac
  done
  return 1
}

fail() { echo "FAIL: $1" >&2; exit 1; }

# Stub git: only `git ls-remote --tags ...` is used for tag resolution here.
FAKE_BIN="$TMP/bin"
mkdir -p "$FAKE_BIN"
cat > "$FAKE_BIN/git" <<'SH'
#!/bin/bash
if [ "$1" = "ls-remote" ]; then
  # Emit a couple of refs; helper takes the highest via sort -V.
  printf 'abc\trefs/tags/v0.4.0\n'
  printf 'def\trefs/tags/v0.5.0\n'
  exit 0
fi
# clone/sparse-checkout are only allowed when a fake upstream subtree is
# provided via FAKE_WP_CODEBOX_SRC; otherwise make it loud.
if [ -n "${FAKE_WP_CODEBOX_SRC:-}" ]; then
  if [ "$1" = "clone" ]; then
    dest="${!#}"
    mkdir -p "$dest/packages"
    cp -a "$FAKE_WP_CODEBOX_SRC" "$dest/packages/wordpress-plugin"
    exit 0
  fi
  if [ "$1" = "-C" ] && [ "$3" = "sparse-checkout" ]; then
    exit 0
  fi
fi
echo "unexpected git invocation: $*" >&2
exit 1
SH
chmod +x "$FAKE_BIN/git"
PATH="$FAKE_BIN:$PATH"
export PATH

make_plugin_dir() {
  local version="$1"
  local dir="$TMP/site/wp-content/plugins/wp-codebox"
  rm -rf "$dir"
  mkdir -p "$dir/src"
  cat > "$dir/wp-codebox.php" <<PHP
<?php
/**
 * Plugin Name: WP Codebox
 * Version: ${version}
 */
PHP
  echo "$dir"
}

# --- Case 1: not installed → skip cleanly. ----------------------------------
SITE_PATH="$TMP/empty-site"
mkdir -p "$SITE_PATH/wp-content/plugins"
LOG_LINES=()
update_wp_codebox_plugin_subtree
logged_contains "not installed" || fail "Case 1: expected not-installed skip"

# --- Case 2: installed and already at latest (0.5.0) → no-op. ----------------
SITE_PATH="$TMP/site"
make_plugin_dir "0.5.0" >/dev/null
LOG_LINES=()
update_wp_codebox_plugin_subtree
logged_contains "already at latest tag (v0.5.0)" || fail "Case 2: expected already-at-latest no-op"
[ "${#UPDATED_ITEMS[@]}" -eq 0 ] || fail "Case 2: must not record an update when current"

# --- Case 3: real git checkout → delegate to update_plugin_to_latest_tag. -----
SITE_PATH="$TMP/site"
plugin_dir="$(make_plugin_dir "0.4.0")"
mkdir -p "$plugin_dir/.git"
LOG_LINES=()
update_wp_codebox_plugin_subtree
logged_contains "DELEGATED: wp-codebox" || fail "Case 3: expected delegation for a git checkout"
rm -rf "$plugin_dir/.git"

# --- Case 4: behind + dry-run → reports the intended sync, performs no write. -
# Dry-run lines are emitted to stdout (echo), matching the codebase convention,
# so capture stdout rather than the log buffer for this case.
SITE_PATH="$TMP/site"
make_plugin_dir "0.4.0" >/dev/null
DRY_RUN=true
UPDATED_ITEMS=()
case4_out="$(update_wp_codebox_plugin_subtree)"
case "$case4_out" in
  *"0.4.0 → 0.5.0"*) : ;;
  *) fail "Case 4: expected dry-run to report 0.4.0 → 0.5.0 (got: $case4_out)" ;;
esac
[ "${#UPDATED_ITEMS[@]}" -eq 0 ] || fail "Case 4: dry-run must not record an update"
DRY_RUN=false

# --- Case 5: --no-data-machine equivalent (INSTALL_DATA_MACHINE=false) skips. -
SITE_PATH="$TMP/site"
make_plugin_dir "0.4.0" >/dev/null
INSTALL_DATA_MACHINE=false
LOG_LINES=()
update_wp_codebox_plugin_subtree
[ "${#LOG_LINES[@]}" -eq 0 ] || fail "Case 5: expected a clean skip when Data Machine install is disabled"
INSTALL_DATA_MACHINE=true

# --- Case 6: symlinked install (e.g. Homeboy release dir) → skip untouched. ---
SITE_PATH="$TMP/link-site"
release_dir="$TMP/.homeboy-releases/wp-codebox/r1/wp-codebox"
mkdir -p "$release_dir/src" "$SITE_PATH/wp-content/plugins"
cat > "$release_dir/wp-codebox.php" <<'PHP'
<?php
/**
 * Plugin Name: WP Codebox
 * Version: 0.4.0
 */
PHP
echo "<?php // trait" > "$release_dir/src/trait-wp-codebox-abilities-permissions.php"
ln -s "$release_dir" "$SITE_PATH/wp-content/plugins/wp-codebox"
before="$(cd "$release_dir" && find . -type f -exec sha256sum {} + | sort)"
FAKE_WP_CODEBOX_SRC="$TMP/upstream-unused"
export FAKE_WP_CODEBOX_SRC
UPDATED_ITEMS=()
LOG_LINES=()
update_wp_codebox_plugin_subtree
unset FAKE_WP_CODEBOX_SRC
logged_contains "managed outside wp-coding-agents" || fail "Case 6: expected managed-outside skip for symlinked install"
[ -L "$SITE_PATH/wp-content/plugins/wp-codebox" ] || fail "Case 6: symlink must remain"
after="$(cd "$release_dir" && find . -type f -exec sha256sum {} + | sort)"
[ "$before" = "$after" ] || fail "Case 6: symlink target must be untouched"
[ "${#UPDATED_ITEMS[@]}" -eq 0 ] || fail "Case 6: must not record an update for a symlinked install"

# --- Case 7: owned copied install behind → staged swap with new files. --------
SITE_PATH="$TMP/site"
plugin_dir="$(make_plugin_dir "0.4.0")"
echo "old" > "$plugin_dir/src/old-only.php"
mkdir -p "$plugin_dir/vendor"
echo "keep" > "$plugin_dir/vendor/autoload.php"
upstream="$TMP/upstream/wordpress-plugin"
mkdir -p "$upstream/src" "$upstream/assets"
cat > "$upstream/wp-codebox.php" <<'PHP'
<?php
/**
 * Plugin Name: WP Codebox
 * Version: 0.5.0
 */
PHP
echo "<?php // trait" > "$upstream/src/trait-wp-codebox-abilities-permissions.php"
echo "css" > "$upstream/assets/app.css"
echo "# readme" > "$upstream/README.md"
FAKE_WP_CODEBOX_SRC="$upstream"
export FAKE_WP_CODEBOX_SRC
UPDATED_ITEMS=()
LOG_LINES=()
update_wp_codebox_plugin_subtree
unset FAKE_WP_CODEBOX_SRC
[ "$(_wp_codebox_header_version "$plugin_dir/wp-codebox.php")" = "0.5.0" ] || fail "Case 7: main file not updated"
[ -f "$plugin_dir/src/trait-wp-codebox-abilities-permissions.php" ] || fail "Case 7: new src file missing"
[ ! -e "$plugin_dir/src/old-only.php" ] || fail "Case 7: stale src file should be replaced"
[ -f "$plugin_dir/assets/app.css" ] || fail "Case 7: assets not synced"
[ -f "$plugin_dir/README.md" ] || fail "Case 7: README not synced"
[ "$(cat "$plugin_dir/vendor/autoload.php")" = "keep" ] || fail "Case 7: extra pre-existing file must survive"
leftovers="$(find "$SITE_PATH/wp-content/plugins" -maxdepth 1 -name 'wp-codebox.wca-*')"
[ -z "$leftovers" ] || fail "Case 7: staging/backup dirs left behind: $leftovers"
[ "${#UPDATED_ITEMS[@]}" -eq 1 ] || fail "Case 7: expected one recorded update"

echo "wp-codebox-subtree tests passed"
