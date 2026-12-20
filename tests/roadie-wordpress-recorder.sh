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
TOKEN=datamachine_AbCdEfGhIjKlMnOpQrStUvWx
OLD_UUID=12345678-1234-1234-1234-123456789abc
mkdir -p "$SITE_PATH" "$(_roadie_secrets_dir)"

wp_cmd() {
  printf '%s\n' "$*" >> "$TMP/wp-calls"
  case "$*" in
    'option get home') printf 'https://site.test/wp\n' ;;
    'datamachine agents token list franklin --format=json --url=https://site.test/wp')
      if [ -f "$TMP/exists" ]; then
        printf '[{"token_id":4,"label":"roadie-recorder"},{"token_id":2,"label":"unrelated"}]\n'
      fi ;;
    'datamachine agents token revoke franklin 4 --url=https://site.test/wp') rm "$TMP/exists" ;;
    'datamachine agents token create franklin --label=roadie-recorder --capabilities=["read"] --format=json --url=https://site.test/wp')
      [ ! -e "$TMP/exists" ] || return 1
      touch "$TMP/exists"
      printf '{"token_id":4,"agent_id":1,"agent_slug":"franklin","label":"roadie-recorder","raw_token":"%s"}\n' "$TOKEN" ;;
    "eval-file $SCRIPT_DIR/bridges/roadie/migrate-recorder-sessions.php recorder franklin 0 --url=https://site.test/wp")
      if [ -e "$TMP/unsupported" ]; then printf 'unsupported\n'; else printf '100 3 0\n'; fi ;;
    "eval-file $SCRIPT_DIR/bridges/roadie/migrate-recorder-sessions.php recorder franklin 100 --url=https://site.test/wp") printf '0 2 0\n' ;;
    'user application-password list recorder --fields=uuid,name --format=json --url=https://site.test/wp')
      printf '[{"name":"roadie-recorder","uuid":"%s"},{"name":"Other integration","uuid":"88888888-1234-1234-1234-123456789abc"}]\n' "$OLD_UUID" ;;
    "user application-password delete recorder $OLD_UUID --url=https://site.test/wp") touch "$TMP/legacy-revoked" ;;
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
config ',"recorder":true'
DRY_RUN=true _roadie_provision_recorder >> "$TMP/setup-log" 2>&1
[ ! -e "$TMP/wp-calls" ]
_roadie_provision_recorder >> "$TMP/setup-log" 2>&1
cp "$CONFIG" "$TMP/setup-config"
cp "$(_roadie_recorder_env_file)" "$TMP/setup-env"
_roadie_provision_recorder > "$TMP/upgrade-log" 2>&1
cmp "$CONFIG" "$TMP/setup-config"
cmp "$(_roadie_recorder_env_file)" "$TMP/setup-env"
[ "$(grep -c 'agents token create' "$TMP/wp-calls")" = 1 ]
python3 - "$CONFIG" "$(_roadie_recorder_env_file)" "$TOKEN" <<'PY'
import json, pathlib, stat, sys
config, env, token = sys.argv[1:]
contexts = json.loads(pathlib.Path(config).read_text())['contexts']
settings = contexts['site']['recorder']
assert settings['url'] == 'https://site.test/wp'
assert set(settings) == {'url', 'tokenEnv'}
assert settings['tokenEnv'].startswith('WP_CODING_AGENTS_ROADIE_RECORDER_TOKEN_')
assert contexts['other']['recorder'] is True
assert contexts['off']['recorder'] is False
file = pathlib.Path(env)
assert file.read_text() == settings['tokenEnv'] + '=' + token + '\n'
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
# A missing token cannot be recovered from the server; revoke and remint.
rm "$(_roadie_recorder_env_file)"
_roadie_provision_recorder > "$TMP/lost-env-log" 2>&1
cmp "$(_roadie_recorder_env_file)" "$TMP/setup-env"
[ "$(grep -c 'agents token revoke' "$TMP/wp-calls")" = 1 ]
[ "$(grep -c 'agents token create' "$TMP/wp-calls")" = 2 ]

# Preserve the legacy config on an older site so the next upgrade can retry.
config ',"recorder":{"user":"recorder","passwordEnv":"OLD_ENV"}'
cp "$CONFIG" "$TMP/legacy-config"
touch "$TMP/unsupported"
_roadie_provision_recorder > "$TMP/unsupported-log" 2>&1
[ "$(grep -c 'requires Agents API 0.28' "$TMP/unsupported-log")" = 1 ]
cmp "$CONFIG" "$TMP/legacy-config"
[ ! -e "$TMP/legacy-revoked" ]
rm "$TMP/unsupported"
_roadie_provision_recorder > "$TMP/legacy-log" 2>&1
[ -e "$TMP/legacy-revoked" ]
grep -q 'migrated 5 legacy session(s), 0 failed' "$TMP/legacy-log"
cmp "$CONFIG" "$TMP/setup-config"
_roadie_provision_recorder >> "$TMP/legacy-log" 2>&1
[ "$(grep -c 'application-password delete' "$TMP/wp-calls")" = 1 ]
[ "$(grep -c 'agents token create' "$TMP/wp-calls")" = 2 ]
# Shared legacy defaults also migrate, without touching unrelated settings
# or secrets already present in the managed env file.
printf 'UNRELATED_SECRET=keep\n' >> "$(_roadie_recorder_env_file)"
python3 - "$CONFIG" "$SITE_PATH" <<'PY'
import json, pathlib, sys
file = pathlib.Path(sys.argv[1])
config = {
    'version': 1,
    'defaultContext': 'site',
    'recorder': {'user': 'recorder', 'passwordEnv': 'OLD_ENV', 'url': 'https://site.test/wp'},
    'contexts': {
        'site': {'sitePath': sys.argv[2], 'agentSlug': 'franklin', 'recorder': True},
        'off': {'sitePath': sys.argv[2], 'recorder': False},
    },
}
file.write_text(json.dumps(config))
PY
_roadie_provision_recorder > "$TMP/shared-log" 2>&1
jq -e '.recorder == {url: "https://site.test/wp"} and (.contexts.site.recorder | has("tokenEnv")) and .contexts.off.recorder == false' "$CONFIG" > /dev/null
grep -qxF 'UNRELATED_SECRET=keep' "$(_roadie_recorder_env_file)"
if grep -qF "$TOKEN" "$CONFIG" "$TMP/"{*-log,service-env,roadie.plist}; then
  echo 'FAIL: recorder token leaked'
  exit 1
fi
php "$SCRIPT_DIR/tests/roadie-recorder-migration.php"
echo 'PASS: Roadie WordPress recorder setup and upgrade provisioning'
