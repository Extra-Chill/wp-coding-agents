#!/bin/bash
# tests/roadie-managed-env.sh — Roadie's managed env reaches every render site.
#
# A managed Roadie service must carry ROADIE_MANAGED=1 (no self-upgrade),
# ROADIE_NO_DEFAULT_CHANNEL=1 (no general-purpose channel or tutorial thread
# on start), ROADIE_PROMPT_CONFIG and ROADIE_SERVICE_TOKEN_FILE. The fresh
# systemd unit, the upgrade-time merge into an existing unit, and the launchd
# plist must all carry them; an upgrade that adds them only to fresh installs
# leaves every existing host on defaults forever.
set -eu

# Do not inherit workspace-specific additions to the service env.
unset HOMEBOY_DATA_DIR AGENT_TMPDIR

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/grants.sh"
source "$SCRIPT_DIR/lib/homeboy.sh"
source "$SCRIPT_DIR/bridges/_dispatch.sh"
source "$SCRIPT_DIR/bridges/roadie.sh"

# Exercise the real version gate without installing Pi or using a host binary.
mkdir -p "$TMP/pi/bin"
printf '#!/bin/sh\nprintf "1.4.0\\n"\n' > "$TMP/pi/bin/pi"
chmod +x "$TMP/pi/bin/pi"
_roadie_provision_pi() { :; }
_roadie_pi_bin() { printf '%s/pi/bin/pi\n' "$TMP"; }
_roadie_pi_agent_dir() { printf '%s/pi-agent\n' "$TMP"; }
# Unit fixtures use root; CI need not have sudo or run as that identity.
_roadie_pi_run() { "$@"; }
unset ROADIE_PI_VERIFIED

FAILED=0
check() {
  if [ "$1" -eq 0 ]; then
    echo "  ok   $2"
  else
    echo "  FAIL $2"
    FAILED=$((FAILED + 1))
  fi
}

echo "==> system PATH normalization preserves operator directory slots"

TAIL_ENV='Environment=HOST_CUSTOM=preserved
Environment=PATH=/opt/first:/bin:/opt/middle:/usr/bin:/usr/local/bin:/opt/last:/usr/bin:/opt/first'
EXPECTED_TAIL_ENV='Environment=HOST_CUSTOM=preserved
Environment=PATH=/opt/first:/usr/local/bin:/opt/middle:/usr/bin:/bin:/opt/last'
NORMALIZED="$(_normalize_systemd_path_tail "$TAIL_ENV")"
if [ "$NORMALIZED" = "$EXPECTED_TAIL_ENV" ]; then rc=0; else rc=1; fi
check "$rc" "only standard-bin slots reorder; all directories are deduped"
if [ "$(_normalize_systemd_path_tail "$NORMALIZED")" = "$NORMALIZED" ]; then rc=0; else rc=1; fi
check "$rc" "normalization is idempotent"
for UNCHANGED in 'Environment=HOST_CUSTOM=preserved' \
  'Environment=PATH=/opt/tools:/usr/bin:/bin' \
  'Environment=PATH=/usr/local/bin:/usr/bin:/bin'; do
  if [ "$(_normalize_systemd_path_tail "$UNCHANGED")" = "$UNCHANGED" ]; then rc=0; else rc=1; fi
  check "$rc" "missing PATH or standard bins are not invented ($UNCHANGED)"
done

echo "==> upgrade merges managed env into an already-installed unit"

SYSTEMD_UNIT_DIR="$TMP/systemd"
mkdir -p "$SYSTEMD_UNIT_DIR" "$TMP/site"

# A Roadie unit without the managed keys, plus an operator-owned variable
# that must survive the merge.
cat > "$SYSTEMD_UNIT_DIR/roadie.service" <<EOF
[Service]
User=root
WorkingDirectory=$TMP/site
Environment=HOME=/root
Environment=PATH=/srv/operator/bin:/usr/bin:/usr/local/bin:/bin:/usr/bin:/srv/operator/bin:/srv/operator/last
Environment=ROADIE_DATA_DIR=/root/.roadie
Environment=DATAMACHINE_SITE_PATH=$TMP/site
Environment=DATAMACHINE_WP_CMD=wp
Environment=HOST_CUSTOM=preserved
Environment=ROADIE_PLUGINS=/opt/roadie-config/roadie-plugins/host-upgrade.mjs,/srv/operator/extra.mjs
Environment=ROADIE_SHELL_ENV="{\"HOMEBOY_CALLER_CONTEXT\":\"roadie:session:{session_id}\",\"HOMEBOY_SESSION_THREAD_ID\":\"{thread_id}\",\"HOMEBOY_SESSION_SEND_COMMAND\":\"/usr/bin/roadie send\",\"stale\":\"pre-requester\"}"
ExecStart=/usr/bin/roadie --data-dir /root/.roadie --auto-restart
EOF

unset ROADIE_UNIT ROADIE_DATA_DIR ROADIE_LOCK_PORT AGENT_SLUG
initialize_roadie_overrides
ROADIE_UNIT=roadie.service
SITE_PATH="$TMP/site"
SERVICE_USER=root
SERVICE_HOME=/root
SERVICE_USER_FORCED=true
LOCAL_MODE=false
ROADIE_DATA_DIR=/root/.roadie
ROADIE_DATA_DIR_EXPLICIT=false
ROADIE_LOCK_PORT=""
ROADIE_LOCK_PORT_EXPLICIT=false
AGENT_SLUG=""
AGENT_SLUG_EXPLICIT=false
ROADIE_SYSTEM_PREFIX="$TMP/roadie-prefix"
ROADIE_SECRETS_ROOT="$TMP/secrets"
PATH=/usr/bin:/bin
DRY_RUN=false
TIMESTAMP="test"
UPDATED_ITEMS=()
WP_CMD=wp
WP_CLI_TRANSPORT=(wp)
IS_STUDIO=false
systemctl() { :; }

bridge_update_systemd

if grep -Fq 'Environment=DATAMACHINE_WP_TRANSPORT_JSON="[\"wp\"]"' "$SYSTEMD_UNIT_DIR/roadie.service"; then
  check 0 "upgrade writes the argv-native WordPress transport"
else
  check 1 "upgrade writes the argv-native WordPress transport"
fi
if grep -q '^Environment=DATAMACHINE_WP_CMD=' "$SYSTEMD_UNIT_DIR/roadie.service"; then
  check 1 "upgrade removes the legacy WordPress command"
else
  check 0 "upgrade removes the legacy WordPress command"
fi

UNIT="$SYSTEMD_UNIT_DIR/roadie.service"
EXPECTED_SYSTEM_TAIL='/srv/operator/bin:/usr/local/bin:/usr/bin:/bin:/srv/operator/last'
UPGRADE_PATH="$(sed -n 's/^Environment=PATH=//p' "$UNIT")"
case "$UPGRADE_PATH" in
  *":$EXPECTED_SYSTEM_TAIL") check 0 "upgrade repairs distro-first PATH and retains operator order" ;;
  *) check 1 "upgrade repairs distro-first PATH and retains operator order ($UPGRADE_PATH)" ;;
esac
cp "$UNIT" "$TMP/first-upgrade.service"
bridge_update_systemd
if cmp -s "$UNIT" "$TMP/first-upgrade.service"; then rc=0; else rc=1; fi
check "$rc" "second upgrade leaves the entire unit byte-identical"
MANAGED_KEYS="ROADIE_MANAGED=1 ROADIE_NO_DEFAULT_CHANNEL=1 ROADIE_PROMPT_CONFIG=/opt/roadie-config/prompt-config.yaml ROADIE_SERVICE_TOKEN_FILE=$TMP/secrets/roadie/send-token"
check_managed_once() {
  local key
  for key in $MANAGED_KEYS; do
    if [ "$(grep -cFx "Environment=$key" "$UNIT")" -eq 1 ]; then
      check 0 "$1: $key exactly once"
    else
      check 1 "$1: $key exactly once"
    fi
  done
}
check_managed_once "upgrade adds"
if grep -q '^Environment=HOST_CUSTOM=preserved$' "$UNIT"; then
  check 0 "operator-owned env survives the merge"
else
  check 1 "operator-owned env survives the merge"
fi

echo "==> upgrade refreshes the installer-owned plugin list (#724)"

# A unit rendered before wordpress-context/fork-workspace shipped must gain
# them on upgrade, keep the operator's extra plugin, and carry one line.
EXPECTED_PLUGINS="$(roadie_plugins_value),/srv/operator/extra.mjs"
if [ "$(grep -c '^Environment=ROADIE_PLUGINS=' "$UNIT")" -eq 1 ]; then
  check 0 "ROADIE_PLUGINS appears exactly once"
else
  check 1 "ROADIE_PLUGINS appears exactly once"
fi
if grep -qFx "Environment=ROADIE_PLUGINS=$EXPECTED_PLUGINS" "$UNIT"; then
  check 0 "managed plugins added, operator extra kept"
else
  check 1 "managed plugins added, operator extra kept ($(grep '^Environment=ROADIE_PLUGINS=' "$UNIT"))"
fi
bridge_update_systemd
if [ "$(grep -c '^Environment=ROADIE_PLUGINS=' "$UNIT")" -eq 1 ] &&
  grep -qFx "Environment=ROADIE_PLUGINS=$EXPECTED_PLUGINS" "$UNIT"; then
  check 0 "a second upgrade leaves the plugin list unchanged"
else
  check 1 "a second upgrade leaves the plugin list unchanged ($(grep '^Environment=ROADIE_PLUGINS=' "$UNIT"))"
fi

echo "==> session attribution travels as ROADIE_SHELL_ENV templates"

# The retired session-attribution.ts Pi plugin is replaced by Roadie's
# --shell-env / ROADIE_SHELL_ENV templates (roadie#186, wp-coding-agents#718).
# The managed service env must map the HOMEBOY_* contract names onto Roadie's
# session fields in both render sites.
SHELL_ENV_LINE="$(grep '^Environment=ROADIE_SHELL_ENV=' "$UNIT" | head -1)"
SHELL_ENV_JSON="$(printf '%s' "$SHELL_ENV_LINE" | sed 's/^Environment=ROADIE_SHELL_ENV="//; s/"$//; s/\\"/"/g')"
EXPECTED_SHELL_ENV_JSON="$(_roadie_shell_env_value)"
if [ -n "$SHELL_ENV_LINE" ]; then
  check 0 "upgraded unit carries ROADIE_SHELL_ENV"
else
  check 1 "upgraded unit carries ROADIE_SHELL_ENV"
fi
if [ "$SHELL_ENV_JSON" = "$EXPECTED_SHELL_ENV_JSON" ]; then
  check 0 "unit ROADIE_SHELL_ENV matches the template builder"
else
  check 1 "unit ROADIE_SHELL_ENV matches the template builder ($SHELL_ENV_JSON)"
fi
if grep -q 'stale' "$UNIT"; then
  check 1 "stale ROADIE_SHELL_ENV is replaced (#729)"
else
  check 0 "stale ROADIE_SHELL_ENV is replaced (#729)"
fi
SHELL_ENV_JSON="$SHELL_ENV_JSON" python3 - "$TMP/secrets/roadie/send-token" <<'PY'
import json
import os
import sys

expected = {
    "HOMEBOY_CALLER_CONTEXT": "roadie:session:{session_id}",
    "HOMEBOY_REQUESTER": "{actor_name}",
    "HOMEBOY_SESSION_THREAD_ID": "{thread_id}",
    "HOMEBOY_SESSION_SEND_URL": "http://127.0.0.1:29988/roadie/send",
    "HOMEBOY_SESSION_SEND_TOKEN_FILE": sys.argv[1],
}
actual = json.loads(os.environ["SHELL_ENV_JSON"])
if actual != expected:
    sys.exit(f"unexpected ROADIE_SHELL_ENV mapping: {actual}")
PY
check $? "upgraded ROADIE_SHELL_ENV replaces the managed command with the authenticated endpoint"
if [ "$(grep -c '^Environment=ROADIE_SHELL_ENV=' "$UNIT")" -eq 1 ]; then
  check 0 "ROADIE_SHELL_ENV appears exactly once"
else
  check 1 "ROADIE_SHELL_ENV appears exactly once"
fi

# Re-running must not accumulate duplicates.
bridge_update_systemd
check_managed_once "re-run keeps"
if [ "$(grep -c '^Environment=ROADIE_SHELL_ENV=' "$UNIT")" -eq 1 ]; then
  check 0 "re-run keeps ROADIE_SHELL_ENV exactly once"
else
  check 1 "re-run keeps ROADIE_SHELL_ENV exactly once"
fi

echo "==> upgrade keeps an operator's sender instead of adding HTTP"
sed -i.bak '/^Environment=ROADIE_SHELL_ENV=/c\
Environment=ROADIE_SHELL_ENV="{\\\"HOMEBOY_SESSION_SEND_COMMAND\\\":\\\"/srv/operator/send\\\"}"' "$UNIT"
bridge_update_systemd >/dev/null
operator_shell_env="$(grep '^Environment=ROADIE_SHELL_ENV=' "$UNIT")"
if [[ "$operator_shell_env" == *'/srv/operator/send'* && "$operator_shell_env" != *'HOMEBOY_SESSION_SEND_URL'* ]]; then
  check 0 "operator command survives without a competing URL"
else
  check 1 "operator command survives without a competing URL"
fi

echo "==> upgrade keeps managed Homeboy ahead of user-tool dirs"

# A managed non-root unit whose home has ~/.local/bin (holding a stale legacy
# Homeboy seed) and ~/.local/bin. Upgrade prepends those user-tool dirs; the
# managed Homeboy dir must still lead so `homeboy` resolves to it.
USER_HOME="$TMP/home"
MANAGED_DIR="$TMP/prefix/wp-coding-agents/bin"
mkdir -p "$USER_HOME/.local/bin" "$USER_HOME/.local/bin" "$MANAGED_DIR"
printf '#!/bin/sh\n' > "$USER_HOME/.local/bin/homeboy"
printf '#!/bin/sh\n' > "$MANAGED_DIR/homeboy"
chmod 0755 "$USER_HOME/.local/bin/homeboy" "$MANAGED_DIR/homeboy"
cat > "$UNIT" <<EOF
[Service]
User=wpagent
WorkingDirectory=$TMP/site
Environment=HOME=$USER_HOME
Environment=PATH=$MANAGED_DIR:/usr/bin:/bin
Environment=ROADIE_DATA_DIR=$USER_HOME/.roadie
Environment=DATAMACHINE_SITE_PATH=$TMP/site
ExecStart=/usr/bin/roadie --data-dir $USER_HOME/.roadie --auto-restart
EOF
SAVED_USER="$SERVICE_USER" SAVED_HOME="$SERVICE_HOME" SAVED_DATA_DIR="$ROADIE_DATA_DIR"
SERVICE_USER=wpagent
SERVICE_HOME="$USER_HOME"
ROADIE_DATA_DIR="$USER_HOME/.roadie"
WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN="$MANAGED_DIR/homeboy"
export WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN
bridge_update_systemd
UNIT_PATH="$(sed -n 's/^Environment=PATH=//p' "$UNIT" | sed -n '1p')"
if [ "${UNIT_PATH%%:*}" = "$MANAGED_DIR" ]; then rc=0; else rc=1; fi
check "$rc" "managed Homeboy dir leads the upgraded PATH ($UNIT_PATH)"
RESOLVED="$(env PATH="$UNIT_PATH" /bin/sh -c 'command -v homeboy')"
if [ "$RESOLVED" = "$MANAGED_DIR/homeboy" ]; then rc=0; else rc=1; fi
check "$rc" "homeboy resolves to the managed binary, not the legacy seed"
case ":$UNIT_PATH:" in
  *":$USER_HOME/.local/bin:"*) check 0 "user-tool dirs are still added" ;;
  *) check 1 "user-tool dirs are still added" ;;
esac
unset WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN
SERVICE_USER="$SAVED_USER" SERVICE_HOME="$SAVED_HOME" ROADIE_DATA_DIR="$SAVED_DATA_DIR"

echo "==> launchd plist carries the managed env"

PLIST="$(SITE_PATH="$TMP/site" LOCAL_MODE=true ROADIE_DATA_DIR="$TMP/.roadie" ROADIE_BIN=/usr/bin/roadie \
  bridge_render_launchd com.wp.roadie 2>/dev/null)"
for key in ROADIE_MANAGED ROADIE_NO_DEFAULT_CHANNEL; do
  if printf '%s' "$PLIST" | grep -A1 "<key>$key</key>" | grep -q '<string>1</string>'; then
    check 0 "launchd plist sets $key=1"
  else
    check 1 "launchd plist sets $key=1"
  fi
done
# Pi is Roadie's only backend (roadie#177): no backend selector is rendered.
if printf '%s' "$PLIST" | grep -q "<key>ROADIE_BACKEND</key>"; then
  check 1 "launchd plist sets no ROADIE_BACKEND"
else
  check 0 "launchd plist sets no ROADIE_BACKEND"
fi
for key in ROADIE_PROMPT_CONFIG ROADIE_SERVICE_TOKEN_FILE; do
  if printf '%s' "$PLIST" | grep -q "<key>$key</key>"; then
    check 0 "launchd plist declares $key"
  else
    check 1 "launchd plist declares $key"
  fi
done
PLIST_SHELL_ENV="$(printf '%s\n' "$PLIST" | sed -n '/<key>ROADIE_SHELL_ENV<\/key>/{n; s/^ *<string>\(.*\)<\/string>$/\1/p;}')"
EXPECTED_PLIST_SHELL_ENV_JSON="$(LOCAL_MODE=true ROADIE_DATA_DIR="$TMP/.roadie" _roadie_shell_env_value)"
if [ "$PLIST_SHELL_ENV" = "$EXPECTED_PLIST_SHELL_ENV_JSON" ]; then
  check 0 "launchd plist carries the same ROADIE_SHELL_ENV template mapping"
else
  check 1 "launchd plist carries the same ROADIE_SHELL_ENV template mapping ($PLIST_SHELL_ENV)"
fi
if printf '%s' "$PLIST" | grep -q '<key>DATAMACHINE_WP_TRANSPORT_JSON</key>'; then
  check 0 "launchd plist declares argv-native WordPress transport"
else
  check 1 "launchd plist declares argv-native WordPress transport"
fi
if printf '%s' "$PLIST" | grep -A1 '<key>DATAMACHINE_WP_TRANSPORT_JSON</key>' | grep -q '<string>\["wp"\]</string>'; then
  check 0 "launchd plist stores the canonical argv JSON"
else
  check 1 "launchd plist stores the canonical argv JSON"
fi

echo "==> launchd PATH resolves the installed Homeboy binary"

# The macOS fork-workspace plugin calls execFile('homeboy') with the rendered
# service PATH. The operator's install lives outside launchd's default dirs
# (a cargo install, e.g. ~/.cargo/bin), so the renderer must resolve the
# installed Homeboy the way the host does and bake its directory into the
# PATH, ahead of a legacy ~/.local/bin seed copy. The fixture binary sits in
# an isolated directory and is what the rendered PATH must actually execute.
FIXTURE_BIN_DIR="$TMP/homeboy-fixture-bin"
mkdir -p "$FIXTURE_BIN_DIR"
printf '#!/bin/sh\nprintf "fixture-homeboy\\n"\n' > "$FIXTURE_BIN_DIR/homeboy"
chmod 0755 "$FIXTURE_BIN_DIR/homeboy"
PLIST_HOMEBOY="$(PATH="$FIXTURE_BIN_DIR:/usr/bin:/bin" SITE_PATH="$TMP/site" LOCAL_MODE=true ROADIE_DATA_DIR="$TMP/.roadie" ROADIE_BIN=/usr/bin/roadie \
  bridge_render_launchd com.wp.roadie 2>/dev/null)"
LAUNCHD_PATH_VALUE="$(printf '%s\n' "$PLIST_HOMEBOY" | sed -n '/<key>PATH<\/key>/{n; s/^ *<string>\(.*\)<\/string>$/\1/p;}')"
if [ "${LAUNCHD_PATH_VALUE%%:*}" = "$FIXTURE_BIN_DIR" ]; then rc=0; else rc=1; fi
check "$rc" "resolved Homeboy dir leads the launchd PATH ($LAUNCHD_PATH_VALUE)"
RESOLVED="$(env PATH="$LAUNCHD_PATH_VALUE" /bin/sh -c 'command -v homeboy')"
if [ "$RESOLVED" = "$FIXTURE_BIN_DIR/homeboy" ]; then rc=0; else rc=1; fi
check "$rc" "launchd PATH resolves homeboy to the installed binary"
if [ "$(env PATH="$LAUNCHD_PATH_VALUE" homeboy)" = "fixture-homeboy" ]; then rc=0; else rc=1; fi
check "$rc" "executing homeboy under the rendered PATH runs the installed binary"
# With nothing resolvable at render time, no directory is invented and no
# empty or relative segment lands in the PATH.
PLIST_NO_HOMEBOY="$(PATH=/usr/bin:/bin SITE_PATH="$TMP/site" LOCAL_MODE=true ROADIE_DATA_DIR="$TMP/.roadie" ROADIE_BIN=/usr/bin/roadie \
  bridge_render_launchd com.wp.roadie 2>/dev/null)"
NO_HOMEBOY_PATH_VALUE="$(printf '%s\n' "$PLIST_NO_HOMEBOY" | sed -n '/<key>PATH<\/key>/{n; s/^ *<string>\(.*\)<\/string>$/\1/p;}')"
case ":$NO_HOMEBOY_PATH_VALUE:" in
  *"::"*|*":.:"*) check 1 "unresolvable Homeboy leaves no empty or relative PATH segment ($NO_HOMEBOY_PATH_VALUE)" ;;
  *) check 0 "unresolvable Homeboy leaves no empty or relative PATH segment ($NO_HOMEBOY_PATH_VALUE)" ;;
esac

WP_CLI_TRANSPORT=("/tmp/wp cli" "--flag with spaces")
PLIST_SPACES="$(SITE_PATH="$TMP/site" LOCAL_MODE=true ROADIE_DATA_DIR="$TMP/.roadie" ROADIE_BIN=/usr/bin/roadie \
  bridge_render_launchd com.wp.roadie 2>/dev/null)"
if printf '%s' "$PLIST_SPACES" | grep -q '<string>\["/tmp/wp cli","--flag with spaces"\]</string>'; then
  check 0 "launchd plist preserves paths and args with spaces"
else
  check 1 "launchd plist preserves paths and args with spaces"
fi
if [ "$(_roadie_datamachine_wp_transport_systemd_env)" = 'Environment=DATAMACHINE_WP_TRANSPORT_JSON="[\"/tmp/wp cli\",\"--flag with spaces\"]"' ]; then
  check 0 "systemd env quotes argv JSON when paths or args contain spaces"
else
  check 1 "systemd env quotes argv JSON when paths or args contain spaces"
fi
WP_CLI_TRANSPORT=(wp)
if [ "$(_roadie_datamachine_wp_transport_systemd_env)" = 'Environment=DATAMACHINE_WP_TRANSPORT_JSON="[\"wp\"]"' ]; then
  check 0 "systemd env quotes compact argv JSON so systemd keeps the quotes"
else
  check 1 "systemd env quotes compact argv JSON so systemd keeps the quotes"
fi

echo "==> the service user's Pi wins over a distro copy"

# Agent shells inherit the service PATH and may run the standalone Pi
# runtime. A stale /usr/bin/pi must not shadow the one the Pi
# installer puts in ~/.local/bin.
FAKE_HOME="$TMP/home-pi"
mkdir -p "$FAKE_HOME/.local/bin"
printf '#!/bin/sh\n' > "$FAKE_HOME/.local/bin/pi"
chmod +x "$FAKE_HOME/.local/bin/pi"
# First PATH dir that could supply `pi`: the user's, or a system dir.
first_pi_dir() {
  printf '%s\n' "$1" | tr ':' '\n' \
    | grep -m1 -xE "$FAKE_HOME/\.local/bin|/usr/bin|/bin|/usr/local/bin" || true
}
FRESH_PATH="$(SERVICE_HOME="$FAKE_HOME" SERVICE_USER=pi ROADIE_BIN=/usr/bin/roadie _roadie_path_value)"
[ "$(first_pi_dir "$FRESH_PATH")" = "$FAKE_HOME/.local/bin" ]
check $? "fresh unit PATH puts ~/.local/bin before system dirs"

# An installed unit written without it gets it first on upgrade.
SAVED_HOME="$SERVICE_HOME"
SERVICE_HOME="$FAKE_HOME"
sed -i "s|^Environment=PATH=.*|Environment=PATH=/usr/local/bin:/usr/bin:/bin|" "$UNIT"
bridge_update_systemd >/dev/null 2>&1
UPGRADED_PATH="$(sed -n 's/^Environment=PATH=//p' "$UNIT")"
[ "${UPGRADED_PATH%%:*}" = "$FAKE_HOME/.local/bin" ]
check $? "upgrade moves ~/.local/bin to the front of an installed unit's PATH"
[ "$(grep -o "$FAKE_HOME/.local/bin" <<< "$UPGRADED_PATH" | wc -l)" -eq 1 ]
check $? "and only once"

# The same cutover also lost pnpm. Exercise actual executable lookup through
# an existing unit's repaired PATH, retaining its custom tool directory.
mkdir -p "$FAKE_HOME/.local/share/pnpm" "$TMP/custom-tools"
printf '#!/bin/sh\nprintf "pnpm-from-user-home\\n"\n' > "$FAKE_HOME/.local/share/pnpm/pnpm"
chmod +x "$FAKE_HOME/.local/share/pnpm/pnpm"
sed -i "s|^Environment=PATH=.*|Environment=PATH=$TMP/custom-tools:/usr/local/bin:/usr/bin:/bin|" "$UNIT"
bridge_update_systemd >/dev/null 2>&1
UPGRADED_PATH="$(sed -n 's/^Environment=PATH=//p' "$UNIT")"
[ "$(PATH="$UPGRADED_PATH" pnpm)" = pnpm-from-user-home ]
check $? "existing-unit repair restores pnpm executable lookup"
case ":$UPGRADED_PATH:" in *":$TMP/custom-tools:"*) check 0 "custom PATH entries survive repair" ;; *) check 1 "custom PATH entries survive repair" ;; esac
bridge_update_systemd >/dev/null 2>&1
[ "$(grep -o "$FAKE_HOME/.local/share/pnpm" "$UNIT" | wc -l)" -eq 1 ]
check $? "repeat upgrade keeps the pnpm directory exactly once"
SERVICE_HOME="$SAVED_HOME"

echo "==> upgrade refreshes display-only agent attribution from the installed slug"

HOME="$TMP/launchd-home"
PLIST_FILE="$HOME/Library/LaunchAgents/com.wp.roadie.plist"
mkdir -p "$(dirname "$PLIST_FILE")"
AGENT_SLUG=site-agent bridge_render_launchd com.wp.roadie > "$PLIST_FILE"
# Seed the old launchd sender so this upgrade exercises both unit formats.
python3 - "$PLIST_FILE" <<'PY'
import json, plistlib, sys

with open(sys.argv[1], 'rb') as file:
    plist = plistlib.load(file)
plist['EnvironmentVariables']['ROADIE_SHELL_ENV'] = json.dumps({
    'HOMEBOY_SESSION_SEND_COMMAND': f"{plist['ProgramArguments'][0]} send",
})
with open(sys.argv[1], 'wb') as file:
    plistlib.dump(plist, file)
PY
sed -i.bak '/^\[Service\]$/a\
Environment=DATAMACHINE_AGENT_SLUG=site-agent
' "$UNIT"
_roadie_install_upgrade_launchd() { :; }
MULTISITE=true SITE_DOMAIN=site.test
wp_cmd() {
  [ "$*" = "datamachine agents show site-agent --format=json --url=site.test" ] || return 2
  [ "$lookup" != offline ] || return 1
  printf '{"agent_name":%s}\n' "$lookup"
}
while IFS='|' read -r lookup expected; do
  bridge_update_systemd >/dev/null
  bridge_update_launchd >/dev/null
  if python3 - "$UNIT" "$PLIST_FILE" "$expected" <<'PY'
import json, pathlib, plistlib, shlex, sys

unit, plist, expected = sys.argv[1:]
assignments = [shlex.split(line.partition('=')[2])[0].replace('%%', '%')
               for line in pathlib.Path(unit).read_text().splitlines()
               if line.startswith(('Environment=HOMEBOY_AGENT=', 'Environment="HOMEBOY_AGENT='))]
assert assignments == ([f'HOMEBOY_AGENT={expected}'] if expected else []), assignments
with open(plist, 'rb') as file:
    env = plistlib.load(file)['EnvironmentVariables']
assert env['DATAMACHINE_AGENT_SLUG'] == 'site-agent', env
assert env.get('HOMEBOY_AGENT') == (expected or None), env.get('HOMEBOY_AGENT')
sender = json.loads(env['ROADIE_SHELL_ENV'])
assert 'HOMEBOY_SESSION_SEND_COMMAND' not in sender
assert sender['HOMEBOY_SESSION_SEND_TOKEN_FILE'] == env['ROADIE_SERVICE_TOKEN_FILE']
assert sender['HOMEBOY_SESSION_SEND_URL'].endswith('/roadie/send')
PY
  then check 0 "both service formats use the current display name ($lookup)"
  else check 1 "both service formats use the current display name ($lookup)"
  fi
done <<'CASES'
"Franklin"|Franklin
"Franklin's \"Roadie\" & Co. 100%"|Franklin's "Roadie" & Co. 100%
null|
"Franklin"|Franklin
offline|
""|
CASES

if [ "$FAILED" -ne 0 ]; then
  echo
  echo "FAILED: $FAILED assertion(s)"
  exit 1
fi

echo
echo "OK: Roadie managed env is present in every render site"
