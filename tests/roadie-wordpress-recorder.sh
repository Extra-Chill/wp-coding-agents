#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
node "$SCRIPT_DIR/tests/roadie-wordpress-recorder.mjs"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=bridges/roadie.sh
source "$SCRIPT_DIR/bridges/roadie.sh"
LOCAL_MODE=true
DRY_RUN=false
SITE_PATH="$TMP/site"
ROADIE_DATA_DIR="$TMP/data"
WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG="$TMP/wordpress-context.json"
CONFIG="$WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG"
WP_CODING_AGENTS_ROADIE_RECORDER=0
PASSWORD=AbCdEfGhIjKlMnOpQrStUvWx
mkdir -p "$SITE_PATH" "$(_roadie_secrets_dir)"

wp_cmd() {
  printf '%s\n' "$*" >> "$TMP/wp-calls"
  case "$*" in
    'option get home') printf 'https://site.test/wp\n' ;;
    'user application-password list recorder --fields=name --format=csv --url=https://site.test/wp')
      printf 'name\n'
      if [ -f "$TMP/exists" ]; then printf 'roadie-recorder\n'; fi ;;
    'user application-password create recorder roadie-recorder --porcelain --url=https://site.test/wp')
      touch "$TMP/exists"
      printf '%s\n' "$PASSWORD" ;;
    *) return 1 ;;
  esac
}

config() {
  printf '{"version":1,"defaultContext":"site","contexts":{"site":{"sitePath":"%s","agentSlug":"franklin"%s},"other":{"sitePath":"/elsewhere","recorder":true},"off":{"sitePath":"%s","recorder":false}}}\n' "$SITE_PATH" "$1" "$SITE_PATH" > "$CONFIG"
}

# Exercise the production provisioner shared by bridge_install (setup) and
# bridge_sync_config (upgrade), without package installation or services.
config ''
_roadie_provision_recorder > "$TMP/setup-log" 2>&1
[ ! -e "$TMP/wp-calls" ]
[ ! -e "$(_roadie_recorder_env_file)" ]
config ',"recorder":{"user":"recorder"}'
DRY_RUN=true _roadie_provision_recorder >> "$TMP/setup-log" 2>&1
[ ! -e "$TMP/wp-calls" ]
_roadie_provision_recorder >> "$TMP/setup-log" 2>&1
cp "$CONFIG" "$TMP/setup-config"
cp "$(_roadie_recorder_env_file)" "$TMP/setup-env"
_roadie_provision_recorder > "$TMP/upgrade-log" 2>&1
cmp "$CONFIG" "$TMP/setup-config"
cmp "$(_roadie_recorder_env_file)" "$TMP/setup-env"
[ "$(grep -c 'application-password create' "$TMP/wp-calls")" = 1 ]
python3 - "$CONFIG" "$(_roadie_recorder_env_file)" "$PASSWORD" <<'PY'
import json, pathlib, stat, sys
config, env, password = sys.argv[1:]
contexts = json.loads(pathlib.Path(config).read_text())['contexts']
settings = contexts['site']['recorder']
assert settings['url'] == 'https://site.test/wp'
assert settings['user'] == 'recorder'
assert contexts['other']['recorder'] is True
assert contexts['off']['recorder'] is False
file = pathlib.Path(env)
assert file.read_text() == settings['passwordEnv'] + '=' + password + '\n'
assert stat.S_IMODE(file.stat().st_mode) == 0o600
PY
_roadie_append_env_files 'Environment=ROADIE_MANAGED=1' > "$TMP/service-env"
grep -qxF "EnvironmentFile=-$(_roadie_recorder_env_file)" "$TMP/service-env"
(
  ROADIE_BIN=/bin/true
  _resolve_node_bin_dir() { printf '/usr/bin'; }
  _compose_path_value() { printf '/usr/bin:/bin'; }
  _roadie_datamachine_wp_transport_json() { printf '["wp"]'; }
  bridge_render_launchd com.wp.roadie
) > "$TMP/roadie.plist"
python3 - "$TMP/roadie.plist" "$(_roadie_recorder_env_file)" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as file:
    args = plistlib.load(file)['ProgramArguments']
assert args[:2] == ['/bin/sh', '-c']
assert args[4:6] == [sys.argv[2], '/bin/true']
PY
if grep -qF "$PASSWORD" "$CONFIG" "$TMP/"{setup-log,upgrade-log,service-env,roadie.plist}; then
  echo 'FAIL: recorder password leaked'
  exit 1
fi

# A lost env file does not prompt creation of a second WP app password.
rm "$(_roadie_recorder_env_file)"
_roadie_provision_recorder > "$TMP/lost-env-log" 2>&1
[ ! -e "$(_roadie_recorder_env_file)" ]
[ "$(grep -c 'application-password create' "$TMP/wp-calls")" = 1 ]
grep -q 'application password already exists' "$TMP/lost-env-log"
echo 'PASS: Roadie WordPress recorder setup and upgrade provisioning'
