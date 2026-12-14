#!/bin/bash
# Exercise the shared setup/upgrade transaction against disposable vhosts.
set -eu
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
source "$SCRIPT_DIR/lib/agents-md-guidance.sh"
source "$SCRIPT_DIR/lib/infrastructure.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
trap 'echo "FAIL: $scenario (line $LINENO)" >&2' ERR

export NGINX_BIN="$TMP/nginx" SYSTEMCTL_BIN="$TMP/systemctl" NGINX_SERVICE=fixture-nginx
export TRACE="$TMP/trace"
unset NGINX_CONFIG_FILE
cat > "$NGINX_BIN" <<'STUB'
#!/bin/bash
[ "$*" = -t ] || exit 99
printf 'test\n' >> "$TRACE"
grep -Fq 'return 404;' "$NGINX_AGENTS_MD_SNIPPET" || exit 98
grep -Fq "include $NGINX_AGENTS_MD_SNIPPET;" "$NGINX_VHOST" ||
  grep -Fq 'location ~ ^/[^/]+\.md$ { return 404; }' "$NGINX_VHOST" || exit 97
[ "$FAIL_TEST" = false ]
STUB
cat > "$SYSTEMCTL_BIN" <<'STUB'
#!/bin/bash
case "$*" in
  "is-active --quiet $NGINX_SERVICE") [ "$ACTIVE" = true ] ;;
  "reload $NGINX_SERVICE") printf 'reload\n' >> "$TRACE"; [ "$FAIL_RELOAD" = false ] ;;
  "enable $NGINX_SERVICE"|"enable php8.3-fpm") : ;;
  *) exit 99 ;;
esac
STUB
chmod +x "$NGINX_BIN" "$SYSTEMCTL_BIN"

warn() { printf 'WARN: %s\n' "$*"; }
log() { :; }
run_cmd() { "$@"; }
write_file() { printf '%s\n' "$2" > "$1"; }
agents_md_web_http_status() {
  printf 'probe %s\n' "$1" >> "$TRACE"
  printf '%s' "$HTTP_STATUS"
}

fixture() {
  scenario=$1
  local base="$TMP/$scenario"
  export NGINX_DIR="$base/etc/nginx"
  export NGINX_SITES_ENABLED_DIR="$NGINX_DIR/enabled" NGINX_CONF_D_DIR="$NGINX_DIR/conf.d"
  export NGINX_AGENTS_MD_SNIPPET="$NGINX_DIR/snippets/deny.conf"
  export NGINX_AGENTS_MD_BACKUP_DIR="$base/backups"
  export NGINX_VHOST="$NGINX_DIR/sites-available/local.conf"
  export ACTIVE=true FAIL_TEST=false FAIL_RELOAD=false
  DRY_RUN=false EXTERNAL_WORDPRESS=false HTTP_STATUS=404
  SITE_DOMAIN=example.com SITE_PATH="$base/www"
  mkdir -p "$SITE_PATH" "$NGINX_DIR/sites-available" "$NGINX_SITES_ENABLED_DIR" "$NGINX_CONF_D_DIR"
  printf 'site-root agent instructions\n' > "$SITE_PATH/AGENTS.md"
  ln -s AGENTS.md "$SITE_PATH/CLAUDE.md"
  ln -s "$NGINX_VHOST" "$NGINX_SITES_ENABLED_DIR/example"
  : > "$TRACE"
}

server() {
  local domain=$1 port=$2
  printf 'server {\n    listen %s;\n    server_name\n        %s www.%s;\n    root "%s";\n    location / { add_header X-Test "quoted }; # value"; try_files $uri /index.php; }\n}\n' \
    "$port" "$domain" "$domain" "$SITE_PATH"
}

include_count() {
  [ "$(grep -Fc "include $NGINX_AGENTS_MD_SNIPPET;" "$1")" -eq "$2" ]
}

probe='probe https://example.com/AGENTS.md'
fixture single-site
server "$SITE_DOMAIN" 80 > "$NGINX_VHOST"
server other.example.com 80 > "$NGINX_CONF_D_DIR/other.conf"
cp "$NGINX_CONF_D_DIR/other.conf" "$TMP/other.orig"
cp "$NGINX_VHOST" "$TMP/single.orig"
chmod 0640 "$NGINX_VHOST"
protect_agents_md_web_access
include_count "$NGINX_VHOST" 1
grep -Fq '# Managed by wp-coding-agents' "$NGINX_VHOST"
cmp "$NGINX_CONF_D_DIR/other.conf" "$TMP/other.orig"
cmp "$NGINX_AGENTS_MD_SNIPPET" "$SCRIPT_DIR/templates/wp-coding-agents-deny-agent-md.conf"
cmp "$TMP/single.orig" "$(find "$NGINX_AGENTS_MD_BACKUP_DIR" -name local.conf -type f)"
[ -L "$NGINX_SITES_ENABLED_DIR/example" ]
[ "$(cat "$TRACE")" = "$(printf 'test\nreload\n%s' "$probe")" ]
[ "$(cat "$SITE_PATH/AGENTS.md")" = 'site-root agent instructions' ]
[ "$(readlink "$SITE_PATH/CLAUDE.md")" = AGENTS.md ]

scenario=already-included
cp "$NGINX_VHOST" "$TMP/converged"
: > "$TRACE"
protect_agents_md_web_access
cmp "$NGINX_VHOST" "$TMP/converged"
include_count "$NGINX_VHOST" 1
[ "$(cat "$TRACE")" = "$probe" ]
[ "$(find "$NGINX_AGENTS_MD_BACKUP_DIR" -name local.conf -type f | wc -l)" -eq 1 ]

fixture certbot-pair
server "$SITE_DOMAIN" 80 > "$NGINX_VHOST"
server "$SITE_DOMAIN" '443 ssl' >> "$NGINX_VHOST"
server other.example.com 443 > "$TMP/other.orig"
cat "$TMP/other.orig" >> "$NGINX_VHOST"
protect_agents_md_web_access
include_count "$NGINX_VHOST" 2
tail -n "$(wc -l < "$TMP/other.orig")" "$NGINX_VHOST" | cmp - "$TMP/other.orig"
[ "$(cat "$TRACE")" = "$(printf 'test\nreload\n%s' "$probe")" ]

fixture certbot-rootless-redirect
server "$SITE_DOMAIN" '443 ssl' > "$NGINX_VHOST"
printf 'server { listen 80; server_name example.com; if ($host = example.com) { return 301 https://$host$request_uri; } return 404; } # managed by Certbot\n' >> "$NGINX_VHOST"
protect_agents_md_web_access
include_count "$NGINX_VHOST" 1

fixture legacy-inline-deny-in-conf-d
rm "$NGINX_SITES_ENABLED_DIR/example"
NGINX_VHOST="$NGINX_CONF_D_DIR/example.conf"
printf 'server { server_name example.com; root %s; location ~ ^/[^/]+\\.md$ { return 404; } }\n' "$SITE_PATH" > "$NGINX_VHOST"
cp "$NGINX_VHOST" "$TMP/inline.orig"
mkdir -p "$(dirname "$NGINX_AGENTS_MD_SNIPPET")"
snippet_template="$SCRIPT_DIR/templates/wp-coding-agents-deny-agent-md.conf"
cp "$snippet_template" "$NGINX_AGENTS_MD_SNIPPET"
protect_agents_md_web_access
cmp "$NGINX_VHOST" "$TMP/inline.orig"
[ "$(cat "$TRACE")" = "$probe" ]
[ ! -e "$NGINX_AGENTS_MD_BACKUP_DIR" ]

scenario=legacy-inline-deny-with-stale-snippet
printf '# stale snippet\n' > "$NGINX_AGENTS_MD_SNIPPET"
: > "$TRACE"
protect_agents_md_web_access
cmp "$NGINX_VHOST" "$TMP/inline.orig"
cmp "$NGINX_AGENTS_MD_SNIPPET" "$snippet_template"
[ "$(cat "$TRACE")" = "$(printf 'test\nreload\n%s' "$probe")" ]

for case_name in no-match wrong-root ambiguous inactive missing-nginx dry-run unsafe-backups; do
  fixture "$case_name"
  server "$SITE_DOMAIN" 80 > "$NGINX_VHOST"
  HTTP_STATUS=200
  case "$case_name" in
    no-match) server other.example.com 80 > "$NGINX_VHOST" ;;
    wrong-root) printf 'server { server_name example.com; root /wrong; }\n' > "$NGINX_VHOST" ;;
    ambiguous) server "$SITE_DOMAIN" 80 >> "$NGINX_VHOST" ;;
    inactive) ACTIVE=false ;;
    dry-run) DRY_RUN=true ;;
    unsafe-backups) NGINX_AGENTS_MD_BACKUP_DIR="$SITE_PATH/backups" ;;
  esac
  cp "$NGINX_VHOST" "$TMP/before"
  if [ "$case_name" = missing-nginx ]; then
    output=$(NGINX_BIN="$TMP/nonexistent" protect_agents_md_web_access 2>&1)
  else
    output=$(protect_agents_md_web_access 2>&1)
  fi
  cmp "$NGINX_VHOST" "$TMP/before"
  [ ! -e "$NGINX_AGENTS_MD_SNIPPET" ]
  [ ! -e "$NGINX_AGENTS_MD_BACKUP_DIR" ]
  if [ "$case_name" = dry-run ]; then
    [[ "$output" == *'[dry-run] Would update'*'restore on failure'* ]]
    [ ! -s "$TRACE" ]
  else
    [[ "$output" == *"WARN: Agent guidance is publicly accessible"* ]]
    [ "$(cat "$TRACE")" = "$probe" ]
  fi
done

for case_name in test-failure reload-failure; do
  fixture "$case_name"
  server "$SITE_DOMAIN" 80 | while IFS= read -r line; do printf '%s\r\n' "$line"; done > "$NGINX_VHOST"
  cp "$NGINX_VHOST" "$TMP/before"
  HTTP_STATUS=200
  if [ "$case_name" = test-failure ]; then
    server "$SITE_DOMAIN" '443 ssl' > "$NGINX_CONF_D_DIR/tls.conf"
    cp "$NGINX_CONF_D_DIR/tls.conf" "$TMP/tls.before"
    FAIL_TEST=true
    expected=$(printf 'test\n%s' "$probe")
  else
    mkdir -p "$(dirname "$NGINX_AGENTS_MD_SNIPPET")"
    printf '# previous snippet\n' > "$NGINX_AGENTS_MD_SNIPPET"
    cp "$NGINX_AGENTS_MD_SNIPPET" "$TMP/snippet.before"
    FAIL_RELOAD=true
    expected=$(printf 'test\nreload\n%s' "$probe")
  fi
  output=$(protect_agents_md_web_access 2>&1)
  cmp "$NGINX_VHOST" "$TMP/before"
  if [ "$case_name" = test-failure ]; then
    cmp "$NGINX_CONF_D_DIR/tls.conf" "$TMP/tls.before"
    cmp "$TMP/tls.before" "$(find "$NGINX_AGENTS_MD_BACKUP_DIR" -name tls.conf -type f)"
    [ ! -e "$NGINX_AGENTS_MD_SNIPPET" ]
  else
    cmp "$NGINX_AGENTS_MD_SNIPPET" "$TMP/snippet.before"
  fi
  [ "$(cat "$TRACE")" = "$expected" ]
  [[ "$output" == *"WARN: Agent guidance is publicly accessible"* ]]
done

fixture fresh-setup
rm "$NGINX_SITES_ENABLED_DIR/example"
export NGINX_VHOST="$NGINX_DIR/sites-available/$SITE_DOMAIN"
MODE=fresh PHP_VERSION=8.3 MULTISITE=false
setup_nginx
protect_agents_md_web_access
include_count "$NGINX_VHOST" 1
cmp "$NGINX_AGENTS_MD_SNIPPET" "$SCRIPT_DIR/templates/wp-coding-agents-deny-agent-md.conf"
[ "$(cat "$TRACE")" = "$(printf 'test\nreload\n%s' "$probe")" ]

fixture still-public-after-reload
server "$SITE_DOMAIN" 80 > "$NGINX_VHOST"
HTTP_STATUS=200
output=$(protect_agents_md_web_access 2>&1)
[[ "$output" == *"WARN: Agent guidance is publicly accessible"* ]]
[ "$(cat "$TRACE")" = "$(printf 'test\nreload\n%s' "$probe")" ]
printf 'PASS: nginx agent Markdown deny convergence fixtures\n'
