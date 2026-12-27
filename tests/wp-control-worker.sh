#!/bin/bash
# End-to-end: plain `wp-control` calls are served by a warm WordPress worker against a
# real SQLite-backed WordPress, with the WP-CLI phar as the external control transport.
# Every warm call is compared byte for byte (stdout, stderr, exit code) with cold `wp`.
#
# Inputs default to downloads and can be pointed at local copies for offline runs:
#   WP_CLI_PHAR, SQLITE_INTEGRATION_DIR.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'pkill -f -- "$TMP/" 2>/dev/null || true; rm -rf "$TMP"' EXIT
SITE="$TMP/site"
mkdir -p "$SITE" "$TMP/bin"

if [ -z "${WP_CLI_PHAR:-}" ]; then
  WP_CLI_PHAR="$TMP/wp-cli.phar"
  curl -fsSL -o "$WP_CLI_PHAR" https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar
fi
if [ -z "${SQLITE_INTEGRATION_DIR:-}" ]; then
  curl -fsSL -o "$TMP/sqlite.zip" https://downloads.wordpress.org/plugin/sqlite-database-integration.zip
  (cd "$TMP" && unzip -q sqlite.zip)
  SQLITE_INTEGRATION_DIR="$TMP/sqlite-database-integration"
fi

wp() { php -d memory_limit=512M "$WP_CLI_PHAR" --path="$SITE" "$@"; }
step() { printf 'ok   %s\n' "$1"; }

wp core download --quiet >/dev/null 2>&1 || wp core download --quiet
cp -R "$SQLITE_INTEGRATION_DIR" "$SITE/wp-content/plugins/sqlite-database-integration"
cp "$SITE/wp-content/plugins/sqlite-database-integration/db.copy" "$SITE/wp-content/db.php"
wp config create --dbname=wp --dbuser=wp --dbpass=wp --skip-check --quiet
wp core install --url=http://wp-control-worker.test --title=Original --admin_user=agent --admin_password=agent --admin_email=agent@example.test --skip-email --quiet

wp user create editor2 editor2@example.test --role=editor --quiet --porcelain > /dev/null

# A plugin that adds a command, dated in the past so an edit always changes its mtime.
PLUGIN="$SITE/wp-content/plugins/wpc-hello.php"
write_plugin() {
  cat > "$PLUGIN" <<PHP
<?php
/* Plugin Name: wpc-hello */
if ( defined( 'WP_CLI' ) ) {
	WP_CLI::add_command( 'wpc-hello', function () { WP_CLI::line( 'hello $1' ); } );
}
PHP
}
write_plugin v1
touch -d '2 hours ago' "$PLUGIN" "$SITE/wp-content/plugins"
# Let the first boots finish their one-time writes (cron events, update transients), which would
# otherwise make the worker's first requests stale.
for _ in 1 2; do wp plugin list > /dev/null; wp post list --post_type=page --format=count > /dev/null; done

# The transport is `php <phar>`; a `php` wrapper counts each WordPress boot (cold calls and workers).
REAL_PHP="$(command -v php)"
CALLS="$TMP/calls"
: > "$CALLS"
cat > "$TMP/bin/php" <<SH
#!/bin/bash
echo call >> "$CALLS"
exec "$REAL_PHP" -d memory_limit=512M "\$@"
SH
chmod +x "$TMP/bin/php"

# Install wp-control the way an external runtime gets it.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/wordpress.sh"
# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/external-wordpress.sh"
log() { :; }
error() { printf '%s\n' "$*" >&2; exit 1; }
DRY_RUN=false
EXTERNAL_WORDPRESS=true
RUNTIME_PROJECT_ROOT="$TMP/project"
SITE_PATH="$RUNTIME_PROJECT_ROOT"
WORDPRESS_PATH="$SITE"
WORDPRESS_USER=agent
export WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/php\",\"$WP_CLI_PHAR\"]"
external_wordpress_prepare_transport
WP_CONTROL="$RUNTIME_PROJECT_ROOT/.wp-coding-agents/bin/wp-control"
[ -x "$WP_CONTROL" ]
export XDG_RUNTIME_DIR="$TMP/run"
mkdir -m 0700 "$XDG_RUNTIME_DIR"
unset WP_CONTROL_WORKER

boots() { echo $(( $(wc -l < "$CALLS") )); }
fail() { echo "FAIL: $1"; for f in warm.out warm.err cold.out cold.err; do [ -f "$TMP/$f" ] && { echo "--- $f"; cat "$TMP/$f"; echo; }; done; exit 1; }
# Waits for the boot count to reach $1 (a worker restart happens in the background).
wait_boots() {
  local i
  for i in $(seq 150); do
    [ "$(boots)" -ge "$1" ] && break
    sleep 0.1
  done
  [ "$(boots)" = "$1" ] || fail "expected $1 boots, saw $(boots)"
}
# Runs wp-control the way an agent's shell tool does (stdin on /dev/null, output to files).
warm() { set +e; "$WP_CONTROL" "$@" < /dev/null > "$TMP/warm.out" 2> "$TMP/warm.err"; warm_status=$?; set -e; }
# Runs cold `wp` with the same global args, outside the boot count.
cold() { set +e; wp --user=agent "$@" < /dev/null > "$TMP/cold.out" 2> "$TMP/cold.err"; cold_status=$?; set -e; }
same() {
  cmp -s "$TMP/warm.out" "$TMP/cold.out" || fail "stdout differs from cold wp for: $*"
  cmp -s "$TMP/warm.err" "$TMP/cold.err" || fail "stderr differs from cold wp for: $*"
  [ "$warm_status" = "$cold_status" ] || fail "exit $warm_status differs from cold wp's $cold_status for: $*"
}
# A read command: warm, then cold, compared byte for byte; the warm call must not boot.
warm_read() {
  local before
  before=$(boots)
  warm "$@"
  [ "$(boots)" = "$before" ] || fail "warm call booted WordPress: $*"
  cold "$@"
  same "$@"
}

# The first call runs cold and starts the daemon, whose worker boots once in the background.
warm option get blogname
[ "$(cat "$TMP/warm.out")" = Original ] || fail 'first call did not read the title'
wait_boots 2
step 'the first call runs cold and starts one worker'

# Repeated calls boot WordPress once, with output and exit codes identical to cold wp.
for _ in 1 2 3; do warm_read option get blogname; done
warm_read plugin list --format=csv
warm_read post list --post_type=page --format=count
warm_read option get nonexistent_option
[ "$warm_status" = 1 ] || fail "missing option exited $warm_status"
step 'repeated calls boot once and match cold wp byte for byte'

# A failing command keeps its exit code; output without a trailing newline stays exact.
warm_read post get 999999
[ "$warm_status" = 1 ] && grep -Fq 'Could not find the post with ID 999999' "$TMP/warm.err" || fail 'failing command'
warm_read eval 'exit( 3 );'
[ "$warm_status" = 3 ] || fail "eval exit(3) exited $warm_status"
warm_read eval 'echo "no newline"; fwrite( STDERR, "err without newline" );'
printf 'no newline' | cmp -s - "$TMP/warm.out" || fail 'stdout without a trailing newline changed'
printf 'err without newline' | cmp -s - "$TMP/warm.err" || fail 'stderr without a trailing newline changed'
warm_read eval 'var_dump( stream_get_contents( fopen( "php://stdin", "r" ) ) );'
grep -Fxq 'string(0) ""' "$TMP/warm.out" || fail 'the command could read something on stdin'
warm_read option get
step 'a failing command keeps its exit code; output without a trailing newline is exact; stdin reads empty'

# option update, then option get: the write changes autoloaded options, so the worker restarts
# right after it, and the next call is served warm by the new worker with the new value.
before=$(boots)
warm option update blogname Updated
[ "$warm_status" = 0 ] && [ "$(cat "$TMP/warm.out")" = "Success: Updated 'blogname' option." ] || fail 'option update'
wait_boots $((before + 1))
warm_read option get blogname
[ "$(cat "$TMP/warm.out")" = Updated ] || fail 'option get after update did not read the new value'
step 'option update restarts the worker at once; the next option get is warm and reads the new value'

# Every chat message schedules an event, so that must not restart the worker.
before=$(boots)
warm eval 'wp_schedule_single_event( time() + 3600, "wpc_later" );'
warm eval 'echo wp_next_scheduled( "wpc_later" ) ? "scheduled" : "missing";'
[ "$(cat "$TMP/warm.out")" = scheduled ] || fail 'the scheduled event was not read back'
[ "$(boots)" = "$before" ] || fail 'scheduling an event restarted the worker'
step 'scheduling an event keeps the worker'

# plugin activate, then that plugin's command: a fingerprint restart.
before=$(boots)
warm plugin activate wpc-hello
[ "$warm_status" = 0 ] || fail 'plugin activate'
wait_boots $((before + 1))
warm_read wpc-hello
[ "$(cat "$TMP/warm.out")" = 'hello v1' ] || fail 'the activated plugin command did not run'
step 'plugin activate restarts the worker at once; its command is then warm'

# An edited plugin file restarts the worker.
before=$(boots)
write_plugin v2
warm wpc-hello
cold wpc-hello
same wpc-hello
[ "$(cat "$TMP/warm.out")" = 'hello v2' ] || fail 'the edited plugin was not reloaded'
wait_boots $((before + 2))
warm_read wpc-hello
step 'an edited plugin file restarts the worker'

# A call made while another is running waits for the worker and is served warm in turn.
slow_call() {
  rm -f "$TMP/slow.started"
  "$WP_CONTROL" eval "touch( '$TMP/slow.started' ); sleep( $1 ); echo 'slow';" < /dev/null > "$TMP/slow.out" 2>&1 &
  slow=$!
  for _ in $(seq 100); do [ -f "$TMP/slow.started" ] && break; sleep 0.1; done
  [ -f "$TMP/slow.started" ] || fail 'the slow call never started'
}
before=$(boots)
slow_call 2
WP_CONTROL_WORKER_QUEUE_WAIT=10 warm option get blogname
cold option get blogname
same option get blogname
wait "$slow" || fail 'the slow call failed'
[ "$(cat "$TMP/slow.out")" = slow ] || fail 'the slow call output changed'
[ "$(boots)" = "$before" ] || fail 'the waiting call or the slow call booted WordPress'
step 'a call made while another runs waits and is served warm'

# Several waiting calls are served in order, all warm.
before=$(boots)
slow_call 1
for n in 1 2 3; do
  WP_CONTROL_WORKER_QUEUE_WAIT=10 "$WP_CONTROL" eval "echo $n;" < /dev/null > "$TMP/queued.$n" 2>&1 &
done
wait
for n in 1 2 3; do [ "$(cat "$TMP/queued.$n")" = "$n" ] || fail "queued call $n printed $(cat "$TMP/queued.$n")"; done
[ "$(boots)" = "$before" ] || fail 'queued calls booted WordPress'
step 'several waiting calls are all served warm'

# A call that waits longer than WP_CONTROL_WORKER_QUEUE_WAIT runs cold, exactly once.
before=$(boots)
: > "$TMP/once"
slow_call 3
WP_CONTROL_WORKER_QUEUE_WAIT=0.3 warm eval "file_put_contents( '$TMP/once', 'x', FILE_APPEND ); echo 'ran';"
[ "$warm_status" = 0 ] && [ "$(cat "$TMP/warm.out")" = ran ] || fail 'the impatient call did not run'
[ "$(boots)" = $((before + 1)) ] || fail 'the impatient call did not run cold'
wait "$slow" || fail 'the slow call failed'
sleep 0.5
[ "$(cat "$TMP/once")" = x ] || fail "the impatient call ran $(wc -c < "$TMP/once") times"
warm_read option get blogname
step 'a call that waits past WP_CONTROL_WORKER_QUEUE_WAIT runs cold, exactly once'

# A killed client cancels its request: the command's process is killed and the worker retires.
before=$(boots)
"$WP_CONTROL" eval "file_put_contents( '$TMP/child.pid', getmypid() ); sleep( 60 );" < /dev/null > /dev/null 2>&1 &
client=$!
for _ in $(seq 100); do [ -s "$TMP/child.pid" ] && break; sleep 0.1; done
[ -s "$TMP/child.pid" ] || fail 'the long call never started'
kill -9 "$client"
wait "$client" 2>/dev/null || true
child=$(cat "$TMP/child.pid")
for _ in $(seq 100); do kill -0 "$child" 2>/dev/null || break; sleep 0.1; done
! kill -0 "$child" 2>/dev/null || fail 'the cancelled command is still running'
wait_boots $((before + 1))
warm_read option get blogname
step 'a killed client cancels its command and retires the worker'

# A command that dies by a signal exits like cold wp and retires the worker.
before=$(boots)
warm eval 'posix_kill( getmypid(), SIGTERM ); sleep( 5 );'
cold eval 'posix_kill( getmypid(), SIGTERM ); sleep( 5 );'
# (bash reports the signal on stderr naming each command, so stderr is not compared here.)
cmp -s "$TMP/warm.out" "$TMP/cold.out" || fail 'signalled command stdout differs from cold wp'
[ "$warm_status" = 143 ] && [ "$cold_status" = 143 ] || fail "signalled command exited $warm_status, cold $cold_status"
wait_boots $((before + 1))
warm_read option get blogname
step 'a command killed by a signal exits the same way and retires the worker'

# stdin piped in, a global flag after the command, or WP_CONTROL_WORKER=0: the call goes cold.
before=$(boots)
[ "$(echo piped | "$WP_CONTROL" option get blogname 2>&1)" = Updated ] || fail 'piped call output'
[ "$(boots)" = $((before + 1)) ] || fail 'a call with stdin piped in did not run cold'
[ "$("$WP_CONTROL" option get blogname --skip-plugins < /dev/null 2>&1)" = Updated ] || fail 'global flag call output'
[ "$(boots)" = $((before + 2)) ] || fail 'a call with a global flag after the command did not run cold'
[ "$("$WP_CONTROL" --debug option get blogname < /dev/null 2>/dev/null)" = Updated ] || fail 'non-boot flag call output'
[ "$(boots)" = $((before + 3)) ] || fail 'a call with a leading non-boot flag did not run cold'
[ "$(WP_CONTROL_WORKER=0 "$WP_CONTROL" option get blogname < /dev/null 2>&1)" = Updated ] || fail 'opted-out call output'
[ "$(boots)" = $((before + 4)) ] || fail 'WP_CONTROL_WORKER=0 did not run cold'
warm_read option get blogname
step 'stdin piped in, a global flag after the command, a non-boot flag, or WP_CONTROL_WORKER=0 runs cold'

# Leading boot flags select a worker booted with them: the first call runs cold and starts it,
# later calls are warm and match cold wp given the same flags.
before=$(boots)
warm --user=editor2 eval 'echo wp_get_current_user()->user_login;'
[ "$(cat "$TMP/warm.out")" = editor2 ] || fail "--user=editor2 ran as $(cat "$TMP/warm.out")"
wait_boots $((before + 2))
warm_read --user=editor2 eval 'echo wp_get_current_user()->user_login, " ", current_user_can( "manage_options" ) ? "admin" : "not-admin";'
[ "$(cat "$TMP/warm.out")" = 'editor2 not-admin' ] || fail "--user=editor2 warm output: $(cat "$TMP/warm.out")"
warm_read --user=editor2 option get blogname
warm_read --user=editor2 post get 999999
warm_read option get blogname
[ "$(boots)" = $((before + 2)) ] || fail 'the default worker was rebooted by a --user call'
step 'a leading --user is served warm by its own worker, matching cold wp byte for byte'

before=$(boots)
warm --skip-plugins --skip-themes option get blogname
wait_boots $((before + 2))
warm_read --skip-plugins --skip-themes plugin list --field=name --status=active
warm_read --skip-plugins --skip-themes option get blogname
step 'leading --skip-plugins/--skip-themes are served warm by their own worker'

# --batch is served warm: one forked child runs every command, with output identical to a cold batch.
batch_pair() {
  set +e
  printf '%s\n' "$@" | "$WP_CONTROL" --batch > "$TMP/warm.out" 2> "$TMP/warm.err"; warm_status=$?
  printf '%s\n' "$@" | WP_CONTROL_WORKER=0 "$WP_CONTROL" --batch > "$TMP/cold.out" 2> "$TMP/cold.err"; cold_status=$?
  set -e
}
"$WP_CONTROL" option get blogname < /dev/null > /dev/null
before=$(boots)
batch_pair 'option get blogname' 'post list --post_type=page --format=count' 'eval "echo \"q\";"'
[ "$(boots)" = $((before + 1)) ] || fail "a warm batch booted WordPress ($(boots) boots; the cold reference is one)"
same 'warm batch'
[ "$warm_status" = 0 ] && grep -Fxq '== wp option get blogname (exit 0)' "$TMP/warm.out" || fail 'warm batch output'
before=$(boots)
batch_pair 'post get 999999' 'option get blogname'
[ "$(boots)" = $((before + 1)) ] || fail 'a warm batch with a failing command booted WordPress'
same 'warm batch with a failing command'
[ "$warm_status" = 1 ] || fail "warm batch with a failing command exited $warm_status"
step '--batch is served warm with output identical to a cold batch'

# Cold against warm `option get` timing.
elapsed_ms() {
  local start end
  start=$(date +%s%N)
  for _ in 1 2 3 4 5; do "$@" > /dev/null 2>&1; done
  end=$(date +%s%N)
  echo $(( (end - start) / 5000000 ))
}
cold_ms=$(WP_CONTROL_WORKER=0 elapsed_ms "$WP_CONTROL" option get blogname < /dev/null)
warm_ms=$(elapsed_ms "$WP_CONTROL" option get blogname < /dev/null)
echo "time option get blogname: cold ${cold_ms} ms, warm ${warm_ms} ms (mean of 5)"

# A transport that merges stderr into stdout (as some managed hosts' `wp` does) is served warm too,
# with the merged output identical to cold wp's.
cat > "$TMP/bin/wp-merged" <<SH
#!/bin/bash
exec "$TMP/bin/php" "$WP_CLI_PHAR" "\$@" 2>&1
SH
chmod +x "$TMP/bin/wp-merged"
merged() { set +e; WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/wp-merged\"]" "$WP_CONTROL" "$@" < /dev/null > "$TMP/warm.out" 2> "$TMP/warm.err"; warm_status=$?; set -e; }
cold_merged() { set +e; wp --user=agent "$@" < /dev/null > "$TMP/cold.out" 2>&1; cold_status=$?; : > "$TMP/cold.err"; set -e; }
before=$(boots)
merged option get blogname
wait_boots $((before + 2))
for args in "option get blogname" "option get nonexistent_option" "eval echo('out');fwrite(STDERR,'err');exit(2);"; do
  # shellcheck disable=SC2086
  { [ "${args#eval }" != "$args" ] && set -- eval "${args#eval }" || set -- $args; }
  merged "$@"
  [ "$(boots)" = $((before + 2)) ] || fail "a merged-stream call booted WordPress: $*"
  cold_merged "$@"
  same "$@"
done
step 'a transport that merges stderr into stdout is served warm with identical output'

# A boot that prints anything is never served warm, and the worker is not rebooted per call.
before=$(boots)
mkdir -p "$SITE/wp-content/mu-plugins"
printf '<?php echo "boot noise\\n";\n' > "$SITE/wp-content/mu-plugins/noise.php"
warm option get blogname
cold option get blogname
same option get blogname
wait_boots $((before + 2))
for n in 3 4; do
  warm option get blogname
  cold option get blogname
  same option get blogname
  sleep 0.5
  [ "$(boots)" = $((before + n)) ] || fail "a noisy boot was served warm or rebooted the worker ($(boots) boots)"
done
step 'a site whose boot prints output always runs cold, without rebooting the worker'

# WP_CONTROL_WORKER_TRANSPORT_JSON boots the worker through its own transport; cold calls keep the
# control transport.
cat > "$TMP/bin/php-worker" <<SH
#!/bin/bash
echo worker >> "$TMP/worker-boots"
exec "$TMP/bin/php" "\$@"
SH
chmod +x "$TMP/bin/php-worker"
rm -f "$SITE/wp-content/mu-plugins/noise.php"
: > "$TMP/worker-boots"
export WP_CONTROL_WORKER_TRANSPORT_JSON="[\"$TMP/bin/php-worker\",\"$WP_CLI_PHAR\"]"
before=$(boots)
warm option get blogname
wait_boots $((before + 2))
[ "$(wc -l < "$TMP/worker-boots")" = 1 ] || fail "the worker did not boot through its own transport ($(wc -l < "$TMP/worker-boots") boots)"
warm_read option get blogname
[ "$(wc -l < "$TMP/worker-boots")" = 1 ] || fail 'a warm call booted through the worker transport'
unset WP_CONTROL_WORKER_TRANSPORT_JSON
step 'WP_CONTROL_WORKER_TRANSPORT_JSON boots the worker; the first, cold call keeps the control transport'

# Each call carries its own turn's conversation, warm, batched or through a transport that drops the
# environment, and a call outside a turn carries none, whichever call booted the worker.
cat > "$TMP/bin/php-no-env" <<SH
#!/bin/bash
exec env -u WP_AGENT_SESSION_ID "$TMP/bin/php" "\$@"
SH
chmod +x "$TMP/bin/php-no-env"
session_of() { "$WP_CONTROL" "$@" < /dev/null; }
printf '%s\n' "eval 'echo getenv( \"WP_AGENT_SESSION_ID\" );'" > "$TMP/session-batch"
for transport in php php-no-env; do
  export WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/$transport\",\"$WP_CLI_PHAR\"]"
  for worker in 0 1; do
    for session in conv-a conv:b.2 ''; do
      got="$(WP_CONTROL_WORKER=$worker WP_AGENT_SESSION_ID=$session session_of eval 'echo getenv( "WP_AGENT_SESSION_ID" );')"
      [ "$got" = "$session" ] || fail "$transport, worker $worker: expected session '$session', got '$got'"
    done
    got="$(WP_CONTROL_WORKER=$worker WP_AGENT_SESSION_ID=conv-c "$WP_CONTROL" --batch < "$TMP/session-batch" | tail -1)"
    [ "$got" = conv-c ] || fail "$transport, worker $worker: the batch lost its session: $got"
  done
done
export WP_CONTROL_TRANSPORT_JSON="[\"$TMP/bin/php\",\"$WP_CLI_PHAR\"]"
[ -z "$(WP_CONTROL_WORKER=0 WP_AGENT_SESSION_ID="x');exit;" session_of eval 'echo getenv( "NONE" ), "";')" ] || fail 'a malformed session ID was sent'
step "a turn's conversation reaches each command it runs"

# Roadie's site calls, with the files its bridge installs.
mkdir "$TMP/roadie-plugins"
cp "$SCRIPT_DIR/scripts/wp-control-transport.py" "$SCRIPT_DIR/bridges/roadie/roadie-plugins/wordpress-ability.mjs" "$TMP/roadie-plugins/"
before=$(boots)
roadie_eval() {
  SITE="$SITE" PHP_CODE="$1" node --input-type=module - "$TMP/roadie-plugins/wordpress-ability.mjs" <<'JS'
const { runWpEval } = await import(process.argv[2])
const binding = { transport: JSON.parse(process.env.WP_CONTROL_TRANSPORT_JSON), sitePath: process.env.SITE }
console.log(await runWpEval(binding, process.env.PHP_CODE).catch((error) => error.message))
JS
}
[ "$(roadie_eval 'echo 1;')" = 1 ] || fail "Roadie's first call"
wait_boots $((before + 2))
[ "$(roadie_eval 'echo 2;')" = 2 ] || fail "Roadie's second call"
roadie_eval 'fwrite( STDERR, "refused" ); exit( 1 );' | grep -Fq 'exit 1: refused' || fail "Roadie's failing call lost its reason"
[ "$(boots)" = $((before + 2)) ] || fail "Roadie's later calls booted WordPress"
step "Roadie's site calls are served warm after the first"

echo 'PASS: wp-control serves plain calls from a warm WordPress worker'
