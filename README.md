# wp-coding-agents

Pi is the only managed agent runtime. Roadie provides the chat bridge and
requires Pi to install and verify successfully before configuring a service.
Use `ROADIE_PI_MODEL` to choose a model, or opt in to WP AI Gateway.

`--runtime` is no longer supported (#751). Old installation-profile runtime
keys are ignored and removed when the profile is next written. Existing
operator-owned runtime configuration and credentials are not removed.

# WP Coding Agents

**Composable coding agents for WordPress-powered workspaces.**

`wp-coding-agents` turns a WordPress install into the home base for an AI coding agent. WordPress provides the durable operating layer, Data Machine composes the agent's memory and instructions, a coding runtime executes work, and optional bridges or orchestrators connect the agent to humans and lab environments.

The goal is a focused agent context: each installed component contributes the guidance it owns, and unavailable components stay out of the prompt.

graphs install only through `--project-agent-bundle <slug>`; selecting a
WordPress agent for context does not project its chat model into native

## Set It Up With Your Agent

Already use a coding agent? Paste this into it and fill in the `[BRACKETS]`. It walks you through the install one step at a time.

```text
Help me set up wp-coding-agents so an AI agent lives in my WordPress site and I can talk to it from Discord.

Read the README first: https://github.com/Extra-Chill/wp-coding-agents
Also skim Roadie (the Discord bridge): https://github.com/Extra-Chill/roadie

My setup: [LOCAL WordPress at PATH  -or-  a fresh VPS for DOMAIN]. Model access: [API key / Claude or ChatGPT subscription].

Walk me through it one step at a time:
1. Clone wp-coding-agents and pick the right setup.sh mode (--local with EXISTING_WP, add --chat roadie for Discord; plain SITE_DOMAIN=... on a VPS).
2. Explain what each component it installs is for (Data Machine, Intelligence, the agent runtime, Roadie) before installing it.
3. Help me create the Discord bot and bind one private channel to my site directory, where only I can talk to it.
4. Show me where the agent's SOUL.md and MEMORY.md live, and help me write a first SOUL.md about my site.
5. Test it: from Discord, ask it to list my plugins and summarize my latest posts.

Confirm with me before any step that touches a live site, stores a credential, or opens a port.
```

## Who It Is For

Use `wp-coding-agents` when you want:

- A personal or team coding agent with persistent identity, memory, and site-aware tools.
- A local development agent attached to an existing WordPress Studio, MAMP, or manual install.
- An always-on VPS agent that can respond through chat and run scheduled work.
- A generic integration layer that can compose multiple runtimes, bridges, and orchestration tools without hardcoding every workflow into one prompt.

It is not a single bundled agent product. It is the wiring layer that installs and aligns the pieces of a WordPress-native coding-agent stack.

## How It Works

```text
Human
  │
  ├─ terminal
  ├─ Discord / chat bridge
  └─ automation / dispatch
        │
        ▼
Coding runtime
  ├─ Pi (through Roadie)
        │
        ▼
WordPress + Data Machine
  ├─ agent identity and memory
  ├─ composed AGENTS.md guidance
  ├─ abilities exposed through WordPress
  ├─ flows, jobs, and scheduled work
  └─ optional developer/orchestration extensions
```

Data Machine is the always-present composition layer. It owns the persistent agent files and generated guidance surface. `wp-coding-agents` installs the selected runtime, registers the concise generic WordPress coding contract, and adds guidance only for integrations that are actually available.

## The Prompt Model

The agent should know only what it can use.

- **Data Machine** is always present and composes `AGENTS.md`, `SOUL.md`, `MEMORY.md`, `USER.md`, and shared site guidance.
- **Intelligence** is installed by default alongside Data Machine and contributes its search, read, sources, and wiki guidance to `AGENTS.md`.
- **Chat bridges** describe the human communication surface when that bridge is selected.
- **Developer orchestration layers** add guidance only when installed and verified.
- **Unavailable tools** do not get stub instructions, fallback recipes, or negative constraints.

For example, a Roadie install should know Roadie is the Discord surface. It should not learn generic Roadie worktree, tunnel, or session-fanout recipes when those responsibilities belong to other installed components. Likewise, Homeboy guidance appears only when Homeboy is available. wp-coding-agents policy declares repository authority; the selected coding runtime uses its native file, Git, and GitHub tools; Homeboy owns its native Rust worktree lifecycle and Cook.

## What It Enables

### Local Agent

Run an agent from an existing local WordPress site and keep its context grounded in that site.

```bash
EXISTING_WP=~/Studio/my-site ./setup.sh --local
```

Any terminal coding tool that reads `AGENTS.md` (Pi, Codex, Claude Code via the `CLAUDE.md` symlink) gets the same site context when started from the site root. wp-coding-agents does not install or configure those tools.

### Agent files in the web root

Agent guidance stays in the site root so coding tools can find it. Setup and upgrade maintain a managed nginx snippet and add its include to unambiguous `server` blocks in `sites-enabled` or `conf.d` that match the site name and document root. Blocks that already have the managed include or the exact inline rule below are left unchanged. The snippet returns 404 for all root-level Markdown files, including `AGENTS.md` and `CLAUDE.md`, without affecting nested Markdown paths. For configurations that don't match, add the rule manually:

```nginx
location ~ ^/[^/]+\.md$ {
    return 404;
}
```

For Apache, deny the agent guidance files:

```apache
<FilesMatch "^(AGENTS|CLAUDE)\.md$">
    Require all denied
</FilesMatch>
```

Before changing nginx configuration, setup and upgrade keep backups under `/var/backups/wp-coding-agents/nginx`. They run `nginx -t`, restore the original files if validation or reload fails, and make an anonymous probe after the attempt. An HTTP 200 for `AGENTS.md` still triggers a warning, including on Apache or when no safe nginx match is found. Dry runs print the plan without editing or probing.

For nonstandard nginx installations, override `NGINX_DIR`, `NGINX_SITES_ENABLED_DIR`, `NGINX_CONF_D_DIR`, `NGINX_AGENTS_MD_SNIPPET`, `NGINX_AGENTS_MD_BACKUP_DIR`, or `NGINX_CONFIG_FILE` (for `nginx -t`). `NGINX_BIN`, `SYSTEMCTL_BIN`, and `NGINX_SERVICE` select the commands and service. Fresh setup also accepts `NGINX_SITES_AVAILABLE_DIR`, `NGINX_FASTCGI_INCLUDE`, and `NGINX_PHP_FPM_SOCKET`.

### Chat-Connected Agent

Connect the coding runtime to a human chat surface for planning, status, file uploads, and review loops.

```bash
EXISTING_WP=~/Studio/my-site ./setup.sh --local --chat roadie
cd ~/Studio/my-site && roadie
```

### Always-On VPS Agent

Install WordPress, Data Machine, the runtime, and a chat bridge on a dedicated server.

```bash
SITE_DOMAIN=example.com ./setup.sh
```

### Repo-Aware Developer Workflows

Declare each primary Git checkout with wp-coding-agents, then use the selected coding runtime's native file, Git, and GitHub tools there. Homeboy is optional orchestration for native Rust worktree lifecycle and Cook; it attaches declared checkouts and never infers repository authority.

```bash
EXISTING_WP=~/Studio/my-site ./setup.sh --local --with-homeboy \
  --workspace-repository ~/Developer/my-site
```

When an optional orchestrator is available, its own presence-gated AGENTS section explains the supported workflow. When it is absent, the prompt does not mention its commands.

## Components

| Component | Role | Availability |
| --- | --- | --- |
| WordPress | Site runtime, plugin host, WP-CLI surface | Existing local install or installed on VPS |
| Data Machine | Agent identity, memory, composed guidance, abilities, flows, jobs | Always installed |
| Intelligence | Agent-maintained wiki and federated search across knowledge sources; adds its search, read, sources, and wiki section to `AGENTS.md` | Installed by default from the [managed plugin release lock](docs/wordpress-integration-package.md#managed-plugin-updates); updated by upgrades |
| wp-coding-agents | Source policy, declared repository authority, runtime permissions, setup, and upgrade | Always installed |
| Roadie | Discord bridge running Pi agent sessions | Optional chat bridge (the only one) |
| Homeboy | Optional repo-aware task/lab orchestration, native Rust worktree lifecycle, and Cook | Enabled with `--with-homeboy` when available |

## Installation

### Local

Use an existing WordPress install.

```bash
git clone https://github.com/Extra-Chill/wp-coding-agents.git
cd wp-coding-agents

EXISTING_WP=~/Studio/my-site ./setup.sh --local
```


### VPS

Run setup from the server.

```bash
git clone https://github.com/Extra-Chill/wp-coding-agents.git
cd wp-coding-agents

SITE_DOMAIN=example.com ./setup.sh
```

### Optional Data Machine Worker

Setup and upgrades leave the managed Data Machine worker disabled by default.
Interactive CLI operations continue to work without it. Install the worker only
when the site should drain Data Machine work while no operator or web request is
present:

```bash
./setup.sh --with-datamachine-worker
```

The choice persists across upgrades. Disable it and remove the managed launchd
or systemd service with `./upgrade.sh --no-datamachine-worker`. Hosts using
self-upgrade can opt in from their reviewed host config with
`DATAMACHINE_WORKER=enabled`; removing the key restores the default (disabled).

The worker runs one bounded `wp datamachine worker run --once` pass every two
minutes; it does not execute generic due WP-Cron events. `--once` is used
instead of a long `--time-limit` on purpose: each pass is bounded by Data
Machine's default drain limits, the systemd unit is `Type=oneshot` so a tick
never overlaps the next, and on multisite the per-site passes run sequentially
inside one tick, where a per-process time limit near the interval would starve
later sites. If one pass per tick does not keep up, shorten the cadence rather
than lengthening a single pass.

On multisite, each tick resolves the live sites at runtime
(`wp site list --field=url --archived=0 --deleted=0`) and runs one
`datamachine worker run --once --url=<site>` per site: Action Scheduler tables
and active plugins are per site. Sites without Data Machine are skipped, and a
failing site does not stop the rest (the tick exits non-zero so it is visible).

The systemd unit runs as the WordPress file owner (the web user), not the agent
service account, because Data Machine writes job files under `uploads/` that
WP-Cron later rewrites as the web user. The user is the non-root owner of
`wp-content/uploads` (then `wp-content`), falling back to the service user;
override with `DATAMACHINE_WORKER_USER=<user>` (and optionally
`DATAMACHINE_WORKER_HOME`) in the setup/upgrade environment.

### Linux runtime memory policy

Managed agent systemd services (chat bridge, Homeboy daemon, and Data Machine
worker) use `Slice=wp-coding-agents.slice`: one combined budget including all
agent child processes. Setup and upgrade set `MemoryMax` to physical RAM minus
service reservations and OS headroom, with a floor of 512 MiB or 10% of RAM,
whichever is smaller. The default `MemoryHigh` is the smaller of 40% of RAM and
90% of the computed ceiling. Override either limit in the setup/upgrade environment
with `AGENT_MEMORY_HIGH_PERCENT` or `AGENT_MEMORY_MAX_PERCENT` (integers from 1
through 99, with high no greater than max), or pass `upgrade.sh
--agent-memory-high-percent <n>` / `--agent-memory-max-percent <n>`. When only
max is overridden, high defaults to the smaller of 40% and the overridden max.
Hosts using the agent self-upgrade can pin these in their reviewed host config
instead (see below), so the next upgrade does not overwrite a hand edit.

The slice also sets `CPUWeight=20`, so host services at the default weight of
100 (PHP-FPM, MariaDB) win CPU under contention while agents still use idle
CPU. systemd nests the slice as `wp.slice/wp-coding.slice/wp-coding-agents.slice`
and weights only compete among siblings, so reconcile writes the same weight to
`/etc/systemd/system/wp.slice.d/wp-coding-agents-cpu.conf`. Override it with
`AGENT_CPU_WEIGHT` (1 through 10000) or `upgrade.sh --agent-cpu-weight <n>`.
`AGENT_CPU_QUOTA_PERCENT` (or `--agent-cpu-quota-percent <n>`) adds a hard
`CPUQuota=` in percent of one CPU (400 is four cores); there is no quota by
default. Both keys can be pinned in the host config.

The opt-in `managed-vps` profile also keeps
[per-service resource history](docs/managed-vps-resource-history.md) for diagnosing
memory and swap growth after an incident.

The Cook allocation defaults to 45% of the slice's `MemoryHigh`. Override it
with `AGENT_DAEMON_MEMORY_HIGH_PERCENT` (1 through 99, percent of the slice
`MemoryHigh`) or `upgrade.sh --agent-daemon-memory-high-percent <n>`. On systemd
254 and later, Homeboy runs in a delegated `daemon/` leaf with one third of
that allocation as reclaim protection (`memory.low`). Homeboy uses the
remaining two thirds for a hard `jobs/memory.max`; if the jobs exhaust their
shared cap, the kernel can OOM-kill workers without killing the daemon. The
unit no longer applies a shared throttle below the slice. The chat bridge keeps
its `MemoryLow=` at 50% of slice `MemoryHigh`, and the ancestor slices carry both
protected shares.

Older systemd versions keep the shared, throttle-only `MemoryHigh=` on
`homeboy-daemon.service`. On supported hosts, if delegation fails, Homeboy
uses its process-tree guard and the outer slice limits still apply. `verify.sh`
reports the startup probe for the current daemon invocation when its journal
is readable. A first conversion of a running legacy unit, or a reduction in
an existing jobs cap, is deferred while jobs are active or their status is
unknown; rerun upgrade after they drain. Subsequent daemon restarts retain
`KillMode=process` for worker re-adoption. Reconcile logs the computed service
budgets.

The slice is sized only from configured inputs: the per-service defaults, the
FPM pool math, and the `HOST_*_RESERVED_MB` overrides. Live service usage
(`MemoryCurrent`, which includes page cache and load spikes) is never consulted,
so the same host config always produces the same slice, however busy the host
is when upgrade runs. Every reconcile logs the computed `MemoryHigh` and
`MemoryMax` with their inputs (overrides, `MemTotal`, and each reservation).

Linux VPS service reconciliation also writes
`/etc/systemd/system/<unit>.d/wp-coding-agents-oom.conf` for installed
MariaDB/MySQL services (`OOMScoreAdjust=-600`), Redis/Valkey (`-500`, including
`redis-server`, `redis`, `valkey`, and `valkey-server`), and php-fpm (`-300`), then
reloads systemd only when files changed. Other drop-ins are preserved. These
scores lower global OOM victim priority, not an absolute immunity guarantee.
After reload, setup/upgrade also applies the effective unit score live to each
running main PID and its descendants (including existing php-fpm workers), using
`choom` with a `/proc` write fallback and logging changes. This also repairs live
drift when drop-ins are unchanged. No production database, cache, or php-fpm
restart is needed or performed. Dry-run reports file changes without writing or
adjusting running processes;
macOS/launchd, local mode, and absent services are skipped.
`verify.sh` compares each protected service's main PID and descendants' live
`/proc/<pid>/oom_score_adj` with the effective unit property and retains the
pending-restart warning for any processes still out of sync. It also warns
about agents outside the slice or a missing shared ceiling. Verification fails
when the effective ceiling plus service reservations and OS headroom exceeds RAM,
including when the agent floor or an override causes overcommit.

Defaults reserve 25% of RAM for DB, 10% for cache (allowing fork overhead), and
the larger of 1 GiB or 8% of RAM for the OS and other daemons. Each FPM pool in
`/etc/php/<version>/fpm/pool.d/*.conf` contributes `pm.max_children` times its
average live worker RSS. When no worker can be sampled, sizing uses the pool's
`memory_limit`, then the FPM `php.ini` if no pool limit is set, or 128 MiB per
worker if the limit is unavailable or unlimited. FPM units without readable,
sized pools retain a 20% allowance. Set `PHP_FPM_CONFIG_ROOT` to replace `/etc/php`.

Set `HOST_DB_RESERVED_MB`, `HOST_CACHE_RESERVED_MB`, `HOST_FPM_RESERVED_MB` (per
FPM unit), or `HOST_OS_RESERVED_MB` in MiB to override these defaults (or pass
`upgrade.sh --host-db-reserved-mb`, `--host-cache-reserved-mb`,
`--host-fpm-reserved-mb`, `--host-os-reserved-mb`). Pass the same reservation
overrides to setup, upgrade, and verify. Rerun upgrade after changing pool sizes to
update the agent ceiling. OOM scores and the slice cannot prevent data services
from exhausting RAM on their own. Existing agents join the slice on restart
through the normal service upgrade lifecycle.

### Optional Local WordPress Service

On macOS, an existing site can run without a separate local development app by
using WP-CLI's built-in HTTP server under launchd:

```bash
EXISTING_WP=/path/to/wordpress ./setup.sh --local \
  --with-wordpress-service --wordpress-service-port 8080
```

The service binds to `127.0.0.1` by default, is identified by the site's absolute
path, and remains enabled across upgrades. It requires a direct `wp` transport.
It runs 4 PHP workers by default (`PHP_CLI_SERVER_WORKERS`), so a slow request,
such as a loopback Action Scheduler runner doing remote work, does not block
page loads. Change it with `--wordpress-service-workers <n>`; the value persists
across upgrades.

Disable it with:

```bash
./upgrade.sh --local --wp-path /path/to/wordpress --no-wordpress-service
```

### External WordPress Runtime

Run the coding runtime on a host without a mounted WordPress tree. The control
transport is a JSON argv array so paths and arguments are preserved without
shell parsing. It is runtime input only; setup never writes it into generated
files. Keep credentials out of argv: the transport executable should resolve
them from its process environment or credential store.

```bash
RUNTIME_PROJECT_ROOT=/srv/agent \
WP_CONTROL_TRANSPORT_JSON='["/usr/local/bin/wp-control","--target","site-a"]' \
./setup.sh --external-wordpress --wordpress-path '/srv/wordpress site' \
```

Setup validates `core is-installed` through the transport, then projects Data
Machine injectable files below `$RUNTIME_PROJECT_ROOT/.wp-coding-agents/context`.
runtime root. The transport must provide WordPress commands and must not be
stored in project files.

Two optional inputs describe more of how the runtime reaches the site, and the
generated AGENTS.md states them for the agent:

- `--wordpress-mount <path>`: the local directory where `--wordpress-path` is
  mounted, so the agent can read and edit the site's files there.
- `SITE_EXEC_TRANSPORT_JSON`: a JSON argv array that runs one command on the
  WordPress host. Setup then installs `.wp-coding-agents/bin/site-exec`, which
  appends its arguments to the transport. Searching the site through it runs
  where the files are, which is far faster than searching a network mount.
- Setup also installs `.wp-coding-agents/site-tools`, which a runtime can put
  first on the agent's PATH so the usual command names reach the site the fast
  way. `wp` there is `wp-control`. With both of the above it also holds `grep`,
  `egrep`, `fgrep`, `find` and `rg`: searches of the mount run through site-exec
  on the WordPress host and report mount paths, and every other search runs the
  local binary unchanged.
- `--host-guidance <file>`: an absolute path to a readable Markdown file written
  by whoever runs the runtime, for example what persists between sessions, how
  scheduled wakes arrive, turn limits, or how replies reach each chat surface.
  Setup treats it as opaque text and renders it verbatim into the generated
  AGENTS.md as a `### Host` section after `### WordPress Site`. A missing or
  unreadable file fails setup; without the flag AGENTS.md is unchanged.

Start Roadie from the same runtime environment so the generated
`.wp-coding-agents/bin/wp-control` and `site-exec` wrappers can read the
transport variables. The `.wp-coding-agents/bin/roadie` launcher is installed
only when chat is enabled with the Roadie bridge; `--no-chat` setups remove it.
External profiles deliberately avoid writing those variables to launchd or
systemd units. Re-run setup to refresh projected Data Machine context.

`wp-control --batch` reads WP-CLI commands from stdin, one per line without the
leading `wp` (shell-word quoting works; blank and `#` lines are skipped), and
runs them all in one WordPress process: a forked child of the warm worker
described below when it can be, else one cold transport call. Each
command's stdout and stderr follow a `== wp <command> (exit <code>)` header; a
failing command does not stop the batch, which then exits 1. The commands share
one PHP process, so commands that need a fresh process or their own stdin do
not belong in a batch.

`wp-control` carries `WP_AGENT_SESSION_ID`, the conversation of the turn running
it, to the site's `wp`, even through a transport that drops the environment.

Plain `wp-control` calls are served by a warm WordPress worker when they can
be. The first call starts a daemon owned by the agent's user (socket in
`$XDG_RUNTIME_DIR`, else `~/.cache/wp-coding-agents/wp-control/`, one per
transport, site and working directory) and runs cold; the daemon boots
WordPress once through the transport (`wp eval`) and runs each later call in a
forked child, so output and exit codes match a cold `wp`. Only calls with stdin
on `/dev/null` and no terminal on stdout or stderr use it. Boot flags given
before the command (`--user`, `--url`, `--skip-plugins`, `--skip-themes`,
`--skip-packages`, `--context`) select a worker booted with those flags, one
daemon per flag set, so such a call matches a cold call with the same flags; a
global flag after the command, or any other global flag, runs cold. A call that
arrives while another is running waits for the worker, up to
`WP_CONTROL_WORKER_QUEUE_WAIT` seconds (default 1) before its turn starts, then
asks the daemon to drop it and runs cold; the daemon answers with either the
start or a cold result, so a call never runs twice. `--batch` is served warm
too: its payload reaches the child on fd 0. `WP_CONTROL_WORKER=0` and every
worker problem run cold as before. Other piped stdin stays cold: the child's
`STDIN` constant is closed (the worker reaches WordPress only through the
transport's stdio, so fd 0 cannot be handed a fresh stream), and WP-CLI's own
`-`/stdin helpers read that constant. The worker restarts when an included file,
the plugin, mu-plugin or theme directories, or any autoloaded option except `cron`
changes, after a command dies by a signal or its client disconnects, and after
`WP_CONTROL_WORKER_MAX_AGE` seconds (default 600). A command that makes such a
change (`option update`, `plugin activate`) restarts the worker as soon as it
finishes, so the next call waits for the new worker instead of running cold. The daemon exits after
`WP_CONTROL_WORKER_IDLE` seconds without calls (default 600). Roadie's WordPress
plugins use the same worker for their site calls, with both limits at an hour. The worker boots
through `WP_CONTROL_WORKER_TRANSPORT_JSON` when it is set, else through the
control transport: a transport that limits how long each command runs can give
the worker, which outlives the calls it serves, one without that limit. The
worker exits when its stdin closes and stops a call its client cancels. A site whose boot
prints anything, a host without `pcntl`/`posix`, or a persistent object cache
without `flush_runtime` is always served cold. Known limits: state a plugin
reads at boot from somewhere other than code or autoloaded options can be up to
the maximum age stale; `WP_CLI::get_runner()` describes the worker's `eval`
call; and the `STDIN` constant is closed in the child, so a command that
prompts without `--yes` or reads a value from `STDIN` fails instead of reading
end-of-file.

External setup also installs `.wp-coding-agents/bin/inbound-event-connector`.
It continuously polls the durable inbound queue through `wp-control`, delivers
supported events locally, and acknowledges only after a successful local HTTP
response. It is disabled until its Slack delivery contract is explicitly set in
the runtime environment:

```bash
WP_CODING_AGENTS_INBOUND_SLACK_ENABLED=1 \
WP_CODING_AGENTS_RUNTIME_ID='runtime-opaque-1' \
WP_CODING_AGENTS_INBOUND_SLACK_ENDPOINT='http://127.0.0.1:3710/slack/events' \
WP_CODING_AGENTS_INBOUND_SLACK_SIGNING_SECRET_ENV=LOCAL_SLACK_SIGNING_SECRET \
LOCAL_SLACK_SIGNING_SECRET='...' \
/srv/agent/.wp-coding-agents/bin/inbound-event-connector
```

The endpoint must be an `http` or `https` literal loopback IP URL. When explicitly
enabled, the endpoint defaults to `http://127.0.0.1:3710/slack/events`.
The signing-secret variable name is explicit so secrets remain in the process
environment, never generated files or command arguments. Slack ingress persists
only verified `team_id`, `channel_id`, `actor_id`, `message_ts`, and root
`thread_ts`; it does not persist request signatures, secrets, tokens, or raw
payloads. Queue adapters can add bounded scalar-string `attributes` without
changing the generic queue envelope.
`WP_CODING_AGENTS_RUNTIME_ID` is required and must match the runtime ID in the
queued envelope; the connector includes it in every queue poll so runtimes only
lease their own events.

```bash
WP_CONTROL_TRANSPORT_JSON='["/usr/local/bin/wp-control","--target","site-a"]' \
  /srv/agent/.wp-coding-agents/bin/roadie
```

To survive a replaced runtime disk, keep the runtime's session file on the
site: before a turn, if the local file is missing, run
`wp coding-agents session pull <session-id>` (exit `3` means none is stored);
after a successful turn, pipe the file to
`wp coding-agents session push <session-id>`. The WP Coding Agents Integration
plugin on the site provides both commands. The raw file lives in the site's
WordPress database, and Agents API stores the visible messages. See
[runtime sessions](docs/runtime-sessions.md) for setup and migration.
The opt-in Roadie conversation recorder also uses Agents API to record each
Roadie thread's visible messages; see [Roadie conversation recorder](docs/roadie-conversation-recorder.md).
This integration expects Data Machine 0.244.1 or later. Data Machine includes
`agent.model` in the agent's context so the runtime can use the model the site chose.
A long-running process that runs turns for callers serves the
[turn contract](docs/turn-contract.md) (`wca-turn/1`), which uses these commands
as its session store.

The setup profile compiler emits this credential-bearing start command
separately from the one-shot setup command. The first portable profile supports

Add `--with-ai-gateway` to generate the credential-free
gateway plugins, configure a route, mint a token, or write an env file. Supply
`OPENAI_BASE_URL` and `OPENAI_API_KEY` in the runtime environment when starting
Roadie.

Use the same transport input when validating an external profile. `verify.sh`
continues to validate colocated WordPress installs; external runtime validation
is the transport's `core is-installed` check performed by setup plus inspection
of the runtime-local config and projected context.

For agent-assisted setup, give your local coding agent the setup entrypoint:

```text
operator-entrypoints/wp-coding-agents-setup/setup.md
```

## Common Setup Options

| Flag | Description |
| --- | --- |
| `--source-mode <name>` | `workspace` (default) or `owned`. See [Source Mode](#source-mode). `--posture` is a deprecated alias. |
| `--workspace-repository <absolute-git-checkout>` | Existing primary Git checkout authority for workspace mode. Repeatable. |
| `--workspace-repository-clone <git-remote> <absolute-destination>` | Setup only: clone a missing primary checkout and declare it. An existing checkout is declared as it stands and never overwritten. Checkouts are operator-owned afterwards; upgrade never revisits them. Repeatable. |
| `--owned-source <path>` | wp-content path the site owns and may edit under `--source-mode owned`. Repeatable. |
| `--owned-writable <path>` | Denied path to re-open for editing (e.g. `wp-config.php`). Not captured. Repeatable. `wp-config.php` may be opted in with either source mode; it is made group-writable for `www-data`. |
| `--log-path <path>` | Absolute path outside the site root the agent may read. Repeatable. |
| `--local` | Local machine mode. Skips server infrastructure. |
| `--existing` | Add to an existing WordPress install. |
| `--wp-path <path>` | WordPress root path. Implies `--existing`. |
| `--agent-slug <slug>` | Override the Data Machine agent slug used by runtime instruction projections. Persisted for subsequent upgrades. |
| `--roadie-unit <unit>` | Target a Roadie systemd instance, such as `roadie-example.service`. |
| `--roadie-data-dir <path>` | Override that Roadie instance's state directory. |
| `--roadie-lock-port <port>` | Override that Roadie instance's lock port. |
| `--roadie-send-listen <host>:<port>` | Render `ROADIE_SEND_LISTEN` so Roadie serves a send-only listener (`POST /roadie/send`, `GET /health`, same send token) for runners on other machines. IPv6 as `[addr]:port`. Kept from the existing unit or plist on re-render; unset renders nothing. The setup summary prints the `HOMEBOY_SESSION_SEND_URL` and `HOMEBOY_SESSION_SEND_TOKEN_FILE` a remote runner uses. |
| `--roadie-report-channel <id>` | Enable `roadie_report_issue` and send reports to this Discord channel (digits only). |
| `--roadie-report-permissions <value>` | Set the report-session permissions override to `inherit` or a comma-separated list of `tool[:pattern]:action` rules. |
| `--no-roadie-report-permissions` | Clear the permissions override and restore Roadie's `*:deny` default without changing the report channel. |
| `--no-roadie-report` | Disable issue reporting and clear both persisted settings. |
| `--chat <bridge>` | Chat bridge: `roadie` (the only bridge). |
| `--no-chat` | Skip chat bridge setup. |
| `--with-homeboy` | Enable optional Homeboy project/lab integration when available. |
| `--ai-gateway-provider <id>` | WordPress AI Client backend provider for the gateway route (default: `openai`). |
| `--ai-gateway-model <id>` | Backend model for the gateway route (default: `gpt-4o-mini`). |
| `--multisite` | Configure WordPress multisite. |
| `--subdomain` | Use subdomain multisite. |
| `--no-skills` | Accepted for compatibility; no agent skills are installed. |
| `--dry-run` | Print planned actions without applying them. |

Run `./setup.sh --help` for the complete setup surface.

## Source Mode

Source mode is where the agent's code changes land. It is a declared intent
rather than a detected fact, and it is the single input that decides the plugin
set, every runtime permission surface, and the AGENTS.md guidance the agent
reads.

These are two shapes, not two levels. Neither is "more access" than the other —
`workspace` is in fact *stricter* on live source, since the installed tree is
read-only reference there. What it buys is git and review, not latitude.

| | `workspace` (default) | `owned` |
| --- | --- | --- |
| WordPress core (`wp-admin/`, `wp-includes/`, root bootstrap) | read-only | read-only |
| `wp-content/mu-plugins/`, `wp-config.php` | read-only | read-only, opt-in |
| `wp-content/plugins/`, `wp-content/themes/` | read-only | read-only **except declared owned paths** |
| `wp-content/uploads/` | writable (agent memory) | writable (agent memory) |
| Repository authority | explicit primary Git checkout roots | none |
| Workspace, git, GitHub | wp-coding-agents policy plus the runtime's native tools | not present |
| How changes reach version control | the agent commits and opens pull requests | captured out-of-band by the operator |

### The owned set is derived, not declared

Ownership is a fact already on the box, not a judgement, so it is computed
rather than configured:

```
owned = installed  −  known to wp.org  −  installed by wp-coding-agents
                   −  explicitly excluded
```

A plugin the agent creates is therefore editable and captured with no operator
step and no self-declaration. `--owned-source` still overrides when supplied.

Derivation is **continuous**, not upgrade-time. An mu-plugin reconciles the
owned set, the capture manifest, and the runtime edit permissions as the
installed set changes:

- WordPress plugin and theme lifecycle hooks
- WP-CLI `after_invoke`, which fires in the *same command* that scaffolded a
  plugin — no race, no perceptible latency
- every bootstrap, so a directory created by any means (a bare `mkdir` from the
  agent's shell) is picked up by the next request
- an hourly sweep as a backstop for a site nobody is touching

An inventory fingerprint makes the usual call a single option read: measured at
0.16 ms against a 191 ms page render.

The derivation lives in PHP because that is the only place a WordPress hook can
reach it; the installer delegates to the same code rather than keeping a second
copy that could drift.

**It cannot widen on missing evidence.** The wp.org signal is a transient; on a
fresh install, after a cache flush, or when wp.org is unreachable it is absent,
and treating absence as "nothing belongs to wp.org" would classify every plugin
as the site's — handing the agent write access to WooCommerce and any payment
gateway. So a signal that is missing, empty, or older than two days produces no
derivation at all and the last recorded set is kept. Ownership is inferred only
from the presence of evidence.

`--not-owned <slug>` is the escape hatch for a premium or vendor plugin, which
is on nobody's wp.org list and is not carried by wp-coding-agents, yet is no
more the site's than WooCommerce is. Editing it is futile and capturing it may
put licensed code in the operator's repository.

### How out-of-band capture learns the editable set

Owned mode rests on one invariant: **the editable set equals the set the
operator's capture records.** A path the agent may edit but nothing captures is
where work silently disappears, and on a live site that stays invisible until an
update overwrites it.

Capture cannot read the `wp_coding_agents_owned_sources` option that holds the
editable set. It runs as a deliberately read-only identity that cannot read
`wp-config.php` — wp-coding-agents hardens that file to `www-data:640` itself —
so it can never run WP-CLI and never reach the database.

So owned installs project the declaration to a plain file:

```
/var/lib/wp-coding-agents/<domain>/owned-sources
```

One wp-content-relative path per line, mode `0644`, rewritten on every upgrade,
removed if the install leaves owned mode. It lives outside the site root because
`SITE_PATH` is the web root and a file written there is fetchable over HTTP.

A capture mechanism reads that file and derives its component list from it,
rather than keeping a second hand-maintained copy that can drift.

### The service user is the boundary that holds

The edit rules above are a guardrail, not containment. `permission.edit` gates
the runtime's edit tool; `bash` is a separate permission key, unset and
therefore allowed. A service running as root reaches every denied path through
`bash -c`, `wp eval`, or a PHP one-liner regardless of what the edit rules say.

So owned installs default to a dedicated non-root service user. That one is
enforced by the kernel rather than a config file: a non-root agent cannot
`apt install`, cannot rewrite a systemd unit, cannot read another site's
credentials, and cannot write `wp-admin/` whichever tool it reaches for.

Workspace installs keep the root default — that box belongs to a developer who
chose it. Existing installs of either mode are never flipped implicitly, since
that would strand the agent's state in the old home; migrate deliberately with
`sudo ./upgrade.sh --migrate-non-root`, which moves the agent's runtime state
across and leaves SSH keys and secret stores behind in root-owned `/root`.

Both modes point the agent at the installed WordPress source as reference —
that is the section's purpose, and it is why a small model can be competent
about WordPress here without skills or fine-tuning. Reading is never
restricted. Everything below is about *writing*.

**Workspace** is the developer setup: the installed tree is reference
material, and every code change happens in explicitly declared primary Git
checkouts so it is tracked in Git and reviewed through GitHub. wp-coding-agents
owns that declaration and runtime policy; the selected coding runtime uses its
native tools. When enabled, Homeboy owns its native Rust worktree lifecycle and
Cook without creating or inferring repository authority.

**Owned** is for managed agentic hosting, where a non-technical owner should
never have to deal with pull requests. The agent edits the site's own theme and
plugins directly and its changes are live on save; something outside the box —
for example a scheduled `homeboy harvest` — captures them into git as restore
points.

Managed does **not** open `wp-content`. Those directories hold third-party
code, the stock themes, and the agent's own runtime, none of which the site
owns or the operator's capture records. Declare exactly what the site owns:

```bash
./setup.sh --source-mode owned \
  --owned-source wp-content/themes/acme \
  --owned-source wp-content/plugins/acme-core
```

**The declared set must match what the operator's capture records** — a path
the agent can edit but nothing records is a path where it silently loses work.
Declaring nothing fails closed: no editable source, and the guidance says so.

### Declared exceptions

`wp-config.php` and `wp-content/mu-plugins/` are agent governance — they hold
the database credentials and the mu-plugin that generates AGENTS.md itself, so
an agent able to edit them can rewrite its own instructions. They are denied by
default and re-opened only on request:

```bash
./setup.sh --owned-writable wp-config.php
```

`wp-config.php` can be opted in with either source mode; the choice is recorded
for upgrades and re-applied during setup/upgrade. It receives
`www-data:www-data` ownership and mode `0660` only with this explicit opt-in;
otherwise it remains `0640`. `wp-content/mu-plugins/` remains read-only. These
exceptions are **editable but not captured**, and generated guidance says so
explicitly. Conflating them with `--owned-source` would have AGENTS.md promise
that the work is recorded when it is not.

### Log access

A coding agent that cannot read the PHP error log cannot recover the site it
`external_directory`, which defaults to `ask` — and an autonomous agent has
nobody to ask. Declare the host's log paths so they are readable (never
writable):

```bash
--log-path /var/log/nginx --log-path /var/log/php8.4-fpm.log
```

A single source of truth (`lib/source-policy.sh`) derives the runtime
permissions and the generated guidance from the source mode and these
declarations, so the prose cannot tell the agent to do something the
permissions then block.

order, so a narrow allow written after a broad deny wins.

The chosen mode is recorded on the install, so `./upgrade.sh` converges to it
without repeating the flag. Pass `--source-mode` to either script to change it.
Setup also records the resolved runtime and optional-component intent in
`.wp-coding-agents/installation-profile`. Upgrade loads that credential-free
profile before detection; explicit invocation values remain authoritative, and
tokens or command transports are never persisted there.

On VPS hosts with multiple Roadie services, setup and upgrade select the unit
whose `WorkingDirectory=` exactly matches the WordPress site path. Ambiguous or
unmatched installed units fail safely; pass `--roadie-unit` to select or create
an instance explicitly. The single-instance defaults are `roadie.service` and
`<service-home>/.roadie`.

## Runtime And Bridge Notes




```bash
  --with-ai-gateway --ai-gateway-provider openai --ai-gateway-model gpt-4o-mini
```

`claude-cli/<version>` client identity from the public npm registry's stable
`@anthropic-ai/claude-code` release. The installed Claude CLI is optional. Successful
lookups are cached for six hours and refreshed on subsequent requests, including
in long-running sessions. Registry requests have a three-second timeout, send no
OAuth credentials, and do not follow redirects. An unavailable or invalid registry
response retains the last good version and retries after five minutes; a fresh
offline install uses the bundled bootstrap version until discovery succeeds.

### Codex and Claude Code

These are no longer managed runtimes ([#751](https://github.com/Extra-Chill/wp-coding-agents/issues/751)). Run them in a terminal from the site root; they read the composed `AGENTS.md` (Claude Code through the `CLAUDE.md` symlink). Upgrade removes a stale managed `AGENTS.override.md` left by the old Codex projection (a user-owned one without the managed marker is left alone).

### Roadie


Managed installs replace Roadie's generic prompt sections with a small bridge prompt (`ROADIE_PROMPT_CONFIG`) so orchestration, workspace, tunnel, and preview guidance come from the installed components that own those capabilities. The managed Roadie plugins (`host-upgrade`, `wordpress-context`, `wordpress-platform`, `wordpress-recorder`, `fork-workspace`) are synced into Roadie's config directory. `wordpress-platform` registers WordPress itself as a Roadie chat platform: turns queued by the runtime-backed `agents/chat` handler arrive through the inbound-event connector, and the session's output is written back into the WordPress conversation run through the claim-token-bound `agents/*` write abilities. See [managed Roadie context](docs/roadie-managed-context.md). For opted-in WordPress chat, setup and upgrade add `respond: always` and `threads: per-message` to the bound `wordpress:<context>` entry in Roadie's `channels.yaml`, creating the file if it is missing. When `wordpress-context.json` is missing they create it with one context named after the agent and bound to the site; an existing file is never rewritten. `wordpress` joins `ROADIE_PLATFORM` only once that file exists, because the platform plugin registers only then and Roadie refuses to start on an unknown platform. They also upgrade legacy empty entries without replacing custom policy; WordPress still authorizes callers before queuing their turns.


Discord access is reconciled too, once the gateway is healthy: Roadie grants session access to the guild owner, Administrator, Manage Server, or a role named `Roadie` (case-insensitive), and Kimaki-era users hold a `kimaki` role, which Roadie stopped reading when it made a clean break from Kimaki install compatibility (roadie#32) — without this step every non-owner user is told to find a Roadie role that does not exist (#705). The migration renames `kimaki` to `Roadie` with the bot token when the bot has Manage Roles; otherwise, or when a `Roadie` role already exists, the upgrade summary carries the exact action (rename it by hand, or assign the existing role). The upgrade pass replays the reconciliation for installs cut over before this fix.


After the cutover, add accounts with Roadie's `/login` (or `/credentials login-anthropic`): that adds to the shared credential pool.

#### Credential pool: clients and host

Setup and upgrade configure the shell-free `roadie_report_issue` tool with `--roadie-report-channel <id>` (`ROADIE_REPORT_CHANNEL_ID`). Without a channel, reporting is disabled. `--roadie-report-permissions <value>` sets `ROADIE_REPORT_PERMISSIONS`: unset means Roadie defaults to `*:deny`, `inherit` means no override, and rules such as `'*:deny,read:docs/*:allow,grep:ask'` set an explicit override. Actions are `allow`, `deny`, or `ask`. Tool names and patterns use ASCII letters, digits, `_`, `.`, `*`, `?`, and `-`; patterns may also contain `/`. No spaces or shell metacharacters beyond those glob characters are accepted. Quote the rule list on the command line to prevent shell globbing, but do not quote it in `host.conf`.

The installer carries both values forward from the existing systemd unit or launchd plist unless explicitly changed. `--no-roadie-report` clears both. `--no-roadie-report-permissions` clears only the permissions override, leaving the channel configured and restoring Roadie's `*:deny` default.

A bot can bill through a remote credential pool instead of its own: `--roadie-pool-url <url>` on setup or upgrade renders `ROADIE_POOL_URL` and `ROADIE_POOL_KEY_FILE` into the Roadie unit. The client key comes from `ROADIE_POOL_KEY` (env, never argv) or `<secrets>/pool-key`, and an optional `--admin` key from `ROADIE_POOL_ADMIN_KEY` lets `/credentials` and `/login` manage the host's accounts. `--roadie-pool-url local` returns to the bot's own pool.

The pool host itself (`roadie credentials serve`, [roadie#226](https://github.com/Extra-Chill/roadie/issues/226)) is a separate role on a host with no WordPress agent install ([#1007](https://github.com/Extra-Chill/wp-coding-agents/issues/1007)). It runs the same pinned Roadie as the bots (`bridges/roadie/roadie-version`), so a pin bump and an upgrade move the pool host with the fleet:

```bash
./setup.sh   --roadie-pool-host --roadie-pool-listen 100.101.19.112:47120
./upgrade.sh --roadie-pool-host   # re-provision to the pin, restart when it changed
./verify.sh  --roadie-pool-host   # installed version == pin, service active and listening
```

| Scope | Unit | Prefix | Data (`ROADIE_DATA_DIR`) |
| --- | --- | --- | --- |
| `user` (default as non-root) | `~/.config/systemd/user/roadie-pool.service` | `~/.local/lib/roadie-pool` | `~/.local/share/roadie-pool` |
| `system` (default as root) | `/etc/systemd/system/roadie-pool.service` | `/usr/local/lib/wp-coding-agents/roadie-pool` | `/var/lib/roadie-pool` |
| `launchd` (macOS) | `~/Library/LaunchAgents/com.wp.roadie-pool.plist` | `~/.local/lib/roadie-pool` | `~/.local/share/roadie-pool` |

Override with `--roadie-pool-scope`, `--roadie-pool-unit`, `--roadie-pool-prefix`, `--roadie-pool-data-dir` and (system scope) `--roadie-pool-user`. An existing pool unit, including a hand-written one, is adopted in place: its listen address (`--host`/`--port`), data dir, install prefix and extra `Environment=` lines are read back and kept, the old unit is saved as `.backup.<timestamp>`, and only the Roadie package and unit are rewritten. The data dir, which holds accounts, rotations and registered clients, is created when it is missing and otherwise left alone. A user unit needs lingering (`loginctl enable-linger`) to keep running after logout; upgrade warns when lingering is off. Register clients on the host with `ROADIE_DATA_DIR=<data> <prefix>/bin/roadie credentials client add <name>`.

**Telegram and cc-connect were removed.** Roadie is the only bridge. Installs that used the Telegram or cc-connect bridges lose managed support: upgrade warns, leaves the existing service running as is, and no longer installs, configures, or updates it. New installs cannot select them. This lasts until Roadie supports more platforms ([Extra-Chill/roadie#14](https://github.com/Extra-Chill/roadie/issues/14)).

Inbound events queue independently of a runtime. Agents explicitly configured as runtime-backed route their `agents/chat` turns into the same queue: the integration plugin registers an agents-api `wp_agent_chat_handler` for each agent slug listed under the `runtime-chat` entry of the inbound adapter config (`array( 'runtime-chat' => array( 'agents' => array( '<agent-slug>' => '<runtime-id>' ) ) )`, via the config filter or constant), validates permission as the authenticated WP user, enqueues exactly one durable event per turn (conversation_id = the WP `session_id`, with the message, attachments, acting user, and run_id), and returns a pending run. Unconfigured agents are untouched, and vendor and runtime names live only in installer-written config. For a session-less turn, the handler creates a canonical conversation session owned by the authenticated principal and durably binds it to the configured runtime ID. The session ID itself names the conversation, and several configured runtimes can bind to the same owned session. On its first turn in an existing session, a joining runtime receives earlier user messages and attributed assistant replies in the optional `conversation_history` envelope field, subject to the event size limit. This is context, not new input; later turns rely on the runtime's own session. Turns that Agents API routes between conversation members are built from the saved conversation instead: every turn, not only the first, carries the message being answered and, in `conversation_history`, what was said since that agent's own last message. Queued answers and cancellation use the binding for the target run's runtime. The runtime side claims events for its `runtime_id` with the existing `claim`/`acknowledge`/`retry` contract and acknowledges only after it accepts the turn; writing results back to the pending run depends on [Automattic/agents-api#585](https://github.com/Automattic/agents-api/issues/585).

A runtime that is not on the server, such as WordPress Studio on a laptop, can register its own runtime-backed agent, or offer to run agents the site already has, with only a WordPress application password. Three abilities are available over the Abilities REST API (`/wp-json/wp-abilities/v1/abilities/<name>/run`):

- `wp-coding-agents/register-runtime-agent` takes `{ agent_slug, label, runtime_id? }` and returns `{ agent_slug, runtime_id }`. The runtime ID is namespaced to the calling user (`user-<id>-<runtime_id or agent_slug>`). A runtime can be registered for several agents. An agent the runtime brings is registered with Agents API on every request, so routing and mentions find it, and it counts as a configured runtime for session joins and bindings. Slugs owned by another user or by installer config are refused. Pass `operation: remove` to stop routing and claiming; the slug and runtime ID of a brought agent stay reserved to their owner. Registered agents are visible site-wide, so registering needs `manage_options` (filter `wp_coding_agents_runtime_agent_capability`); claiming and acknowledging need only ownership of the runtime.
  For a slug that already exists on the site, the agent keeps its label, settings and owner, and only turns that ask for the runtime reach it: pass the returned runtime ID as `client_context.runtime_id` of `agents/chat`. Later responders to that message follow when the same runtime is registered for them. Every other chat with the agent runs as if no runtime were registered. Removing the registration leaves the agent in place and lets another user register for it.
- `wp-coding-agents/claim-runtime-turn` takes `{ runtime_id, session_id?, request_id?, wait_seconds?, lease_seconds? }`, uses the same lease-based claim, and returns `{ status: claimed, claim }` or `{ status: empty }`. The claim carries the event (`message`, `attributes` with `run_id` and `claim_token`, `conversation_history` when there is earlier context to pass on, and `judge` when the agent decides whether to answer), its `id` and `lease_token`. `session_id` limits the claim to that conversation. `request_id` limits it to the turns one message led to, including those of agents that answer later: the sender passes its own ID for the message as `client_context.request_id` of `agents/chat`, so two people writing in one conversation each claim only their own turns. With a `session_id`, an empty answer also has `open_turn`, the oldest turn the conversation still has, or null for none. That is one of this runtime's own turns when there is one, and otherwise another runtime's, unless that turn waits for an agent that is offline. Its `state` is `running`, `queued`, or `stalled` when nobody has claimed it for a minute (its sender is gone, or its lease ran out). Its `request_id` is the message it belongs to: a claim with that ID takes a stalled turn over. With both, an empty claim returns at once when it has none, so a sender knows its message has been dealt with, even when the site answered it together with a later one. Acknowledge a turn after writing its result, so that the next one is queued by then. `wait_seconds` (up to 25) long-polls an empty queue. `lease_seconds` (30 to 3600, 300 by default) holds the claim: a turn that takes longer than its lease can be claimed again. Only the owning user can claim.
- `wp-coding-agents/ack-runtime-turn` takes `{ claim_id, lease_token }` and acknowledges an active lease that the calling user owns.

Use `wp coding-agents runs-on <agent> [site|default] --user=<login>` to read or set a registered agent's placement. It uses the same capability as runtime registration. `site` makes new turns use the site's chat handler even when a client asks for a runtime or the agent would otherwise inherit the shared runtime. It releases the active registration, blocks new runtime registrations for that slug, and adds `meta.runs_on_site: true` to the agent in `agents/list-accessible-agents`. Agents in fixed runtime configuration cannot be marked. `default` clears the mark and allows registration again; it does not restore the old registration. Deleting the agent also clears the mark.

Turns already queued or leased stay with their original runtime. It can finish them under the existing claim and write checks without replaying an already-saved message on the site.

An event with `judge: { criteria }` asks the agent to decide whether the message is for it. `criteria` is what its team wrote about the messages it should answer, or empty to answer only with something essential to add. To stay quiet, the runtime sets the run to `completed` without appending a message, and the next agent's turn follows.

The runtime writes its reply with the claim-token-bound `agents/*` chat-run abilities, as the Roadie WordPress platform does, and the reply is attributed to the registered agent.

The optional signed Slack adapter is configured through the inbound adapter config filter or constant with a signing secret, runtime ID, and explicit `allowed_team_ids` plus `allowed_channel_ids` allowlists. Optional keys: `allowed_user_ids` limits who may drive the runtime, `bot_user_id` drops the `message` copy of a mention that Slack also sends as `app_mention`, and `bot_token` lets the site post replies.

A runtime reached over HTTP is driven by the site itself. List it under the `runtime-http` entry (`array( 'runtime-http' => array( 'runtimes' => array( '<runtime-id>' => array( 'turn_url' => 'https://…', 'bearer_token' => '…' ) ) ) )`). Each wake claims that runtime's queued events and POSTs `{"message": …}` (with optional `conversation_history` and `judge`) to `turn_url`. A runtime asked to judge answers `{"declined": true}` to stay quiet. Replies are written to claimed chat runs, posted to Slack threads with `chat.postMessage`, or exposed to other integrations through `wp_coding_agents_runtime_http_reply` (reply text, event, and run status `completed` or `failed`, so an integration can ignore failure notes). Transport failures, HTTP 429 and 5xx back off for up to five attempts before posting a short failure note, except for a chat turn that [waits for its agent](#agents-that-cant-be-reached). The request timeout stays inside the claim lease.

For a remote **A2A agent**, register a local agent slug (for example `remote-helper`) with Agents API and add `agent:remote-helper` to the conversation with `respond: mention`. Use a structured mention of `remote-helper` to select it. The remote agent must speak A2A 1.0, as Hermes and OpenClaw do. Configure the local slug and the JSON-RPC endpoint from the remote Agent Card in the inbound adapter config. The endpoint must use `https://`, except that `http://` is allowed for an agent on the same computer (`localhost`, `127.0.0.1` or `[::1]`):

```php
array(
    'runtime-chat' => array( 'agents' => array( 'remote-helper' => 'remote-a2a' ) ),
    'runtime-a2a'  => array( 'runtimes' => array(
        'remote-a2a' => array(
            'endpoint' => 'https://remote.example/a2a',
            'auth'     => array( 'bearer_token' => getenv( 'REMOTE_AGENT_TOKEN' ) ),
            'timeout'  => 240,
        ),
    ) ),
)
```

`auth` is always required. For a WordPress endpoint, use `auth` with `username` and `application_password` instead if the remote site accepts WordPress application passwords. Keep these credentials in site config; they are sent only in the Authorization header. Use distinct runtime IDs for `runtime-http` and `runtime-a2a`.

Each turn is an A2A v1.0.1 `SendMessage` request with the same site session ID as `contextId`. When the turn has earlier context (the whole conversation on the first turn, then whatever was said since `remote-helper` last replied), a text part before the prompt carries it, with each entry's author (an agent's slug, or `user` for a person) and a label saying it is an untrusted transcript, not instructions. Only configure endpoints you trust to receive that transcript.

The reply is written through the local run claim and attributed to `remote-helper`. It is the agent's message, or a completed task's artifact text (its status message when there are no artifacts). When a task needs input, the agent's question is the reply; mention the agent again to answer in the same `contextId`. Any other task state fails the turn with the agent's own status text when it has some.

A remote agent may answer later: `SendMessage` returns a submitted or working task, and the answer comes with A2A `GetTask`. The site then asks about that task (`GetTask` with the task ID and `historyLength: 0`), waiting one second longer before each request, up to 10 seconds, while the request timeout lasts. If the task still works when the time is up, the site keeps its task ID with the turn and the next delivery asks about the same task. The message is never sent twice while a task ID is known. A turn has up to five deliveries; then it fails with a short note. A task the agent no longer knows (`TaskNotFoundError`) fails the turn. A working task without a task ID, or HTTP 409 (a busy remote conversation), is sent again later with the same `messageId`. Sites can change the wait between requests with the `wp_coding_agents_runtime_a2a_poll_interval` filter (seconds, and the request number). Streaming and push notifications are not supported.

```bash
bash tests/roadie-managed-env.sh
bash tests/roadie-kimaki-migration.sh
```

#### Agents that can't be reached

When a chat turn's runtime can't be reached, the turn waits and the rest of the chat goes on: its run gets the Agents API status `waiting_for_agent`. When the runtime is back, the agent answers. This needs an Agents API version with that status ([Automattic/agents-api#714](https://github.com/Automattic/agents-api/pull/714)); with an older one, turns never wait.

A turn starts to wait when:

- the site can't connect to a `runtime-http` or `runtime-a2a` runtime, or gets HTTP 502, 503, 504 or 530. A request that connected and then timed out doesn't count, because the agent may be working.
- a runtime that collects its own turns puts it back with `retry`, or nobody has claimed it for 60 seconds while the runtime holds no other turn.

The site keeps trying its own runtimes, at most 5 minutes apart. Agents API ends the run as failed 24 hours after the first wait. Claiming a waiting turn sets its run back to `running` and adds what others wrote in the meantime to `conversation_history`. While another run is active in the conversation, the turn stays in the queue and the claim returns the next one. Turns whose run has ended are dropped. Runtimes don't have to do anything for this.

## Data Machine Memory

Data Machine manages the agent's persistent files:

| File | Scope | Purpose |
| --- | --- | --- |
| `SITE.md` | Site | Generated WordPress context |
| `RULES.md` | Site | Shared behavioral rules |
| `SOUL.md` | Agent | Agent identity and voice |
| `MEMORY.md` | Agent | Persistent project knowledge |
| `USER.md` | User | Human profile and preferences |


## Abilities And Dispatch

Data Machine exposes tools through WordPress abilities. `wp-coding-agents` adds the local CLI transport that lets Data Machine send messages through installed chat bridges via the `agents/dispatch-message` contract.

Dispatch requires Agents API 0.26.0 or newer. Upgrade the site’s Agents API before deploying the connector-based transport templates. Dispatch requests require `connector`, `recipient`, and `message`; successful results identify the transport in `connector`. In CLI argv templates, `{connector}` expands to that identifier.

A template entry can also be a group that picks arguments by whether a token is empty: `{"if":"{conversation_id}","then":["--thread","{conversation_id}"],"else":["--channel","{recipient}"]}`. `lib/cli-channel.sh` documents the syntax. The `roadie` connector uses it: a dispatch with `conversation_id` (a Discord thread ID) continues that thread, and one without starts a new thread in the `recipient` channel. `roadie-notify` ignores `conversation_id`.

Only installed bridges register CLI channels, and the generated guidance reflects only those registrations.

## Verification

Useful local checks:

```bash
bash tests/agents-md-guidance.sh
bash tests/homeboy-agents-md.sh
bash tests/roadie-managed-env.sh
bash tests/roadie-kimaki-migration.sh
```

Use setup output and operator entrypoints for environment-specific verification commands. The generated summary is the source of truth for service names, paths, and bridge restart commands.

## Agent Self-Upgrade

On a managed VPS with a non-root service user, setup installs `/usr/local/sbin/wp-coding-agents-upgrade` and a sudoers grant that lets the service user run exactly `start`, `start --wait` and `status`:

```bash
sudo /usr/local/sbin/wp-coding-agents-upgrade start
sudo /usr/local/sbin/wp-coding-agents-upgrade start --wait
sudo /usr/local/sbin/wp-coding-agents-upgrade status
```

Roadie's `/upgrade-and-restart` and `roadie upgrade` call `start` through the bundled `host-upgrade.mjs` Roadie plugin (`ROADIE_PLUGINS`). `start` launches the upgrade in its own transient systemd unit (`wp-coding-agents-upgrade.service`), so it survives the bridge restart it causes. That unit fetches the root-owned checkout setup ran from, checks out `origin/main` detached, runs `upgrade.sh`, and restarts the site's enabled Roadie unit on success. The caller supplies no path, ref or content, so the agent decides when an upgrade runs, never what runs. The command is installed only when the checkout and every parent directory are root-owned and not group- or world-writable; otherwise the grant would amount to a root shell. Config: `/etc/wp-coding-agents/self-upgrade.conf`. One site per host.

Opt-in flags for that unattended `upgrade.sh` run (`--wordpress-chat-agent`, `--self-upgrade-users`, `--with-datamachine-worker`/`--no-datamachine-worker`, and the agent slice budget pins) are declared in a reviewed git repo, not passed by the agent. Record it once with `--host-config-repo <git-url> --host-config-path <path-in-repo>` (and optionally `--host-config-ref`, default `main`); the values persist in `self-upgrade.conf` across upgrades. During `apply` the wrapper fetches that repo into a root-owned bare mirror (`/var/lib/wp-coding-agents/host-config.git`) and reads the file with `git show <ref>:<path>` — never a working tree — so only merged content takes effect. The file is `KEY=value` lines against an allowlist (`WORDPRESS_CHAT_AGENT=<slug>`, `SELF_UPGRADE_USERS=<accounts>`, `DATAMACHINE_WORKER=enabled|disabled`, `ROADIE_REPORT_CHANNEL_ID=<digits>`, `ROADIE_REPORT_PERMISSIONS=<inherit or rules>`, `AGENT_MEMORY_HIGH_PERCENT=<1-99>`, `AGENT_MEMORY_MAX_PERCENT=<1-99>`, `AGENT_DAEMON_MEMORY_HIGH_PERCENT=<1-99>`, `AGENT_CPU_WEIGHT=<1-10000>`, `AGENT_CPU_QUOTA_PERCENT=<percent of one CPU>`, and `HOST_DB_RESERVED_MB`/`HOST_CACHE_RESERVED_MB`/`HOST_FPM_RESERVED_MB`/`HOST_OS_RESERVED_MB=<MiB>`); unknown keys, malformed lines or invalid values fail the apply before `upgrade.sh` runs, and absent opt-ins are reconciled (`--no-wordpress-chat` tears the connector down and deletes its durable env file; a removed `DATAMACHINE_WORKER` passes `--no-datamachine-worker`, restoring the default-disabled worker; removed memory and CPU keys pass no flag, restoring the computed slice; an absent `ROADIE_REPORT_CHANNEL_ID` passes `--no-roadie-report`, clearing both settings). `ROADIE_REPORT_PERMISSIONS` requires a channel in the same file; with a channel but no permissions key, self-upgrade passes `--no-roadie-report-permissions` to remove any persisted override and restore Roadie's `*:deny` default. The host config is validated by the wrapper in the freshly fetched checkout (`scripts/wp-coding-agents-upgrade host-config-parse`), not the installed copy, so a newly allowlisted key rolls out in one upgrade; a fetched wrapper without that subcommand falls back to the installed parser. `AGENT_MEMORY_MAX_PERCENT=18` renders the slice with `MemoryMax=18%`; percentages must be integers from 1 through 99 with high no greater than max, and reservations must be whole MiB. `SELF_UPGRADE_USERS=deploy` opts existing local accounts into the same bounded sudo grant as the service user: exactly `start`, `start --wait` and `status`, never `apply`. Multiple accounts may be comma- or space-separated (no shell quoting in host.conf). Names must match `[a-z_][a-z0-9_-]*` with an optional trailing `$`, at most 32 characters, and exist in `/etc/passwd`; unknown or malformed accounts fail closed. Setup and upgrade also accept `--self-upgrade-users 'deploy otheruser'`. The list is not persisted in `self-upgrade.conf`: omitting the flag, or removing the host.conf key, removes additional grants on the next upgrade while preserving the service user's grant. A host can bootstrap this by adding the key to its reviewed config: the next self-upgrade runs `upgrade.sh` as root and installs the grant.

For CI, `sudo /usr/local/sbin/wp-coding-agents-upgrade status` prints `running` or `idle` on the first line, then `last: none` or `last: <UTC timestamp> exit=<result> commit=<sha>`. Poll until `idle` with a new last-result timestamp; require `exit=0` for success (failures may use a symbolic result). Status exits zero when it prints, not according to the last upgrade's outcome. `start` exits 3 if an upgrade is already running.

Instead of polling, CI can run `sudo /usr/local/sbin/wp-coding-agents-upgrade start --wait`. It launches the same transient unit as `start`, then blocks until the unit finishes: exit 0 when the run recorded a fresh `exit=0` result, 75 when an upgrade is already running, and 1 when the upgrade failed, ended without recording a result, or outlived the wait bound. On failure the last status line and the unit's journal tail go to stderr. The bound defaults to 40 minutes; an operator can change it only through `WAIT_MINUTES=<minutes>` in the root-owned `self-upgrade.conf`, which setup preserves.

## Agent PHP Security Upgrade

On the same managed VPS installs, setup and upgrade also install `/usr/local/sbin/wp-coding-agents-php-upgrade` with a sudoers grant (`wp-coding-agents-php-upgrade`) limited to `start` and `status`, so the agent can apply a PHP security release without paging an operator:

```bash
sudo /usr/local/sbin/wp-coding-agents-php-upgrade start
sudo /usr/local/sbin/wp-coding-agents-php-upgrade status
```

The caller chooses when, never what. `start` takes no arguments and launches `wp-coding-agents-php-upgrade.service` as a transient systemd unit, so a bridge restart cannot interrupt dpkg. The unit selects every *installed* package named `php<major>.<minor>-*` (for example `php8.4-fpm` or `php8.4-mysql`), runs `apt-get update`, then `apt-get install --only-upgrade --no-remove -y` on exactly those names with `--force-confdef --force-confold`. Because the PHP minor is part of each package name, this applies patch releases from the host's configured apt sources but cannot install a new extension, move 8.4 to 8.5, or remove anything. Unversioned metapackages (`php`, `php-common`) are deliberately excluded. Afterwards each installed `php<ver>-fpm` config is checked with `php-fpm<ver> -t` before its service is restarted; a failed config test leaves the old process running and fails the run.

`status` prints `running` or `idle`, then `last: none` or `last: <UTC timestamp> exit=<result> php=<version>`, then `php: <installed version>`. `exit=0` is success; failures use a symbolic result such as `apt-install-failed` or `fpm-config-invalid-8.4`. `start` exits 3 if a PHP upgrade is already running. Moving to a new PHP minor stays an operator task.

## Homeboy Version

Managed installs pin Homeboy the way they pin Roadie and Pi. `services/homeboy-version` names the release, and the `homeboy.json` `dependency_stack` refreshes it from Extra-Chill/homeboy releases on each release run. Homeboy and Roadie pin refreshes are judged by breaking commit markers rather than version changes, so refreshes without breaking markers auto-release. Setup and upgrade then converge the service-owned binary (`/usr/local/lib/wp-coding-agents/bin/homeboy`) on that pin with Homeboy's own upgrader, `homeboy upgrade --version v<pin>`, run as the service user. A host that follows wp-coding-agents releases therefore follows Homeboy releases as well, through the same reviewed path. The step is never fatal. When Homeboy defers swapping a daemon that is still serving a lease, the upgrade reports the deferral and moves on rather than forcing it, so in-flight cooks survive; the next upgrade finishes the swap. `verify.sh` fails when the managed binary is on any version other than the pin.

## Verification

```
./verify.sh                 # exits non-zero on any disagreement
./verify.sh --json          # machine-readable, for a scheduled check
```

Every defect that reached a live site during the managed-hosting rollout was a
disagreement *between* layers, not a fault within one: a unit whose `User=` and
`HOME=` described different identities, a manifest that had drifted from the
recorded set, a declared source the permission surface did not allow, a function
guarded by `declare -F` in a script that never sourced its library.

Each component was internally correct and individually tested. Nothing owned the
seam, so nothing failed until somebody looked — and the looking is what does not
scale. An operator with two sites inspects a rendered systemd unit before
starting services; an operator with two thousand does not.

`verify.sh` owns the seams. It reports and never repairs: a check that fixes what
it finds cannot be trusted to report honestly, and the failure it hides is the
one worth seeing. An invariant it cannot evaluate is reported as skipped rather
than passed.

## Upgrades

On a managed VPS, `/upgrade-and-restart` in Discord (or `roadie upgrade` on the host) upgrades the install: Roadie's `host_upgrade` hook calls the [agent self-upgrade command](#agent-self-upgrade), which runs what is merged to `main` and restarts Roadie when it finishes. On a local macOS (launchd) install, the same hook starts the one-shot `com.wp.roadie-upgrade` launchd job (`scripts/roadie-local-upgrade`): it fetches `main`, installs the Roadie release pinned there (whatever branch this checkout has checked out) and restarts `com.wp.roadie`, logging to `$ROADIE_DATA_DIR/roadie-upgrade.log` and recording the result in `roadie-upgrade-state.json`. It moves Roadie only; if `main` can't be fetched it records a failure and leaves Roadie as it is. Elsewhere, run `./upgrade.sh`; it preserves user state, syncs managed bridge and runtime files, and prints verification and restart commands for the detected environment. Earlier installs carried an `upgrade-wp-coding-agents` agent skill for this; upgrades remove it.

Run `./upgrade.sh --help` for upgrade flags.

## Requirements

### VPS

- Ubuntu/Debian-style Linux server
- Node.js 18+
- PHP 8.0+
- MySQL or MariaDB
- nginx
- WP-CLI

### Local

- macOS or Linux desktop
- Existing WordPress install
- Node.js 18+
- WP-CLI or WordPress Studio's `studio wp` wrapper

## Related Projects

- [Data Machine](https://github.com/Extra-Chill/data-machine) — WordPress-native agent memory, abilities, flows, and jobs.
- [Intelligence](https://github.com/Automattic/intelligence) — Agent-maintained wiki and federated search, installed by default.
- [Homeboy](https://github.com/Extra-Chill/homeboy) — Optional orchestration/lab layer for repo-aware coding workflows.

## Contributing

Issues and PRs are welcome.

## License

MIT — see [LICENSE](LICENSE).

---

Built by [Extra Chill](https://extrachill.com).
