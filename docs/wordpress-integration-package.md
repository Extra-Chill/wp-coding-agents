# WordPress integration package

`wp-coding-agents-integration` is the canonical regular WordPress plugin for retained in-process contracts owned by wp-coding-agents. It is selected through the normalized installation profile's explicit carried-plugin intent and receives normal activation and fatal-error recovery semantics.

Generated MU-plugins remain limited to installation governance that must always load, such as runtime registration, channel transport, [runtime sessions](runtime-sessions.md) and source reconciliation. Host installation, repository policy, and Homeboy lifecycle stay outside the WordPress package.

The runtime bridge ships in the plugin as `src/RuntimeBridge.php`: the durable inbound event queue, runtime-backed `agents/chat` routing, the register/claim/ack runtime abilities, HTTP and A2A delivery, and the `wp-coding-agents-runtime` dispatch connector. Without inbound config or registered runtime agents its chat, cancel, queue and dispatch filters pass through unchanged. Setup and upgrade remove the retired `wp-content/mu-plugins/wp-coding-agents-inbound-events.php` copy on self-hosted sites; if a leftover copy loads first, the plugin skips its bridge file entirely. Adapter configuration in `wp-coding-agents-inbound-config.php` is unchanged.

The package owns two generic, fail-closed host-execution contracts: `wp_coding_agents_host_can_execute_processes` and `wp_coding_agents_host_has_writable_process_workspace`. Each filter receives `false`; the installed integration declares process support only after its shell probe and the CLI transport's `proc_open`, POSIX cleanup, and session-launcher requirements succeed. Consumers inspect these filters directly and do not depend on this package's PHP namespace. The package's Intelligence adapters consume the same declarations, including the writable-workspace declaration. No product, Studio, or host-profile logic belongs in the contract.

`WpCodingAgents\Integration\HostCapabilities` remains private to the provider package and adapts its probes onto Intelligence-owned `intelligence_host_has_shell` and `intelligence_host_has_writable_content_directory` filters. Intelligence and Data Machine do not reference this package or namespace. No DMC workspace, GitHub, ability, flow, task, or lifecycle implementation is included.

## Managed plugin updates

The package keeps Data Machine and Intelligence on the release lock in `carried-plugins/wp-coding-agents-integration/locks/`. `homeboy.json`'s `dependency_stack` keeps `data-machine-version` and `intelligence-version` current through `deps-refresh.yml`. When the plugin is packaged (`scripts/package-integration-plugin.sh`, attached to each release as `wp-coding-agents-integration.zip`) or synced into a site, `locks/plugins.json` is written. It maps each plugin's `Update URI` to the locked version, the release zip URL and the zip's SHA-256, taken from the GitHub release asset `digest`.

`WpCodingAgents\Integration\PluginUpdates` answers core's `update_plugins_github.com` filter from that lock, so the update check, the Plugins screen, `wp plugin update` and background auto-updates all converge on it. Core never offers a version older than the installed one. In `upgrader_pre_download` the class downloads only the locked zip for a locked plugin and refuses it unless the SHA-256 matches. Sites make no GitHub API calls at runtime. The package also updates itself from the latest wp-coding-agents release (`Update URI: https://github.com/Extra-Chill/wp-coding-agents`). That self-update has no hash check, because the lock cannot contain its own zip's hash. `upgrade.sh` installs the same locked versions and verifies them the same way.

Hosts that pin their own versions return `false` from `wp_coding_agents_manage_plugin_updates`. The updater then does nothing.

Trust: merge rights and release tokens on wp-coding-agents, Data Machine and Intelligence are the trust root for every site that runs this updater. The SHA-256 check stops a swapped release asset. It cannot stop a malicious merge, because the same automation writes the lock.
