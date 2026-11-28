#!/bin/bash
# tests/verify.sh — the cross-layer invariant checker.
#
# The only property worth testing here is that it CATCHES things. A checker that
# passes on a healthy install and also passes on a broken one is worse than no
# checker, because it converts "nobody looked" into "something looked and said
# it was fine".
#
# So every assertion below breaks one seam and demands a specific complaint.
# The seams are the real ones: each corresponds to a defect that reached a live
# site during the managed-hosting rollout, where every individual component was
# correct and tested and nothing owned the space between them.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

FAILED=0
TMP="$(mktemp -d)"
# Only the manifest is accessed as www-data. TMPDIR may be inside a private
# checkout (or /root), so chmod on TMP alone cannot make its ancestors
# traversable. Keep this non-executable, cross-user fixture under /tmp.
MANIFEST_ROOT="$(mktemp -d /tmp/wp-coding-agents-verify-manifest.XXXXXXXXXX)"
chmod 755 "$MANIFEST_ROOT"
trap 'rm -rf "$TMP" "$MANIFEST_ROOT"' EXIT
# This suite models a disposable install, including its privilege grants.
# Host sudoers files are outside the fixture and must not affect its verdict.
export GRANTS_SUDOERS_DIR="$TMP/sudoers"
mkdir -p "$GRANTS_SUDOERS_DIR"

assert_contains() {
  case "$1" in *"$2"*) echo "  ok   $3" ;; *) echo "  FAIL $3 (missing: $2)"; FAILED=$((FAILED + 1)) ;; esac
}
refute_contains() {
  case "$1" in *"$2"*) echo "  FAIL $3 (unexpectedly present: $2)"; FAILED=$((FAILED + 1)) ;; *) echo "  ok   $3" ;; esac
}

# A fake install. wp is stubbed so this needs no database.
SITE="$TMP/site"
mkdir -p "$SITE/wp-content/mu-plugins" "$TMP/units" "$MANIFEST_ROOT/site"
HOMEBOY_FIXTURE_BIN="$TMP/managed homeboy path/homeboy"
mkdir -p "$(dirname "$HOMEBOY_FIXTURE_BIN")"
printf '#!/bin/sh\nexit 0\n' > "$HOMEBOY_FIXTURE_BIN"
chmod 0755 "$HOMEBOY_FIXTURE_BIN"
# When running as root the manifest-writability check is live, so the fixture
# has to model a correctly-provisioned directory.
if [ "$(id -u)" -eq 0 ] && id -u www-data >/dev/null 2>&1; then
  chown root:www-data "$MANIFEST_ROOT/site"
  chmod 2775 "$MANIFEST_ROOT/site"
fi
: > "$SITE/wp-config.php"
touch "$SITE/wp-content/mu-plugins/wp-coding-agents-source-reconcile.php" \
      "$SITE/wp-content/mu-plugins/wp-coding-agents-runtime-guard.php"
# The site root models the provisioned sharing contract (#644): group-writable,
# so the non-root service identity can write at the root.
chmod 2775 "$SITE"

cat > "$TMP/wp" <<'WP'
#!/bin/bash
# Stub: `wp option get <name>`
for arg in "$@"; do
  [ "$arg" = eval ] || continue
  printf '%s\n' unavailable
  exit 0
done
for a in "$@"; do case "$a" in --path=*) ;; esac; done
[ "${WP_STUB_NOISE:-}" != 1 ] || printf '%s\n\n%s\n' \
  'PHP Deprecated: dependency diagnostic' \
  'Deprecated: dependency diagnostic'
case "$3" in
  wp_coding_agents_source_mode)   echo owned ;;
  wp_coding_agents_owned_sources) printf 'wp-content/plugins/acme-core\nwp-content/themes/acme\n' ;;
  DB_NAME)                        echo site_production ;;
  *) : ;;
esac
WP
chmod +x "$TMP/wp"

write_manifest() { printf '%s\n' "$@" > "$MANIFEST_ROOT/site/owned-sources"; chmod 644 "$MANIFEST_ROOT/site/owned-sources"; }
write_pi() {
  python3 - "$SITE/pi.json" "$@" <<'PY'
import json, sys
out = sys.argv[1]
allows = sys.argv[2:]
rules = {}
for d in ("wp-admin/**","wp-includes/**","wp-content/plugins/**","wp-content/themes/**","wp-config.php"):
    rules[d] = "deny"
for a in allows:
    rules[a + "/**"] = "allow"
json.dump({"permission": {"edit": rules}}, open(out, "w"), indent=2)
PY
}
write_unit() {
  # $1 name, $2 User, $3 HOME, [$4 extra Environment line]
  { printf '[Service]\nUser=%s\nEnvironment=HOME=%s\n' "$2" "$3"
    [ -n "${4:-}" ] && printf '%s\n' "$4"
    printf 'ExecStart=/bin/true\n'
  } > "$TMP/units/$1"
}

run_verify() {
  PATH="$TMP:$PATH" \
  SYSTEMD_UNIT_DIR="$TMP/units" \
  SOURCE_POLICY_MANIFEST_ROOT="$MANIFEST_ROOT" \
  WP_CODING_AGENTS_HOMEBOY_MANAGED_BIN="$HOMEBOY_FIXTURE_BIN" \
    bash verify.sh --site-path "$SITE" 2>&1 || true
}

# Baseline: everything agrees.
write_manifest wp-content/plugins/acme-core wp-content/themes/acme
write_pi wp-content/plugins/acme-core wp-content/themes/acme
write_unit roadie.service pi /home/pi "Environment=PATH=$(dirname "$HOMEBOY_FIXTURE_BIN"):/usr/local/bin:/usr/bin:/bin"
source lib/agents-md-guidance.sh
CURRENT_PRODUCER="version=$(agents_md_guidance_producer_version) source=$(agents_md_guidance_producer_source)"
printf '%s\n' "<!-- wp-coding-agents-provenance: $CURRENT_PRODUCER -->" > "$SITE/wp-content/mu-plugins/wp-coding-agents-agents-md.php"
printf '%s\n' "<!-- wp-coding-agents-provenance: $CURRENT_PRODUCER -->" > "$SITE/AGENTS.md"

echo "verify: a healthy install passes"
OUT="$(run_verify)"
refute_contains "$OUT" "FAIL" "no complaints when every seam agrees"
refute_contains "$OUT" "permission.edit" "no retired OpenCode permission checks"
assert_contains "$OUT" "manifest agrees with the recorded set" "checks the manifest seam"
assert_contains "$OUT" "managed Homeboy executable is mode 755 at $HOMEBOY_FIXTURE_BIN" "uses the full managed-binary override path"
assert_contains "$OUT" "roadie.service PATH includes managed Homeboy directory" "checks managed Homeboy service PATH agreement"

OUT="$(WP_STUB_NOISE=1 run_verify)"
assert_contains "$OUT" "source mode: owned" "ignores WP-CLI deprecation output"
assert_contains "$OUT" "manifest agrees with the recorded set" "checks seams despite WP-CLI deprecation output"

if PATH="$TMP:$PATH" SYSTEMD_UNIT_DIR="$TMP/units" SOURCE_POLICY_MANIFEST_ROOT="$MANIFEST_ROOT" bash verify.sh --site-path "$SITE" --quiet; then
  echo "  ok   exits 0 when healthy"
else
  echo "  FAIL healthy install exited non-zero"
  FAILED=$((FAILED + 1))
fi

echo ""
echo "verify: quoted service assignments (#917)"
cat > "$TMP/systemctl" <<'SYSTEMCTL'
#!/bin/sh
printf '%s\n' wp-coding-agents.slice
SYSTEMCTL
chmod +x "$TMP/systemctl"
for quote in '"' "'"; do
  # Exercise quoted HOME and another home-relative assignment.
  printf '[Service]\nUser=pi\nEnvironment=%sHOME=/home/pi%s\nEnvironment=%sDATA=/home/pi/data%s\n' \
    "$quote" "$quote" "$quote" "$quote" > "$TMP/units/homeboy-daemon.service"
  OUT="$(run_verify)"
  assert_contains "$OUT" 'homeboy-daemon.service: User=pi and HOME=/home/pi agree' "quoted HOME agrees"
  refute_contains "$OUT" 'FAIL' "quoted assignments inside the user home pass"
  printf '[Service]\nUser=pi\nEnvironment=%sHOME=/home/other%s\nEnvironment=%sDATA=/home/other/data%s\n' \
    "$quote" "$quote" "$quote" "$quote" > "$TMP/units/homeboy-daemon.service"
  OUT="$(run_verify)"
  assert_contains "$OUT" 'User=pi but HOME=/home/other' "quoted wrong HOME still fails"
  assert_contains "$OUT" "points outside pi's home" "quoted stale data path still fails"
done
rm "$TMP/units/homeboy-daemon.service"

echo ""
echo "verify: Composer version health (#917)"
mkdir -p "$TMP/composer"
touch "$TMP/composer/composer.phar"
cat > "$TMP/php" <<'PHP'
#!/bin/sh
printf '%s\n' 'PHP version 8.4.28 (/usr/bin/php8.4)' 'Run the diagnose command to get more detailed diagnostics output.' >&2
case "${COMPOSER_STUB_MODE:-healthy}" in
  healthy) echo 'Composer version 2.10.3 2026-01-01 00:00:00' ;;
  nonzero) echo 'Composer version 2.10.3'; exit 1 ;;
  missing) echo 'not a version' ;;
  stderr-only) echo 'Composer version 2.10.3' >&2 ;;
esac
PHP
chmod +x "$TMP/php"
run_verify_composer() {
  SYSTEMS_CAPABILITIES_PROFILE=managed-vps COMPOSER_PROVISION_LIB_DIR="$TMP/composer" run_verify
}
OUT="$(run_verify_composer)"
assert_contains "$OUT" 'runs successfully and reports a Composer version' "normal Composer stderr is healthy"
refute_contains "$OUT" 'exists but does not run clean' "normal stderr does not fail verification"
for mode in nonzero missing stderr-only; do
  OUT="$(COMPOSER_STUB_MODE="$mode" run_verify_composer)"
  assert_contains "$OUT" 'exists but does not run clean' "Composer $mode still fails"
done
rm "$TMP/php"

echo ""
echo "verify: guidance provenance exposes source/install/runtime drift"

# The source checkout includes #573's bounded direct-runtime fallback, while
# the installed mu-plugin and composed AGENTS.md were produced before it.
if grep -Fq 'request explicit operator authorization before invoking a coding runtime directly' guidance/homeboy.sh; then
  echo "  ok   source checkout contains the #573 recovery policy"
else
  echo "  FAIL source checkout is missing the #573 recovery policy"
  FAILED=$((FAILED + 1))
fi
OLD_PRODUCER='version=1.21.1 source=commit:0000000000000000000000000000000000000000'
printf '%s\n' "<!-- wp-coding-agents-provenance: $OLD_PRODUCER -->" > "$SITE/wp-content/mu-plugins/wp-coding-agents-agents-md.php"
printf '%s\n%s\n' "<!-- wp-coding-agents-provenance: $OLD_PRODUCER -->" '## Homeboy' > "$SITE/AGENTS.md"
OUT="$(run_verify)"
assert_contains "$OUT" 'installed guidance plugin is version=1.21.1' "distinguishes installed plugin freshness"
assert_contains "$OUT" 'generated AGENTS.md matches the installed guidance plugin' "distinguishes generated-file freshness"
assert_contains "$OUT" 'runtime/service guidance is version=1.21.1' "distinguishes runtime/service freshness"
assert_contains "$OUT" 'remedy: ./upgrade.sh --agents-md-only' "reports one safe generic recomposition command"

echo ""
echo "verify: disabled guidance is healthy but gated"
rm -f "$SITE/wp-content/mu-plugins/wp-coding-agents-agents-md.php"
printf '%s\n' '## User-owned AGENTS guidance' > "$SITE/AGENTS.md"
OUT="$(run_verify)"
assert_contains "$OUT" 'Data Machine AGENTS.md composition is disabled or unavailable; freshness is gated' "distinguishes disabled guidance from stale output"
refute_contains "$OUT" 'generated AGENTS.md has no producer provenance' "does not misclassify disabled guidance as stale"
printf '%s\n' "<!-- wp-coding-agents-provenance: $CURRENT_PRODUCER -->" > "$SITE/wp-content/mu-plugins/wp-coding-agents-agents-md.php"
printf '%s\n' "<!-- wp-coding-agents-provenance: $CURRENT_PRODUCER -->" > "$SITE/AGENTS.md"

echo ""
echo "verify: local Cook provider route (#870)"
PI_ENV_DIR="$TMP/pool-client"
mkdir -p "$PI_ENV_DIR/pi-agent"
printf '{}\n' > "$PI_ENV_DIR/pi-agent/models.json"
write_unit homeboy-daemon.service pi /home/pi
OUT="$(run_verify)"
assert_contains "$OUT" "local Cook provider route unauthenticated: homeboy-daemon.service loads no Roadie pool client EnvironmentFile" "reports a daemon without a pool client"
write_unit homeboy-daemon.service pi /home/pi "EnvironmentFile=-$PI_ENV_DIR/pi.env"
OUT="$(run_verify)"
assert_contains "$OUT" "local Cook provider route unauthenticated: $PI_ENV_DIR/pi.env is missing" "reports a missing pool client env file"
printf 'ROADIE_PI_KEY=rpc_x\nPI_CODING_AGENT_DIR=%s/pi-agent\n' "$PI_ENV_DIR" > "$PI_ENV_DIR/pi.env"
chmod 600 "$PI_ENV_DIR/pi.env"
OUT="$(run_verify)"
assert_contains "$OUT" "local Cook provider route authenticated" "passes a converged pool client route"
rm -f "$TMP/units/homeboy-daemon.service"

echo ""
echo "verify: it catches the defects that reached a live site"

# 1. The identity bug. The migration rendered User=pi with HOME=/root, and
#    the agent would have started with a home it cannot read. Nothing owned the
#    relationship between those two lines.
write_unit roadie.service pi /root
OUT="$(run_verify)"
assert_contains "$OUT" "User=pi but HOME=/root" "catches a User/HOME mismatch"

# 2. A value left pointing into the home the install migrated away from. PATH and
#    KIMAKI_DATA_DIR both did this; enumerating key names would have missed it.
write_unit roadie.service pi /home/pi "Environment=ROADIE_DATA_DIR=/root/.roadie"
OUT="$(run_verify)"
assert_contains "$OUT" "points outside pi's home" "catches a stale value from the old identity"

write_unit roadie.service pi /home/pi

# 3. Manifest drift. Capture reads the manifest; permissions come from the
#    option. Disagreement means the agent edits what nothing records.
write_manifest wp-content/plugins/acme-core wp-content/plugins/GONE
OUT="$(run_verify)"
assert_contains "$OUT" "manifest disagrees with the recorded set" "catches manifest drift"
assert_contains "$OUT" "acme-core" "names both sides of the disagreement"

# 4. Manifest missing entirely — the state h44lacrosse.com was in after the
#    first release that was supposed to create it.
rm -f "$MANIFEST_ROOT/site/owned-sources"
OUT="$(run_verify)"
assert_contains "$OUT" "manifest missing" "catches a missing manifest"
write_manifest wp-content/plugins/acme-core wp-content/themes/acme

# 5. A deny removed. This is the one that matters most: it is the difference
#    between an agent that cannot touch a payment gateway and one that can.
python3 - "$SITE/pi.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d["permission"]["edit"].pop("wp-content/plugins/**", None)
json.dump(d, open(sys.argv[1], "w"), indent=2)
PY
OUT="$(run_verify)"
refute_contains "$OUT" "permission.edit" "legacy permission data is ignored"
write_pi wp-content/plugins/acme-core wp-content/themes/acme

# 6. Permissions that do not match the declaration.
write_pi wp-content/plugins/acme-core
OUT="$(run_verify)"
refute_contains "$OUT" "permission.edit" "legacy allows are ignored"
write_pi wp-content/plugins/acme-core wp-content/themes/acme

# 7. A missing owned-mode component.
mv "$SITE/wp-content/mu-plugins/wp-coding-agents-source-reconcile.php" "$TMP/held"
OUT="$(run_verify)"
assert_contains "$OUT" "wp-coding-agents-source-reconcile is missing" "catches a half-applied owned mode"
mv "$TMP/held" "$SITE/wp-content/mu-plugins/wp-coding-agents-source-reconcile.php"

echo ""
echo "verify: failure is reported, not repaired"

# A checker that fixes what it finds cannot be trusted to report honestly, and
# the failure it hides is the one worth seeing.
write_manifest wp-content/plugins/acme-core wp-content/plugins/GONE
run_verify >/dev/null
if grep -q 'GONE' "$MANIFEST_ROOT/site/owned-sources"; then
  echo "  ok   a broken manifest is left broken"
else
  echo "  FAIL verify repaired the manifest instead of reporting it"
  FAILED=$((FAILED + 1))
fi

if PATH="$TMP:$PATH" SYSTEMD_UNIT_DIR="$TMP/units" SOURCE_POLICY_MANIFEST_ROOT="$MANIFEST_ROOT" bash verify.sh --site-path "$SITE" --quiet; then
  echo "  FAIL exited 0 despite a disagreement"
  FAILED=$((FAILED + 1))
else
  echo "  ok   exits non-zero on disagreement"
fi

# An invariant that could not be checked must not report as healthy.
OUT="$(run_verify)"
assert_contains "$OUT" "skip" "unverifiable invariants are skipped, not passed"

echo ""
echo "verify: codebox test database isolation (#624)"

# The previous section deliberately left the manifest broken to prove verify
# does not repair what it finds. Restore the healthy fixture before asserting
# on a different seam, or its unrelated FAIL bleeds into these assertions.
write_manifest wp-content/plugins/acme-core wp-content/themes/acme

# A stub mysql client: succeeds on the create/drop probe, and answers the
# isolation probe against the site database according to MYSQL_STUB_LEAK,
# which the two scenarios below flip.
cat > "$TMP/mysql" <<'MYSQL'
#!/bin/bash
targets_site_db=false
for a in "$@"; do [ "$a" = site_production ] && targets_site_db=true; done
if [ "$targets_site_db" = true ]; then
  [ "${MYSQL_STUB_LEAK:-0}" = 1 ] && exit 0 || exit 1
fi
exit 0
MYSQL
chmod +x "$TMP/mysql"

mkdir -p "$TMP/etc"
CODEBOX_ENV="$TMP/etc/codebox-db.env"
printf 'WP_CODEBOX_DB_HOST=127.0.0.1\nWP_CODEBOX_DB_PORT=3306\nWP_CODEBOX_DB_USER=wp_coding_agents_codebox\nWP_CODEBOX_DB_PASSWORD=test\n' > "$CODEBOX_ENV"
chmod 600 "$CODEBOX_ENV"

run_verify_codebox() {
  PATH="$TMP:$PATH" \
  SYSTEMD_UNIT_DIR="$TMP/units" \
  SOURCE_POLICY_MANIFEST_ROOT="$MANIFEST_ROOT" \
  SYSTEMS_CAPABILITIES_PROFILE=managed-vps \
  CODEBOX_DATABASE_ENV_FILE="$CODEBOX_ENV" \
    bash verify.sh --site-path "$SITE" 2>&1 || true
}

OUT="$(MYSQL_STUB_LEAK=0 run_verify_codebox)"
assert_contains "$OUT" "codebox database user can create and drop" "confirms the account can create/drop a codebox_ database"
assert_contains "$OUT" "codebox database user cannot read the site database" "confirms isolation when the account is properly scoped"
refute_contains "$OUT" "CAN read the site database" "does not misreport isolation as broken when it holds"

OUT="$(MYSQL_STUB_LEAK=1 run_verify_codebox)"
assert_contains "$OUT" "codebox database user CAN read the site database" "catches the account being able to read the site database"
assert_contains "$OUT" "the isolation this account exists for is broken" "names the security invariant that broke"

OUT="$(SYSTEMS_CAPABILITIES_PROFILE=managed-vps CODEBOX_DATABASE_ENV_FILE="$TMP/no-such-file.env" \
  PATH="$TMP:$PATH" SYSTEMD_UNIT_DIR="$TMP/units" SOURCE_POLICY_MANIFEST_ROOT="$MANIFEST_ROOT" \
  bash verify.sh --site-path "$SITE" 2>&1 || true)"
assert_contains "$OUT" "no codebox test database env file" "skips cleanly when the profile is enabled but nothing was provisioned yet"
refute_contains "$OUT" "FAIL" "an unprovisioned codebox database is skipped, not failed"

echo "verify: site-root sharing drift is reported without repair"
chmod 2755 "$SITE"
OUT="$(run_verify)"
assert_contains "$OUT" 'site root mode 2755 is not group-writable' "detects the non-root composition failure"
[ "$(stat -c '%a' "$SITE" 2>/dev/null || stat -f '%Lp' "$SITE")" = 2755 ] || { echo 'FAIL: verifier repaired directory mode'; FAILED=$((FAILED + 1)); }
chmod 2775 "$SITE"
OUT="$(run_verify)"
assert_contains "$OUT" 'site root is group-writable' "reports the repaired sharing contract"

echo ""
if [ "$FAILED" -eq 0 ]; then
  echo "verify: all assertions passed"
else
  echo "verify: $FAILED assertion(s) failed"
  exit 1
fi
