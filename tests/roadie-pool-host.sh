#!/bin/bash
# tests/roadie-pool-host.sh — the Roadie credential pool host role (#1007).
#
# A pool-only host runs `roadie credentials serve` at the pinned Roadie. This
# drives the real entrypoints against a fixture HOME (so the default layout is
# the Lab layout: ~/.config/systemd/user/roadie-pool.service,
# ~/.local/lib/roadie-pool, ~/.local/share/roadie-pool):
#
#   setup → verify → pin bump → verify fails → upgrade → verify
#
# and adopts a hand-installed pool host (hand-written unit on an old Roadie,
# populated data dir) in place without touching its data.
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
LISTENER_PID=""
trap '[ -z "$LISTENER_PID" ] || kill "$LISTENER_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

FAIL=0
PASS=0
check() {
  if [ "$1" -eq 0 ]; then echo "  ok   $2"; PASS=$((PASS + 1)); else echo "  FAIL $2"; FAIL=$((FAIL + 1)); fi
}

# On a checkout without the role, setup.sh would ignore --roadie-pool-host and
# run a full WordPress install; stop before driving it.
if [ ! -f "$SCRIPT_DIR/lib/roadie-pool-host.sh" ]; then
  echo "FAIL: lib/roadie-pool-host.sh is missing (no credential pool host role)"
  exit 1
fi

# A private copy of the checkout, so the test can bump the Roadie pin.
REPO="$TMP/repo"
mkdir -p "$REPO"
(cd "$SCRIPT_DIR" && tar --exclude=./.git -cf - .) | tar -xf - -C "$REPO"
PIN="$(tr -d '[:space:]' < "$REPO/bridges/roadie/roadie-version")"
NEXT_PIN="${PIN%.*}.$(( ${PIN##*.} + 1 ))"
url_for() { printf 'https://github.com/Extra-Chill/roadie/releases/download/v%s/extrachill-roadie-%s.tgz\n' "$1" "$1"; }

# Fake npm installs the version named by the release tarball.
# Fake systemctl records argv; `restart` marks the unit active.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/npm" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$NPM_LOG"
prefix="" version=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) prefix="$2"; shift ;;
    *.tgz) version="${1##*/extrachill-roadie-}"; version="${version%.tgz}" ;;
  esac
  shift
done
[ -n "$prefix" ] || exit 0
mkdir -p "$prefix/lib/node_modules/@extrachill/roadie/dist/agent-backend/pi" "$prefix/bin"
touch "$prefix/lib/node_modules/@extrachill/roadie/dist/agent-backend/pi/roadie-extension.js"
printf '{"version":"%s"}\n' "$version" > "$prefix/lib/node_modules/@extrachill/roadie/package.json"
printf '#!/bin/sh\nexit 0\n' > "$prefix/bin/roadie"
chmod 0755 "$prefix/bin/roadie"
SH
cat > "$TMP/bin/systemctl" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
args=("$@")
[ "${args[0]}" = --user ] && args=("${args[@]:1}")
case "${args[0]}" in
  is-active) [ -f "$SYSTEMCTL_ACTIVE" ] ;;
  restart) touch "$SYSTEMCTL_ACTIVE" ;;
  *) exit 0 ;;
esac
SH
printf '#!/bin/sh\necho yes\n' > "$TMP/bin/loginctl"
chmod +x "$TMP/bin/npm" "$TMP/bin/systemctl" "$TMP/bin/loginctl"
export ROADIE_POOL_PLATFORM=Linux PATH="$TMP/bin:$PATH" NPM_LOG="$TMP/npm.log" SYSTEMCTL_LOG="$TMP/systemctl.log"
export SYSTEMCTL_ACTIVE="$TMP/active" WP_CODING_AGENTS_TEST_EUID=1000
unset XDG_CONFIG_HOME ROADIE_DATA_DIR ROADIE_SYSTEM_PREFIX

# Something listening, standing in for `credentials serve`.
PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
python3 -c 'import socket,sys,time
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(16)
while True:
    c,_=s.accept(); c.close()' "$PORT" &
LISTENER_PID=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && break
  sleep 0.2
done

pool() { HOME="$CASE_HOME" bash "$REPO/$1.sh" --roadie-pool-host "${@:2}" > "$TMP/out.log" 2>&1; }
reset_logs() { : > "$NPM_LOG"; : > "$SYSTEMCTL_LOG"; }

# ---------------------------------------------------------------------------
echo "==> fresh pool host: setup installs the pin and renders the user unit"
CASE_HOME="$TMP/fresh-home"; mkdir -p "$CASE_HOME"
UNIT="$CASE_HOME/.config/systemd/user/roadie-pool.service"
PREFIX="$CASE_HOME/.local/lib/roadie-pool"
DATA="$CASE_HOME/.local/share/roadie-pool"
reset_logs; rm -f "$SYSTEMCTL_ACTIVE"
pool setup --roadie-pool-listen "127.0.0.1:$PORT"; rc=$?
[ "$rc" -eq 0 ] || cat "$TMP/out.log"
check "$rc" "setup --roadie-pool-host exits 0"
grep -F "install -g --prefix $PREFIX/.releases/$PIN." "$NPM_LOG" | grep -Fq " $(url_for "$PIN")"; check $? "pinned tarball staged in the user-owned prefix"
grep -qxF "ExecStart=$PREFIX/bin/roadie credentials serve --host 127.0.0.1 --port $PORT" "$UNIT"; check $? "unit runs credentials serve on the listen address"
grep -qxF "Environment=ROADIE_DATA_DIR=$DATA" "$UNIT"; check $? "unit sets ROADIE_DATA_DIR to ~/.local/share/roadie-pool"
grep -q "^Environment=PATH=$PREFIX/bin:" "$UNIT"; check $? "unit PATH leads with the pool prefix"
grep -qxF "Restart=always" "$UNIT" && grep -qxF "WantedBy=default.target" "$UNIT"; check $? "user unit restarts always and is wanted by default.target"
! grep -q '^User=' "$UNIT"; check $? "a user unit has no User="
[ "$(stat -c %a "$DATA" 2>/dev/null || stat -f %Lp "$DATA")" = 700 ]; check $? "new data dir is 0700"
grep -qxF -- "--user daemon-reload" "$SYSTEMCTL_LOG" && grep -qxF -- "--user enable roadie-pool.service" "$SYSTEMCTL_LOG"; check $? "user manager reloaded and unit enabled"
grep -qxF -- "--user restart roadie-pool.service" "$SYSTEMCTL_LOG"; check $? "service (re)started"
pool verify; check $? "verify passes: pin installed, active, listening"

echo "==> missing listen address on a fresh host is refused"
CASE_HOME="$TMP/nolisten-home"; mkdir -p "$CASE_HOME"
pool setup; rc=$?
[ "$rc" -ne 0 ] && grep -qF -- "--roadie-pool-listen" "$TMP/out.log"; check $? "setup without --roadie-pool-listen fails naming the flag"
[ ! -e "$CASE_HOME/.config/systemd/user/roadie-pool.service" ]; check $? "no unit written"
CASE_HOME="$TMP/fresh-home"

echo "==> upgrade at the pin with nothing changed is a no-op"
reset_logs
pool upgrade; check $? "upgrade exits 0"
[ ! -s "$NPM_LOG" ]; check $? "no npm call at the pin"
! grep -q restart "$SYSTEMCTL_LOG"; check $? "no restart"
[ -z "$(ls "$UNIT".backup.* 2>/dev/null)" ]; check $? "unchanged unit is not rewritten"

echo "==> pin bump: verify reports drift, upgrade re-provisions and restarts"
printf '%s\n' "$NEXT_PIN" > "$REPO/bridges/roadie/roadie-version"
pool verify; rc=$?
[ "$rc" -ne 0 ] && grep -qF "installed Roadie $PIN" "$TMP/out.log" && grep -qF "pin is $NEXT_PIN" "$TMP/out.log"; check $? "verify fails naming installed $PIN and pin $NEXT_PIN"
reset_logs
pool upgrade; rc=$?
[ "$rc" -eq 0 ] || cat "$TMP/out.log"
check "$rc" "upgrade --roadie-pool-host exits 0"
grep -F "install -g --prefix $PREFIX/.releases/$NEXT_PIN." "$NPM_LOG" | grep -Fq " $(url_for "$NEXT_PIN")"; check $? "new pin installed into the same prefix"
grep -qxF -- "--user restart roadie-pool.service" "$SYSTEMCTL_LOG"; check $? "service restarted onto the new pin"
grep -qxF "ExecStart=$PREFIX/bin/roadie credentials serve --host 127.0.0.1 --port $PORT" "$UNIT"; check $? "listen address kept from the unit"
pool verify; check $? "verify passes on the new pin"
has_release() { compgen -G "$PREFIX/.releases/$1.*" >/dev/null; }
has_release "$PIN" && has_release "$NEXT_PIN"; check $? "the previous release is kept as a rollback"
THIRD_PIN="${PIN%.*}.$(( ${PIN##*.} + 2 ))"
printf '%s\n' "$THIRD_PIN" > "$REPO/bridges/roadie/roadie-version"
pool upgrade; check $? "a second pin bump upgrades"
! has_release "$PIN" && has_release "$NEXT_PIN" && has_release "$THIRD_PIN"; check $? "older releases are pruned once the restarted pool is listening"

echo "==> verify fails when the service is down"
rm -f "$SYSTEMCTL_ACTIVE"
pool verify; rc=$?
[ "$rc" -ne 0 ] && grep -qF "roadie-pool.service is not active" "$TMP/out.log"; check $? "inactive service fails verify"
touch "$SYSTEMCTL_ACTIVE"
printf '%s\n' "$PIN" > "$REPO/bridges/roadie/roadie-version"

# ---------------------------------------------------------------------------
echo "==> adopt a hand-installed pool host (Lab layout) in place"
CASE_HOME="$TMP/lab-home"
UNIT="$CASE_HOME/.config/systemd/user/roadie-pool.service"
PREFIX="$CASE_HOME/.local/lib/roadie-pool"
DATA="$CASE_HOME/.local/share/roadie-pool"
mkdir -p "$(dirname "$UNIT")" "$PREFIX/lib/node_modules/@extrachill/roadie" "$PREFIX/bin" "$DATA/credentials/shared"
printf '{"version":"0.84.15"}\n' > "$PREFIX/lib/node_modules/@extrachill/roadie/package.json"
printf '#!/bin/sh\nexit 0\n' > "$PREFIX/bin/roadie"; chmod 0755 "$PREFIX/bin/roadie"
printf '{"accounts":[{"id":"chubes-max","refresh":"r1"}]}\n' > "$DATA/credentials/shared/accounts.json"
printf '{"rotations":{"anthropic-claude-opus":["chubes-max"]}}\n' > "$DATA/credentials/shared/rotations.json"
printf '{"clients":[{"name":"mac-bot","hash":"abc"}]}\n' > "$DATA/credentials/clients.json"
chmod 0750 "$DATA"
cat > "$UNIT" <<'UNIT'
[Unit]
Description=Roadie credential pool (hand-installed)
After=network-online.target

[Service]
Environment=ROADIE_DATA_DIR=%h/.local/share/roadie-pool
Environment=PATH=%h/.local/lib/roadie-pool/bin:/usr/bin:/bin
Environment=NODE_OPTIONS=--max-old-space-size=512
ExecStart=%h/.local/lib/roadie-pool/bin/roadie credentials serve --host 100.101.19.112 --port 47120
Restart=always

[Install]
WantedBy=default.target
UNIT
data_digest() { (cd "$DATA" && find . -print0 | sort -z | xargs -0 stat -c '%n %a %s %Y' 2>/dev/null; find . -type f -print0 | sort -z | xargs -0 cat) | cksum; }
BEFORE="$(data_digest)"
reset_logs; touch "$SYSTEMCTL_ACTIVE"
pool upgrade; rc=$?
[ "$rc" -eq 0 ] || cat "$TMP/out.log"
check "$rc" "upgrade --roadie-pool-host adopts with no other flags"
grep -F "install -g --prefix $PREFIX/.releases/$PIN." "$NPM_LOG" | grep -Fq " $(url_for "$PIN")"; check $? "0.84.15 re-provisioned to the pin in the existing prefix"
grep -qxF "ExecStart=$PREFIX/bin/roadie credentials serve --host 100.101.19.112 --port 47120" "$UNIT"; check $? "listen 100.101.19.112:47120 adopted"
grep -qxF "Environment=ROADIE_DATA_DIR=$DATA" "$UNIT"; check $? "data dir adopted (%h expanded)"
grep -qxF "Environment=NODE_OPTIONS=--max-old-space-size=512" "$UNIT"; check $? "operator environment carried over"
[ "$(grep -c '^Environment=PATH=' "$UNIT")" -eq 1 ]; check $? "PATH rendered once"
[ -n "$(ls "$UNIT".backup.* 2>/dev/null)" ]; check $? "hand-written unit backed up"
grep -qxF -- "--user restart roadie-pool.service" "$SYSTEMCTL_LOG"; check $? "adopted service restarted on the pin"
[ "$(data_digest)" = "$BEFORE" ]; check $? "data dir untouched (accounts, rotations, clients, modes)"
HOME="$CASE_HOME" bash "$REPO/verify.sh" --roadie-pool-host > "$TMP/out.log" 2>&1
grep -qF "ok    installed Roadie $PIN in $PREFIX matches the pin" "$TMP/out.log"; check $? "verify: adopted host is on the pin"
grep -qF "ok    roadie-pool.service is active" "$TMP/out.log"; check $? "verify: adopted service active"
grep -qF "100.101.19.112:47120" "$TMP/out.log"; check $? "verify probes the adopted listen address"
reset_logs
pool upgrade; check $? "second upgrade exits 0"
[ ! -s "$NPM_LOG" ] && ! grep -q restart "$SYSTEMCTL_LOG"; check $? "adopted host converges: second upgrade is a no-op"

# ---------------------------------------------------------------------------
echo "==> system scope renders User= and multi-user.target"
CASE_HOME="$TMP/system-home"; mkdir -p "$CASE_HOME"
export SYSTEMD_UNIT_DIR="$TMP/system-units"
mkdir -p "$SYSTEMD_UNIT_DIR"
reset_logs
WP_CODING_AGENTS_TEST_EUID=0 pool setup --roadie-pool-scope system --roadie-pool-user "$(id -un)" \
  --roadie-pool-prefix "$TMP/sys-prefix" --roadie-pool-data-dir "$TMP/sys-data" --roadie-pool-listen 127.0.0.1:47120; rc=$?
[ "$rc" -eq 0 ] || cat "$TMP/out.log"
check "$rc" "system-scope setup exits 0"
grep -qxF "User=$(id -un)" "$SYSTEMD_UNIT_DIR/roadie-pool.service" && grep -qxF "WantedBy=multi-user.target" "$SYSTEMD_UNIT_DIR/roadie-pool.service"; check $? "system unit has User= and multi-user.target"
grep -qxF "restart roadie-pool.service" "$SYSTEMCTL_LOG"; check $? "system manager (no --user) restarts it"
unset SYSTEMD_UNIT_DIR

echo "==> launchd plist renders credentials serve and round-trips through adoption"
(
  HOME="$TMP/mac-home"; mkdir -p "$HOME/Library/LaunchAgents"
  # shellcheck disable=SC1091
  source "$REPO/lib/roadie-pool-host.sh"
  _roadie_pool_init
  ROADIE_POOL_SCOPE=launchd ROADIE_POOL_LISTEN=100.101.19.112:47120
  roadie_pool_resolve
  roadie_pool_render > "$ROADIE_POOL_UNIT_FILE"
  _roadie_pool_init
  ROADIE_POOL_SCOPE=launchd
  roadie_pool_resolve
  grep -qF '<string>serve</string>' "$ROADIE_POOL_UNIT_FILE" && grep -qF '<key>KeepAlive</key>' "$ROADIE_POOL_UNIT_FILE" \
    && [ "$ROADIE_POOL_UNIT_FILE" = "$HOME/Library/LaunchAgents/com.wp.roadie-pool.plist" ] \
    && [ "$ROADIE_POOL_LISTEN" = 100.101.19.112:47120 ] \
    && [ "$ROADIE_POOL_PREFIX" = "$HOME/.local/lib/roadie-pool" ] \
    && [ "$ROADIE_POOL_DATA_DIR" = "$HOME/.local/share/roadie-pool" ]
); check $? "plist runs credentials serve, KeepAlive, and adopts back to the same layout"

echo
if [ "$FAIL" -gt 0 ]; then
  echo "FAIL: $FAIL assertion(s)"
  exit 1
fi
echo "PASS: tests/roadie-pool-host.sh ($PASS assertions)"
