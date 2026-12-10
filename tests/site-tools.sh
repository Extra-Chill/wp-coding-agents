#!/bin/bash
# .wp-coding-agents/site-tools: `wp` runs wp-control; grep and find on the mounted site run on the
# WordPress host through site-exec; every other search runs the real local binary unchanged.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
source "$SCRIPT_DIR/lib/common.sh"
source "$SCRIPT_DIR/lib/external-wordpress.sh"
log() { :; }
warn() { :; }
error() { printf '%s\n' "$*" >&2; exit 1; }

FAILED=0
fail() { echo "  FAIL $*"; FAILED=$((FAILED + 1)); }
ok() { echo "  ok   $*"; }

# The "host" stands in for wordpress_path; the mount holds different content, so the output shows
# which side a search ran on.
HOST="$TMP/host"
MOUNT="$TMP/mount"
LOCAL="$TMP/local"
mkdir -p "$HOST/wp-content/plugins/demo" "$MOUNT/wp-content/plugins/demo" "$LOCAL" "$TMP/bin"
printf '%s\n' "add_action( 'init', 'host_init' );" > "$HOST/wp-content/plugins/demo/demo.php"
printf '%s\n' 'host only' > "$HOST/wp-content/plugins/demo/readme.txt"
printf '%s\n' "add_action( 'init', 'mount_init' );" > "$MOUNT/wp-content/plugins/demo/demo.php"
printf '%s\n' "add_action( 'init', 'local_init' );" > "$LOCAL/local.php"

REAL_PATH="$PATH"
export REAL_PATH TRANSPORT_LOG="$TMP/transport.log"
# The fake transport records its argv and runs the command against the host directory, with the
# real PATH as a remote host would have.
cat > "$TMP/bin/transport" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$TRANSPORT_LOG"
PATH="$REAL_PATH" exec "$@"
SH
cat > "$TMP/bin/broken-transport" <<'SH'
#!/bin/bash
printf '%s\n' "$@" > "$TRANSPORT_LOG"
exit 255
SH
chmod +x "$TMP/bin/transport" "$TMP/bin/broken-transport"

EXTERNAL_WORDPRESS=true
DRY_RUN=false
RUNTIME_PROJECT_ROOT="$TMP/project"
SITE_PATH="$RUNTIME_PROJECT_ROOT"
WORDPRESS_PATH="$HOST"
WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/transport\"]"
SEARCH_DIR="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/site-tools"
PROFILE="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/wordpress.json"

echo "site-tools: installation"
installed_names() { (cd "$SEARCH_DIR" 2>/dev/null && ls) | tr '\n' ' '; }
for case in 'mount-only|1||' 'site-exec-only||1|' 'neither|||'; do
  IFS='|' read -r label with_mount with_exec _ <<< "$case"
  unset WORDPRESS_MOUNT SITE_EXEC_TRANSPORT_JSON
  [ -z "$with_mount" ] || WORDPRESS_MOUNT="$MOUNT"
  [ -z "$with_exec" ] || export SITE_EXEC_TRANSPORT_JSON="[\"$TMP/bin/transport\"]"
  mkdir -p "$SEARCH_DIR" && touch "$SEARCH_DIR/grep"
  external_wordpress_prepare_transport
  [ "$(installed_names)" = 'wp ' ] && ok "$label installs only wp" || fail "$label installed: $(installed_names)"
done
[ "$(python3 -c 'import json,sys; print(repr(json.load(open(sys.argv[1]))["wordpress_mount"]))' "$PROFILE")" = "''" ] \
  && ok "wordpress.json has an empty wordpress_mount without a mount" || fail "wordpress_mount not empty"

WORDPRESS_MOUNT="$MOUNT"
export SITE_EXEC_TRANSPORT_JSON="[\"$TMP/bin/transport\"]"
external_wordpress_prepare_transport
[ "$(installed_names)" = 'egrep fgrep find grep rg wp ' ] && ok "installs grep egrep fgrep find rg wp" || fail "installed: $(installed_names)"
cmp -s "$SCRIPT_DIR/scripts/site-search.py" "$SEARCH_DIR/grep" && [ "$(stat -c %a "$SEARCH_DIR/grep")" = 755 ] \
  && ok "grep is the script, mode 0755" || fail "grep is not the script with mode 0755"
for name in egrep fgrep find rg; do
  [ "$(readlink "$SEARCH_DIR/$name")" = grep ] || fail "$name is not a symlink to grep"
done
[ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wordpress_mount"])' "$PROFILE")" = "$MOUNT" ] \
  && ok "wordpress.json records wordpress_mount" || fail "wordpress_mount missing"

export PATH="$SEARCH_DIR:$REAL_PATH"
[ "$(command -v grep)" = "$SEARCH_DIR/grep" ] || fail "site-tools is not first on PATH"

# `wp` is wp-control: the call reaches the control transport with its arguments.
rm -f "$TRANSPORT_LOG"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > "%s"\n' "$TRANSPORT_LOG" > "$TMP/bin/control-transport"
chmod +x "$TMP/bin/control-transport"
WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/control-transport\"]" WP_CONTROL_WORKER=0 wp option get blogname >/dev/null 2>&1 || true
grep -qx 'blogname' "$TRANSPORT_LOG" 2>/dev/null && grep -qx 'option' "$TRANSPORT_LOG" \
  && ok "wp runs wp-control with its arguments" || fail "wp did not reach the control transport: $(tr '\n' ' ' < "$TRANSPORT_LOG" 2>/dev/null)"

# run_case <label> <working directory> <expected status> <expected stdout> <expected transport argv>
# <command...>. An empty argv means the transport must not run. Stdout and argv show newlines as ';'
# and NUL as '@'.
echo "site-tools: routing"
run_case() {
  local label="$1" dir="$2" want_status="$3" want_out="$4" want_argv="$5"
  shift 5
  rm -f "$TRANSPORT_LOG"
  local status=0
  (cd "$dir" && "$@") > "$TMP/out" 2> "$TMP/err" < /dev/null || status=$?
  local got_out got_argv=""
  got_out="$(tr '\0' '@' < "$TMP/out" | tr '\n' ';')"
  [ ! -f "$TRANSPORT_LOG" ] || got_argv="$(tr '\n' ';' < "$TRANSPORT_LOG")"
  if [ "$status" != "$want_status" ] || [ "$got_out" != "$want_out" ] || [ "$got_argv" != "$want_argv" ]; then
    fail "$label"
    echo "         status $status (want $want_status)"
    echo "         stdout $got_out"
    echo "         want   $want_out"
    echo "         argv   $got_argv"
    echo "         want   $want_argv"
    sed 's/^/         stderr /' "$TMP/err"
  else
    ok "$label"
  fi
}

P="wp-content/plugins/demo"
run_case 'a mount search runs on the host and reports mount paths' "$TMP" 0 \
  "$MOUNT/$P/demo.php;" "grep;-rl;add_action;$HOST/wp-content;" \
  grep -rl add_action "$MOUNT/wp-content"
run_case 'a local search runs the real grep' "$TMP" 0 \
  "$LOCAL/local.php;" '' \
  grep -rl add_action "$LOCAL"
run_case 'a mixed mount and local search runs locally' "$TMP" 0 \
  "$MOUNT/$P/demo.php;$LOCAL/local.php;" '' \
  grep -rl add_action "$MOUNT/wp-content" "$LOCAL"
run_case 'a relative search under the mount runs on the host via cd' "$MOUNT/wp-content" 0 \
  "plugins/demo/demo.php:add_action( 'init', 'host_init' );;" \
  "sh;-c;cd \"\$1\" && shift && exec \"\$@\";sh;$HOST/wp-content;grep;-r;host_init;plugins;" \
  grep -r host_init plugins
run_case 'no match keeps exit status 1' "$TMP" 1 \
  '' "grep;-r;mount_init;$HOST;" \
  grep -r mount_init "$MOUNT"
run_case 'find -print0 output is translated' "$TMP" 0 \
  "$MOUNT/$P/readme.txt@" "find;$HOST/$P;-name;readme.txt;-print0;" \
  find "$MOUNT/$P" -name readme.txt -print0
run_case 'rg on the mount fails at once with status 2' "$TMP" 2 \
  '' '' \
  rg add_action "$MOUNT"
grep -Fqx 'rg: the mounted site is searched on its host, which has no rg; use grep -r, which runs there' "$TMP/err" \
  || fail 'rg explains that the host has no rg'

export SITE_EXEC_TRANSPORT_JSON="[\"$TMP/bin/broken-transport\"]"
run_case 'a transport failure falls back to the local run' "$TMP" 0 \
  "add_action( 'init', 'mount_init' );;" "grep;-rh;_init;$HOST/wp-content;" \
  grep -rh _init "$MOUNT/wp-content"
grep -q 'site-exec transport failed' "$TMP/err" && [ "$(wc -l < "$TMP/err")" -eq 1 ] \
  && ok 'the fallback prints one line to stderr' || fail 'the fallback did not print one stderr line'

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "site-tools: all assertions passed"
else
  echo "site-tools: $FAILED assertion(s) failed"
  exit 1
fi
