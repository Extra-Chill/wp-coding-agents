# Runtime sessions

A runtime that drives Pi keeps its conversation in a session file on its own
disk. When that disk is replaced (a rebuilt sandbox, a cleanup, a template
upgrade), the history goes with it. The `wp-coding-agents-runtime-sessions.php`
mu-plugin keeps a copy in a dedicated table in the site's WordPress database,
so the runtime can put it back. Agents API stores the projected conversation.

Setup and upgrade install the mu-plugin on colocated sites. An
`--external-wordpress` setup with `--wordpress-mount <path>` copies it into
`<path>/wp-content/mu-plugins`. The copy only happens when the file is missing
or different, and it leaves the mount's ownership and mode alone because the
remote host owns those files. Without a mount, setup skips the mu-plugin. Hosts
that install mu-plugins themselves copy
`templates/wp-coding-agents-runtime-sessions.php`.

## Commands

Run them as the user who owns the conversation (`--user=<user>`), through
whatever transport reaches the site (`wp-control`, or `site-exec wp …`).

```bash
wp --user=agent coding-agents session push <conversation> [--agent=<slug>] [--porcelain] < session.jsonl
wp --user=agent coding-agents session pull <conversation> > session.jsonl
wp --user=agent coding-agents session list
```

- `push` reads the runtime's session file on stdin and upserts one
  conversation session owned by the current user. `<conversation>` is the
  runtime's conversation ID, 1–191 characters of letters, digits, `.`, `_`,
  `:` or `-`. Later pushes for the same user and conversation update that
  session instead of creating another. Push requires Agents API 0.32.0 or later.
  Configure the runtime's save command with `--agent=<slug>` when the runtime
  knows the answering agent (for example, the `agent` in a WordPress chat
  turn's event attributes). Omit the flag when no slug is available.
  `--porcelain` prints only the Agents API session ID.
- `pull` writes the stored file to stdout byte for byte. Exit status `3` means
  no session is stored for that user and conversation. Any other failure exits
  `1`.
- `list` prints the ID of each of the current user's conversations with a
  stored session, one per line, newest first. A runtime can use this list at
  startup to decide which conversations need restoring, even during migration.

## Migrating an existing site

After syncing the mu-plugin, setup and upgrade run `wp coding-agents session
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

Until migration completes, `list` includes both runtime-table conversations
and legacy conversations in the Agents API table store without loading their
session files. After migration it lists only runtime-table conversations.
An unmigrated session can still be pulled, and a push to it moves the payload
and updates the same Agents API session.

## Before and after each turn

1. Before a turn, if the local session file is missing, `pull` it into place.
   Exit `3` means this is a new conversation; start with no file. A
   conversation missing from a `list` taken since the runtime started, and
   with no local file, is new too, so it needs no `pull`.
2. After a successful turn, `push` the session file.

The payload is the runtime's own file and stays opaque. Pi is today's runtime;
another runtime can use the same two commands with its own file.

The [Roadie conversation recorder](roadie-conversation-recorder.md) uses the
same store for the visible messages of Roadie chat threads.

The [turn contract](turn-contract.md) (`wca-turn/1`) uses `pull`, `push` and
`list` as its session store's restore, save and list commands.

## What is stored

Sessions use the store `WP_Agent_Conversation_Sessions::get_store()` resolves,
in the `site` workspace of the current blog. The mu-plugin turns on the Agents
API default table store (`agents_api_enable_default_conversation_store`) unless
the host already registered a store through `wp_agent_conversation_store`. If
Agents API is not loaded or no store resolves, the commands exit `1` and say
so.

- The runtime table keys sessions by user and runtime conversation ID and stores
  the raw file gzip-compressed and base64-encoded with its byte length and
  SHA-256. Tool calls, compaction and branch entries survive because the whole
  file is kept. `pull` checks the hash before writing anything.
- Agents API metadata exposes `runtime_conversation` without the raw file.
  The legacy `wp_coding_agents_runtime` key stays private until migration.
- Push appends only new projected Pi messages to the shared transcript, in
  file order, without replacing messages from other agents. The projection
  includes plain user and assistant text, not thinking, tool calls or tool
  results. User messages are attributed to the pushing WordPress user, and
  assistant messages use the supplied agent slug, if any. If the projection
  shrinks, the runtime's saved count resets without changing the transcript.
  Clients can read the messages with `agents/get-conversation-session`.
- On creation the title is the first 80 characters of the first message.

Sessions are private to their owner under the store's existing visibility and
capability rules. Another user's `pull` reports not found.

## Size limit

`push` rejects a session whose compressed, encoded form exceeds 12 MiB
(`WpCodingAgents_Runtime_Sessions::MAX_ENCODED_BYTES`), so the database write
stays under MariaDB's default 16 MiB `max_allowed_packet`. Pi session text
usually compresses well, so the raw file can be several times larger. A MySQL
server with a smaller `max_allowed_packet` lowers the effective limit.

## Test

`tests/runtime-sessions.sh` builds a throwaway SQLite-backed WordPress with
Agents API, installs the mu-plugin with the installer, and checks the round
trip and the listing with a Pi session fixture (`tests/fixtures/runtime-sessions/pi-session.jsonl`,
written by Pi's `SessionManager`). It downloads WP-CLI, Agents API and the
SQLite integration unless `WP_CLI_PHAR`, `AGENTS_API_DIR` and
`SQLITE_INTEGRATION_DIR` point at local copies.

`tests/external-wordpress-runtime.sh` checks the external install. It covers a
first install into the mount, a repeat run that leaves the file untouched, and a
run without a mount that still succeeds.
