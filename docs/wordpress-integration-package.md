# WordPress integration package

`wp-coding-agents-integration` is the canonical regular WordPress plugin for retained in-process contracts owned by wp-coding-agents. It is selected through the normalized installation profile's explicit carried-plugin intent and receives normal activation and fatal-error recovery semantics.

Generated MU-plugins remain limited to installation governance that must always load, such as runtime registration, channel transport and source reconciliation. Host installation, repository policy, and Homeboy lifecycle stay outside the WordPress package.

The runtime bridge ships in the plugin as `src/RuntimeBridge.php`: the durable inbound event queue, runtime-backed `agents/chat` routing, the register/claim/ack runtime abilities, HTTP and A2A delivery, and the `wp-coding-agents-runtime` dispatch connector. Without inbound config or registered runtime agents its chat, cancel, queue and dispatch filters pass through unchanged. Setup and upgrade remove the retired `wp-content/mu-plugins/wp-coding-agents-inbound-events.php` copy on self-hosted sites; if a leftover copy loads first, the plugin skips its bridge file entirely. Adapter configuration in `wp-coding-agents-inbound-config.php` is unchanged.

[Runtime sessions](runtime-sessions.md) ship as `src/RuntimeSessions.php`: the `wp coding-agents session push|pull|list|migrate` commands, the default Agents API conversation store and the private session metadata keys. Setup and upgrade remove the retired `wp-content/mu-plugins/wp-coding-agents-runtime-sessions.php` copy once the installed plugin has that file, including through `--wordpress-mount`; while a leftover copy is loaded, the plugin skips its own.

When WordPress.com runs an agent, a plain `agents/chat` call for it from a user connected in Jetpack, such as a Data Machine `message` step's, is queued for WordPress.com, and `src/WordPressComConversations.php` asks WordPress.com to answer it. The caller gets a pending run that ends with the reply or the reason there is none. The site asks again for up to an hour when WordPress.com can't take the turn yet, and starts at most 24 such turns in 24 hours, set by the `wp_coding_agents_conversation_daily_limit` filter. Another host does the same through the `wp_coding_agents_site_starts_runtime` and `wp_coding_agents_site_started_turn_refusal` filters and the `wp_coding_agents_runtime_requested` action.

On a site whose agent WordPress.com hosts and whose runtime has used the session commands, `src/WordPressComConversations.php` adds the `wordpress-com` dispatch connector: a scheduled job, such as a Data Machine `message` step, sends the agent a message and the reply appears in that conversation. `recipient` is the login of the user the job runs as, who must be connected in Jetpack, and `conversation_id` is the conversation to answer in, or omitted for a new one. Messages wait in the inbound event queue; one the agent never started, because its conversation was busy or WordPress.com was unreachable, is sent again up to five times, and any other failure is logged and not repeated. When WordPress.com says a message gets no answer, such as when the site is out of AI credits, the conversation says so once, with the reason. It is said again only after a message got through. Missed runs are not repeated. A site sends at most 24 messages in 24 hours, which the `wp_coding_agents_conversation_daily_limit` filter changes. The agent learns how to schedule its own work from a section in its chat context. Jobs run when WP-Cron does, so a quiet site needs a system cron entry.

The package owns two generic, fail-closed host-execution contracts: `wp_coding_agents_host_can_execute_processes` and `wp_coding_agents_host_has_writable_process_workspace`. Each filter receives `false`; the installed integration declares process support only after its shell probe and the CLI transport's `proc_open`, POSIX cleanup, and session-launcher requirements succeed. Consumers inspect these filters directly and do not depend on this package's PHP namespace. The package's Intelligence adapters consume the same declarations, including the writable-workspace declaration. No product, Studio, or host-profile logic belongs in the contract.

The process rules live in one file, `src/HostProcessProbe.php`. Setup and upgrade also install it as the `wp-coding-agents-host-process-probe.php` mu-plugin beside the CLI transport, which uses it to answer `wp_coding_agents_host_can_execute_processes`. On a multisite, `agents/dispatch-message` through a CLI channel therefore works on every site, including those where this plugin is not active. The transport answers at the earliest priority, so any other filter on the hook can turn it off; where this plugin is active it answers again at priority 10, so a denial there must run later. The workspace and Intelligence declarations, runtime bridge, onboarding, REST routes and agent registration stay with the plugin.

`WpCodingAgents\Integration\HostCapabilities` remains private to the provider package and adapts its probes onto Intelligence-owned `intelligence_host_has_shell` and `intelligence_host_has_writable_content_directory` filters. Intelligence and Data Machine do not reference this package or namespace. No DMC workspace, GitHub, ability, flow, task, or lifecycle implementation is included.

## Provision a site's agent with WP-CLI

Install and activate the packaged `wp-coding-agents-integration.zip`, then run:

```sh
wp coding-agents setup [--agent=<slug>] [--name=<name>] [--owner=<user>]
```

Setup installs missing copies of Data Machine and Intelligence from the release lock, verifies their zips by SHA-256, updates older releases, and activates both plugins for the selected site. It never downgrades a plugin or replaces a git checkout. A checkout below the lock must be updated separately. The explicit command still installs from the lock when background plugin updates are disabled.

If the site has no agent, setup creates `site-agent`, named `<site name> Agent` in plain text (or `Site Agent` if the name is blank), owned by the administrator with the lowest user ID. `--owner` accepts a user ID, login, or email. An explicit `--agent` ensures that slug exists even if the site already has other agents. Existing agents are not changed.

Run it again at any time, including after an update. It reports what it did and exits 0 on success or 1 with the reason it could not finish. On multisite, pass `--url` for the site you want to provision. The WP-CLI process must be able to write the plugin files and launch a fresh WP-CLI process so newly installed or activated plugins can load.

## Managed plugin updates

The package keeps Data Machine and Intelligence on the release lock in `carried-plugins/wp-coding-agents-integration/locks/`. `homeboy.json`'s `dependency_stack` keeps `data-machine-version` and `intelligence-version` current through `deps-refresh.yml`. When the plugin is packaged (`scripts/package-integration-plugin.sh`, attached to each release as `wp-coding-agents-integration.zip`) or synced into a site, `locks/plugins.json` is written. It maps each plugin's `Update URI` to the locked version, the release zip URL and the zip's SHA-256, taken from the GitHub release asset `digest`.

`WpCodingAgents\Integration\PluginUpdates` answers core's `update_plugins_github.com` filter from that lock, so the update check, the Plugins screen, `wp plugin update` and background auto-updates all converge on it. Core never offers a version older than the installed one. In `upgrader_pre_download` the class downloads only the locked zip for a locked plugin and refuses it unless the SHA-256 matches. Sites make no GitHub API calls at runtime. The package also updates itself from the latest wp-coding-agents release (`Update URI: https://github.com/Extra-Chill/wp-coding-agents`). If that repository moves, the updater follows GitHub's redirect to its new address. That self-update has no hash check, because the lock cannot contain its own zip's hash. `upgrade.sh` installs the same locked versions and verifies them the same way.

Hosts that pin their own versions return `false` from `wp_coding_agents_manage_plugin_updates`. The updater then does nothing.

Trust: merge rights and release tokens on wp-coding-agents, Data Machine and Intelligence are the trust root for every site that runs this updater. The SHA-256 check stops a swapped release asset. It cannot stop a malicious merge, because the same automation writes the lock.
