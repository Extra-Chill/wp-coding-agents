# Roadie conversation recorder

Roadie's opt-in `wordpress-recorder.mjs` plugin records the original visible
messages in each thread in the site's Agents API conversation store. It does
not record tool output, thinking, status footers, or messages from Roadie's
`wordpress` platform (WordPress is already their store).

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
      "recorder": { "url": "https://example.com", "user": "agent" }
    }
  }
}
```

On managed local WordPress installs, setup and upgrade provision an application
password named `roadie-recorder` for the WordPress login in `recorder.user`.
If `url` is omitted, they use the WordPress `home` URL. They store the password
in the service's private (`0600`) `wordpress-recorder.env` file and add its
variable name as `recorder.passwordEnv`. Leave `passwordEnv` unset to let the
installer choose it; if you supply a custom name, supply its value yourself.
Subsequent runs reuse the managed credential. If the env file is lost, restore
it from a secure backup or revoke the application password before rerunning
setup or upgrade; WordPress cannot show the password again.

For an external WordPress site or a hand-managed service, provide all three
fields and set the named variable in Roadie's environment to the application
password. Use HTTPS outside of local development. Do not put the password itself
in JSON or in a service template. Restart Roadie after changing its environment.

A channel uses the context in `channelContexts`, falling back to
`defaultContext`. Top-level `recorder` settings can supply defaults; a context
with `recorder: false` opts out. Legacy opt-ins (`recorder: true` or
`WP_CODING_AGENTS_ROADIE_RECORDER=1`) still require REST credentials. For
provisioning, `WP_CODING_AGENTS_ROADIE_RECORDER_USER` can supply a missing login.
The context's CLI `transport` is not used for recording.

Use WordPress with the core Abilities REST API and an Agents API release that
includes [idempotent conversation appends](https://github.com/Automattic/agents-api/pull/625).
The WordPress user must be authorized to use the conversation abilities. Each
request posts `{ "input": { ... } }` to
`{url}/wp-json/wp-abilities/v1/abilities/{ability}/run` using HTTP Basic auth.

## What is recorded

- **One session per thread.** `agents/create-conversation-session` uses the
  authenticated user's site workspace and the context's `agentSlug`. The
  conversation has `context: "chat"`, scope `<platform>:<channelId>` and
  metadata `roadie_session_key: "<platform>:<threadId>"`. A fork supplies
  `parent_session_id` if the parent can be resolved. On a cache miss for an
  existing thread, the recorder pages through `agents/list-conversation-sessions`
  in the same scope and matches the metadata key before creating a session.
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
