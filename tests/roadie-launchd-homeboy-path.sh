#!/bin/bash
# Exercise launchd rendering and upgrade against a temporary service definition.
# Fixture variables are read by the sourced bridge and library functions.
# shellcheck disable=SC2034
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
unset WP_CODING_AGENTS_HOMEBOY_SYSTEM_BIN

# No host Homeboy can leak into command -v under the unattended PATH.
mkdir -p "$TMP/tools" "$HOME/Library/LaunchAgents"
for tool in awk cat cmp cp dirname python3 sed; do
  ln -s "$(command -v "$tool")" "$TMP/tools/$tool"
done

source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/homeboy.sh"
source "$SCRIPT_DIR/bridges/_dispatch.sh"
source "$SCRIPT_DIR/bridges/roadie.sh"
LOCAL_MODE=true
EXTERNAL_WORDPRESS=false
DRY_RUN=false
ROADIE_DATA_DIR="$TMP/.roadie"
ROADIE_BIN="$TMP/roadie/bin/roadie"
SITE_PATH="$TMP/site"
WP_CLI_TRANSPORT=(wp)
TIMESTAMP=fixture
UPDATED_ITEMS=()

# Only the service file under the fake HOME may be changed. Skip unrelated
# upgrade-job installation and Pi selection; never invoke launchd.
_roadie_install_upgrade_launchd() { :; }
_roadie_select_pi() { :; }
roadie_bin() { printf '%s\n' "$ROADIE_BIN"; }
launchctl() { printf 'unexpected launchctl call\n' >&2; exit 1; }

make_homeboy() {
  mkdir -p "$1"
  printf '#!/bin/sh\nexit 0\n' > "$1/homeboy"
  chmod +x "$1/homeboy"
}
plist_path() {
  python3 -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb"))["EnvironmentVariables"]["PATH"])' "$1"
}
assert_equal() {
  if [ "$1" != "$2" ]; then
    printf 'FAIL: %s\nexpected: %s\nactual:   %s\n' "$3" "$1" "$2" >&2
    exit 1
  fi
}

plist="$HOME/Library/LaunchAgents/com.wp.roadie.plist"
custom_dir="$HOME/tools & utilities/bin"
output="$TMP/rendered.plist"
notices="$TMP/notices"
base_path="$HOME/.local/bin:$TMP/roadie/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# First installation without Homeboy keeps exactly the default PATH.
PATH="$TMP/tools" bridge_render_launchd com.wp.roadie > "$output" 2> "$notices"
assert_equal "$base_path" "$(plist_path "$output")" 'no Homeboy adds no directory'
assert_equal '' "$(<"$notices")" 'no Homeboy adds no notice'

# First installation can find Cargo without an interactive PATH or old plist.
make_homeboy "$HOME/.cargo/bin"
assert_equal "$HOME/.cargo/bin/homeboy" "$(PATH="$TMP/tools" homeboy_bin)" 'shared lookup finds Cargo'
PATH="$TMP/tools" bridge_render_launchd com.wp.roadie > "$output" 2> "$notices"
assert_equal "$HOME/.cargo/bin:$base_path" "$(plist_path "$output")" 'Cargo leads PATH'
assert_equal '' "$(<"$notices")" 'first installation does not report retention'

# Install with a custom binary, then rewrite with an unattended PATH. The
# custom directory is still present in the old plist, not in the base PATH.
make_homeboy "$custom_dir"
plist_document > "$plist" <<EOF
    <key>EnvironmentVariables</key>
    <dict>
        <key>PATH</key>
        <string>$(xml_escape "$custom_dir")</string>
    </dict>
EOF
assert_equal "$custom_dir/homeboy" "$(PATH="$TMP/tools" homeboy_bin)" 'shared lookup finds the installed service binary before Cargo'
# Use a fixture-only candidate PATH to exercise the notice even on hosts that
# have a separate Homeboy in one of the default service directories.
retained_path="$(PATH="$TMP/tools" _roadie_launchd_path_value "$TMP/roadie/bin" 2> "$notices")"
assert_equal "$custom_dir:$TMP/roadie/bin" "$retained_path" 'preserves the old directory when the candidate PATH has no Homeboy'
assert_equal "Keeping Homeboy directory $custom_dir from the existing Roadie service PATH." "$(<"$notices")" 'emits exactly one retention notice'
PATH="$TMP/tools" bridge_update_launchd > "$TMP/upgrade.log" 2> "$notices"
assert_equal "$custom_dir:$base_path" "$(plist_path "$plist")" 'unattended upgrade rewrites PATH without losing the custom directory'

make_homeboy "$HOME/explicit/bin"
export WP_CODING_AGENTS_HOMEBOY_SYSTEM_BIN="$HOME/explicit/bin/homeboy"
assert_equal "$WP_CODING_AGENTS_HOMEBOY_SYSTEM_BIN" "$(PATH="$custom_dir:$TMP/tools" homeboy_bin)" 'explicit binary beats PATH, installed service, and Cargo'
PATH="$TMP/tools" bridge_render_launchd com.wp.roadie > "$output" 2> "$notices"
assert_equal "$HOME/explicit/bin:$base_path" "$(plist_path "$output")" 'explicit binary directory leads PATH'
assert_equal '' "$(<"$notices")" 'explicit selection does not report retention'

# A stale plist is not evidence that the binary is still installed.
unset WP_CODING_AGENTS_HOMEBOY_SYSTEM_BIN
cp "$plist.backup.$TIMESTAMP" "$plist"
chmod -x "$custom_dir/homeboy"
rm "$HOME/.cargo/bin/homeboy"
PATH="$TMP/tools" bridge_render_launchd com.wp.roadie > "$output" 2> "$notices"
assert_equal "$base_path" "$(plist_path "$output")" 'stale PATH does not reintroduce a missing Homeboy directory'
assert_equal '' "$(<"$notices")" 'stale PATH adds no notice'
printf 'PASS: tests/roadie-launchd-homeboy-path.sh\n'
