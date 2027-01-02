# Managed Roadie context and ownership

Roadie supplies the Discord bridge. Composed agent guidance owns coding runtime,
workspace, orchestration, and evidence policy.

## Prompt contract

Roadie builds its system prompt from named sections and reads a prompt config
from `ROADIE_PROMPT_CONFIG`. The managed `bridges/roadie/prompt-config.yaml`
disables every built-in section and appends the compact bridge contract, so
Roadie's generic worktree, tunnel, and session-fanout guidance never reaches
the model. Nothing is filtered after the fact: the sections are not generated.

assembled request and refused dispatch when a later hook reinjected generic
instructions. Roadie's prompt config replaces it; upgrades drop the plugin


bridge used to install into `roadie-config/plugins` and wire into
plugins survive):

| Retired plugin | Roadie-native replacement |
| --- | --- |
| `dm-agent-sync.ts` | Roadie's `wordpress-context` plugin / `--context-provider` supplies Data Machine memory per session and speaker |
| `roadie-command-guard.ts` | Project-channel creation is gone from Roadie (roadie#187): channels come only from `ROADIE_CHANNELS_CONFIG` |
| `session-attribution.ts` | Roadie's `--shell-env` / `ROADIE_SHELL_ENV` templates (roadie#186), rendered into the managed service env |

### Memory

`dm-agent-sync.ts` only refreshed memory before a session's first message.
Memory delivery itself is unchanged: setup and upgrade still sync Data
`wordpress-context.json` configured, all Data Machine memory comes from Roadie's
`wordpress-context` plugin instead (`--speaker-context`) for Roadie's Pi sessions. Freshness now follows
Data Machine's own composition (or a manual `wp datamachine memory compose`)
rather than a compose on every session start.

### Session attribution

Roadie's configurable agent-shell environment (roadie#186) replaces
`session-attribution.ts`. The managed service env carries

```
ROADIE_SHELL_ENV={"HOMEBOY_CALLER_CONTEXT":"roadie:session:{session_id}","HOMEBOY_REQUESTER":"{actor_name}","HOMEBOY_SESSION_THREAD_ID":"{thread_id}","HOMEBOY_SESSION_SEND_URL":"http://127.0.0.1:<lock port>/roadie/send","HOMEBOY_SESSION_SEND_TOKEN_FILE":"<managed secrets dir>/send-token"}
```

in both the systemd unit and the launchd plist. Roadie substitutes
`{session_id}` and `{thread_id}` wherever it builds an agent shell
environment — falling back to the session's thread binding exactly like the
plugin's `roadie session discord-url` lookup — and leaves a variable unset
when its fields have no value for the turn, which preserves the plugin's fork
rule (a forked shell never inherits the parent's caller context). The bot
token is still never exported.

`HOMEBOY_REQUESTER` maps `{actor_name}` (Roadie 0.84.0+) to the speaker's chat
display name, for example `chubes`. Homeboy renders it verbatim as
`Requested by: ...` in published pull requests, so it must be a human-readable
label, not an internal key: `{person_id}` (`wordpress:<site path>:<user id>`)
would leak the server's filesystem layout into public PRs. It stays unset when
the turn has no human speaker. The value is display-only attribution, never
authority; permissions still flow through the WordPress person filter.
The mapping is managed and regenerated on upgrade, so existing units gain it.

`HOMEBOY_AGENT` is separate from the session templates. The managed systemd
unit and launchd plist pass it to agent shells as the configured Data Machine
agent's display name (for example, `Franklin`), which Homeboy uses in its Cook
disclosure. Setup and upgrade look up the configured slug in the site's agent
records, so renames take effect after the next upgrade and service restart.
If the display name cannot be resolved, the variable is omitted rather than
falling back to `DATAMACHINE_AGENT_SLUG`. It grants no authority.

Homeboy uses the same authenticated loopback sender in agent shells and in
`homeboy-daemon.service`, for WordPress and Discord threads alike. The rendered
environment contains only the token path; the `send-token` file is owned by
the service user with mode `0600`. WordPress CLI dispatch uses a separate
copy where the web user needs access. `--roadie-send-listen` is for remote
runners and does not change this loopback URL.

Upgrade replaces the installer-generated `roadie send` command with the HTTP
sender. An operator's custom command or HTTP sender is kept instead of the
managed default. Set only one sender: Homeboy rejects a configuration that
sets both `HOMEBOY_SESSION_SEND_COMMAND` and `HOMEBOY_SESSION_SEND_URL`.
If you use a systemd drop-in to supply a command, unset the managed URL and
token-file variables in that drop-in.

## Verification

```bash
bash tests/roadie-managed-env.sh
```

`tests/roadie-managed-env.sh` asserts the rendered systemd unit and launchd
plist both carry `ROADIE_SHELL_ENV` with `HOMEBOY_REQUESTER`,
`HOMEBOY_CALLER_CONTEXT`, and the authenticated HTTP sender.
It also checks that upgrades refresh or remove `HOMEBOY_AGENT` in both formats.
`claude-code-auth.ts`.
