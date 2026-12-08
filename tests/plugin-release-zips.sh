#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/lib/wordpress.sh"
source "$ROOT/lib/plugin-upgrade.sh"
source "$ROOT/lib/data-machine.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
SITE_PATH="$tmp/site"
DRY_RUN=false
MULTISITE=false
LOCAL_MODE=true
WP_ROOT_FLAG=''
UPDATED_ITEMS=()
PLUGIN_UPDATE_MUTATED=false
mkdir -p "$tmp/bin"
export RELEASE_FIXTURES="$ROOT/tests/fixtures/plugin-updates" API_CALLS="$tmp/api"
# Stub the real API executable; exercise the actual bounded phase runner.
printf '%s\n' '#!/bin/bash' 'echo "$*" >> "$API_CALLS"' 'case "$*" in' '*/releases/tags/*) /bin/cat "$TAG_FIXTURES/${2##*/}.json" ;;' '*Automattic/intelligence*page=1) /bin/cat "$RELEASE_FIXTURES/intelligence-releases.json" ;;' '*Automattic/intelligence*) echo "[]" ;;' '*page=1) /bin/cat "$RELEASE_FIXTURES/releases.json" ;;' '*page=2) if [ "${LEGACY_ONLY:-false}" = true ]; then echo "[]"; else /bin/cat "$RELEASE_FIXTURES/releases-page-2.json"; fi ;;' '*) echo "[]" ;;' 'esac' > "$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"
# Upgrades install the locked release: version files plus the release asset
# digest for that tag, served here as file:// zips.
export TAG_FIXTURES="$tmp/tags"
PLUGIN_LOCK_DIR="$tmp/locks"
mkdir -p "$TAG_FIXTURES" "$PLUGIN_LOCK_DIR"
echo 0.201.0 > "$PLUGIN_LOCK_DIR/data-machine-version"
echo 1.0.1 > "$PLUGIN_LOCK_DIR/intelligence-version"
lock_release() { # tag asset [digest]
  printf 'zip %s\n' "$1" > "$tmp/$2"
  local sha="${3:-$(sha256sum "$tmp/$2" | awk '{print $1}')}"
  printf '{"tag_name":"%s","assets":[{"name":"%s","browser_download_url":"file://%s","digest":"sha256:%s"}]}\n' "$1" "$2" "$tmp/$2" "$sha" > "$TAG_FIXTURES/$1.json"
}
lock_release data-machine-v0.201.0 data-machine.zip
lock_release v1.0.1 intelligence.zip
log() { echo "$*"; }
warn() { echo "$*" >&2; }
wp_cmd() {
  printf '%s\n' "$*" >> "$tmp/wp"
  if [ "$1 $2" = 'plugin get' ]; then
    echo "$installed"
  elif [ "$1 $2" = 'option get' ]; then
    [ -f "$tmp/owned" ] && cat "$tmp/owned" || return 1
  elif [ "$1 $2" = 'option update' ]; then
    [ "$DRY_RUN" = true ] || printf '%s\n' "$4" > "$tmp/owned"
  elif [ "$1 $2" = 'plugin install' ]; then
    [ "$DRY_RUN" = true ] || { rm -rf "$SITE_PATH/wp-content/plugins/${plugin_slug:-data-machine}"; mkdir -p "$SITE_PATH/wp-content/plugins/${plugin_slug:-data-machine}"; }
  fi
}
update() { update_plugin_from_release_zip data-machine; }
assert_contains() { grep -Fq -- "$2" "$1" || { echo "Missing: $2" >&2; exit 1; }; }

install_plugin_from_release_zip data-machine Extra-Chill/data-machine data-machine.zip data-machine
assert_contains "$tmp/wp" 'plugin install https://example.test/data-machine.zip --force'
assert_contains "$tmp/wp" 'plugin activate data-machine'
assert_contains "$tmp/api" 'page=3'
assert_contains "$tmp/owned" 'data-machine'
echo 'PASS fresh install, sibling filtering and pagination, ownership recorded'

: > "$tmp/wp"
installed=0.200.1
update
[ "$PLUGIN_UPDATE_MUTATED" = true ]
[ "${UPDATED_ITEMS[0]}" = 'data-machine data-machine-v0.201.0' ]
assert_contains "$tmp/wp" '/data-machine.zip --force'
assert_contains "$tmp/api" 'repos/Extra-Chill/data-machine/releases/tags/data-machine-v0.201.0'
echo 'PASS zip upgrade to the locked release'

# A zip whose SHA-256 differs from the locked digest is never installed.
lock_release data-machine-v0.201.0 data-machine.zip "$(printf '0%.0s' $(seq 64))"
: > "$tmp/wp"
PLUGIN_UPDATE_MUTATED=false
if update > "$tmp/wrong-sha" 2>&1; then echo 'wrong sha update succeeded' >&2; exit 1; fi
! grep -q 'plugin install' "$tmp/wp"
[ "$PLUGIN_UPDATE_MUTATED" = false ]
assert_contains "$tmp/wrong-sha" 'does not match locked'
lock_release data-machine-v0.201.0 data-machine.zip
echo 'PASS wrong sha256 refused'

: > "$tmp/wp"
PLUGIN_UPDATE_MUTATED=false
installed=0.201.0
update
! grep -q 'plugin install' "$tmp/wp"
[ "$PLUGIN_UPDATE_MUTATED" = false ]
echo 'PASS already current'

plugin_dir="$SITE_PATH/wp-content/plugins/data-machine"
git init -q "$plugin_dir"
git -C "$plugin_dir" -c user.name=Test -c user.email=test@example.test commit -qm initial --allow-empty
update
[ ! -e "$plugin_dir/.git" ]
[ "$PLUGIN_UPDATE_MUTATED" = true ]
echo 'PASS same-version git migration'

git init -q "$plugin_dir"
echo dirty > "$plugin_dir/local.txt"
: > "$tmp/wp"
update
[ -e "$plugin_dir/local.txt" ]
[ ! -s "$tmp/wp" ]
echo 'PASS dirty checkout skipped'
rm -rf "$plugin_dir/.git" "$plugin_dir/local.txt"

installed=0.200.1
DRY_RUN=true
: > "$tmp/wp"
update > "$tmp/dry"
assert_contains "$tmp/dry" '[dry-run] Would install'
assert_contains "$tmp/dry" "file://$tmp/data-machine.zip (sha256 "
! grep -q 'plugin install' "$tmp/wp"
DRY_RUN=false

installed=0.999.0
: > "$tmp/wp"
update
! grep -q 'plugin install' "$tmp/wp"
echo 'PASS dry run and no downgrade'

# A directory placed by something else (deploy pipeline, wp-admin) is never
# touched: not on upgrade, not on setup.
rm -f "$tmp/owned"
installed=0.100.0
: > "$tmp/wp"
PLUGIN_UPDATE_MUTATED=false
update > "$tmp/foreign"
! grep -q 'plugin install' "$tmp/wp"
[ "$PLUGIN_UPDATE_MUTATED" = false ]
assert_contains "$tmp/foreign" 'managed outside wp-coding-agents'
: > "$tmp/wp"
install_plugin_from_release_zip data-machine Extra-Chill/data-machine data-machine.zip data-machine > "$tmp/foreign"
! grep -q 'plugin install' "$tmp/wp"
assert_contains "$tmp/foreign" 'managed outside wp-coding-agents'
echo 'PASS foreign-managed install left alone'

# Intelligence installs and updates from the public Automattic/intelligence
# release zip by default, right after Data Machine.
grep -A1 '^    install_data_machine$' "$ROOT/setup.sh" | grep -q '^    install_intelligence$'
plugin_slug=intelligence
rm -f "$tmp/owned"
: > "$tmp/wp"; : > "$tmp/api"
MULTISITE=false
install_intelligence > /dev/null
assert_contains "$tmp/api" 'repos/Automattic/intelligence/releases'
assert_contains "$tmp/wp" 'plugin install https://example.test/intelligence.zip --force'
assert_contains "$tmp/wp" 'plugin activate intelligence'
assert_contains "$tmp/owned" 'intelligence'
echo 'PASS Intelligence fresh install from Automattic/intelligence'

: > "$tmp/wp"
installed=1.0.1
install_intelligence > /dev/null
assert_contains "$tmp/wp" 'plugin install https://example.test/intelligence.zip --force'
UPDATED_ITEMS=()
PLUGIN_UPDATE_MUTATED=false
INSTALL_DATA_MACHINE=true
PLUGINS_ONLY=true
: > "$tmp/wp"
plugin_update_execute() { shift; "$@"; }
upgrade_data_machine_plugins > "$tmp/intelligence-upgrade"
! grep -q 'plugin install' "$tmp/wp"
assert_contains "$tmp/intelligence-upgrade" 'Plugin intelligence already current (1.0.1); locked release is 1.0.1'
echo 'PASS Intelligence setup re-run and upgrade idempotent'

installed=1.0.0
: > "$tmp/wp"
upgrade_data_machine_plugins > /dev/null
assert_contains "$tmp/wp" '/intelligence.zip --force'
[ "${UPDATED_ITEMS[0]}" = 'intelligence v1.0.1' ]
[ "$PLUGIN_UPDATE_MUTATED" = true ]
echo 'PASS Intelligence upgrade to the locked release'
unset -f plugin_update_execute
PLUGINS_ONLY=false
plugin_slug=data-machine

export LEGACY_ONLY=true
resolved=$(plugin_release_zip_resolve Extra-Chill/data-machine data-machine.zip data-machine)
[[ "$resolved" = *https://example.test/legacy.zip ]]
echo 'PASS legacy-only repository'

# Force the curl fallback without depending on whether gh is host-installed.
command() {
  if [ "$*" = '-v gh' ]; then return 1; fi
  builtin command "$@"
}
curl() {
  printf '%s\n' "$*" >> "$tmp/curl"
  case "${*: -1}" in
    *page=1) /bin/cat "$RELEASE_FIXTURES/releases.json" ;;
    *) echo '[]' ;;
  esac
}
export GH_TOKEN=fixture-token
resolved=$(plugin_release_zip_resolve Extra-Chill/data-machine data-machine.zip data-machine)
[[ "$resolved" = *https://example.test/legacy.zip ]]
assert_contains "$tmp/curl" 'Authorization: Bearer fixture-token'
echo 'PASS authenticated curl fallback'
