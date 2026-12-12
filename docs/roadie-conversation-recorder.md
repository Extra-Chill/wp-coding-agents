# Roadie conversation recorder

The managed `wordpress-recorder.mjs` Roadie plugin records each Roadie
thread's visible conversation in the site's Agents API conversation store.
That is the same store [runtime sessions](runtime-sessions.md) use. Runtime
sessions keep the runtime's raw session file. The recorder keeps what people
saw in chat: each person's message and each Roadie reply.

It subscribes to Roadie's core thread and message actions (roadie#547):
`thread_created`, `message_received`, `message_sent`, `message_edited` and
`message_deleted`.

## Turning it on

The recorder is off by default. Turn it on for a host with either:

- `WP_CODING_AGENTS_ROADIE_RECORDER=1` in the Roadie service environment, or
- `"recorder": true` in `roadie-config/wordpress-context.json`, either at the
  top level for every context or on one context.

```json
{
  "version": 1,
  "defaultContext": "site-agent",
  "contexts": {
    "site-agent": {
      "sitePath": "/srv/site",
      "agentSlug": "site-agent",
      "transport": ["wp"],
      "recorder": { "user": "agent" }
    }
  }
}
```

A channel's events go to the context that `channelContexts` binds it to, or to
`defaultContext`, just as the [current-speaker context](roadie-user-context.md)
binds them. Threads on the `wordpress` platform are not recorded, because
WordPress is already their store.

## Owner and workspace

Like runtime sessions, recorded sessions belong to the current WordPress user,
in the `site` workspace of the current blog. The recorder runs WP-CLI through
the context's `transport` as that user. If the transport already passes
`--user`, that user is the owner. Otherwise the recorder adds `--user=<user>`
from `recorder.user` on the context, `recorder.user` at the top level, or
`WP_CODING_AGENTS_ROADIE_RECORDER_USER`. A flush without a user fails with
`roadie_recorder_no_user`, and the recorder keeps the queue.

## What is stored

- **One session per thread.** A thread's session key is
  `<platform>:<threadId>`. The session is created with
  `agents/create-conversation-session`, with `context` `chat` and `scope`
  `<platform>:<channelId>`. Its metadata holds `platform`, `channel_id`,
  `thread_id`, `title` and `roadie_session_key`. A thread created with a
  `parentThreadId` (a fork) gets `parent_session_id` set to the parent
  thread's session when the recorder knows that session. Its metadata also
  holds `parent_thread_id`. The spool remembers which session ID belongs to
  which key. If the spool is lost, the recorder looks for a session whose
  `metadata.roadie_session_key` matches, using
  `agents/list-conversation-sessions`, before it creates a new one.
- **One item per visible message**, appended with
  `agents/append-conversation-session`, as
  `{ id: "<platform>:<messageId>", role, content, metadata }`.
  `message_received` gives role `user`, with `author_id`,
  `author_display_name`, `created_at` and `attachments` (`url`, `name`,
  `content_type`). `message_sent` gives role `assistant`, with `created_at`,
  `attachments` and `roadie_session_id`. Footers (`footer: true`) are not
  recorded.
- **Edits and deletes** are markers in session metadata, keyed by item ID:
  `edited[<id>] = { edited_at, text }` and `deleted[<id>] = { deleted_at }`.
  The recorded message itself is left unchanged. The recorder writes the
  markers through the store's `get_session` and `update_session`. On a store
  without those methods, the markers are skipped rather than blocking later
  messages.

## Batching and the spool

Roadie's replies never wait on WordPress. Each action is first written to a
durable spool at `$ROADIE_DATA_DIR/wordpress-recorder/spool.json` (by default
`~/.roadie/wordpress-recorder/spool.json`).
`WP_CODING_AGENTS_ROADIE_RECORDER_SPOOL` overrides the path. The queue
survives a restart.

The queue is flushed in the background, at most every 5 seconds, or as soon
as 50 events are waiting. A flush is one `wp --path=<site> eval` that runs
every queued create and append in order. For each step it completes, it
prints a `ROADIE-RECORDER {json}` line. The recorder commits only the steps
that report success. A failed or interrupted flush keeps everything after
the last completed step. It retries with backoff, doubling from 5 seconds up
to 5 minutes. One flush carries at most about 64 KiB of events so that it
fits in one command-line argument, and any remaining events follow in the
next `wp eval`.

The store does not reject duplicates, so idempotency comes from the spool. It
keeps the last 1000 appended item IDs of each session, and an event whose
item ID is already recorded or already queued is dropped. Re-sending the same
`messageId` after a retry or a restart therefore adds nothing. If the spool
itself is lost, the session is found again, but a replayed message can be
appended twice.

The WordPress plugins share their WP-CLI plumbing through
`wordpress-ability.mjs`, which builds the ability-call PHP, runs
`wp eval` and parses its output. That module registers nothing, and it is
not listed in `ROADIE_PLUGINS`.

## Test

`tests/roadie-wordpress-recorder.mjs` drives the plugin with a fake Roadie
action bus and a fake `wp` that records the PHP it receives and plays the
conversation store. It checks these cases:

- three messages become one create and three appends in a single flush;
- footers are skipped;
- a replayed message after a restart adds nothing;
- a fork sets the parent session;
- a failing `wp` keeps the spool, and a later flush succeeds.

When `php` is installed, it also runs the batch PHP against stub abilities.
