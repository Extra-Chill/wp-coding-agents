#!/bin/bash
# tests/self-upgrade.sh — the agent can upgrade its own install, and only that.
#
# Installer: the root-owned command, its config, and a sudoers grant limited to
# `start`, `start --wait` and `status` are installed only on a managed VPS with a non-root
# service user and a locked-down checkout. Wrapper: rejects every argument
# shape it does not own, and refuses to run privileged steps without root.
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
source "$SCRIPT_DIR/lib/self-upgrade.sh"

log() { :; }
warn() { printf '%s\n' "$*" >> "$TMP/warn.log"; }
chown() { :; }            # the test is not root; ownership is stubbed below
DRY_RUN=false
LOCAL_MODE=false
EXTERNAL_WORDPRESS=false
SERVICE_USER=pi
SITE_PATH=/var/www/site
GRANTS_SUDOERS_DIR="$TMP/sudoers.d"
SELF_UPGRADE_BIN="$TMP/sbin/wp-coding-agents-upgrade"
SELF_UPGRADE_CONFIG="$TMP/etc/self-upgrade.conf"
export WP_CODING_AGENTS_TEST_EUID=0
OWNER=root
file_owner() { printf '%s\n' "$OWNER"; }
file_mode() { printf '755\n'; }
mkdir -p "$TMP/checkout/.git"
SCRIPT_DIR_REAL="$SCRIPT_DIR"
reset() { rm -rf "$TMP/sbin" "$TMP/etc" "$TMP/sudoers.d" "$TMP/warn.log"; }

run_apply() { ( SCRIPT_DIR="$1"; self_upgrade_apply ); }

echo "==> installs on a managed VPS with a locked checkout"
# The installer reads the wrapper from SCRIPT_DIR/scripts, so point at the repo
# but stub the lock check's ownership view (the repo is not root-owned here).
run_apply "$SCRIPT_DIR_REAL"
cmp -s "$SCRIPT_DIR_REAL/scripts/wp-coding-agents-upgrade" "$SELF_UPGRADE_BIN"; check $? "wrapper installed verbatim"
[ "$(stat -c %a "$SELF_UPGRADE_BIN" 2>/dev/null || stat -f %Lp "$SELF_UPGRADE_BIN")" = 755 ]; check $? "wrapper is 0755"
[ "$(cat "$SELF_UPGRADE_CONFIG")" = "$(printf 'CHECKOUT=%s\nSITE_PATH=/var/www/site\nTRUST_REF=main' "$SCRIPT_DIR_REAL")" ]; check $? "config names checkout, site, and trust ref main"
GRANT="$GRANTS_SUDOERS_DIR/wp-coding-agents-self-upgrade"
SCOPE="$SELF_UPGRADE_BIN start, $SELF_UPGRADE_BIN start --wait, $SELF_UPGRADE_BIN status"
[ "$(cat "$GRANT")" = "pi ALL=(root) NOPASSWD: $SCOPE" ]; check $? "grant allows exactly start, start --wait and status"
[ "$(stat -c %a "$GRANT" 2>/dev/null || stat -f %Lp "$GRANT")" = 440 ]; check $? "grant is 0440"
grep -q "apply\|\*" "$GRANT"; [ $? -ne 0 ]; check $? "grant has no wildcard and no apply"
if command -v visudo >/dev/null 2>&1; then
  visudo -cf "$GRANT" >/dev/null 2>&1; check $? "grant passes visudo"
fi

echo "==> extra local accounts"
( SELF_UPGRADE_USERS='root, root'; run_apply "$SCRIPT_DIR_REAL" )
[ "$(wc -l < "$GRANT" | tr -d ' ')" = 2 ]; check $? "one extra line despite duplicate accounts"
grep -Fxq "root ALL=(root) NOPASSWD: $SCOPE" "$GRANT"; check $? "extra account has exactly the service scope, including start --wait"
if command -v visudo >/dev/null 2>&1; then
  visudo -cf "$GRANT" >/dev/null 2>&1; check $? "multi-user grant passes visudo"
fi
for bad in no_such_wca_user_871 'root ALL' 'root;id' '%root' '*' 'ROOT' 'root:root'; do
  before="$(cat "$GRANT")"
  ( SELF_UPGRADE_USERS="$bad"; run_apply "$SCRIPT_DIR_REAL" ); rc=$?
  [ "$rc" -ne 0 ] && [ "$(cat "$GRANT")" = "$before" ]; check $? "invalid account '$bad' rejected without changing policy"
done
run_apply "$SCRIPT_DIR_REAL"
[ "$(wc -l < "$GRANT" | tr -d ' ')" = 1 ]; check $? "removing opt-in replaces policy with service-only grant"
( grant_validate() { return 1; }; SELF_UPGRADE_USERS=root; run_apply "$SCRIPT_DIR_REAL" )
[ "$(wc -l < "$GRANT" | tr -d ' ')" = 1 ]; check $? "shared validation refusal preserves previous policy"
( SELF_UPGRADE_USERS=root; SCRIPT_DIR="$SCRIPT_DIR_REAL"; self_upgrade_apply; [ "$(grant_declared_content "$SELF_UPGRADE_GRANT")" = "$(cat "$GRANT")" ] ); check $? "installed extra-user policy equals declaration"

echo "==> refuses when the checkout is not locked down"
reset; OWNER=pi
run_apply "$SCRIPT_DIR_REAL"
[ ! -e "$SELF_UPGRADE_BIN" ] && [ ! -e "$GRANTS_SUDOERS_DIR" ]; check $? "nothing installed for an agent-writable checkout"
grep -q "root-owned git checkout" "$TMP/warn.log"; check $? "operator told why"
OWNER=root

echo "==> scope"
reset; ( LOCAL_MODE=true; run_apply "$SCRIPT_DIR_REAL" ); [ ! -e "$SELF_UPGRADE_BIN" ]; check $? "local installs: nothing"
reset; ( SERVICE_USER=root; run_apply "$SCRIPT_DIR_REAL" ); [ ! -e "$SELF_UPGRADE_BIN" ]; check $? "root service user: no grant needed"
reset; ( EXTERNAL_WORDPRESS=true; run_apply "$SCRIPT_DIR_REAL" ); [ ! -e "$SELF_UPGRADE_BIN" ]; check $? "external WordPress: nothing"
reset; ( WP_CODING_AGENTS_TEST_EUID=1000; run_apply "$SCRIPT_DIR_REAL" ); [ ! -e "$SELF_UPGRADE_BIN" ]; check $? "non-root run: nothing"
reset; mkdir -p "$TMP/etc"; printf 'SITE_PATH=/var/www/other\n' > "$SELF_UPGRADE_CONFIG"
run_apply "$SCRIPT_DIR_REAL"
grep -q "other" "$SELF_UPGRADE_CONFIG" && [ ! -e "$SELF_UPGRADE_BIN" ]; check $? "a second site does not take over the first site's config"

echo "==> host config keys persist across upgrades (#799)"
reset
( HOST_CONFIG_REPO=ssh://git@example.invalid/host-config.git HOST_CONFIG_PATH=hosts/agent1.conf HOST_CONFIG_REF=main
  run_apply "$SCRIPT_DIR_REAL" )
grep -qx 'HOST_CONFIG_REPO=ssh://git@example.invalid/host-config.git' "$SELF_UPGRADE_CONFIG"; check $? "host config repo recorded"
grep -qx 'HOST_CONFIG_PATH=hosts/agent1.conf' "$SELF_UPGRADE_CONFIG"; check $? "host config path recorded"
grep -qx 'HOST_CONFIG_REF=main' "$SELF_UPGRADE_CONFIG"; check $? "host config ref recorded"
run_apply "$SCRIPT_DIR_REAL"   # a later upgrade without the flags
grep -qx 'HOST_CONFIG_REPO=ssh://git@example.invalid/host-config.git' "$SELF_UPGRADE_CONFIG" \
  && grep -qx 'HOST_CONFIG_PATH=hosts/agent1.conf' "$SELF_UPGRADE_CONFIG" \
  && grep -qx 'HOST_CONFIG_REF=main' "$SELF_UPGRADE_CONFIG"; check $? "host config keys preserved on a flagless upgrade"
grep -qx "SITE_PATH=/var/www/site" "$SELF_UPGRADE_CONFIG"; check $? "site path still recorded alongside host config"
GRANT="$GRANTS_SUDOERS_DIR/wp-coding-agents-self-upgrade"
[ "$(cat "$GRANT")" = "pi ALL=(root) NOPASSWD: $SCOPE" ]; check $? "grant is unchanged by host config (still exactly start, start --wait and status)"
reset
run_apply "$SCRIPT_DIR_REAL"
[ "$(cat "$SELF_UPGRADE_CONFIG")" = "$(printf 'CHECKOUT=%s\nSITE_PATH=/var/www/site\nTRUST_REF=main' "$SCRIPT_DIR_REAL")" ]; check $? "no host config keys appear without the flags"

echo "==> start --wait bound is root-owned config only"
reset; mkdir -p "$TMP/etc"; printf 'SITE_PATH=/var/www/site\nWAIT_MINUTES=90\n' > "$SELF_UPGRADE_CONFIG"
run_apply "$SCRIPT_DIR_REAL"
grep -qx 'WAIT_MINUTES=90' "$SELF_UPGRADE_CONFIG"; check $? "an operator-set WAIT_MINUTES survives setup re-rendering the config"
reset

echo "==> wrapper argument and privilege surface"
W="$SCRIPT_DIR_REAL/scripts/wp-coding-agents-upgrade"
bash -n "$W"; check $? "wrapper parses"
for args in "" "frobnicate" "start now" "start --wait now" "start --nowait" "start now --wait" "status --all" "status --wait" "apply x"; do
  # shellcheck disable=SC2086
  bash "$W" $args >/dev/null 2>&1; [ $? -eq 2 ]; check $? "rejects '${args}'"
done
if [ "$(id -u)" -ne 0 ]; then
  bash "$W" start 2>&1 | grep -q "must run as root"; check $? "start refuses without root"
  bash "$W" start --wait 2>&1 | grep -q "must run as root"; check $? "start --wait refuses without root"
  bash "$W" apply 2>&1 | grep -q "must run as root"; check $? "apply refuses without root"
  bash "$W" status | head -1 | grep -qx "idle\|running"; check $? "status works unprivileged"
fi
grep -q 'grep -q "/$UNIT.service\\$" /proc/self/cgroup' "$W"; check $? "apply only runs inside its own transient unit"
grep -q 'checkout --quiet --force --detach "origin/$TRUST_REF"' "$W"; check $? "runs only the fetched trust ref"

echo "==> start --wait blocks until the unit finishes"
# Drive the wrapper's start/wait functions with systemd stubbed: systemd-run
# marks the unit active, each poll's sleep counts down, and the finished unit
# writes the outcome through the same status-line format as record.
WT="$TMP/wait"
wait_run() {  # $1: outcome written when the unit ends ("" = none); $2: already running
  rm -rf "$WT"; mkdir -p "$WT"
  printf '2020-01-01T00:00:00Z exit=0 commit=old\n' > "$WT/state"
  [ -z "${2:-}" ] || : > "$WT/active"
  (
    set -Eeuo pipefail
    for fn in start_unit cmd_start last_status wait_fail cmd_start_wait; do
      eval "$(sed -n "/^$fn() {/,/^}/p" "$W")"
    done
    UNIT=wp-coding-agents-upgrade PROGRAM=wp-coding-agents-upgrade SELF=/usr/local/sbin/wp-coding-agents-upgrade
    STATE="$WT/state" WAIT_POLL_SECONDS=0 WAIT_JOURNAL_LINES=40 OUTCOME="$1"
    id() { printf '0\n'; }
    load_config() { WAIT_MINUTES="${WAIT_MINUTES_STUB:-40}"; }
    log() { printf '%s\n' "$*" >&2; }
    die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }
    systemctl() {
      case "$1" in
        is-active) [ -e "$WT/active" ] ;;
        *) return 0 ;;
      esac
    }
    systemd-run() { printf '%s\n' "$*" > "$WT/launched"; printf '%s\n' "${POLLS:-2}" > "$WT/active"; }
    sleep() {
      local n; n="$(cat "$WT/active")"
      if [ "$n" = forever ]; then return 0; fi
      if [ "$n" -le 1 ]; then
        rm -f "$WT/active"
        [ -z "$OUTCOME" ] || printf '2030-01-01T00:00:00Z %s\n' "$OUTCOME" > "$WT/state"
      else
        printf '%s\n' "$((n - 1))" > "$WT/active"
      fi
    }
    journalctl() { printf 'journal: upgrade.sh line\n'; }
    cmd_start_wait
  ) > "$WT/out" 2> "$WT/err"
}
wait_run 'exit=0 commit=abc1234'; rc=$?
[ "$rc" -eq 0 ]; check $? "--wait exits 0 when the upgrade succeeds"
grep -q -- '--unit=wp-coding-agents-upgrade .*--collect --quiet /usr/local/sbin/wp-coding-agents-upgrade apply' "$WT/launched"; check $? "--wait launches the same transient unit as start"
[ ! -e "$WT/active" ]; check $? "--wait returns only after the unit finished"
grep -qx 'last: 2030-01-01T00:00:00Z exit=0 commit=abc1234' "$WT/out"; check $? "--wait success prints the fresh status line"

wait_run 'exit=0 commit=abc1234' running; rc=$?
[ "$rc" -eq 75 ]; check $? "--wait exits 75 when an upgrade is already running"
[ ! -e "$WT/launched" ]; check $? "already running: nothing launched"

wait_run 'exit=1 commit=abc1234'; rc=$?
[ "$rc" -eq 1 ]; check $? "--wait exits 1 when the upgrade fails"
grep -qx 'last: 2030-01-01T00:00:00Z exit=1 commit=abc1234' "$WT/err"; check $? "failure puts the last status line on stderr"
grep -q 'journal: upgrade.sh line' "$WT/err"; check $? "failure puts the unit's journal tail on stderr"

wait_run 'exit=fetch-failed commit=unknown'; rc=$?
[ "$rc" -eq 1 ]; check $? "--wait exits 1 on a symbolic failure result"

wait_run ''; rc=$?
[ "$rc" -eq 1 ] && grep -q 'without recording a result' "$WT/err"; check $? "--wait exits 1 when the unit ends without a fresh result"

# Timeout: the unit never ends; the clock jumps past the bound after launch.
wait_timeout() {
  POLLS=forever WAIT_MINUTES_STUB=1
  date() { local f="$WT/clock"; local t; t="$(cat "$f" 2>/dev/null || echo 1000)"; printf '%s\n' "$((t + 61))" > "$f"; printf '%s\n' "$t"; }
  wait_run 'exit=0 commit=never'
}
( wait_timeout ); rc=$?
[ "$rc" -eq 1 ] && grep -q 'timed out after 1 minutes' "$WT/err" && grep -q 'journal: upgrade.sh line' "$WT/err"; check $? "--wait times out with exit 1 and the journal tail"

echo "==> plain start is unchanged"
start_body="$(sed -n '/^cmd_start() {/,/^}/p' "$W")"
grep -q 'die "an upgrade is already running; check: $PROGRAM status" 3' <<< "$start_body"; check $? "plain start still exits 3 when already running"
grep -q "started %s.service" <<< "$start_body"; check $? "plain start still prints the started message and returns"

echo "==> installer tools use locked local prefixes, not the caller PATH"
eval "$(sed -n '/^installer_path() {/,/^}/p' "$W")"
root_locked() { [ "${DENIED_PREFIX:-}" != "$1" ]; }
die() { printf '%s\n' "$1" >&2; exit "$2"; }
BOOTSTRAP_PATH=/usr/sbin:/usr/bin:/sbin:/bin
CHILD_PATH="$(PATH="$BOOTSTRAP_PATH" installer_path)"
[ "$CHILD_PATH" = "/usr/local/sbin:/usr/local/bin:$BOOTSTRAP_PATH" ]; check $? "installer receives setup's local prefixes with the fixed bootstrap tail"
env PATH="$CHILD_PATH" sh -c 'command -v sh >/dev/null'; check $? "installer child can resolve tools through the admitted PATH"
if [ -d /usr/local/bin ]; then
  ( DENIED_PREFIX=/usr/local/bin; PATH="$BOOTSTRAP_PATH" installer_path ) >"$TMP/path.out" 2>&1
  [ $? -eq 2 ]; check $? "an unlocked executable prefix is refused before the installer starts"
fi
if [ -d /usr/local ]; then
  ( DENIED_PREFIX=/usr/local; PATH="$BOOTSTRAP_PATH" installer_path ) >"$TMP/path.out" 2>&1
  [ $? -eq 2 ]; check $? "an unlocked parent of executable prefixes is refused"
fi

echo "==> host-declared opt-ins come from the mirror's merged ref (#799)"
# Hermetic: a local bare repo is HOST_CONFIG_REPO, the mirror lives in TMP,
# and the wrapper's host_config_* functions are driven directly with die,
# record, and root_locked stubbed.
eval "$(sed -n '/^host_config_fetch() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_read() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_account_valid() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_parse() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_parse_with() {/,/^}/p' "$W")"
eval "$(sed -n '/^host_config_collect_flags() {/,/^}/p' "$W")"
SELF=/usr/local/sbin/wp-coding-agents-upgrade
log() { :; }
record() { printf '%s\n' "$1" > "$TMP/record"; }
die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }
root_locked() { return 0; }
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
GIT="git -c user.email=t@test -c user.name=t"
HSRC="$TMP/host-src"
mkdir -p "$HSRC/hosts"
git init -q -b main "$HSRC" 2>/dev/null || { git init -q "$HSRC"; git -C "$HSRC" checkout -q -b main; }
printf '# reviewed opt-ins\nWORDPRESS_CHAT_AGENT=intelligence\n' > "$HSRC/hosts/agent1.conf"
$GIT -C "$HSRC" add -A && $GIT -C "$HSRC" commit -qm 'opt in'
git clone -q --bare "$HSRC" "$TMP/host-config-origin.git"
HOST_CONFIG_REPO="$TMP/host-config-origin.git"
HOST_CONFIG_PATH=hosts/agent1.conf
HOST_CONFIG_REF=main
HOST_CONFIG_MIRROR="$TMP/var/host-config.git"

# Collect in a subshell (die exits it) and print the flags it produced.
collect() { ( host_config_collect_flags >/dev/null 2>&1 && printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" ); }
chat_flags() { collect | head -2; }
collect_fetched() { ( host_config_collect_flags "$W" >/dev/null 2>&1 && printf '%s\n' "${HOST_CONFIG_FLAGS[@]}" ); }

[ "$(chat_flags)" = "$(printf -- '--wordpress-chat-agent\nintelligence')" ]; check $? "a valid host config adds --wordpress-chat-agent <slug>"
[ -d "$HOST_CONFIG_MIRROR" ] && [ ! -e "$HOST_CONFIG_MIRROR/hosts/agent1.conf" ]; check $? "mirror is bare: no working tree to edit"

# The trust anchor is the merged remote ref. Edits to a checkout — even
# committed ones that were never pushed — have no effect on what is read.
printf 'WORDPRESS_CHAT_AGENT=attacker\n' > "$HSRC/hosts/agent1.conf"
[ "$(chat_flags)" = "$(printf -- '--wordpress-chat-agent\nintelligence')" ]; check $? "an edited checkout has no effect (uncommitted)"
$GIT -C "$HSRC" commit -qam 'local only'
[ "$(chat_flags)" = "$(printf -- '--wordpress-chat-agent\nintelligence')" ]; check $? "a committed-but-unpushed change has no effect"

push_content() { printf '%s\n' "$1" > "$HSRC/hosts/agent1.conf"; $GIT -C "$HSRC" commit -qam update; git -C "$HSRC" push -q "$HOST_CONFIG_REPO" main; }

# Fail closed: unknown keys, bad slugs, metacharacters, malformed lines.
refused() { rm -f "$TMP/record"; ( host_config_collect_flags ) >/dev/null 2>&1 && return 1; grep -qx host-config-invalid "$TMP/record"; }
push_content 'EVIL_KEY=1'
refused; check $? "an unknown key fails closed (recorded host-config-invalid)"
push_content 'WORDPRESS_CHAT_AGENT=Bad_Slug'
refused; check $? "an uppercase slug fails closed"
push_content 'WORDPRESS_CHAT_AGENT=a;rm -rf /'
refused; check $? "shell metacharacters in the value fail closed"
push_content 'not a key value line'
refused; check $? "a malformed line fails closed"
push_content 'WORDPRESS_CHAT_AGENT=$(reboot)'
refused; check $? "a command substitution in the value fails closed"

push_content 'SELF_UPGRADE_USERS=root, root'
[ "$(collect)" = "$(printf -- '--no-wordpress-chat\n--no-roadie-report\n--self-upgrade-users\nroot, root\n--no-datamachine-worker')" ]; check $? "reviewed local account list becomes one upgrade flag argument"
for bad in no_such_wca_user_871 'root;id' '%root' 'ROOT' 'root ALL'; do
  push_content "SELF_UPGRADE_USERS=$bad"
  refused; check $? "host config rejects account '$bad' before upgrade"
done

push_content 'DATAMACHINE_WORKER=enabled'
[ "$(collect | tail -1)" = "--with-datamachine-worker" ]; check $? "DATAMACHINE_WORKER=enabled maps to --with-datamachine-worker"
push_content 'DATAMACHINE_WORKER=disabled'
[ "$(collect | tail -1)" = "--no-datamachine-worker" ]; check $? "DATAMACHINE_WORKER=disabled maps to --no-datamachine-worker"
for bad in true 1 Enabled 'enabled;id' ''; do
  push_content "DATAMACHINE_WORKER=$bad"
  refused; check $? "host config rejects DATAMACHINE_WORKER='$bad'"
done

# Agent slice pins (#976) become upgrade.sh flags; invalid values fail closed.
push_content $'AGENT_MEMORY_MAX_PERCENT=18\nHOST_FPM_RESERVED_MB=3072'
[ "$(collect | tail -4)" = "$(printf -- '--agent-memory-max-percent\n18\n--host-fpm-reserved-mb\n3072')" ]; check $? "AGENT_MEMORY_MAX_PERCENT and HOST_*_RESERVED_MB map to upgrade.sh flags"
push_content $'AGENT_CPU_WEIGHT=20\nAGENT_CPU_QUOTA_PERCENT=400'
[ "$(collect | tail -4)" = "$(printf -- '--agent-cpu-weight\n20\n--agent-cpu-quota-percent\n400')" ]; check $? "AGENT_CPU_WEIGHT and AGENT_CPU_QUOTA_PERCENT map to upgrade.sh flags"
[ "$(collect_fetched | tail -4)" = "$(printf -- '--agent-cpu-weight\n20\n--agent-cpu-quota-percent\n400')" ]; check $? "the fetched wrapper validates host config and yields the same flags"
for bad in AGENT_MEMORY_MAX_PERCENT=100 AGENT_MEMORY_HIGH_PERCENT=0 'AGENT_MEMORY_MAX_PERCENT=18;id' HOST_DB_RESERVED_MB=1G \
  AGENT_CPU_WEIGHT=0 AGENT_CPU_WEIGHT=10001 AGENT_CPU_QUOTA_PERCENT=0 'AGENT_CPU_QUOTA_PERCENT=4;id'; do
  push_content "$bad"
  refused; check $? "host config rejects '$bad' before upgrade"
done

# Issue reporting is managed by reviewed host config, including removal.
for bad in 'ROADIE_REPORT_CHANNEL_ID=' 'ROADIE_REPORT_CHANNEL_ID=abc' 'ROADIE_REPORT_CHANNEL_ID=123;id' \
  'ROADIE_REPORT_PERMISSIONS=inherit' $'ROADIE_REPORT_CHANNEL_ID=42\nROADIE_REPORT_PERMISSIONS=' \
  $'ROADIE_REPORT_CHANNEL_ID=42\nROADIE_REPORT_PERMISSIONS=read:execute' \
  $'ROADIE_REPORT_CHANNEL_ID=42\nROADIE_REPORT_PERMISSIONS=read:$(id):allow'; do
  push_content "$bad"
  refused; check $? "host config rejects invalid or orphaned reporting settings: ${bad//$'\n'/, }"
done
push_content 'ROADIE_REPORT_CHANNEL_ID=123456789012345678'
[ "$(collect_fetched)" = "$(printf -- '--no-wordpress-chat\n--roadie-report-channel\n123456789012345678\n--no-roadie-report-permissions\n--self-upgrade-users\n\n--no-datamachine-worker')" ]; check $? "channel alone sets the channel and explicitly clears the permissions override"
push_content $'ROADIE_REPORT_CHANNEL_ID=123456789012345678\nROADIE_REPORT_PERMISSIONS=inherit'
collect_fetched | grep -A1 '^--roadie-report-permissions$' | grep -qxF inherit; check $? "inherit maps to the permissions flag"
push_content $'ROADIE_REPORT_CHANNEL_ID=123456789012345678\nROADIE_REPORT_PERMISSIONS=*:deny,read:docs/*:allow,grep:ask'
[ "$(collect_fetched)" = "$(printf -- '--no-wordpress-chat\n--roadie-report-channel\n123456789012345678\n--roadie-report-permissions\n*:deny,read:docs/*:allow,grep:ask\n--self-upgrade-users\n\n--no-datamachine-worker')" ]; check $? "channel and permissions rules map to separate flag arguments"

# Removing keys must remove their effects, including an explicit empty list.
push_content '# opt-ins removed'
[ "$(collect)" = "$(printf -- '--no-wordpress-chat\n--no-roadie-report\n--self-upgrade-users\n\n--no-datamachine-worker')" ]; check $? "absent keys disable chat and reporting, clear extra upgrade users, and restore the default-disabled worker"

# Missing file, ref, or repo are hard failures recorded through record.
hard_fail() { rm -f "$TMP/record"; ( host_config_collect_flags ) >/dev/null 2>&1 && return 1; grep -qx "$1" "$TMP/record"; }
( HOST_CONFIG_PATH=hosts/missing.conf; hard_fail host-config-missing ); check $? "a missing file in the repo fails hard"
( HOST_CONFIG_REF=no-such-branch; hard_fail host-config-fetch-failed ); check $? "a missing ref fails hard"
( HOST_CONFIG_REPO="$TMP/no-such-repo.git" HOST_CONFIG_MIRROR="$TMP/var/other-mirror.git"; hard_fail host-config-fetch-failed ); check $? "a missing repo fails hard"

# Without HOST_CONFIG_REPO the collect pass is a no-op: behavior unchanged.
flags_when_unset="$( HOST_CONFIG_REPO=""; host_config_collect_flags && printf '%s' "${HOST_CONFIG_FLAGS[*]-}" )"
[ -z "$flags_when_unset" ]; check $? "no host config repo: no flags, behavior unchanged"

# The wrapper wires it fail-closed: flags are collected before upgrade.sh and
# the invocation carries them; the file is read from the mirror, never a tree.
grep -q 'host_config_collect_flags' "$W"; check $? "cmd_apply collects host config flags"
apply_body="$(sed -n '/^cmd_apply() {/,/^}/p' "$W")"
printf '%s\n' "$apply_body" | grep -n 'host_config_collect_flags\|./upgrade.sh' | sort -n | head -1 | grep -q host_config_collect_flags; check $? "flags are collected before upgrade.sh runs"
printf '%s\n' "$apply_body" | grep -q 'HOST_CONFIG_FLAGS\[@\]'; check $? "upgrade.sh invocation carries the validated flags"
grep -q 'git --git-dir="\$HOST_CONFIG_MIRROR" show "refs/heads/\$HOST_CONFIG_REF:\$HOST_CONFIG_PATH"' "$W"; check $? "the file is read with git show from the bare mirror's ref"
grep -q 'source\|eval' <<< "$(sed -n '/^host_config_parse() {/,/^}/p' "$W")"; [ $? -ne 0 ]; check $? "the host config file is never sourced or eval'd"

# Bridges restart only when something they loaded changed: a no-op upgrade
# leaves the running bot (and its in-flight turns) alone; a new Roadie package,
# unit file or config file restarts it.
B="$TMP/bridge"; mkdir -p "$B/units" "$B/roadie-config" "$B/roadie/bin" "$B/roadie/lib/node_modules/roadie/bin"
printf '{"version":"1.0.0"}\n' > "$B/roadie/lib/node_modules/roadie/package.json"
: > "$B/roadie/lib/node_modules/roadie/bin/roadie"
ln -s ../lib/node_modules/roadie/bin/roadie "$B/roadie/bin/roadie"
printf 'a\n' > "$B/roadie-config/prompt.yaml"
printf 'WorkingDirectory=/var/www/site\nEnvironment=ROADIE_PROMPT_CONFIG=%s/roadie-config/prompt.yaml\nExecStart=%s/roadie/bin/roadie\n' "$B" "$B" > "$B/units/roadie.service"
for fn in site_bridge_units bridge_fingerprint snapshot_bridges restart_bridges; do
  eval "$(sed -n "/^$fn() {/,/^}/p" "$W" | sed "s#/etc/systemd/system#$B/units#")"
done
systemctl() { [ "$1" = restart ] && printf '%s\n' "$2" >> "$B/restarts"; return 0; }
upgrade_with() { snapshot_bridges; eval "$1"; : > "$B/restarts"; restart_bridges; cat "$B/restarts"; }
[ -z "$(upgrade_with :)" ]; check $? "no-op upgrade: bridge keeps running"
printf 'a.bak\n' > "$B/roadie-config/prompt.yaml.bak-1"
[ -z "$(upgrade_with :)" ]; check $? "config backups alone do not restart the bridge"
[ "$(upgrade_with "printf '{\"version\":\"1.1.0\"}\n' > $B/roadie/lib/node_modules/roadie/package.json")" = roadie.service ]; check $? "new Roadie package restarts the bridge"
[ "$(upgrade_with "printf 'b\n' > $B/roadie-config/prompt.yaml")" = roadie.service ]; check $? "changed bridge config restarts the bridge"
[ "$(upgrade_with "printf 'Environment=X=1\n' >> $B/units/roadie.service")" = roadie.service ]; check $? "changed unit file restarts the bridge"

# Older Roadie/Pi releases are pruned only after every bridge unit on the host
# restarted and reported a ready gateway.
bridge_healthy_after() { snapshot_bridges; printf '%s\n' "$1" > "$B/roadie-config/prompt.yaml"; restart_bridges >/dev/null 2>&1; [ "$BRIDGES_RESTARTED_HEALTHY" = true ]; }
sleep() { :; }
HEALTH='{"discordReady":true}'
curl() { printf '%s\n' "$HEALTH"; }
roadie_prune=old-release
bridge_healthy_after c; check $? "restarted bridge with a ready gateway allows pruning"
HEALTH='{"discordReady":false}'
! bridge_healthy_after d; check $? "an unready gateway keeps older releases"
HEALTH='{"discordReady":true}'
printf 'WorkingDirectory=/var/www/other\n' > "$B/units/roadie-other.service"
! bridge_healthy_after e; check $? "another site's unrestarted bridge keeps older releases"
rm "$B/units/roadie-other.service"
unset -f systemctl curl sleep

# shellcheck disable=SC1091
source "$SCRIPT_DIR/lib/roadie-releases.sh"
R="$TMP/releases"; mkdir -p "$R/bin" "$R/.releases/1.a/bin" "$R/.releases/2.b/bin" "$R/.releases/3.partial" "$R/.releases/4.d/bin"
touch "$R/.releases/1.a/.verified" "$R/.releases/2.b/.verified" "$R/.releases/4.d/.verified"
ln -s ../.releases/2.b/bin/roadie "$R/bin/roadie"
candidates="$(_roadie_release_prune_candidates "$R" roadie)"
[ "$candidates" = "$R/.releases/1.a
$R/.releases/4.d" ]; check $? "candidates exclude the current release and unfinished installs"
ln -sfn ../.releases/4.d/bin/roadie "$R/bin/roadie"
_roadie_prune_releases "$R" roadie "$candidates"
[ ! -e "$R/.releases/1.a" ] && [ -d "$R/.releases/2.b" ] && [ -d "$R/.releases/3.partial" ] && [ -d "$R/.releases/4.d" ]; check $? "pruning keeps the previous, unfinished and newly current releases"

echo
if [ "$FAIL" -gt 0 ]; then echo "FAIL: $FAIL assertion(s)"; exit 1; fi
echo "PASS: tests/self-upgrade.sh ($PASS assertions)"
