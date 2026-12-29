# Current-speaker WordPress context

Roadie's native `person` and `context_sections` hooks resolve chat speakers
without assigning the conversation owner's identity to every participant.
WordPress supplies registered memory; Roadie carries the authenticated actor.

The installer copies `wordpress-context.mjs` into the managed Roadie plugin
directory. It is a thin adapter over Data Machine's
`datamachine/resolve-chat-person` ability: WordPress decides who the speaker
is, whether they may use the agent, which seat they hold and which memory they
get. The plugin activates only when `roadie-config/wordpress-context.json`
(version 1) exists. It binds Roadie contexts to a site and agent and nothing
else. Setup and upgrade with `--wordpress-chat-agent <slug>` create it when it
is missing, in this shape with the agent slug as the context name; otherwise
the operator provides it, and an existing file is never rewritten:

```json
{
  "version": 1,
  "defaultContext": "site-agent",
  "contexts": {
    "site-agent": {
      "sitePath": "/srv/site",
      "agentSlug": "site-agent",
      "transport": ["wp"]
    }
  }
}
```

`WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG` can select its path. Multiple
channels can share the same context. Roadie's context/project binding selects
a named context; `channelContexts` can explicitly bind identity lookup
channels when several contexts are configured.

## Chat identity links

A chat actor is linked to a WordPress user in Data Machine, on the user, per
platform. Links are not scoped by server, guild or workspace, so moving the
bot to another server needs no change:

```sh
wp datamachine chat-identity link discord <discord-user-id> --target-user=<user>
wp datamachine chat-identity link slack <slack-user-id> --target-user=<user>
wp datamachine chat-identity list
wp datamachine chat-identity unlink discord --target-user=<user>
```

Display names never resolve identity. Unlinked actors are denied when this
plugin is configured. The linked user must be the agent owner, a WordPress
administrator, or hold a viewer-or-higher Data Machine agent grant; the
canonical `datamachine_can_access_agent` filter also applies.

The old `people` block (`<platform>:<space>:<actor>` → `userId`,
`capabilities`) is no longer read. A leftover block grants nothing and logs a
warning; link each entry with the command above, then delete the block.
The upgrade prints the exact `chat-identity link` command for each entry.

The supported Data Machine release is v0.244.1 or later. When wordpress-context.json
exists, the Roadie bridge step checks through WP-CLI that the site provides
`datamachine/resolve-chat-person`; if it does not, the step fails and leaves
the installed Roadie plugin files and `ROADIE_PLUGINS` unchanged. Update Data
Machine, then re-run the upgrade.

## Calling the ability

Each lookup runs `wp --path=<sitePath> eval '<one Abilities API call>'`
through the context's `transport`, so remote control transports work as
before and no PHP or memory file is copied into the runtime. The evaluated
code only calls `wp_get_ability( 'datamachine/resolve-chat-person' )->execute()`
and prints the JSON result; it touches no Data Machine class. WP-CLI runs it
as the host operator. PHP diagnostics that wp-cli prints ahead of the JSON
are tolerated; any other output fails the lookup.

| Roadie hook | Ability input | Used from the result |
|-------------|---------------|----------------------|
| `person` | `platform`, `actor_id`, `event: person` | `allowed`, `user_id` (person id `wordpress:<sitePath>:<user_id>`), `role` |
| `context_sections`, `turn` | `platform`, `actor_id`, `event: turn` | personal sections, only when `user_id` matches Roadie's person id |
| `context_sections`, other events | empty `actor_id` | agent-layer sections returned with `allowed: false`, `reason: no_actor` |

Shared context needs Data Machine with actorless resolution
(data-machine#3615). On older versions the `session_start` lookup fails with
a message naming that change; Roadie logs it and continues without shared
memory.

## Lookup failures and slow sites

Each lookup runs WP-CLI through the context's `transport` with a 12 second
bound. A local site whose WP-CLI boots slower (a desktop WordPress app, a cold
container) can raise it per context with `"lookupTimeoutMs": 30000` (1000 to
120000). When a lookup fails, Roadie answers "Couldn't verify your account"
and logs the cause: command not found (transport or service PATH), timed out
(raise `lookupTimeoutMs`), or the exit status with the tail of stderr, such as
a PHP fatal error.

## WordPress chat writes

Replies, notices and run status all use a claimed run. For a person’s turn,
the event carries the URL of `POST wp-coding-agents/v1/run-write`, and
the run's claim token in the JSON body authorizes the write. The route runs
only the five `agents/*` run-write abilities. Roadie uses the URL only when it
is https, or http on a loopback host, follows no redirects, and bounds each
request with `lookupTimeoutMs`.

The write goes through the context's `transport` instead when the event has no
usable URL (an older plugin sends none), or when the request certainly did not
run: no connection (which includes a certificate Node does not trust), a 404
saying the route does not exist, or a site that blocks REST requests without a
login. Any other failure is an error and is not tried over the transport,
because the site may already have applied the write.

Roadie versions with platform delivery hooks also route sleep wakes,
scheduled prompts, and `roadie send --thread` to existing WordPress threads.
Wakes and prompts appear as run notices, with replies in the transcript;
notification-only sends appear as assistant messages and do not start a turn.
Channel targets, files, and `--wait` are not supported for WordPress delivery.

If no run is open, Roadie uses the context’s operator transport and its
configured `WP_CODING_AGENTS_RUNTIME_ID`. The site checks the durable mapping
and starts a claim-bound run as the stored session owner. That run’s writes
also use the transport, and the run ends at session idle (immediately after a
notification-only send). A wake uses a stable run ID to prevent duplicate
runs. Recovery if the site opened the run but its claim was lost is tracked
in [agents-api#787](https://github.com/Automattic/agents-api/issues/787).

A turn whose final reply could not be saved ends as `failed`.

## AGENTS.md WP-CLI commands run as the speaker

Composed AGENTS.md routes WP-CLI through the generated wrapper
`<site>/wp-content/mu-plugins/wp-coding-agents-agent-wp`, and its commands
omit `--user`. Roadie exports `ROADIE_PERSON_ID=wordpress:<site_path>:<user_id>`
into agent shells. When the caller passes no `--user` (neither `--user=X` nor
`--user X`), the wrapper injects `--user=<user_id>` if `<site_path>` is the
wrapper's own site (trailing slashes ignored) and `<user_id>` is a positive
integer. Commands then run with that person's capabilities, so they work
verbatim for whoever is speaking.

An explicit `--user` always wins. With no person, a person on a different
site, or a malformed value, the arguments pass through untouched. There is no
fallback to an administrator. An injected ID is unambiguous, so the wrapper
drops WP-CLI's `Ambiguous user match detected` warning for that ID only (a
user whose login is a number would otherwise trigger it). Caller-supplied
`--user` values still show the warning.

## Per-person MCP servers

A context can name MCP servers that every allowed seat gets as its own
(Roadie person-MCP, roadie#152):

```json
"site-agent": {
  "sitePath": "/srv/site",
  "agentSlug": "site-agent",
  "mcpServers": [
    {"name": "site", "url": "https://auth.example.com/wp-json/extrachill-mcp/v1/mcp"}
  ]
}
```

`credential` defaults to `name`. Names must match `^[a-z0-9][a-z0-9_-]{0,39}$`
and URLs must be https (http only on loopback). Invalid or duplicate entries
are dropped. Roadie registers each server with the speaker's own OAuth token
and only for that speaker's turns. The person connects once in chat with
`/connect` (OAuth device grant, roadie#271), so WordPress abilities run as
that WordPress user, within their own capabilities. Until they connect, the
server is simply absent.

## Ability tools

An agent without WP-CLI (for example in a sandboxed channel) can still use
chosen site abilities. List them per context, and Roadie offers each one to the
agent as a tool:

```json
"site-agent": {
  "sitePath": "/srv/site",
  "agentSlug": "site-agent",
  "abilityTools": [
    {
      "name": "remember",
      "ability": "datamachine/write-self-memory",
      "input": { "file": "MEMORY.md" }
    }
  ]
}
```

This lets the agent save notes to its own `MEMORY.md`, and to no other file.

**Saved memory is read in every later session of that agent, including an
admin's.** Anyone with operator access can therefore influence what the agent
does for others. Offer such a tool only where you trust the operators with that.

- **`name`** is the tool name: `^[a-z][a-z0-9_]{0,39}$`, not starting with
  `roadie_` or `mcp__`, and not a built-in tool or permission name such as
  `bash` or `edit`.
- **`ability`** is one full ability name. There is no wildcard, and nothing is
  offered unless it is listed. The description and input schema come from the
  ability as registered on the site.
- **`input`** (optional) pins fields. The agent does not see them, and they
  override anything it sends. A pin the ability has no field for is treated as
  a mistake, and the tool is not offered. Fields you do not pin are the
  agent's to fill in.

Only a speaker with a linked chat account and `operator` or `admin` access to
the agent gets the tools. The site and agent come from the context and the
speaker from Roadie's authenticated actor, never from the tool arguments. In a
thread, the parent channel's context applies, then `defaultContext`. Each call
runs `datamachine/run-chat-agent-ability`, which resolves the speaker again and
runs the ability as that agent.

WP-CLI passes most WordPress permission checks, so this list is what decides
which abilities can be reached. List only what every operator of the agent may
use.

For an operator's team seat, the configured names are added to the permission
rules (`<name>:allow`), and the offered tools are named in the seat guidance.
The tools are marked `sandboxSafe`, because each makes only its one configured
call.

The ability's description and schema, and the speaker's access, are cached for
up to five minutes (a failed lookup for 30 seconds), so a new ability or grant
can take that long to show up. Revoked access is refused on the next call.
A refusal is returned to the agent as text; tool input and results are not
logged.

This needs a Roadie release with the `agent_tools` hook (roadie#575) and a Data
Machine release with `datamachine/run-chat-agent-ability` (data-machine#4598).
If either is missing, or a listed ability is not registered, that tool is
absent, one warning is logged, and everything else keeps working.

## Self-serve identity linking

A person nobody has linked yet can link themselves by signing in at the site
from chat (Roadie `/connect` or the **Link your account** prompt, roadie#292; `/connect` links first, then lists tool accounts).
Enable it per context by naming one of its `mcpServers`:

```json
"site-agent": {
  "sitePath": "/srv/site",
  "agentSlug": "site-agent",
  "mcpServers": [
    {"name": "site", "url": "https://auth.example.com/wp-json/extrachill-mcp/v1/mcp"}
  ],
  "selfLink": {"server": "site"}
}
```

On extrachill.com this is `"selfLink": {"server": "extrachill"}`.

- **`identity_link_provider`** returns that server's `{ url, name, credential }`.
  Roadie discovers its OAuth authorization server the same way `/connect`
  does. Without `selfLink`, or if it names no valid server, the filter returns
  `null` and nothing changes.
- **`link_identity`** sends the access token as a bearer token to `userinfoUrl`
  with a GET request and reads the WordPress user `id` from the response.
  `userinfoUrl` defaults to `<server origin>/wp-json/wp/v2/users/me`. The URL
  must be https (http only on loopback), redirects are refused, and the request
  times out after `lookupTimeoutMs`. The plugin then runs
  `datamachine/link-chat-identity` with `{ user_id, platform, actor_id }`
  through the same transport as the lookups.

The ability is admin-only and lets WP-CLI run it as the host operator, the same
way as `resolve-chat-person`. The plugin does not pass `--user`: Data Machine
would still accept the call through its WP-CLI operator rule, so it would
restrict nothing. Instead, the plugin itself decides the link input. `user_id`
is always the id the site returned for the token, and the actor is the one
Roadie authenticated. A person can only link the chat account they are using
to the WordPress account they signed in as.

If the actor is already linked to a different user, Data Machine refuses
(`chat_identity_conflict`) and the person is told to ask an admin. If the
signed-in user already had a different actor on that platform, the new link
replaces it, as with `wp datamachine chat-identity link`. Linking grants no
access: admission is still the agent access grant. On every failure the filter
returns `{ linked: false, reason }` with a plain reason. The token never
appears in a reason or a log line, and it is never passed to WP-CLI.

The user ids must belong to the same WordPress install as `sitePath`. On a
multisite, users are network-wide, so any site's `users/me` works.

## Seat tiers

The ability returns the speaker's Data Machine agent access role: the agent
owner and WordPress administrators are `admin`, otherwise the grant's role
(`operator` or `viewer`). A user admitted only through
`datamachine_can_access_agent` is a `viewer`. The role decides the seat:

| Role | Roadie capabilities | Session permission rules |
|------|---------------------|--------------------------|
| `admin` | `sessions`, `shell`, `admin` | none (full toolset) |
| `operator`, `viewer`, missing/unknown | `sessions` only | `bash:deny`, `edit:deny`, `external_directory:deny`; `read`/`grep`/`find`/`ls` allowed only under `wp-content` (see below); for `operator`, configured [ability tools](#ability-tools) allowed |

Roadie's `shell` capability only gates user-typed raw shell (`!cmd`,
`/run-shell-command`). The agent's own tools follow the host runtime config,
which on a WordPress host includes the operator's credentials (for example the
host `gh` login). Without these rules every admitted seat would hold them. A
team seat's agent can still read the site tree inside the session directory
and use Roadie's own tools; it acts on WordPress through abilities (per-person
MCP, roadie#152) rather than through shell. Rules are applied per turn, so in a
shared thread an admin's turn runs unrestricted and a team member's turn runs
restricted.

Team seats research code with Pi's `read` tool and its read-only `grep`,
`find` and `ls` tools (#898, #906). The installer enables the search tools for
every Roadie session by merging `"defaultTools": ["+grep", "+find", "+ls"]`
into the `settings.json` of Roadie's Pi agent dir (`<ROADIE_DATA_DIR>/pi-agent`),
keeping other keys and any tool the operator already names.

For team seats all four tools share one scope, declared once in
`bridges/roadie/roadie-plugins/wordpress-context.mjs` (`scopedFileRules`):

- Allowed: `wp-content` (plugins, themes, mu-plugins) as `wp-content/…`,
  `./wp-content/…` or an absolute `/…/wp-content/…` path inside the session
  directory.
- Denied: a call with no path, the site root and every other site-root file or
  directory (`wp-config.php`, `.wp-coding-agents/wp-ai-gateway.env`, `.env`,
  `.htaccess`, `wp-includes`, …), any path containing `..`, `~` and `@`
  prefixes (Pi expands and strips them, so they match no allow rule), and paths
  outside the session directory (`external_directory:deny`).
- Denied inside `wp-content`, as defense in depth: `wp-config.php` by name,
  `*.env` and `.env*` files, `.git` metadata (remote URLs can carry tokens),
  and Data Machine's file store `wp-content/uploads/datamachine-files` (other
  people's memory files, email attachments and job packets).

The site-root `AGENTS.md` is not readable by tool and does not need to be: Pi
injects it into the system prompt as a context file, and Data Machine memory
reaches the agent through the runtime (below). Rules are last-match-wins globs
on the raw path, where `*` also spans `/`, which is why `..` is refused
outright. The denies match the path argument only: a recursive `grep` or
`find` over a `wp-content` directory still descends into files below it.

The onboarding worker's proactive turn (`WpCodingAgents\Integration\Onboarding` in the integration plugin)
passes the same rules; `tests/onboarding-intro.php` checks the two lists match.

The shared instructions route work through shell commands, so a team seat's
`turn` context ends with a `wordpress-team-seat-tools` section (#789). It says
shell, file edits and Roadie CLI commands are unavailable on this turn and
routes the work to the context's `mcpServers` by name: search abilities first,
then call one by name, including Intelligence/wiki retrieval (`intelligence/*`)
and calendar lookups. Roadie keeps the tokens, so the plugin cannot tell
whether the speaker has connected. The section states it conditionally: if the
server's tools are missing or refused as not connected, ask the speaker to run
`/connect`. A context without `mcpServers` gets only the shell notice. Admin
turns get no such section. An operator's section also names the context's
[ability tools](#ability-tools), when the site offers them.

Shared/agent memory is supplied on `session_start`, without a speaker. User
and agent-user memory is supplied on `turn`, for the speaker Roadie
authenticated: the actor is resolved again and must still link to the same
user, so an unlinked actor stops receiving personal memory on the next turn.
Sections that Data Machine marks with a `convention_path` (for example
`AGENTS.md`) are skipped when the runtime already loads that file from the
session directory or one of its ancestors (#733).

The provider needs Roadie's first-turn/reconstructed-turn speaker-context fix
(roadie #102). Shared context is pinned without a speaker. First turns,
speaker changes, and reconstruction resolve the current user separately.

With this configuration present, the provider owns all Data Machine memory:
setup/upgrade removes every managed memory path (shared, agent, user and
it from one place and never twice. Operator-owned instructions remain intact. Existing sessions have
historical prompts and user context; create a fresh conversation to establish
the new shared prompt contract.

Layer selection, size caps and memory reads belong to the ability.

This identity link supplies **context and chat admission**, not impersonation for
WordPress abilities. It does not set the acting WP user, credentials, approval
owner, or asynchronous run owner. Those require their own explicit execution
principal contract. The one exception is a listed [ability tool](#ability-tools),
which Data Machine runs as the agent. CLI-asserted actors cannot obtain personal
context.

A shared conversation still contains the prior participants' messages and
context. Use separate sessions for private conversations.

Verification:

```sh
bash tests/roadie-wordpress-context.sh
bash tests/bridge-render.sh
```

The plugin test runs the adapter against a fake WordPress that plays the
ability. It verifies seat tiers (admin unrestricted; operator, viewer and
missing roles restricted; denied and unlinked rejected), platform-scoped
links across servers, two concurrent users, Discord/Slack actors, mismatched
and missing identities, unlinking between turns, actorless shared context,
the pre-#3615 failure, convention-file skipping, and that the adapter never
asserts a WordPress user. For self-serve linking it runs a loopback
`users/me` server and covers: the verified id linked without `--user`,
relinking, refusal when the actor is linked elsewhere, linking without a
grant (still denied), a 401, a 500, a non-JSON body, a body with no id,
redirects, timeouts, a missing token or actor, transport failure, config
validation, and that the token never leaks. It also runs the generated PHP
against a stub ability.

`tests/roadie-ability-tools.mjs` covers ability tools against a fake Roadie and
a fake WordPress. Before activation, run the plugin read-only against the target's
registered agent with a linked actor and a `session_start`, checking section
ids without printing private content.
