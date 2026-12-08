#!/bin/bash
# WordPress operations: WP-CLI helpers, install, database, multisite

# Run a WP-CLI command with the correct flags for the current platform.
wp_cmd() {
  wp_cli_transport_ensure
  if [ "${EXTERNAL_WORDPRESS:-false}" = true ]; then
    local user_args=()
    [ -z "${WORDPRESS_USER:-}" ] || user_args=("--user=$WORDPRESS_USER")
    run_cmd "${WP_CLI_TRANSPORT[@]}" "${user_args[@]}" "--path=$WORDPRESS_PATH" "$@"
    return
  fi
  run_cmd "${WP_CLI_TRANSPORT[@]}" "$@" $WP_ROOT_FLAG --path="$SITE_PATH"
}

# Compose registered files as the actual owner of SITE_PATH. Data Machine
# atomically replaces files in that directory, and its euid detection controls
# whether generated WP-CLI guidance includes --allow-root.
wp_run_as_site_owner() {
  local owner current_user service_home status compose_err
  if [ "${LOCAL_MODE:-false}" = true ]; then
    wp_cli "$@" $WP_ROOT_FLAG
    return $?
  fi

  owner="$(file_owner "$SITE_PATH" 2>/dev/null)" || {
    printf '%s\n' "AGENTS.md compose failed [site_owner_unavailable]: cannot determine SITE_PATH owner; check that SITE_PATH exists and is accessible." >&2
    return 1
  }
  if [ -n "${WP_CODING_AGENTS_COMPOSE_USER:-}" ] && [ "$WP_CODING_AGENTS_COMPOSE_USER" != "$owner" ]; then
    printf 'AGENTS.md compose failed [compose_identity_mismatch]: configured compose identity does not match SITE_PATH owner %s; align WP_CODING_AGENTS_COMPOSE_USER or directory ownership.\n' "$owner" >&2
    return 1
  fi

  if [ "$owner" = root ] && [ -n "${SERVICE_USER:-}" ] && [ "$SERVICE_USER" != root ]; then
    printf '%s\n' 'AGENTS.md compose failed [root_owned_site_for_nonroot_service]: a non-root managed service cannot receive correct non-root guidance from a root-owned SITE_PATH. Assign SITE_PATH to the service/site owner, then re-run upgrade.' >&2
    return 1
  fi

  current_user="$(id -un)"
  if [ "$current_user" = "$owner" ]; then
    wp_cli "$@" $WP_ROOT_FLAG
    return $?
  fi

  if ! command -v sudo >/dev/null 2>&1 || ! sudo -n -H -u "$owner" test -w "$SITE_PATH" >/dev/null 2>&1; then
    printf 'AGENTS.md compose failed [cannot_switch_to_site_owner]: SITE_PATH owner %s is not writable through non-interactive sudo; run upgrade as root or repair ownership/permissions. AGENTS.md was not composed.\n' "$owner" >&2
    return 1
  fi

  # sudo -H selects the target account's HOME; preserve the managed service's
  # configured HOME when the site owner is that service identity.
  service_home=""
  [ "$owner" != "${SERVICE_USER:-}" ] || service_home="${SERVICE_HOME:-}"
  wp_cli_transport_ensure
  compose_err="$(mktemp "${TMPDIR:-/tmp}/wp-coding-agents-compose-err.XXXXXX")"
  if [ -n "$service_home" ]; then
    sudo -n -H -u "$owner" env HOME="$service_home" PATH="$PATH" "${WP_CLI_TRANSPORT[@]}" "$@" >/dev/null 2>"$compose_err"
  else
    sudo -n -H -u "$owner" env PATH="$PATH" "${WP_CLI_TRANSPORT[@]}" "$@" >/dev/null 2>"$compose_err"
  fi
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'AGENTS.md compose failed [compose_command_failed]: WP-CLI composition as SITE_PATH owner %s returned status %s; redacted stderr below names the failing precondition.\n' "$owner" "$status" >&2
    # Surface the actionable diagnostic instead of a bare typed message
    # (#628): when the site root is not writable by the compose identity,
    # Data Machine refuses its atomic temp-file-plus-rename write, and that
    # refusal is exactly what the operator needs to see. Values of
    # credential-shaped KEY=VALUE lines are redacted before display — the
    # bounded-output contract from #642 (compose stderr must never leak
    # secrets into upgrade logs) still holds, so only the diagnostic
    # survives.
    if [ -s "$compose_err" ]; then
      awk '
        {
          line = $0
          low = tolower(line)
          if (low ~ /(credential|password|passwd|secret|token|api_key|apikey)[a-z_]*=/) {
            sub(/=.*/, "=[redacted]", line)
          }
          print line
        }
      ' "$compose_err" | tail -n 20 | sed 's/^/  compose: /' >&2
    fi
  fi
  rm -f "$compose_err"
  return "$status"
}

# Activate a plugin, handling multisite --url= branching.
activate_plugin() {
  local slug="$1"
  if [ "$MULTISITE" = true ]; then
    wp_cmd plugin activate "$slug" --url="$SITE_DOMAIN" || \
      warn "$slug may already be active"
  else
    wp_cmd plugin activate "$slug" || \
      warn "$slug may already be active"
  fi
}

# Install a WordPress plugin from a git repo.
install_plugin() {
  local slug="$1"
  local repo_url="$2"
  local plugin_dir="$SITE_PATH/wp-content/plugins/$slug"

  if [ ! -d "$plugin_dir" ] || [ "$DRY_RUN" = true ]; then
    git_clone_with_retry "$repo_url" "$plugin_dir" || \
      warn "Clone failed for $slug — install will continue without it"
  elif [ -d "$plugin_dir/.git" ]; then
    log "Plugin $slug already exists — pulling latest..."
    run_cmd git -C "$plugin_dir" pull --ff-only 2>/dev/null || \
      warn "Could not pull latest $slug — check for local changes"
  fi

  install_plugin_dependencies "$slug" "$plugin_dir" false

  activate_plugin "$slug"
  fix_ownership "$plugin_dir"
}

# Install/build plugin dependencies. Set force=true after a code update so lockfile
# or asset changes are applied even when vendor/node_modules already exist.
install_plugin_dependencies() {
  local slug="$1"
  local plugin_dir="$2"
  local force="${3:-false}"

  if [ -f "$plugin_dir/composer.json" ] && { [ "$force" = true ] || [ ! -d "$plugin_dir/vendor" ] || [ "$DRY_RUN" = true ]; }; then
    run_cmd env COMPOSER_ALLOW_SUPERUSER=1 composer install \
      --no-dev --no-interaction --working-dir="$plugin_dir" || \
      warn "Composer failed, some $slug features may not work"
  fi
  if [ -f "$plugin_dir/package.json" ] && { [ "$force" = true ] || [ ! -d "$plugin_dir/node_modules" ] || [ "$DRY_RUN" = true ]; }; then
    log "Building $slug JS assets..."
    run_cmd npm install --prefix "$plugin_dir" || \
      warn "npm install failed for $slug"

    # Some plugins' `npm run build` is a wp-env/Docker wrapper around steps
    # we already ran natively (e.g. mcp-adapter's build is just `composer
    # install` inside wp-env). Studio installs don't have Docker, so wp-env
    # fails loudly on the canonical setup path. Skip the build in that
    # case — the host-side composer install above already produced the
    # runtime artifacts.
    local build_script
    build_script=$(jq -r '.scripts.build // ""' "$plugin_dir/package.json" 2>/dev/null)
    if echo "$build_script" | grep -q "wp-env" && ! docker info &>/dev/null; then
      log "Skipping $slug build — script requires wp-env (Docker daemon not reachable)."
    else
      run_cmd npm run build --prefix "$plugin_dir" || \
        warn "npm build failed for $slug — admin pages may not work"
    fi
  fi
}

# Resolve component and legacy releases across every API page. Do not use
# /latest: sibling components in a monorepo share the release list.
github_api_get() {
  local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if command -v gh >/dev/null 2>&1; then
    gh api "$1"
    return
  fi
  local headers=(-H 'Accept: application/vnd.github+json')
  [ -z "$token" ] || headers+=(-H "Authorization: Bearer $token")
  curl --fail --silent --show-error --connect-timeout 10 --max-time 60 \
    "${headers[@]}" "https://api.github.com/$1"
}

plugin_release_zip_resolve() {
  local repo="$1" asset="$2" prefix="$3" page=1 response releases='[]'
  while :; do
    response=$(github_api_get "repos/$repo/releases?per_page=100&page=$page") || return $?
    jq -e 'type == "array"' >/dev/null <<<"$response" || return 1
    [ "$(jq length <<<"$response")" -ne 0 ] || break
    releases=$(jq -cn --argjson old "$releases" --argjson new "$response" '$old + $new') || return 1
    page=$((page + 1))
  done
  # Numeric tuple ordering avoids publication-date and lexicographic ordering.
  jq -er --arg prefix "$prefix" --arg asset "$asset" '
    [.[] | select(.draft == false and .prerelease == false)
      | .tag_name as $tag
      | (if ($tag | startswith($prefix + "-v")) then $tag[($prefix | length) + 2:]
         elif ($tag | startswith("v")) then $tag[1:] else "" end) as $version
      | select($version | test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))
      | {tag: $tag, version: $version, key: ($version | split(".") | map(tonumber)),
         url: ([.assets[] | select(.name == $asset) | .browser_download_url][0])}]
    | sort_by(.key) | last
    | select(.url != null and .url != "")
    | [.version, .tag, .url] | @tsv' <<<"$releases"
}

# Managed plugins pinned by version files under the integration plugin's
# locks/ directory; homeboy.json's dependency_stack keeps those files current.
# Fields: slug, GitHub repo, release asset, release tag prefix.
WP_CODING_AGENTS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN_LOCK_DIR="${PLUGIN_LOCK_DIR:-$WP_CODING_AGENTS_ROOT/carried-plugins/wp-coding-agents-integration/locks}"
PLUGIN_LOCK_MANIFEST=(
  "data-machine Extra-Chill/data-machine data-machine.zip data-machine-v"
  "intelligence Automattic/intelligence intelligence.zip v"
)

# Print "version<TAB>tag<TAB>zip URL<TAB>sha256<TAB>repo" for a locked plugin.
# The SHA-256 is the GitHub release asset's digest for the locked tag.
plugin_lock_resolve() {
  local slug="$1" entry name repo asset prefix version response
  for entry in "${PLUGIN_LOCK_MANIFEST[@]}"; do
    read -r name repo asset prefix <<<"$entry"
    [ "$name" = "$slug" ] && break
    name=''
  done
  [ -n "$name" ] || { warn "Plugin $slug has no release lock"; return 1; }
  version=$(tr -d '[:space:]' < "$PLUGIN_LOCK_DIR/$slug-version") || return 1
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { warn "Invalid $slug lock version: $version"; return 1; }
  response=$(github_api_get "repos/$repo/releases/tags/$prefix$version") || return $?
  jq -er --arg version "$version" --arg tag "$prefix$version" --arg asset "$asset" --arg repo "$repo" '
    [.assets[] | select(.name == $asset)][0]
    | select(.browser_download_url != null and ((.digest // "") | test("^sha256:[0-9a-f]{64}$")))
    | [$version, $tag, .browser_download_url, (.digest | ltrimstr("sha256:")), $repo] | @tsv' <<<"$response"
}

# Write the lock JSON the integration plugin reads, keyed by Update URI.
plugin_lock_write_json() {
  local dest="$1" entry slug lock='{}' version tag url sha repo
  for entry in "${PLUGIN_LOCK_MANIFEST[@]}"; do
    slug="${entry%% *}"
    IFS=$'\t' read -r version tag url sha repo < <(plugin_lock_resolve "$slug") || return 1
    [ -n "$sha" ] || return 1
    lock=$(jq -c --arg uri "https://github.com/$repo" --arg version "$version" --arg url "$url" --arg sha "$sha" \
      '.[$uri] = {version: $version, package: $url, sha256: $sha}' <<<"$lock") || return 1
  done
  mkdir -p "$(dirname "$dest")"
  jq . <<<"$lock" > "$dest"
}

# Finish an installed or packaged copy of the integration plugin: stamp this
# checkout's version (its self-update compares against the latest release)
# and write the lock JSON its updater reads.
integration_plugin_finalize() {
  local main="$1/wp-coding-agents-integration.php" version
  version=$(tr -d '[:space:]' < "$WP_CODING_AGENTS_ROOT/VERSION") || return 1
  sed "s/^ \* Version: .*/ * Version: $version/" "$main" > "$main.tmp" && mv "$main.tmp" "$main" || return 1
  plugin_lock_write_json "$1/locks/plugins.json"
}

# Download a release zip and keep it only when its SHA-256 matches.
plugin_lock_download() {
  local url="$1" sha="$2" dest="$3" actual
  curl --fail --silent --show-error --location --connect-timeout 10 --max-time 300 -o "$dest" "$url" || return $?
  actual=$( (sha256sum "$dest" 2>/dev/null || shasum -a 256 "$dest") | awk '{print $1}')
  if [ "$actual" != "$sha" ]; then
    rm -f "$dest"
    warn "Refusing $url: sha256 $actual does not match locked $sha"
    return 1
  fi
  chmod 644 "$dest"
}

# Install the verified locked zip; the temp dir stays readable for WP-CLI users.
plugin_lock_install() {
  local url="$1" sha="$2" dir status=0
  dir=$(mktemp -d) || return 1
  chmod 755 "$dir"
  plugin_lock_download "$url" "$sha" "$dir/${url##*/}" && wp_cmd plugin install "$dir/${url##*/}" --force || status=$?
  rm -rf "$dir"
  return "$status"
}

# Reads must still execute in dry-run, while all writes use wp_cmd/run_cmd.
plugin_release_installed_version() {
  local DRY_RUN=false
  wp_cmd plugin get "$1" --field=version
}

# Release-zip installs this tool owns. A plugin directory that is neither a git
# checkout nor recorded here was put there by something else (a deploy
# pipeline, wp-admin, a host); upgrades must leave it alone rather than become
# a second writer of the same directory.
PLUGIN_RELEASE_ZIP_OPTION="wp_coding_agents_release_zip_plugins"

plugin_release_zip_owned() {
  local DRY_RUN=false owned
  owned=$(wp_cmd option get "$PLUGIN_RELEASE_ZIP_OPTION" 2>/dev/null) || owned=''
  printf '%s\n' $owned | grep -qx -- "$1"
}

plugin_release_zip_record() {
  local slug="$1" owned
  plugin_release_zip_owned "$slug" && return 0
  owned=$(DRY_RUN=false wp_cmd option get "$PLUGIN_RELEASE_ZIP_OPTION" 2>/dev/null) || owned=''
  wp_cmd option update "$PLUGIN_RELEASE_ZIP_OPTION" "$(printf '%s %s' "$owned" "$slug" | xargs)" >/dev/null
}

install_plugin_from_release_zip() {
  local slug="$1" repo="$2" asset="$3" prefix="$4" resolved tree
  local plugin_dir="$SITE_PATH/wp-content/plugins/$slug"
  if [ -e "$plugin_dir/.git" ]; then
    tree=$(git -C "$plugin_dir" status --porcelain) || return $?
    if [ -n "$tree" ]; then
      warn "Plugin $slug has local changes — skipping release zip install"
      return 0
    fi
  elif [ -d "$plugin_dir" ] && ! plugin_release_zip_owned "$slug"; then
    log "Plugin $slug already installed and managed outside wp-coding-agents — leaving it alone"
    activate_plugin "$slug"
    return 0
  fi
  resolved=$(plugin_release_zip_resolve "$repo" "$asset" "$prefix") || return $?
  local version tag url
  IFS=$'\t' read -r version tag url <<<"$resolved"
  wp_cmd plugin install "$url" --force || return $?
  plugin_release_zip_record "$slug" || warn "Could not record $slug as a wp-coding-agents release-zip install"
  activate_plugin "$slug"
  fix_ownership "$plugin_dir"
}

# Upgrade a release-zip plugin to its locked release, verifying the zip's sha256.
update_plugin_from_release_zip() {
  local slug="$1"
  local plugin_dir="$SITE_PATH/wp-content/plugins/$slug" migration=false
  if [ -e "$plugin_dir/.git" ]; then
    plugin_update_run_phase "$slug" working-tree-inspection git -C "$plugin_dir" status --porcelain || return $?
    if [ -n "$PLUGIN_PHASE_OUTPUT" ]; then
      warn "Plugin $slug has local changes — skipping release zip update"
      return 0
    fi
    migration=true
  elif [ -d "$plugin_dir" ] && ! plugin_release_zip_owned "$slug"; then
    log "Plugin $slug is managed outside wp-coding-agents (not a git checkout or recorded release-zip install) — skipping"
    return 0
  fi
  plugin_update_run_phase "$slug" release-discovery plugin_lock_resolve "$slug" || return $?
  local version tag url sha current='' newest
  IFS=$'\t' read -r version tag url sha _ <<<"$PLUGIN_PHASE_OUTPUT"
  if [ -d "$plugin_dir" ]; then
    plugin_update_run_phase "$slug" installed-version plugin_release_installed_version "$slug" || return $?
    current="$PLUGIN_PHASE_OUTPUT"
    [[ "$current" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { warn "Cannot compare $slug version: $current"; return 1; }
    newest=$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)
    if [ "$newest" = "$current" ] && { [ "$migration" = false ] || [ "$version" != "$current" ]; }; then
      log "Plugin $slug already current ($current); locked release is $version"
      return 0
    fi
  fi
  if [ "$DRY_RUN" = true ]; then
    log "[dry-run] Would install $slug $tag from $url (sha256 $sha) --force (git migration=$migration)"
    return 0
  fi
  # WP-CLI replaces the plugin directory (including .git), not its database
  # records or activation option. Do not deactivate/uninstall during migration.
  plugin_update_run_phase "$slug" release-install plugin_lock_install "$url" "$sha" || return $?
  plugin_update_run_phase "$slug" ownership-record plugin_release_zip_record "$slug" || return $?
  UPDATED_ITEMS+=("$slug $tag")
  PLUGIN_UPDATE_MUTATED=true
  if [ -z "$current" ]; then
    plugin_update_run_phase "$slug" activation activate_plugin "$slug" || return $?
  fi
  plugin_update_run_phase "$slug" ownership-normalization fix_ownership "$plugin_dir" || return $?
}

# Update a git-installed plugin to its latest version tag.
update_plugin_to_latest_tag() {
  local slug="$1"
  local repo_url="$2"
  local plugin_dir="$SITE_PATH/wp-content/plugins/$slug"

  if [ ! -d "$plugin_dir" ]; then
    log "Plugin $slug missing — installing before tag checkout..."
    install_plugin "$slug" "$repo_url"
    [ ! -d "$plugin_dir" ] || PLUGIN_UPDATE_MUTATED=true
  fi

  if [ ! -d "$plugin_dir/.git" ]; then
    warn "Plugin $slug is not a git checkout — skipping tagged release update"
    return 0
  fi

  if [ "$DRY_RUN" = true ]; then
    echo -e "${BLUE}[dry-run]${NC} git -C $plugin_dir fetch --tags --force origin"
    echo -e "${BLUE}[dry-run]${NC} git -C $plugin_dir checkout --detach <latest-tag>"
    echo -e "${BLUE}[dry-run]${NC} Would rebuild dependencies for $slug if composer.json/package.json exist"
    return 0
  fi

  local phase_status
  if plugin_update_run_phase "$slug" working-tree-inspection git -C "$plugin_dir" status --porcelain; then
    :
  else
    phase_status=$?
    warn "Could not inspect the $slug working tree"
    return "$phase_status"
  fi
  if [ -n "$PLUGIN_PHASE_OUTPUT" ]; then
    warn "Plugin $slug has local changes — skipping tagged release update"
    return 0
  fi

  if plugin_update_run_phase "$slug" tag-fetch git -C "$plugin_dir" fetch --tags --force origin; then
    :
  else
    phase_status=$?
    warn "Could not fetch tags for $slug"
    return "$phase_status"
  fi

  local latest_tag
  if plugin_update_run_phase "$slug" tag-discovery git -C "$plugin_dir" tag --sort=-v:refname; then
    :
  else
    phase_status=$?
    warn "Could not inspect tags for $slug"
    return "$phase_status"
  fi
  latest_tag=$(printf '%s\n' "$PLUGIN_PHASE_OUTPUT" | grep -E '^v?[0-9]' | head -n 1)
  if [ -z "$latest_tag" ]; then
    warn "No version tags found for $slug — skipping"
    return 1
  fi

  local current_ref
  if plugin_update_run_phase "$slug" current-release bash -c \
      'git -C "$1" describe --tags --exact-match 2>/dev/null || git -C "$1" rev-parse --short HEAD' _ "$plugin_dir"; then
    current_ref="$PLUGIN_PHASE_OUTPUT"
  else
    phase_status=$?
    warn "Could not identify the installed release for $slug"
    return "$phase_status"
  fi

  if [ "$current_ref" = "$latest_tag" ]; then
    log "Plugin $slug already at latest tag ($latest_tag)"
  else
    log "Updating plugin $slug: $current_ref → $latest_tag"
    if plugin_update_run_phase "$slug" release-checkout git -C "$plugin_dir" checkout --detach "$latest_tag"; then
      :
    else
      phase_status=$?
      warn "Could not checkout $latest_tag for $slug"
      return "$phase_status"
    fi
    UPDATED_ITEMS+=("$slug $latest_tag")
    PLUGIN_UPDATE_MUTATED=true
  fi

  install_plugin_dependencies_bounded "$slug" "$plugin_dir" || return $?
  plugin_update_run_phase "$slug" ownership-normalization fix_ownership "$plugin_dir" || return $?
}

install_plugin_dependencies_bounded() {
  local slug="$1" plugin_dir="$2"
  if [ -f "$plugin_dir/composer.json" ]; then
    plugin_update_run_phase "$slug" composer-install env COMPOSER_ALLOW_SUPERUSER=1 composer install \
      --no-dev --no-interaction --working-dir="$plugin_dir" || return $?
  fi
  if [ -f "$plugin_dir/package.json" ]; then
    log "Building $slug JS assets..."
    plugin_update_run_phase "$slug" npm-install npm install --prefix "$plugin_dir" || return $?
    plugin_update_run_phase "$slug" build-script-inspection jq -r '.scripts.build // ""' "$plugin_dir/package.json" || return $?
    local build_script="$PLUGIN_PHASE_OUTPUT"
    if printf '%s' "$build_script" | grep -q "wp-env"; then
      if ! command -v docker >/dev/null 2>&1; then
        log "Skipping $slug build — script requires wp-env (Docker is not installed)."
      elif plugin_update_run_phase "$slug" docker-readiness docker info; then
        plugin_update_run_phase "$slug" npm-build npm run build --prefix "$plugin_dir" || return $?
      else
        log "Skipping $slug build — script requires wp-env (Docker daemon not reachable within the plugin phase deadline)."
      fi
    else
      plugin_update_run_phase "$slug" npm-build npm run build --prefix "$plugin_dir" || return $?
    fi
  fi
}

# Normalize web-tree ownership or group permissions (no-op in local mode).
fix_ownership() {
  if [ "$LOCAL_MODE" = false ]; then
    if [ "$(id -u)" -eq 0 ]; then
      run_cmd chown -R www-data:www-data "$1"
    elif [ "$DRY_RUN" = true ]; then
      echo -e "${BLUE}[dry-run]${NC} normalize group-writable permissions for $1"
    else
      service_dir_normalize_perms "$1"
    fi
  fi
}

install_extra_plugins() {
  if [ -z "${EXTRA_PLUGINS:-}" ]; then
    return
  fi

  log "Installing extra plugins..."
  for entry in $EXTRA_PLUGINS; do
    slug="${entry%%:*}"
    url="${entry#*:}"
    if [ -z "$slug" ] || [ -z "$url" ]; then
      warn "Skipping malformed EXTRA_PLUGINS entry: $entry"
      continue
    fi
    install_plugin "$slug" "$url"
  done
}

setup_database() {
  if [ "$MODE" = "fresh" ]; then
    log "Phase 2: Configuring database..."
    run_cmd mysql -e "CREATE DATABASE IF NOT EXISTS $DB_NAME;"
    run_cmd mysql -e "CREATE USER IF NOT EXISTS '$DB_USER'@'localhost' IDENTIFIED BY '$DB_PASS';"
    run_cmd mysql -e "GRANT ALL PRIVILEGES ON $DB_NAME.* TO '$DB_USER'@'localhost';"
    run_cmd mysql -e "FLUSH PRIVILEGES;"
  else
    log "Phase 2: Using existing database"
  fi
}

install_wordpress() {
  if [ "$MODE" = "fresh" ]; then
    log "Phase 3: Installing WordPress..."
    run_cmd mkdir -p "$SITE_PATH"
    if [ "$DRY_RUN" = false ]; then
      cd "$SITE_PATH"
    fi

    if [ ! -f wp-config.php ] || [ "$DRY_RUN" = true ]; then
      wp_cli_transport_ensure
      run_cmd "${WP_CLI_TRANSPORT[@]}" core download --allow-root
      run_cmd "${WP_CLI_TRANSPORT[@]}" config create --allow-root \
        --dbname="$DB_NAME" --dbuser="$DB_USER" --dbpass="$DB_PASS" --dbhost="localhost"
      run_cmd "${WP_CLI_TRANSPORT[@]}" core install --allow-root \
        --url="https://$SITE_DOMAIN" --title="My Site" \
        --admin_user="$WP_ADMIN_USER" --admin_password="$WP_ADMIN_PASS" \
        --admin_email="$WP_ADMIN_EMAIL"
    fi
    run_cmd chown -R www-data:www-data "$SITE_PATH"
  else
    log "Phase 3: Using existing WordPress at $SITE_PATH"
    if [ "$DRY_RUN" = false ]; then
      cd "$SITE_PATH"
    fi
  fi
}

setup_multisite() {
  if [ "$MULTISITE" = true ] && [ "$MODE" = "fresh" ]; then
    log "Phase 3.5: Converting to WordPress Multisite ($MULTISITE_TYPE)..."

    if [ "$MULTISITE_TYPE" = "subdomain" ]; then
      wp_cli_transport_ensure
      run_cmd "${WP_CLI_TRANSPORT[@]}" core multisite-convert --subdomains --allow-root --path="$SITE_PATH"
    else
      wp_cli_transport_ensure
      run_cmd "${WP_CLI_TRANSPORT[@]}" core multisite-convert --allow-root --path="$SITE_PATH"
    fi

    log "Multisite conversion complete"
  elif [ "$MULTISITE" = true ] && [ "$MODE" = "existing" ]; then
    log "Phase 3.5: Existing multisite detected — skipping conversion"
  fi
}

# Moved here from lib/infrastructure.sh, which setup.sh sources and upgrade.sh
# does not. The service-identity migration called this behind a
# `declare -F` guard, so on an upgrade the function did not exist, the guard
# silently skipped it, and wp-config.php was left group-writable by the blanket
# `chmod -R g+w` that runs just before. A guard around a function you REQUIRE
# converts a missing dependency into silent breakage; the call site is now
# unconditional and this lives where every caller already sources it.
# Restrict the credentials file after the site-wide grant (issue #302).
#
# The recursive `chmod -R g+w` above exists so the service user — a member of
# www-data — can edit themes and plugins. Applied to the whole site path it
# also sweeps in wp-config.php, which holds the database credentials, salts,
# and auth keys. That leaves the file world-readable (any local account can
# read the credentials) and agent-writable (the coding agent can rewrite the
# site's database connection), neither of which the agent needs.
#
# 0640 owned by www-data keeps PHP-FPM and nginx working — both run as
# www-data on a standard provision — while removing world read and group
# write. Applied unconditionally so re-running provisioning corrects a mode
# an earlier install left loosened, rather than only fixing fresh sites.
harden_wp_config_permissions() {
  local site_path="$1"
  local config="$site_path/wp-config.php"

  if [ "$DRY_RUN" != true ] && [ ! -f "$config" ]; then
    return 0
  fi

  run_cmd chown www-data:www-data "$config"
  local mode=640
  if printf '%s\n' "${OWNED_WRITABLE:-}" | tr ' ' '\n' | grep -qx 'wp-config.php'; then
    mode=660
  fi
  run_cmd chmod "$mode" "$config"
}

# Restore setup's shared webroot contract after directory-mode drift (#644).
# AGENTS.md composition needs an atomic rename at the root. Only add group
# write to this directory; preserve ownership, special bits, and all children.
ensure_site_root_group_write() {
  local site_path="$1"
  SITE_ROOT_GROUP_WRITE_CHANGED=0
  SITE_ROOT_GROUP_WRITE_REPAIR_REQUIRED=false
  SITE_ROOT_GROUP_WRITE_REPAIR_COMMAND=""
  [ -n "$site_path" ] && [ -d "$site_path" ] || return 0

  local mode
  mode="$(file_mode "$site_path" 2>/dev/null || true)"
  case "${mode: -2:1}" in
    2|3|6|7) return 0 ;;  # group digit already carries write
  esac
  [ -n "$mode" ] || return 0

  local owner_id euid
  owner_id="$(file_owner_id "$site_path" 2>/dev/null || true)"
  euid="$(id -u)"
  if [ "$euid" -eq 0 ] || [ "$owner_id" = "$euid" ]; then
    run_cmd chmod g+w "$site_path"
    if [ "${DRY_RUN:-false}" != true ]; then
      SITE_ROOT_GROUP_WRITE_CHANGED=1
      log "[site-root] re-asserted group-write on $site_path (was $mode)"
    fi
    return 0
  fi

  SITE_ROOT_GROUP_WRITE_REPAIR_REQUIRED=true
  SITE_ROOT_GROUP_WRITE_REPAIR_COMMAND="sudo chmod g+w $(printf '%q' "$site_path")"
  local owner
  owner="$(file_owner "$site_path" 2>/dev/null || true)"
  [ -n "$owner" ] || owner="uid $owner_id"
  warn "[site-root] $site_path (mode $mode, owner $owner) is not group-writable; the service identity cannot write files at the site root (#644)."
  warn "[site-root] one-time repair: $SITE_ROOT_GROUP_WRITE_REPAIR_COMMAND"
  printf '{"status":"root_repair_required","component":"site_root_group_write","paths":["%s"],"repair_command":"%s"}\n' \
    "$(json_escape "$site_path")" \
    "$(json_escape "$SITE_ROOT_GROUP_WRITE_REPAIR_COMMAND")"
  return 0
}
