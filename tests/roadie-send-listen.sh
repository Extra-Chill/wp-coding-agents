#!/bin/bash
# tests/roadie-send-listen.sh — --roadie-send-listen renders ROADIE_SEND_LISTEN
# (Roadie's send-only listener, roadie v0.91.0) into the systemd unit and the
# launchd plist, survives re-renders without the flag, renders nothing when
# unset, and refuses malformed values naming the option (#942). Also covers
# the Roadie issue-report env options using the same service fixtures (#1042).
# shellcheck disable=SC2034,SC2319 # fixture globals; check() reads the test status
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
source "$SCRIPT_DIR/lib/grants.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/homeboy.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/_dispatch.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/roadie.sh"

log() { :; }
warn() { :; }
error() { printf 'ERROR: %s\n' "$*" >> "$TMP/error.log"; return 1; }
systemctl() { :; }
launchctl() { :; }

LISTEN="100.64.0.7:47130"
SYSTEMD_UNIT_DIR="$TMP/systemd"
mkdir -p "$SYSTEMD_UNIT_DIR" "$TMP/site" "$TMP/home/Library/LaunchAgents"

unset ROADIE_UNIT ROADIE_DATA_DIR ROADIE_LOCK_PORT AGENT_SLUG ROADIE_POOL_URL ROADIE_SEND_LISTEN \
  ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS ROADIE_PI_MODEL ROADIE_PI_TITLE_MODEL ROADIE_CHANNELS_CONFIG HOMEBOY_DATA_DIR AGENT_TMPDIR
initialize_roadie_overrides
ROADIE_UNIT=roadie.service
SITE_PATH="$TMP/site"
SERVICE_USER="$(id -un)"
SERVICE_HOME="$TMP/home"
SERVICE_USER_FORCED=true
LOCAL_MODE=false
ROADIE_DATA_DIR="$TMP/home/.roadie"
ROADIE_DATA_DIR_EXPLICIT=true
ROADIE_SYSTEM_PREFIX="$TMP/roadie-prefix"
ROADIE_SECRETS_ROOT="$TMP/secrets"
ROADIE_CONFIG_DIR="$TMP/config"
DRY_RUN=false
TIMESTAMP="test"
UPDATED_ITEMS=()
PENDING_ITEMS=()
WP_CMD=wp
WP_CLI_TRANSPORT=(wp)
IS_STUDIO=false
ROADIE_PI_VERIFIED=none
_roadie_select_pi() { ROADIE_PI_BIN=/fixture/pi; }
ROADIE_BIN="$(roadie_bin)"
UNIT="$SYSTEMD_UNIT_DIR/roadie.service"

write_unit() {
  cat > "$UNIT" <<EOF
[Service]
User=$SERVICE_USER
WorkingDirectory=$TMP/site
Environment=HOME=$TMP/home
Environment=PATH=/usr/bin:/bin
Environment=ROADIE_DATA_DIR=$TMP/home/.roadie
Environment=DATAMACHINE_SITE_PATH=$TMP/site
$1
ExecStart=/usr/bin/roadie --data-dir $TMP/home/.roadie --auto-restart
EOF
}
count() { grep -cFx "Environment=$1" "$UNIT"; }
fresh_overrides() {
  unset ROADIE_SEND_LISTEN ROADIE_REPORT_CHANNEL_ID ROADIE_REPORT_PERMISSIONS
  initialize_roadie_overrides
  ROADIE_UNIT=roadie.service
  ROADIE_DATA_DIR="$TMP/home/.roadie" ROADIE_DATA_DIR_EXPLICIT=true
}

echo "==> systemd: the option renders the env line"
write_unit ""
ROADIE_SEND_LISTEN="$LISTEN" ROADIE_SEND_LISTEN_EXPLICIT=true
_roadie_resolve_instance
[ "$ROADIE_SEND_LISTEN" = "$LISTEN" ]; check $? "explicit value wins over the unit"
bridge_update_systemd >/dev/null 2>&1
[ "$(count "ROADIE_SEND_LISTEN=$LISTEN")" -eq 1 ]; check $? "ROADIE_SEND_LISTEN rendered once"
fresh_render="$(_roadie_template_env /usr/bin)"
grep -qFx "Environment=ROADIE_SEND_LISTEN=$LISTEN" <<< "$fresh_render"; check $? "fresh install env block carries the line"

echo "==> systemd: re-render without the option keeps the unit's value"
fresh_overrides
_roadie_resolve_instance
[ "$ROADIE_SEND_LISTEN" = "$LISTEN" ]; check $? "instance resolution adopts ROADIE_SEND_LISTEN"
bridge_update_systemd >/dev/null 2>&1
[ "$(count "ROADIE_SEND_LISTEN=$LISTEN")" -eq 1 ]; check $? "value kept without the flag"
cp "$UNIT" "$TMP/converged"
bridge_update_systemd >/dev/null 2>&1
cmp -s "$UNIT" "$TMP/converged"; check $? "re-runs are byte-identical"

echo "==> systemd: a new explicit value replaces the old one"
ROADIE_SEND_LISTEN="[fd7a:115c::1]:47131" ROADIE_SEND_LISTEN_EXPLICIT=true
bridge_update_systemd >/dev/null 2>&1
[ "$(grep -c '^Environment=ROADIE_SEND_LISTEN=' "$UNIT")" -eq 1 ]; check $? "exactly one line after override"
[ "$(count "ROADIE_SEND_LISTEN=[fd7a:115c::1]:47131")" -eq 1 ]; check $? "IPv6 value rendered"

echo "==> systemd: unset renders no line"
write_unit ""
fresh_overrides
_roadie_resolve_instance
[ -z "$ROADIE_SEND_LISTEN" ]; check $? "nothing adopted from a unit without it"
bridge_update_systemd >/dev/null 2>&1
! grep -q '^Environment=ROADIE_SEND_LISTEN=' "$UNIT"; check $? "no env line"
! grep -q 'ROADIE_SEND_LISTEN' <<< "$(_roadie_template_env /usr/bin)"; check $? "fresh env block has no line"

echo "==> launchd: the option renders, re-render keeps it, unset renders nothing"
PLIST="$TMP/home/Library/LaunchAgents/com.wp.roadie.plist"
ROADIE_SEND_LISTEN="$LISTEN" ROADIE_SEND_LISTEN_EXPLICIT=true
bridge_render_launchd com.wp.roadie > "$PLIST"
grep -A1 '<key>ROADIE_SEND_LISTEN</key>' "$PLIST" | grep -qF "<string>$LISTEN</string>"; check $? "plist carries ROADIE_SEND_LISTEN"
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$PLIST" >/dev/null; check $? "plist stays valid"
fi
fresh_overrides
HOME="$TMP/home" bridge_update_launchd >/dev/null 2>&1
[ "$ROADIE_SEND_LISTEN" = "$LISTEN" ]; check $? "plist value adopted without the flag"
grep -A1 '<key>ROADIE_SEND_LISTEN</key>' "$PLIST" | grep -qF "<string>$LISTEN</string>"; check $? "plist re-render keeps the value"
fresh_overrides
ROADIE_SEND_LISTEN=""
! bridge_render_launchd com.wp.roadie | grep -q 'ROADIE_SEND_LISTEN'; check $? "plist without the option has no key"

echo "==> summary prints the remote sender settings"
ROADIE_SEND_LISTEN="$LISTEN"
summary="$(roadie_send_listen_summary)"
grep -qF "HOMEBOY_SESSION_SEND_URL=http://$LISTEN/roadie/send" <<< "$summary"; check $? "send URL"
grep -qF "HOMEBOY_SESSION_SEND_TOKEN_FILE=$(_roadie_send_token_file)" <<< "$summary"; check $? "send token file"
ROADIE_SEND_LISTEN="[fd7a:115c::1]:47131"
grep -qF "HOMEBOY_SESSION_SEND_URL=http://[fd7a:115c::1]:47131/roadie/send" <<< "$(roadie_send_listen_summary)"; check $? "IPv6 send URL"
ROADIE_SEND_LISTEN=""
[ -z "$(roadie_send_listen_summary)" ]; check $? "no summary without a listener"

echo "==> rendered Homeboy sender reaches the local endpoint with only its own environment"
(
  LOCAL_MODE=true HOME="$TMP/home" ROADIE_DATA_DIR="$TMP/home/.roadie"
  SERVICE_USER="$(id -un)"
  token_file="$(_roadie_send_token_file)"
  mkdir -p "$(dirname "$token_file")" || exit
  printf 'fixture-send-token\n' > "$token_file" && chmod 0640 "$token_file" || exit
  _roadie_install_secrets || exit
  [ "$(file_mode "$token_file")" = 600 ] || exit 1
  [ "$(< "$token_file")" = fixture-send-token ] || exit 1
  export HOME ROADIE_DATA_DIR SCRIPT_DIR SITE_PATH
  python3 - <<'PY'
import http.server
import json
import pathlib
import plistlib
import subprocess
import sys
import threading

thread = 'wordpress:example:52ae036f-809a-4df1-9dc9-82c0cc7fd012'
received = []

class Endpoint(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != '/roadie/send' or self.headers.get('Authorization') != f'Bearer {token}':
            self.send_error(403)
            return
        received.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"exit":0}\n')

with http.server.HTTPServer(('127.0.0.1', 0), Endpoint) as server:
    # Reuse the service's configured lock port, not ROADIE_SEND_LISTEN.
    render = subprocess.check_output(['bash', '-c', '''
        source "$SCRIPT_DIR/lib/common.sh"
        source "$SCRIPT_DIR/bridges/_dispatch.sh"
        source "$SCRIPT_DIR/bridges/roadie.sh"
        LOCAL_MODE=true ROADIE_BIN=/usr/bin/roadie ROADIE_LOCK_PORT="$1" bridge_render_launchd com.wp.roadie
    ''', 'render', str(server.server_port)])
    env = plistlib.loads(render)['EnvironmentVariables']
    assert env['ROADIE_LOCK_PORT'] == str(server.server_port)
    shell_env = json.loads(env['ROADIE_SHELL_ENV'])
    token = pathlib.Path(shell_env['HOMEBOY_SESSION_SEND_TOKEN_FILE']).read_text().strip()
    assert token and token.encode() not in render
    assert 'HOMEBOY_SESSION_SEND_COMMAND' not in shell_env
    shell_env['HOMEBOY_SESSION_THREAD_ID'] = thread
    server.timeout = 5
    listener = threading.Thread(target=server.handle_request, daemon=True)
    listener.start()
    subprocess.run([sys.executable, '-c', '''
import json, os, pathlib, urllib.request
body = json.dumps({'options': {'thread': os.environ['HOMEBOY_SESSION_THREAD_ID'], 'prompt': 'Job finished'}}).encode()
token = pathlib.Path(os.environ['HOMEBOY_SESSION_SEND_TOKEN_FILE']).read_text().strip()
request = urllib.request.Request(os.environ['HOMEBOY_SESSION_SEND_URL'], body, {
    'Authorization': f'Bearer {token}', 'Content-Type': 'application/json',
})
with urllib.request.urlopen(request, timeout=5) as response:
    assert json.load(response) == {'exit': 0}
'''], env=shell_env, check=True, timeout=6)
    listener.join(timeout=5)
assert received == [{'options': {'thread': thread, 'prompt': 'Job finished'}}], received
PY
)
check $? "authenticated WordPress thread delivery uses only the rendered Homeboy variables"

echo "==> invalid values fail naming the option"
for bad in "nohost" ":47130" "host:" "host:0" "host:65536" "host:port" "fd7a::1:47130" "[]:47130" "[fd7a::1]" "bad host:1"; do
  : > "$TMP/error.log"
  ROADIE_SEND_LISTEN="$bad"
  if ( _roadie_validate_send_listen ) >/dev/null 2>&1; then rc=1; else rc=0; fi
  check "$rc" "rejects '$bad'"
  grep -qF -- "--roadie-send-listen '$bad'" "$TMP/error.log"; check $? "error names the option for '$bad'"
done
for good in "127.0.0.1:1" "0.0.0.0:65535" "my-host.tailnet.ts.net:47130" "[::]:47130"; do
  ROADIE_SEND_LISTEN="$good"
  ( _roadie_validate_send_listen ) >/dev/null 2>&1; check $? "accepts '$good'"
done
: > "$TMP/error.log"
write_unit ""
ROADIE_SEND_LISTEN="host:99999" ROADIE_SEND_LISTEN_EXPLICIT=true
( _roadie_resolve_instance ) >/dev/null 2>&1
grep -qF -- "--roadie-send-listen" "$TMP/error.log"; check $? "instance resolution refuses an invalid value"

echo "==> issue reporting: systemd render, carry, override, clear"
fresh_overrides
write_unit ""
ROADIE_DATA_DIR_EXPLICIT=false
CHANNEL=123456789012345678
PERMISSIONS='*:deny,read:docs/*:allow,grep:ask'
roadie_report_set_option --roadie-report-channel "$CHANNEL"
roadie_report_set_option --roadie-report-permissions "$PERMISSIONS"
_roadie_resolve_instance
fresh_render="$(_roadie_template_env /usr/bin)"
grep -qxF "Environment=ROADIE_REPORT_CHANNEL_ID=$CHANNEL" <<< "$fresh_render"; check $? "fresh env has the report channel"
grep -qxF "Environment=ROADIE_REPORT_PERMISSIONS=$PERMISSIONS" <<< "$fresh_render"; check $? "fresh env has the report permissions"
bridge_update_systemd >/dev/null 2>&1; check $? "writes the report settings"
fresh_overrides
_roadie_resolve_instance
[ "$ROADIE_REPORT_CHANNEL_ID" = "$CHANNEL" ] && [ "$ROADIE_REPORT_PERMISSIONS" = "$PERMISSIONS" ]; check $? "adopts both report settings from the unit"
cp "$UNIT" "$TMP/report-unit"
ROADIE_DATA_DIR_EXPLICIT=false
bridge_update_systemd >/dev/null 2>&1
cmp -s "$TMP/report-unit" "$UNIT"; check $? "carried settings leave the unit unchanged"
fresh_overrides
roadie_report_set_option --roadie-report-permissions inherit
_roadie_resolve_instance
bridge_update_systemd >/dev/null 2>&1
[ "$(count "ROADIE_REPORT_CHANNEL_ID=$CHANNEL")" -eq 1 ] && [ "$(count 'ROADIE_REPORT_PERMISSIONS=inherit')" -eq 1 ] \
  && [ "$(grep -c '^Environment=ROADIE_REPORT_PERMISSIONS=' "$UNIT")" -eq 1 ]; check $? "explicit policy replaces the old one while the channel carries"
fresh_overrides
roadie_report_set_option --no-roadie-report-permissions
_roadie_resolve_instance
bridge_update_systemd >/dev/null 2>&1; check $? "updates the unit with permissions explicitly cleared"
[ "$(count "ROADIE_REPORT_CHANNEL_ID=$CHANNEL")" -eq 1 ] \
  && ! grep -q '^Environment=ROADIE_REPORT_PERMISSIONS=' "$UNIT"; check $? "permissions-only clear removes the unit line while the channel carries"
cp "$TMP/report-unit" "$UNIT"
fresh_overrides
roadie_report_set_option --no-roadie-report
_roadie_resolve_instance
bridge_update_systemd >/dev/null 2>&1
! grep -q '^Environment=ROADIE_REPORT_' "$UNIT"; check $? "clear removes both installer-owned unit lines"
! grep -q 'ROADIE_REPORT_' <<< "$(_roadie_template_env /usr/bin)"; check $? "unset report options render nothing"

fresh_overrides
roadie_report_set_option --roadie-report-channel "$CHANNEL"
bridge_render_launchd com.wp.roadie > "$PLIST"
! grep -q 'ROADIE_REPORT_PERMISSIONS' "$PLIST"; check $? "a channel alone leaves Roadie's default policy in effect"
roadie_report_set_option --roadie-report-permissions "$PERMISSIONS"
bridge_render_launchd com.wp.roadie > "$PLIST"
grep -A1 '<key>ROADIE_REPORT_CHANNEL_ID</key>' "$PLIST" | grep -qF "<string>$CHANNEL</string>"; check $? "plist has the report channel"
grep -A1 '<key>ROADIE_REPORT_PERMISSIONS</key>' "$PLIST" | grep -qF "<string>$PERMISSIONS</string>"; check $? "plist has the report permissions"
fresh_overrides
HOME="$TMP/home" bridge_update_launchd >/dev/null 2>&1; check $? "updates plist with carried settings"
[ "$ROADIE_REPORT_CHANNEL_ID" = "$CHANNEL" ] && [ "$ROADIE_REPORT_PERMISSIONS" = "$PERMISSIONS" ]; check $? "adopts both report settings from the plist"
fresh_overrides
roadie_report_set_option --roadie-report-channel 42
HOME="$TMP/home" bridge_update_launchd >/dev/null 2>&1
grep -A1 '<key>ROADIE_REPORT_CHANNEL_ID</key>' "$PLIST" | grep -qF '<string>42</string>'; check $? "explicit channel replaces the old plist channel"
[ "$ROADIE_REPORT_PERMISSIONS" = "$PERMISSIONS" ]; check $? "permissions still carry when only the channel changes"
roadie_report_set_option --no-roadie-report
HOME="$TMP/home" bridge_update_launchd >/dev/null 2>&1
! grep -q 'ROADIE_REPORT_' "$PLIST"; check $? "clear removes both keys from the plist"

for script in setup.sh upgrade.sh; do
  for bad in '' '+42' '42 43' '42x'; do
    ! bash "$SCRIPT_DIR/$script" --roadie-report-channel "$bad" --help > "$TMP/cli.log" 2>&1 \
      && grep -qF 'Invalid --roadie-report-channel' "$TMP/cli.log"; check $? "$script rejects channel '$bad'"
  done
  for bad in '' 'read:execute' 'read::ask' 'read:ask,' '*:deny, read:allow' 'read:$HOME:ask' \
    'read:`id`:ask' 'read:foo;bar:ask' 'read:foo\bar:ask' 'read:"foo":ask' "read:'foo':ask"; do
    ! bash "$SCRIPT_DIR/$script" --roadie-report-permissions "$bad" --help > "$TMP/cli.log" 2>&1 \
      && grep -qF 'Invalid --roadie-report-permissions' "$TMP/cli.log"; check $? "$script rejects permissions '$bad'"
  done
  bash "$SCRIPT_DIR/$script" --roadie-report-channel "$CHANNEL" --roadie-report-permissions "$PERMISSIONS" \
    --no-roadie-report --no-roadie-report-permissions --help > "$TMP/cli.log" 2>&1 \
    && grep -qE -- '--no-roadie-report([[:space:]]|$)' "$TMP/cli.log" \
    && grep -qE -- '--no-roadie-report-permissions([[:space:]]|$)' "$TMP/cli.log"; check $? "$script accepts and documents the report flags"
done

fresh_overrides
write_unit 'Environment=ROADIE_REPORT_CHANNEL_ID=not-digits'
! ( _roadie_resolve_instance ); check $? "refuses malformed report settings carried from a unit"

echo
if [ "$FAIL" -ne 0 ]; then
  echo "FAIL: tests/roadie-send-listen.sh ($FAIL failed, $PASS passed)"
  exit 1
fi
echo "PASS: tests/roadie-send-listen.sh ($PASS assertions)"
