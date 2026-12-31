# Runtime sessions

A runtime that drives Pi keeps its conversation in a session file on its own
disk. When that disk is replaced (a rebuilt sandbox, a cleanup, a template
upgrade), the history goes with it. The
[WP Coding Agents Integration plugin](wordpress-integration-package.md)
(`src/RuntimeSessions.php`) keeps a copy in a dedicated table in the site's
WordPress database, so the runtime can put it back. Agents API stores the
projected conversation.

Setup and upgrade install the plugin on colocated sites. On an external site
(`--external-wordpress`) the host installs and activates it. With
`--wordpress-mount <path>`, setup warns when the site has no copy of runtime
sessions at all.

Earlier versions installed the `wp-coding-agents-runtime-sessions.php`
mu-plugin instead. While it is present, the plugin skips its own copy. Setup and
upgrade remove it, through the mount on an external site, once the installed
plugin has `src/RuntimeSessions.php`. Without a mount, the host removes it.

## Commands

Run them as the current user (`--user=<user>`), through whatever transport
reaches the site (`wp-control`, or `site-exec wp …`). A conversation has one
identifier: its Agents API session ID.

```bash
wp --user=agent coding-agents session push <session-id> [--agent=<slug>] [--porcelain] < session.jsonl
wp --user=agent coding-agents session pull <session-id> > session.jsonl
wp --user=agent coding-agents session list
```

- `push` saves stdin under the supplied session ID. If that ID does not exist,
  it creates it verbatim, owned by the current user in the site's workspace.
  Push requires Agents API 0.32.0 or later and a store that supports named
  sessions and summary updates (such as the table and posts stores).
  Pass `--agent=<slug>` when the runtime knows the answering agent, for
  example from a chat turn's `agent` attribute. `--porcelain` prints only
  the supplied session ID.
- `pull` writes the stored file to stdout byte for byte. Exit `3` means no
  session exists under that ID or an accessible session has no runtime file.
  A denied read or any other failure exits `1`, without writing a file.
- `list` prints accessible session IDs with saved files, one per line, newest
  first, without loading their payloads.

Agents API checks access on existing sessions: only the owner of a user-owned
session or a participant in a channel-owned session may restore or save it.

## Migrating an existing site

After removing a leftover mu-plugin, setup and upgrade run `wp coding-agents session
migrate --batch=500` in the background using the configured WP-CLI transport
and, for external WordPress, the configured user. Each run stops at zero
remaining, after 20 batches, or on the first error. Migration errors are logged
through `logger` under `wp-coding-agents` and do not fail setup or upgrade.
A later run picks up unfinished work. Dry runs and external setups without a
WordPress mount do not start the migration.

On a completed site, the command reports `Migrated: 0. Remaining: 0.` without
scanning session metadata. You can also run `wp coding-agents session migrate
--batch=50` manually, once per batch until it reports zero remaining. It requires
the Agents API table store and covers all owners on the selected site (no
`--user` needed). If the site still has Agents API session posts to import,
finish that import with `wp agents sessions migrate --from=posts --to=table`.

Run migration before resuming traffic on an upgraded site. It renames existing
sessions to their former runtime keys (including hosted `u<user>-<hash>` keys),
preserving the transcript and parent references. It moves legacy metadata
payloads into the runtime table and removes the old metadata alias. There is
no fallback lookup by a previous ID and unmigrated payloads are not listed
or restored. Only this job upgrades v1 and v2 to v3: it adds a nullable cursor
column if needed, preserves any saved cursor when renaming a session, and
removes the old mapping columns and index once all rows have moved. Push
refuses saves against the old schema. If a target ID is
already taken, the job reports and skips that row without replacing either
session. Resolve the conflict before retrying. Non-table stores are reported
as unmigrated.

## Before and after each turn

1. Before a turn, if the local session file is missing, `pull` it into place.
   Exit `3` means this is a new conversation; start with no file. A
   conversation missing from a `list` taken since the runtime started, and
   with no local file, is new too, so it needs no `pull`.
2. After a successful turn, `push` the session file.

### Messages the site adds

The site can add messages between turns, such as an approval decision or a
notice about a scheduled job. They are not in the runtime's file. The plugin
lists them in the turn's chat context, `wp agents chat-context
--session-id=<id>`, which the runtime adds to its system prompt. Each message
appears once, in order, with the message it came after. The list is there on
every turn, so nothing needs to track what the runtime has already seen, and it
survives a restored session. It holds the newest 20, up to 2,000 characters each.

`push` marks the messages it saves with `wp_coding_agents_runtime_message`;
every other message counts as the site's. In a conversation with messages saved
before that marker existed, the list starts at the first marked one.

The payload is the runtime's own file and stays opaque. Pi is today's runtime;
another runtime can use the same two commands with its own file.

The [Roadie conversation recorder](roadie-conversation-recorder.md) uses the
same store for the visible messages of Roadie chat threads.

The [turn contract](turn-contract.md) (`wca-turn/1`) uses `pull`, `push` and
`list` as its session store's restore, save and list commands.

## What is stored

Sessions use the store `WP_Agent_Conversation_Sessions::get_store()` resolves,
in the `site` workspace of the current blog. The plugin turns on the Agents
API default table store (`agents_api_enable_default_conversation_store`) unless
the host already registered a store through `wp_agent_conversation_store`. If
Agents API is not loaded or no store resolves, the commands exit `1` and say
so.

- The runtime table keys files by Agents API session ID alone and stores
  the raw file gzip-compressed and base64-encoded with its byte length and
  SHA-256. Tool calls, compaction and branch entries survive because the whole
  file is kept. `pull` checks the hash before writing anything.
- Agents API keeps a private saved-file marker so a newly recreated session
  does not restore a leftover file for the previous session. The legacy
  `wp_coding_agents_runtime` key stays private until migration.
- Push appends only new projected Pi messages in file order without replacing
  the shared transcript or other agents' messages. The projection includes
  plain user and assistant text, not thinking, tool calls or tool results.
  User messages are attributed to the pushing WordPress user; assistant
  messages use the supplied agent slug, if any. Clients can read the messages
  with `agents/get-conversation-session`.
- Push checkpoints `pushed_messages` by session ID after each batch of up to
  100 messages so a retry can resume. For a legacy file with no saved cursor,
  the existing transcript length is the baseline. A shorter projection
  resets the cursor to its new length without truncating the transcript.
- On creation the title is the first 80 characters of the first message.

An inbound Agents API chat event carries the session ID in `conversation_id`.
The bridge separately binds the session to the configured `runtime_id` for
routing; it does not allocate another conversation ID.

## Size limit

`push` rejects a session whose compressed, encoded form exceeds 12 MiB
(`WpCodingAgents_Runtime_Sessions::MAX_ENCODED_BYTES`), so the database write
stays under MariaDB's default 16 MiB `max_allowed_packet`. Pi session text
usually compresses well, so the raw file can be several times larger. A MySQL
server with a smaller `max_allowed_packet` lowers the effective limit.

## Test

`tests/runtime-sessions.sh` builds a throwaway SQLite-backed WordPress with
Agents API and the integration plugin, and checks the load order, the removal of
a leftover mu-plugin, the round trip and the listing with a Pi session fixture (`tests/fixtures/runtime-sessions/pi-session.jsonl`,
written by Pi's `SessionManager`). It downloads WP-CLI, Agents API and the
SQLite integration unless `WP_CLI_PHAR`, `AGENTS_API_DIR` and
`SQLITE_INTEGRATION_DIR` point at local copies. The tool tests also use a Data
Machine release that supports `person_id`, or a local copy at `DATA_MACHINE_DIR`.

`tests/external-wordpress-runtime.sh` checks external sites: the warning when
the plugin is missing, the removal through the mount, and a run without a mount
that changes nothing.

## Approval requests

A turn's commands run with `WP_AGENT_SESSION_ID` set to the conversation's session ID. The integration plugin gives it to Agents API, so an approval request raised by a `wp` command shows up in that conversation. An ID the current user can't save to is ignored.

While a runtime holds a chat turn's event, the plugin also gives Agents API that turn's run and claim, found by agent slug and session ID. `wp agents chat-context --agent=<slug> --session-id=<id>` then includes what is only for that turn, such as the replies to work the agent sent to other channels, and `wp coding-agents tools run` can send such work. Neither command takes or prints the claim. Needs Agents API 0.89.0.

A `wp` command inside a turn can't approve or decline a request; a person does that. This keeps an agent from answering its own request, but it isn't a sandbox: an agent with a shell on the site can change the site without asking.

With Agents API 0.99.0 or newer, `wp coding-agents tools run` raises a held change for the person whose message started the turn and, if they still have access to the agent and their effective mode is `approve`, applies it as them only if they have permission to make the change. Requests marked `always_ask` still wait for the asker to confirm. Commands outside a turn and unscoped administrator turns without a single asker do not auto-approve.

### Private turns run by a chat host

When the site does not hand out turns for a private chat, the host can call `wp-coding-agents/private-turn` over the Abilities REST API, authenticated as the person who wrote the message. Send `agent` (the registered runtime agent's slug), `session_id` and `state: started` before asking for tools or running the turn. The conversation must belong to the person or not be saved yet, and cannot be a channel or have other members. A claimed site turn always takes precedence.

The host must send `state: ended` with the same agent and session, authenticated as the same person, when the turn finishes, including on failure or cancellation. A record expires after at most 15 minutes; a person can have up to 20 open records, with the oldest dropped first. Scheduled runs and other agents never send `started`. A valid record lets an administrator's effective `approve` mode apply a held change as them; `ask` and `always_ask` still wait.

## An agent's own tools

An agent can be limited to some tools: its `tool_policy` in Data Machine. Data Machine applies it to the turns it runs itself. Pi runs tools with its own access to the site, so the integration plugin applies the policy to those turns through Agents API: `tools` in the answer of `wp agents chat-context --agent=<slug>` and `chat_tools` in `agents/can-access-agent`. It counts for everyone, administrators included. A caller passes the list on as the turn's [`tools`](turn-contract.md), and doesn't run the turn when it can't get one.

The list names two kinds of tools:

- **Pi's own:** `read`, `grep`, `find`, `ls`, `bash`, `edit` and `write`. `bash` can do whatever the others do, so an agent that has it isn't really limited.
- **The site's:** the tools `datamachine/list-agent-tools` gives the agent, such as `agent_memory`. A caller registers these with Pi. An agent without `bash` has no other way to use its memory.

Non-administrators get an agent's policy-allowed site tools only in a turn identified as answering their own message, either from a site claim or a [private turn record](#private-turns-run-by-a-chat-host). The host asks for `chat_tools` with `session_id` and runs each tool with the same ID in `WP_AGENT_SESSION_ID`. Non-administrators never get Pi's tools, even when a site tool shares a name with one. This requires Data Machine's tool abilities to accept `person_id`. The CLI takes that person from the turn record, not the tool arguments. Tools run with only the permissions shared by the asker and the agent owner; permission refusals leave nothing pending.

A site-managed turn for a non-administrator with no single identifiable asker cannot list or run site tools. Without a private turn record, a host-run private chat keeps the previous behavior: site tools run with the runtime account's access, so the host must ask for `chat_tools` first and leave the tools out for anyone it answers with an empty list.

| Command | What it does |
|---|---|
| `wp coding-agents tools list --agent=<slug>` | Prints the site tools the agent has, as a JSON array of `name`, `description`, `parameters` and more. With `--site-abilities`, also the other abilities of the site's plugins it may use, with `deferred` set: there can be hundreds, so have the model search them. |
| `wp coding-agents tools run <tool> --agent=<slug>` | Runs one as the agent. Its parameters are a JSON object on stdin, and its result is printed as JSON, also when the tool fails. |

`tests/smoke-agent-turn-tools.php` checks the list.
