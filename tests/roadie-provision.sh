#!/bin/bash
# tests/roadie-provision.sh — Roadie is installed from the pinned release.
#
# VPS installs put the pinned release tarball into a root-owned, world-readable
# system prefix: the service user runs it, the web user runs `roadie send` from
# it, and Roadie never upgrades itself (ROADIE_MANAGED=1). Local installs use
# the user's global npm. The installed version is read from package.json, so
# detection never launches the binary (an installed bridge may keep running
# after printing --version).
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

FAIL=0
PASS=0
check() {
  if [ "$1" -eq 0 ]; then echo "  ok   $2"; PASS=$((PASS + 1)); else echo "  FAIL $2"; FAIL=$((FAIL + 1)); fi
}

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/roadie.sh"

log() { :; }
warn() { printf 'WARN: %s\n' "$*" >> "$TMP/warn.log"; }
DRY_RUN=false
UPDATED_ITEMS=()
PENDING_ITEMS=()
SITE_PATH="$TMP/site"

# Fake npm: records argv and lays out a package at the requested prefix.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/npm" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$NPM_LOG"
if [ "$1" = root ]; then printf '%s\n' "$FAKE_GLOBAL_ROOT"; exit 0; fi
prefix=""
while [ $# -gt 0 ]; do
  [ "$1" = --prefix ] && prefix="$2"
  shift
done
[ -n "$prefix" ] || exit 0
[ -n "${FAKE_NPM_NOOP:-}" ] && exit 0
pkg="$prefix/lib/node_modules/@extrachill/roadie"
mkdir -p "$pkg/dist/agent-backend/pi" "$prefix/bin"
printf '{"version":"%s"}\n' "$FAKE_VERSION" > "$pkg/package.json"
[ -z "${INSTALL_HOOK:-}" ] || "$INSTALL_HOOK" during || exit 1
[ -z "${FAKE_NPM_FAIL:-}" ] || exit 1
cp "$CLI_FIXTURE" "$pkg/bin.mjs"
chmod 0700 "$pkg/bin.mjs"
ln -s ../lib/node_modules/@extrachill/roadie/bin.mjs "$prefix/bin/roadie"
[ -n "${FAKE_NO_EXTENSION:-}" ] || printf 'export default "%s";\n' "$FAKE_VERSION" > "$pkg/dist/agent-backend/pi/roadie-extension.js"
SH
chmod +x "$TMP/bin/npm"
export PATH="$TMP/bin:$PATH" NPM_LOG="$TMP/npm.log" VERSION_PROBE="$TMP/version-invoked" CLI_FIXTURE="$TMP/cli.mjs"
cat > "$CLI_FIXTURE" <<'JS'
#!/usr/bin/env node
import fs from 'node:fs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
const [mailbox] = process.argv.slice(2);
if (!mailbox) { fs.writeFileSync(process.env.VERSION_PROBE, ''); process.exit(); }
const extension = new URL('./dist/agent-backend/pi/roadie-extension.js', import.meta.url);
fs.writeFileSync(`${mailbox}.path`, fileURLToPath(extension));
// Stand-in for Pi loading the extension passed by Roadie's backend.
let seen = '';
const timer = setInterval(() => {
  const request = fs.readFileSync(`${mailbox}.request`, 'utf8');
  if (request === seen) return;
  seen = request;
  if (request === 'stop') { clearInterval(timer); return; }
  const result = spawnSync(process.execPath, ['--input-type=module', '-e',
    'console.log((await import(process.argv[1])).default)', extension.href], {encoding: 'utf8', timeout: 3000});
  fs.writeFileSync(`${mailbox}.${request}`, result.status === 0 ? result.stdout : 'failed');
}, 20);
setTimeout(() => process.exit(2), 20000).unref();
JS
cat > "$TMP/agent-turn" <<'SH'
#!/bin/bash
turn="$1"
printf '%s' "$turn" > "$MAILBOX.request"
for _ in {1..100}; do
  [ ! -s "$MAILBOX.$turn" ] || { grep -Fxq "$EXPECTED" "$MAILBOX.$turn"; exit $?; }
  sleep .05
done
exit 1
SH
chmod +x "$TMP/agent-turn"
export FAKE_GLOBAL_ROOT="$TMP/global/lib/node_modules"

PIN="$(tr -d '[:space:]' < "$SCRIPT_DIR/bridges/roadie/roadie-version")"
export FAKE_VERSION="$PIN"
URL="https://github.com/Extra-Chill/roadie/releases/download/v$PIN/extrachill-roadie-$PIN.tgz"

echo "==> pin and release URL"
[ "$(roadie_pinned_version)" = "$PIN" ]; check $? "pinned version comes from bridges/roadie/roadie-version ($PIN)"
[ "$(roadie_release_url)" = "$URL" ]; check $? "release URL is the pinned tarball"

echo "==> VPS root install goes into the system prefix"
LOCAL_MODE=false
ROADIE_SYSTEM_PREFIX="$TMP/prefix"
WP_CODING_AGENTS_TEST_EUID=0
_roadie_provision_package
grep -qF "install -g --prefix $TMP/prefix/.releases/$PIN." "$NPM_LOG" && grep -qF " $URL" "$NPM_LOG"; check $? "npm installs the pinned tarball into an isolated release"
[ "$(_roadie_installed_version)" = "$PIN" ]; check $? "installed version read from package.json"
[ "$(stat -Lc %a "$TMP/prefix/bin/roadie" 2>/dev/null || stat -f %Lp "$TMP/prefix/bin/roadie")" = 755 ]; check $? "prefix is made world-readable (binary 0700 -> 0755)"
[ "$(roadie_bin)" = "$TMP/prefix/bin/roadie" ]; check $? "roadie_bin is the system-prefix binary"
[ ! -e "$VERSION_PROBE" ]; check $? "detection never launched the binary"

echo "==> re-run at the pinned version is a no-op"
: > "$NPM_LOG"
_roadie_provision_package
[ ! -s "$NPM_LOG" ]; check $? "no npm call when the pinned version is installed"

echo "==> a non-root upgrade reports a root repair instead of installing"
printf '{"version":"0.0.1"}\n' > "$(roadie_package_dir)/package.json"
: > "$NPM_LOG"
WP_CODING_AGENTS_TEST_EUID=1000
PENDING_ITEMS=()
_roadie_provision_package
[ ! -s "$NPM_LOG" ]; check $? "no npm call without root"
printf '%s\n' "${PENDING_ITEMS[@]}" | grep -qF "Roadie $PIN install (root)"; check $? "pending item names the pinned version"
grep -qF -- "--roadie-only" "$TMP/warn.log"; check $? "warning gives the --roadie-only root repair command"

echo "==> a failed npm install is reported, not claimed (#797)"
old_dir="$(roadie_package_dir)"
old_link="$(readlink "$(roadie_bin)")"
WP_CODING_AGENTS_TEST_EUID=0
UPDATED_ITEMS=()
FAKE_NPM_FAIL=1 _roadie_provision_package; rc=$?
[ "$rc" -ne 0 ]; check $? "npm failure returns non-zero"
[ "${#UPDATED_ITEMS[@]}" -eq 0 ]; check $? "npm failure records no update"
[ "$(_roadie_installed_version)" = 0.0.1 ]; check $? "previous version is left in place"
FAKE_NPM_NOOP=1 _roadie_provision_package; rc=$?
[ "$rc" -ne 0 ]; check $? "a zero-exit npm that installed nothing is caught by the version check"
[ "${#UPDATED_ITEMS[@]}" -eq 0 ]; check $? "a version mismatch records no update"
FAKE_NO_EXTENSION=1 _roadie_provision_package; rc=$?
[ "$rc" -ne 0 ] && [ "$(readlink "$(roadie_bin)")" = "$old_link" ]; check $? "missing extension is rejected without switching the link"
export MAILBOX="$TMP/old" EXPECTED="$PIN"
: > "$MAILBOX.request"
"$(roadie_bin)" "$MAILBOX" &
pid=$!
for _ in {1..100}; do [ ! -s "$MAILBOX.path" ] || break; sleep .05; done
grep -Fxq "$old_dir/dist/agent-backend/pi/roadie-extension.js" "$MAILBOX.path"; check $? "Node resolves the npm entry point and extension inside the old release"
"$TMP/agent-turn" after-failure; check $? "agent still loads its extension after a failed install"
FAKE_VERSION="$PIN" INSTALL_HOOK="$TMP/agent-turn" _roadie_provision_package; rc=$?
[ "$rc" -eq 0 ] && [ "$(_roadie_installed_version)" = "$PIN" ] && [ "$(roadie_package_dir)" != "$old_dir" ]; check $? "a successful retry publishes a new release"
grep -Fxq "$PIN" "$MAILBOX.during"; check $? "old process launches an agent before npm writes the new extension"
"$TMP/agent-turn" after; check $? "old process launches an agent after publication, before restart"
printf stop > "$MAILBOX.request"
wait "$pid"; check $? "old process stayed alive until stopped"

echo "==> migration leaves old on-disk package paths intact"
ROADIE_SYSTEM_PREFIX="$TMP/legacy"
FAKE_VERSION=0.0.1 npm install -g --prefix "$ROADIE_SYSTEM_PREFIX" legacy
legacy_dir="$(roadie_package_dir)"
export MAILBOX="$TMP/legacy-turn" EXPECTED=0.0.1
: > "$MAILBOX.request"
"$(roadie_bin)" "$MAILBOX" &
pid=$!
for _ in {1..100}; do [ ! -s "$MAILBOX.path" ] || break; sleep .05; done
grep -Fxq "$legacy_dir/dist/agent-backend/pi/roadie-extension.js" "$MAILBOX.path"; check $? "legacy process resolved its extension in the original prefix"
INSTALL_HOOK="$TMP/agent-turn" _roadie_provision_package; rc=$?
[ "$rc" -eq 0 ] && [ "$(_roadie_installed_version)" = "$PIN" ]; check $? "legacy prefix upgraded at the stable CLI path"
"$TMP/agent-turn" after; check $? "legacy process can still start an agent after publication"
printf stop > "$MAILBOX.request"
wait "$pid"; check $? "legacy process stayed alive until stopped"
ROADIE_SYSTEM_PREFIX="$TMP/prefix"

echo "==> the Node floor reads the installed package's engines.node"
# roadie_min_node_major resolves the installed package through
# roadie_package_dir; when that helper was missing every setup printed
# "roadie_package_dir: command not found" and fell back silently.
LOCAL_MODE=false
case "$(roadie_package_dir)" in "$TMP/prefix/.releases/$PIN."*/lib/node_modules/@extrachill/roadie) check 0 "roadie_package_dir names the published package" ;; *) check 1 "roadie_package_dir names the published package" ;; esac
PKG_JSON="$(roadie_package_dir)/package.json"
PKG_BEFORE="$(cat "$PKG_JSON")"
printf '{"version":"%s","engines":{"node":">=26"}}\n' "$PIN" > "$PKG_JSON"
MIN_OUT="$(roadie_min_node_major 2>&1)"
[ "$MIN_OUT" = 26 ]; check $? "a simple >=N engines.node wins, with no stray error output"
printf '%s\n' "$PKG_BEFORE" > "$PKG_JSON"
[ "$(roadie_min_node_major 2>&1)" = "$ROADIE_MIN_NODE_MAJOR" ]; check $? "without engines.node the constant answers"
LOCAL_MODE=true
[ "$(roadie_package_dir)" = "$FAKE_GLOBAL_ROOT/@extrachill/roadie" ]; check $? "local roadie_package_dir is the global npm package"

echo "==> local install uses the user's global npm"
LOCAL_MODE=true
WP_CODING_AGENTS_TEST_EUID=1000
: > "$NPM_LOG"
_roadie_provision_package
grep -qxF "install -g $URL" "$NPM_LOG"; check $? "npm install -g of the pinned tarball, no prefix"

# Under the bounded reconciler the npm invocation goes through the progress
# heartbeat wrapper (#725); the argv the package manager sees must not change.
echo "==> npm invocation is identical under the progress heartbeat"
mkdir -p "$FAKE_GLOBAL_ROOT/@extrachill/roadie"
printf '{"version":"0.0.1"}\n' > "$FAKE_GLOBAL_ROOT/@extrachill/roadie/package.json"
: > "$NPM_LOG"
RECONCILER_STEP_PROGRESS_FILE="$TMP/progress" _roadie_provision_package
grep -qxF "install -g $URL" "$NPM_LOG"; check $? "heartbeat wrapper passes the same npm argv"

echo
if [ "$FAIL" -gt 0 ]; then
  echo "FAIL: $FAIL assertion(s)"
  exit 1
fi
echo "PASS: tests/roadie-provision.sh ($PASS assertions)"
