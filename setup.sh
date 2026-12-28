#!/bin/bash
#
# wp-coding-agents setup script
# Bootstrap WordPress + Data Machine + a coding agent on a VPS or local machine
# with a pluggable chat interface layer and auto-discovered runtime modules.
#
# Usage:
#   Fresh VPS:        SITE_DOMAIN=example.com ./setup.sh
#   Existing WP:      EXISTING_WP=/var/www/mysite ./setup.sh --existing
#   Local (macOS):    EXISTING_WP=/path/to/wordpress ./setup.sh --local
#   Without Discord:  ./setup.sh --no-chat
#
# Data Machine is the substrate wp-coding-agents composes on top of — memory
# files (SOUL/MEMORY/USER/RULES/SITE), auto-composed AGENTS.md,
# MCP surface. Workspace policy and repository authority belong to
# wp-coding-agents. Installed by default.
#

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Credential pool host role (#1007): a host that runs only `roadie credentials
# serve`, with no WordPress install. It has its own flags; see
# lib/roadie-pool-host.sh.
for _pool_arg in "$@"; do
  if [ "$_pool_arg" = --roadie-pool-host ]; then
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/lib/roadie-pool-host.sh"
    roadie_pool_host_main setup "$@"
    exit $?
  fi
done

# Source shared modules
for lib in common grants detect install-source source-policy owned-source-discovery agent-state-ownership desired-state-reconciler convergence-orchestrator integration-adapters runtime-guidance-desired-state bridge-service-adapters wordpress external-wordpress infrastructure data-machine carried-plugins homeboy ai-gateway skills summary cli-transport inbound-event-bridge runtime-sessions runtime-model wordpress-chat cli-channel runtime-signature runtime-guard source-reconcile agents-md-guidance systems-capabilities self-upgrade php-upgrade codebox-database composer-provision; do
  source "$SCRIPT_DIR/lib/${lib}.sh"
done

# Bridge dispatcher — auto-discovers bridges/*.sh. Adding a new bridge is
# "drop a file in bridges/" — no edit here.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/bridges/_dispatch.sh"

# Guidance dispatcher — auto-discovers guidance/*.sh AGENTS.md section units.
# Adding a section is "drop a file in guidance/" — no edit here.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/guidance/_dispatch.sh"
source "$SCRIPT_DIR/services/datamachine-worker.sh"
source "$SCRIPT_DIR/services/homeboy-daemon.sh"
source "$SCRIPT_DIR/services/wordpress-service.sh"


# ============================================================================
# Parse arguments
# ============================================================================

MODE="fresh"
LOCAL_MODE=false
SKIP_DEPS=false
SKIP_SSL=false
INSTALL_CHAT=true
INSTALL_DATA_MACHINE=true
CHAT_BRIDGE=""
SHOW_HELP=false
DRY_RUN=false
RUN_AS_ROOT=true
SERVICE_USER_FORCED=false
MULTISITE=false
MULTISITE_TYPE="subdirectory"
INSTALL_SKILLS=true
SKILLS_ONLY=false
RUNTIME_ONLY=false
WITH_HOMEBOY=false
WITH_AI_GATEWAY=false
ROTATE_AI_GATEWAY_TOKEN=false
WORDPRESS_SERVICE_REQUEST=""
WORDPRESS_SERVICE_HOST="${WORDPRESS_SERVICE_HOST:-}"
WORDPRESS_SERVICE_PORT="${WORDPRESS_SERVICE_PORT:-}"
WORDPRESS_SERVICE_WORKERS="${WORDPRESS_SERVICE_WORKERS:-}"
HOMEBOY_MODE="auto"
SOURCE_MODE=""
SOURCE_MODE_EXPLICIT=false
WORKSPACE_REPOSITORY_CLONES=""
WORKSPACE_REPOSITORIES_EXPLICIT=false
OWNED_SOURCES=""
OWNED_SOURCES_EXPLICIT=false
OWNED_WRITABLE=""
OWNED_WRITABLE_EXPLICIT=false
SOURCE_LOG_PATHS=""
SOURCE_LOG_PATHS_EXPLICIT=false
HOMEBOY_PROJECT_ID="${HOMEBOY_PROJECT_ID:-}"
IS_STUDIO=false
EXTERNAL_WORDPRESS=false
initialize_roadie_overrides

while [[ $# -gt 0 ]]; do
  case $1 in
    --skills-only)
      SKILLS_ONLY=true
      INSTALL_SKILLS=true
      shift
      ;;
    --existing)
      MODE="existing"
      shift
      ;;
    --wp-path)
      MODE="existing"
      EXISTING_WP="$2"
      shift 2
      ;;
    --external-wordpress)
      EXTERNAL_WORDPRESS=true
      MODE="existing"
      LOCAL_MODE=true
      SKIP_DEPS=true
      SKIP_SSL=true
      RUN_AS_ROOT=false
      shift
      ;;
    --runtime-project-root)
      RUNTIME_PROJECT_ROOT="$2"
      shift 2
      ;;
    --wordpress-path)
      WORDPRESS_PATH="$2"
      shift 2
      ;;
    --wordpress-user)
      WORDPRESS_USER="$2"
      shift 2
      ;;
    --wordpress-mount)
      WORDPRESS_MOUNT="$2"
      shift 2
      ;;
    --context-file)
      EXTERNAL_WORDPRESS_CONTEXT_FILE="$2"
      shift 2
      ;;
    --host-guidance)
      HOST_GUIDANCE_FILE="$2"
      shift 2
      ;;
    --local)
      LOCAL_MODE=true
      MODE="existing"
      SKIP_DEPS=true
      SKIP_SSL=true
      RUN_AS_ROOT=false
      shift
      ;;
    --skip-deps)
      SKIP_DEPS=true
      shift
      ;;
    --no-data-machine)
      INSTALL_DATA_MACHINE=false
      shift
      ;;
    --no-chat)
      INSTALL_CHAT=false
      shift
      ;;
    --chat)
      CHAT_BRIDGE="$2"
      shift 2
      ;;
    --skip-ssl)
      SKIP_SSL=true
      shift
      ;;
    --root)
      RUN_AS_ROOT=true
      SERVICE_USER_FORCED=true
      shift
      ;;
    --non-root)
      RUN_AS_ROOT=false
      SERVICE_USER_FORCED=true
      shift
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --multisite)
      MULTISITE=true
      shift
      ;;
    --subdomain)
      MULTISITE_TYPE="subdomain"
      shift
      ;;
    --no-skills)
      INSTALL_SKILLS=false
      shift
      ;;
    --with-homeboy)
      HOMEBOY_MODE="enabled"
      WITH_HOMEBOY=true
      shift
      ;;
    --agent-tmpdir)
      AGENT_TMPDIR_REQUEST="$2"
      shift 2
      ;;
    --with-datamachine-worker)
      DATAMACHINE_WORKER_REQUEST=enabled
      shift
      ;;
    --with-wordpress-service)
      WORDPRESS_SERVICE_REQUEST=enabled
      shift
      ;;
    --no-wordpress-service)
      WORDPRESS_SERVICE_REQUEST=disabled
      shift
      ;;
    --wordpress-service-host)
      WORDPRESS_SERVICE_HOST="$2"
      shift 2
      ;;
    --wordpress-service-port)
      WORDPRESS_SERVICE_PORT="$2"
      shift 2
      ;;
    --wordpress-service-workers)
      WORDPRESS_SERVICE_WORKERS="$2"
      shift 2
      ;;
    --no-datamachine-worker)
      DATAMACHINE_WORKER_REQUEST=disabled
      shift
      ;;
    --with-ai-gateway)
      WITH_AI_GATEWAY=true
      shift
      ;;
    --ai-gateway-provider)
      AI_GATEWAY_ROUTE_PROVIDER="$2"
      shift 2
      ;;
    --ai-gateway-model)
      AI_GATEWAY_ROUTE_MODEL="$2"
      shift 2
      ;;
    --ai-gateway-api-model)
      AI_GATEWAY_API_MODEL_ID="$2"
      shift 2
      ;;
    --rotate-ai-gateway-token)
      ROTATE_AI_GATEWAY_TOKEN=true
      shift
      ;;
    --wordpress-chat-agent)
      WORDPRESS_CHAT_AGENT="$2"
      shift 2
      ;;
    --no-wordpress-chat)
      WORDPRESS_CHAT_DISABLE=true
      shift
      ;;
    --self-upgrade-users)
      SELF_UPGRADE_USERS="$2"
      shift 2
      ;;
    --host-config-repo)
      HOST_CONFIG_REPO="$2"
      shift 2
      ;;
    --host-config-path)
      HOST_CONFIG_PATH="$2"
      shift 2
      ;;
    --host-config-ref)
      HOST_CONFIG_REF="$2"
      shift 2
      ;;
    --no-homeboy)
      HOMEBOY_MODE="disabled"
      shift
      ;;
    --homeboy-project-id)
      HOMEBOY_PROJECT_ID="$2"
      shift 2
      ;;
    --runtime-only)
      RUNTIME_ONLY=true
      MODE="existing"
      shift
      ;;
    --runtime|--runtime=*)
      error "--runtime was removed with OpenCode (#751). Pi is the only runtime."
      ;;
    --source-mode|--posture)
      SOURCE_MODE="$2"
      SOURCE_MODE_EXPLICIT=true
      shift 2
      ;;
    --workspace-repository)
      source_policy_begin_workspace_repository_declarations
      source_policy_add_workspace_repository "$2"
      shift 2
      ;;
    --workspace-repository-clone)
      source_policy_begin_workspace_repository_declarations
      source_policy_add_workspace_repository_clone "$2" "$3"
      shift 3
      ;;
    --not-owned)
      owned_discovery_add_exclusion "$2"
      shift 2
      ;;
    --owned-source|--managed-source)
      OWNED_SOURCES="${OWNED_SOURCES}${OWNED_SOURCES:+ }$2"
      OWNED_SOURCES_EXPLICIT=true
      shift 2
      ;;
    --owned-writable|--managed-writable)
      OWNED_WRITABLE="${OWNED_WRITABLE}${OWNED_WRITABLE:+ }$2"
      OWNED_WRITABLE_EXPLICIT=true
      shift 2
      ;;
    --log-path)
      SOURCE_LOG_PATHS="${SOURCE_LOG_PATHS}${SOURCE_LOG_PATHS:+ }$2"
      SOURCE_LOG_PATHS_EXPLICIT=true
      shift 2
      ;;
    --systems-capabilities)
      SYSTEMS_CAPABILITIES_PROFILE="$2"
      shift 2
      ;;
    --agent-slug)
      AGENT_SLUG="$2"
      AGENT_SLUG_EXPLICIT=true
      shift 2
      ;;
    --agent-name)
      AGENT_NAME="$2"
      shift 2
      ;;
    --kimaki-unit|--kimaki-data-dir|--kimaki-lock-port)
      error "$1 was renamed to ${1/kimaki/roadie} (Kimaki was replaced by Roadie)."
      ;;
    --roadie-unit)
      ROADIE_UNIT="$2"
      ROADIE_UNIT_EXPLICIT=true
      shift 2
      ;;
    --roadie-data-dir)
      ROADIE_DATA_DIR="$2"
      ROADIE_DATA_DIR_EXPLICIT=true
      shift 2
      ;;
    --roadie-lock-port)
      ROADIE_LOCK_PORT="$2"
      ROADIE_LOCK_PORT_EXPLICIT=true
      shift 2
      ;;
    --roadie-pool-url)
      ROADIE_POOL_URL="$2"
      ROADIE_POOL_URL_EXPLICIT=true
      shift 2
      ;;
    --roadie-send-listen)
      ROADIE_SEND_LISTEN="$2"
      ROADIE_SEND_LISTEN_EXPLICIT=true
      shift 2
      ;;
    --roadie-report-channel|--roadie-report-permissions)
      roadie_report_set_option "$1" "${2:-}"
      shift 2
      ;;
    --no-roadie-report-permissions|--no-roadie-report)
      roadie_report_set_option "$1"
      shift
      ;;
    --help|-h)
      SHOW_HELP=true
      shift
      ;;
    *)
      shift
      ;;
  esac
done

systems_capabilities_validate_profile

if [ "$SHOW_HELP" = true ]; then
  cat << HELP
wp-coding-agents setup script

Bootstrap WordPress + Data Machine + a coding agent on a VPS or local machine,
with a pluggable chat bridge for talking to your agent.


USAGE:
  Fresh VPS:          SITE_DOMAIN=example.com ./setup.sh
  Existing WordPress: EXISTING_WP=/var/www/mysite ./setup.sh --existing
  Local (macOS/Linux): EXISTING_WP=/path/to/wordpress ./setup.sh --local

OPTIONS:
  --existing         Add agent to existing WordPress (skip WP install)
  --wp-path <path>   Path to WordPress root (implies --existing)
  --external-wordpress Attach a local runtime to WordPress through a supplied control transport
  --runtime-project-root <path>
                      Local runtime root for config, skills, and projected context
  --wordpress-path <path>
                      WordPress-side path passed only to the control transport
  --wordpress-user <user>
                      Optional WordPress user passed only to the control transport
  --wordpress-mount <path>
                      Optional local directory where --wordpress-path is mounted
  --context-file <path>
                      With --external-wordpress, project this already-fetched
                      context instead of fetching it through the transport: the
                      JSON array 'wp datamachine memory injectable-files
                      --with-content --format=json' prints
  --host-guidance <file>
                      With --external-wordpress, render this Markdown file
                      (absolute, readable path) into the generated AGENTS.md
                      as a "### Host" section, as opaque host-written text
  --local            Local machine mode (skip infrastructure: no apt, nginx,
                     systemd, SSL, service users). Works with any local
                     WordPress install (Studio, MAMP, manual, etc.)
   --source-mode <name>
                     Where the agent's code changes land. These are two shapes,
                     not two levels — neither is "more access" than the other.
                      workspace (default): installed source is read-only
                        reference and every change goes through declared
                        repositories, git, and GitHub. Recorded by review.
                     owned: the agent edits the site's own declared components
                       in place; no workspace, no git, no GitHub, and
                        repository workspace is not used. Recorded by the
                       operator's out-of-band capture. For managed agentic
                       hosting.
                     Recorded on the install so upgrades converge without
                     repeating the flag. (--posture is accepted as a
                      deprecated alias; engineering=workspace, managed=owned.)
   --workspace-repository <absolute-git-checkout>
                       Declares a repository authority for workspace mode.
                       Repeatable; no repository path is inferred.
   --workspace-repository-clone <git-remote> <absolute-destination>
                       Declares a primary checkout, cloning it first when the
                       destination is missing. Repeatable. An existing
                       checkout is declared as it stands and never
                       overwritten. Setup-only: the checkout is
                       operator-owned afterwards and upgrade never revisits it.
  --not-owned <slug> Plugin or theme slug that is NOT the site's despite
                     classifying as owned — a premium or vendor plugin,
                     typically. Repeatable. Recorded on the install.
  --owned-source <path>
                     wp-content path this site owns and the agent may edit
                     under --source-mode owned. Repeatable. Must be a plugin or
                     theme directory, e.g.
                     wp-content/themes/acme or wp-content/plugins/acme-core.
                     Everything not declared stays read-only, including
                      third-party plugins. Declare exactly what the operator's
                      harvest captures.
   --owned-writable <path>
                      Re-open a denied path without claiming it is captured.
                      wp-config.php is supported in workspace or owned mode;
                      explicit opt-in uses www-data:www-data mode 0660.
  --agent-slug <s>   Override Data Machine agent slug (default: derived from domain)
  --agent-name <n>   Override Data Machine agent display name (default: blogname)
  --roadie-unit <u>  Roadie systemd unit (default: roadie.service)
  --roadie-data-dir <path>
                     Roadie state directory (default: <service-home>/.roadie)
  --roadie-lock-port <port>
                     Roadie lock port (default: Roadie's built-in default)
  --roadie-pool-url <url>
                     Bill through a remote credential pool host
                     (roadie credentials serve). The client key comes from
                     ROADIE_POOL_KEY (env, never argv) or an existing
                     <secrets>/pool-key file. An optional admin client key
                     (client add <name> --admin) from ROADIE_POOL_ADMIN_KEY
                     or <secrets>/pool-admin-key lets /credentials and /login
                     manage the host's accounts. Pass "local" to return to
                     the bot's own pool.
  --roadie-pool-host --roadie-pool-listen <host>:<port>
                     Install this host as the credential pool host itself
                     (roadie credentials serve at the pinned Roadie), with no
                     WordPress install. Adopts an existing roadie-pool unit.
                     See ./setup.sh --roadie-pool-host --help.
  --roadie-report-channel <id>
                      Enable Roadie issue reporting to a Discord channel (digits only)
  --roadie-report-permissions <value>
                      Report-session policy: inherit or comma-separated tool[:pattern]:action rules
  --no-roadie-report-permissions
                      Clear the permissions override (default: *:deny), keeping the report channel
  --no-roadie-report  Clear both persisted Roadie issue reporting settings
  --roadie-send-listen <host>:<port>
                     Serve a send-only listener (POST /roadie/send, GET
                     /health; same send token) so a runner on another
                     machine can deliver Homeboy notifications. IPv6 as
                     [addr]:port. Kept from the existing unit or plist on
                     re-render; unset renders no listener.
  --no-data-machine  Skip Data Machine, Intelligence and agent provisioning
  --no-chat          Skip the chat bridge
  --chat <bridge>    Chat bridge to install. The only bridge is roadie (Discord),
                     installed by default for the pi runtime
  --skip-deps        Skip apt package installation
  --multisite        Convert to WordPress Multisite (subdirectory by default)
  --subdomain        Use subdomain multisite (requires wildcard DNS; use with --multisite)
  --no-skills        Accepted for compatibility (no skills are installed)
  --systems-capabilities managed-vps
                       Opt in to root-managed journald and debug-log rotation on
                       a VPS.
  --with-homeboy     Create/update a Homeboy project and install/verify the
                       WordPress Homeboy extension
  --agent-tmpdir <path>
                      Put agent scratch (TMPDIR) at <path>, e.g. a workspace
                      volume, with files older than 3 days aged out
  --with-datamachine-worker
                      Opt in to a managed service that runs one bounded Data
                      Machine worker pass every two minutes. This does not run
                      generic WP-Cron events.
  --no-datamachine-worker
                      Disable the worker and remove its managed service state.
  --with-wordpress-service
                      Run this local WordPress site with a managed macOS
                      launchd service backed by \`wp server\`.
  --no-wordpress-service
                      Disable and remove the managed local WordPress service.
  --wordpress-service-host <host>
                      Bind host for the local service (default: 127.0.0.1).
  --wordpress-service-port <port>
                      Bind port for the local service (default: 8080).
  --wordpress-service-workers <n>
                      Concurrent PHP workers for the local service (default: 4).
                      One slow request no longer blocks every page.
  --with-ai-gateway  Opt in to WP AI Gateway setup for Pi (Roadie sessions).
                     Installs/activates the gateway/provider stack, configures
                     the gateway route, mints/reuses a gateway token, merges a
                     gateway provider into Pi's models.json, and points the
                     Roadie unit's ROADIE_PI_MODEL at it. Without the flag, Pi
                     stays on Roadie's credential pool. An existing
  --ai-gateway-provider <id>
                     Backend WordPress AI Client provider for site-default
                     routing (default: openai)
  --ai-gateway-model <id>
                      Backend provider model for site-default routing
                      (default: gpt-4o-mini)
  --ai-gateway-pi-provider <id>
                      Provider identity shown by Pi
                      (default: wp-ai-gateway)
  --ai-gateway-pi-model <id>
                      Model identity shown by Pi
                      (default: site-default)
  --ai-gateway-api-model <id>
                      Model ID sent to WP AI Gateway (default: the Pi
                      model identity)
  --rotate-ai-gateway-token
                      Mint a new gateway token instead of reusing the existing
                      .wp-coding-agents/wp-ai-gateway.env value
  --wordpress-chat-agent <slug>
                      Opt in to WordPress-native chat for one agent: writes the
                      runtime-chat adapter config (agent slug -> runtime ID),
                      mints and reuses a shared signing secret in a 0600 env
                      file, runs the inbound-event-connector as a managed
                      service next to Roadie, adds wordpress to the Roadie
                      platform list, and ensures a wordpress:<context> channel
                      entry. Recorded durably; upgrades converge without
                      repeating the flag.
  --no-wordpress-chat
                      Disable WordPress-native chat: stop and remove the
                      inbound-event-connector service, delete the durable env
                      file, and drop wordpress from the Roadie platform list.
  --self-upgrade-users <users>
                      Grant self-upgrade start/status to existing local accounts
                      (comma/space-separated; default empty, not persisted).
  --host-config-repo <git-url>
  --host-config-path <path-in-repo>
  --host-config-ref <branch>
                      Record where the agent self-upgrade reads host-declared
                      opt-in flags from: a reviewed git repo fetched into a
                      root-owned bare mirror and read at the merged ref
                      (default main), never a working tree. Persisted in
                      /etc/wp-coding-agents/self-upgrade.conf across upgrades.
  --no-homeboy       Skip Homeboy project setup, even if homeboy is installed
  --homeboy-project-id <id>
                     Override Homeboy project ID (default: agent/site slug)
  --skills-only      Only remove retired managed skills from an existing site
  --runtime-only     Only run runtime setup on an existing agent install
  --skip-ssl         Skip SSL/HTTPS configuration
  --root             Run agent as root (default in workspace mode)
  --non-root         Run agent as dedicated service user (pi;
                     default in owned mode). Agent state written by a
                     root-run setup is handed to this user.
  --dry-run          Print commands without executing
  --help, -h         Show this help

ENVIRONMENT VARIABLES:
  SITE_DOMAIN        Domain for fresh install (required)
  SITE_PATH          WordPress path (default: /var/www/\$SITE_DOMAIN)
  EXISTING_WP        Path to existing WordPress (required with --existing)
  DB_NAME            Database name (fresh install only)
  DB_USER            Database user (fresh install only)
  DB_PASS            Database password (auto-generated if not set)
  AGENT_SLUG         Override agent slug (default: derived from domain)
  AGENT_NAME         Override agent display name (default: blogname)
  HOMEBOY_PROJECT_ID Override Homeboy project ID (default: agent/site slug)
  HOMEBOY_SERVER_ID  Homeboy server ID for VPS project registration
  AI_GATEWAY_ROUTE_PROVIDER  Backend provider used by --with-ai-gateway
  AI_GATEWAY_ROUTE_MODEL     Backend model used by --with-ai-gateway
  AI_GATEWAY_PROVIDER_ID     Provider identity shown by Pi
  AI_GATEWAY_MODEL_ID        Model identity shown by Pi
  AI_GATEWAY_API_MODEL_ID    Model ID sent to WP AI Gateway
  AI_GATEWAY_SITE_URL        Public site URL for OPENAI_BASE_URL override
  ROADIE_BOT_TOKEN          Discord bot token (stored in a root-managed token
                            file; skips interactive setup)
  ROADIE_UNIT               Roadie systemd unit (default: roadie.service)
  ROADIE_DATA_DIR           Roadie state directory
  ROADIE_LOCK_PORT          Roadie lock port
  ROADIE_PI_MODEL           Pi model for Roadie sessions (provider/model);
                            default: Pi's settings.json defaultModel
  ROADIE_PI_TITLE_MODEL     Small Pi model for thread titles (provider/model);
                            default: the session model
  EXTRA_PLUGINS      Space-separated slug:url pairs for additional plugins
  MCP_SERVERS        JSON object merged into runtime config (requires jq)
  WP_CLI_TRANSPORT_JSON
                     Explicit WP-CLI argv JSON (e.g., '["studio","wp"]')
  WP_CMD             Legacy command-string input; parsed once into argv
  WP_CONTROL_TRANSPORT_JSON  JSON argv array used by --external-wordpress
  WP_CONTROL_WORKER_TRANSPORT_JSON
                             Optional JSON argv array the warm WP-CLI worker
                             boots through (default: WP_CONTROL_TRANSPORT_JSON)
  SITE_EXEC_TRANSPORT_JSON   Optional JSON argv array that runs a command on the
                             WordPress host, for --external-wordpress
  HOMEBOY_EXTENSIONS_SOURCE  Homeboy extensions git URL/path
                     (default: https://github.com/Extra-Chill/homeboy-extensions.git)

MIGRATION WORKFLOW:
  1. On old server: Export database and wp-content
     mysqldump dbname > backup.sql
     tar -czf wp-content.tar.gz wp-content/

  2. On new VPS: Import and run setup
     mysql dbname < backup.sql
     tar -xzf wp-content.tar.gz -C /var/www/mysite/
     EXISTING_WP=/var/www/mysite ./setup.sh --existing
HELP
  exit 0
fi

# ============================================================================
# Runtime resolution
# ============================================================================


# Roadie is the only chat bridge.
if [ "$INSTALL_CHAT" = true ]; then
  CHAT_BRIDGE="${CHAT_BRIDGE:-roadie}"
  [ "$CHAT_BRIDGE" = roadie ] || error "Unsupported chat bridge '$CHAT_BRIDGE'. The only bridge is roadie."
fi

# ============================================================================
# Execute
# ============================================================================

# Every managed file below is copied out of $SCRIPT_DIR. Say so before the run
# starts when that tree is not clean default-branch, so an install that seeds a
# site with stale artifacts is visible rather than silent.
install_source_report_integrity

external_wordpress_prepare_transport
detect_environment

# The source mode must resolve BEFORE anything that enforces it: the plugin set, the
# runtime permission surfaces, and the AGENTS.md guidance all derive from it.
source_policy_resolve_mode
source_policy_materialize_workspace_repositories
source_policy_validate_workspace_repositories
source_policy_resolve_owned_sources
source_policy_resolve_writable_paths
source_policy_resolve_log_paths
source_policy_resolve_workspace_dir
source_policy_resolve_homeboy_data_dir
source_policy_resolve_agent_tmpdir

# Owned mode defaults to a non-root service user (#327). Must run after the mode
# resolves and before create_service_user / setup_service_permissions, both of
# which branch on RUN_AS_ROOT.
detect_apply_source_mode_identity_default

if [ "$INSTALL_CHAT" = true ] && [ "$CHAT_BRIDGE" = "roadie" ] && [ "$LOCAL_MODE" = false ]; then
  bridge_load roadie
  _roadie_resolve_instance
fi
# Fail fast on a malformed --roadie-send-listen before anything is installed
# (systemd hosts already validated it while resolving the instance).
if [ "$INSTALL_CHAT" = true ] && [ "$CHAT_BRIDGE" = "roadie" ] && [ -n "${ROADIE_SEND_LISTEN:-}" ]; then
  bridge_load roadie
  _roadie_validate_send_listen
fi

# Persist only declarative installation intent after environment and optional
# component selection have settled. Credentials remain runtime-only inputs.
installation_profile_normalize "$INSTALLATION_OPERATION_SETUP"

# --skills-only early exit
if [ "$SKILLS_ONLY" = true ]; then
  remove_retired_skills
  exit 0
fi

# --runtime-only skips infrastructure phases (plugins, database, agent creation).
# Use when adding a runtime to an existing agent that already has plugins installed.
if [ "$RUNTIME_ONLY" != true ]; then
  if [ "$EXTERNAL_WORDPRESS" = true ]; then
    log "External WordPress profile: site installation and mutation phases are skipped"
  else
    install_system_deps
    setup_database
    install_wordpress
    setup_multisite
    create_service_user
    if [ "$INSTALL_DATA_MACHINE" = true ]; then
      # The CLI command lives in the carried plugin and must be available before
      # the rest of setup configures the site's agent runtime.
      sync_carried_plugins
      CARRIED_PLUGINS_SYNCED=true
      setup_site_agent
    fi
    install_extra_plugins
    setup_nginx
    setup_ssl
    setup_service_permissions
    homeboy_provision_service_bin
    homeboy_converge_pinned_version
  fi
fi

if [ "$RUNTIME_ONLY" != true ] && [ "$EXTERNAL_WORDPRESS" != true ]; then
  source_policy_record_mode
  owned_discovery_record_exclusions
  source_policy_record_owned_sources
  source_policy_record_writable_paths
  source_policy_record_log_paths
  ai_gateway_apply
  # The shared WordPress chat secret must exist before any bridge render
  # references its env file or inlines its values (#779), and so must the
  # Roadie context binding and channel entry the wordpress platform needs to
  # start (a fresh install has neither).
  wordpress_chat_write_env
  wordpress_chat_prepare_roadie_config
fi

[ "$RUNTIME_ONLY" != true ] && systems_capabilities_apply
[ "$RUNTIME_ONLY" != true ] && self_upgrade_apply
[ "$RUNTIME_ONLY" != true ] && php_upgrade_apply
CONVERGENCE_ENTRYPOINT="$SCRIPT_DIR/setup.sh"
CONVERGENCE_REPLAY_ARGUMENTS="--wp-path $(printf '%q' "${SITE_PATH:-${EXISTING_WP:-}}")"
[ "$DRY_RUN" = true ] && CONVERGENCE_REPLAY_ARGUMENTS="--dry-run $CONVERGENCE_REPLAY_ARGUMENTS"
[ "$RUNTIME_ONLY" != true ] || CONVERGENCE_SCOPE=runtime
# Move an existing Homeboy data root before any unit renders HOMEBOY_DATA_DIR (#710).
homeboy_data_dir_migrate
if convergence_run "$INSTALLATION_OPERATION_SETUP"; then :; else
  CONVERGENCE_EXIT_STATUS=$?
  reconciler_print_partial_evidence
  exit "$CONVERGENCE_EXIT_STATUS"
fi
[ "$RUNTIME_ONLY" != true ] && remove_retired_skills
if [ "$RUNTIME_ONLY" != true ]; then if [ "$EXTERNAL_WORDPRESS" != true ]; then cli_transport_install; inbound_event_bridge_retire; runtime_sessions_install; runtime_model_retire; wordpress_chat_apply; else inbound_event_connector_install; runtime_sessions_install; runtime_model_retire; fi; fi
# Install the reconciler, then run it once so a fresh install converges the same
# way a live change will.
if [ "$RUNTIME_ONLY" != true ] && [ "$EXTERNAL_WORDPRESS" != true ]; then source_reconcile_sync; source_reconcile_run; fi

# Everything above may have run as root on behalf of a non-root service user.
# Agent state follows the service identity (#598): hand it over before the
# summary so the first non-root upgrade can maintain all of it.
agent_state_ownership_reconcile
[ "$RUNTIME_ONLY" != true ] && installation_profile_write
if [ "$RUNTIME_ONLY" = true ]; then
  protect_agents_md_web_access warn-only
else
  protect_agents_md_web_access
fi
print_summary
