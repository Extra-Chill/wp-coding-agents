# Roadie conversation recorder

Roadie's opt-in `wordpress-recorder.mjs` plugin records the original visible
messages in each thread in the site's Agents API conversation store. It does
not record tool output, thinking, status footers, or messages from Roadie's
`wordpress` platform (WordPress is already their store).

Each recorded thread carries the thread's current name as its session title:
the name it was created with, then each `thread_renamed` (Roadie renames
threads to follow session titles, and people rename them). Only the latest name
is sent, and an unchanged name is not resent.

## Enable recording

Set `recorder` on the context in `roadie-config/wordpress-context.json`:

```json
{
  "version": 1,
  "defaultContext": "site-agent",
  "contexts": {
    "site-agent": {
      "sitePath": "/srv/site",
      "agentSlug": "site-agent",
      "recorder": { "url": "https://example.com" }
    }
  }
}
```

On managed local WordPress installs, setup and upgrade provision a Data Machine
agent token named `roadie-recorder` with the `read` capability for the context's
`agentSlug`. If `url` is omitted, they use the WordPress `home` URL. They store
the token in the service's private (`0600`) `wordpress-recorder.env` file and add
its variable name as `recorder.tokenEnv`. Leave `tokenEnv` unset to let the
installer choose it. Subsequent runs reuse the managed token. If its env value
is missing, setup or upgrade revokes the old recorder token and mints a new one:
Data Machine cannot show the token again.

For an external WordPress site or a hand-managed service, set `recorder.url` and
`recorder.tokenEnv` and provide that variable in Roadie's environment. Mint the
token on the target site:

```sh
wp datamachine agents token create site-agent --label=roadie-recorder --capabilities='["read"]' --format=json
```

The `raw_token` is shown only once. Use HTTPS outside of local development, keep
the token out of JSON config and service templates, and restart Roadie after
changing its environment.

A channel uses the context in `channelContexts`, falling back to
`defaultContext`. Top-level `recorder` settings can supply defaults; a context
with `recorder: false` opts out. Legacy opt-ins (`recorder: true` or
`WP_CODING_AGENTS_ROADIE_RECORDER=1`) still require a token. The context's CLI
`transport` is not used for recording.

Use WordPress with the core Abilities REST API and Data Machine with Agents API
0.28 or newer. Verify the installed Data Machine build actually bundles or loads
that Agents API version before enabling the recorder. Requests post `{ "input": { ... } }` to
`{url}/wp-json/wp-abilities/v1/abilities/{ability}/run` with
`Authorization: Bearer datamachine_...`. The bridge authenticates as its agent,
not a WordPress user, and can record only its own agent's threads.

## Upgrade from an application password

The recorder no longer reads `user` or `passwordEnv`. On a managed installation,
setup or upgrade migrates the old user's Roadie sessions for that context's
agent in WP-CLI batches, provisions the agent token, revokes only that user's
`roadie-recorder` application password, and replaces the old settings with `url`
and `tokenEnv`. Migration keeps session IDs and lineage and backfills
participants from message authors. It is safe to retry and never runs in a web
request. If the channel store is unavailable, the installer warns and keeps the
old settings for a retry after the site is updated. For a hand-managed site, run
the same migration script with `wp eval-file` (arguments: old login, agent slug,
and cursor starting at `0`; repeat with the reported cursor until it is `0`),
switch the config and environment, and revoke the old password on that site.

## What is recorded

- **Server and channel.** `agents/record-channel` records the platform as the
  connector, a server when provided, and the channel with its name, kind and
  parent server. If only a message arrives, it records the channel without those
  details. The spool caches channel IDs and sends updates when details change.
- **One session per thread.** `agents/create-conversation-session` uses the
  recorded channel as `session_owner` and the context's `agentSlug` as `agent`.
  The conversation has `context: "chat"`, scope `<platform>:<channelId>` and
  metadata `roadie_session_key: "<platform>:<threadId>"`. A fork supplies
  `parent_session_id` if the parent can be resolved. On a cache miss, the
  recorder lists sessions under the same channel owner and scope and matches
  the metadata key before creating a session. A person can read that channel's
  threads when one of their linked identities has posted there.
- **One item per visible message.** `agents/append-conversation-session`
  receives `id: "<platform>:<messageId>"`, `role` (`user` or `assistant`),
  `content` and metadata such as the author, timestamp and attachment links.
  The store skips item IDs already present in the session.
- **Edits and deletes are not recorded.** The REST abilities do not expose
  the former direct store metadata update. Original messages and any markers
  already stored are left unchanged.

## Batching and recovery

Actions append a small journal entry to
`$ROADIE_DATA_DIR/wordpress-recorder/spool.json` (default
`~/.roadie/wordpress-recorder/spool.json`). Set
`WP_CODING_AGENTS_ROADIE_RECORDER_SPOOL` to override the path. The recorder
checkpoints the journal after each flush, and can read pending events from the
previous spool format.

A flush starts after 5 seconds or when 50 events are queued. It groups queued
messages by session, preserving their order within each session, and sends up
to 100 messages per append request. A failed request stops the flush: completed
requests are checkpointed, and the failed group and unattempted work stay queued.
Background retries double the delay from 5 seconds to a maximum of 5 minutes.

The thread-to-session cache keeps the 2,000 most recently used entries. The
fast replay filter keeps up to 200 recent item IDs per thread, expires threads
inactive for 14 days, and discards older entries sooner to keep the combined
cache under about 1 MB. The undelivered queue is separate from that budget and
can grow during a long outage; it is not pruned. Once IDs fall out of the local
cache, duplicate prevention relies on the WordPress store.
