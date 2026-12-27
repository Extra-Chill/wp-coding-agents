# Turn contract v1 (`wca-turn/1`)

This is the interface wp-coding-agents defines for running agent turns. A caller (a WordPress.com turn hook, wca's WordPress chat connector, or a shell script) uses it to send a message into a conversation and get back events and a reply. It works the same whichever harness runs underneath. An **implementation** is a long-running process that serves this API. Roadie's session host is the default implementation.

## Transport

- The implementation serves HTTP/1.1 on a Unix socket. The installer chooses the path, and the socket is mode `0600`, owned by the user the agent runs as.
- Request bodies are JSON (`content-type: application/json`).
- A streaming response is NDJSON (`content-type: application/x-ndjson`): one JSON object per line, flushed as each record is produced.
- Every route is under `/v1/`.

## Conversation IDs

The conversation ID is the Agents API session ID. Pass it through unchanged from the caller to the runtime and the [session store](runtime-sessions.md). For an A2A caller it is `message.contextId`; for an Agents API chat event it is `conversation_id`. A2A accepts up to 128 characters (letters, digits, `.`, `_`, `:` or `-`); the runtime store also accepts longer legacy IDs up to 191 characters.

## `GET /v1/status`

Returns `200` with:

```json
{
  "contract": "wca-turn/1",
  "implementation": { "name": "roadie-session-host", "version": "0.100.0" },
  "harness": { "name": "pi", "version": "1.8.0" },
  "uptime_ms": 25146,
  "conversations": [
    { "conversation": "u1-abc", "busy": false, "saving": false, "idle_ms": 13964 }
  ]
}
```

- `conversations` lists every conversation with a session that is open, busy, or still saving.
- A caller treats the implementation as ready once `/v1/status` answers `200` with `contract` equal to `wca-turn/1`.

## `POST /v1/turns`

Request:

| Field | Type | Required | Meaning |
|---|---|---|---|
| `conversation` | string | yes | The conversation ID. |
| `message` | string | yes | The user's message, non-empty. |
| `images` | string[] | no | Absolute paths to PNG, JPEG, GIF or WebP files to attach to the message. |
| `system_prompt_append` | string[] | no | Text added to the end of the system prompt for this turn only. |
| `model` | string | no | `provider/id`. This turn and later turns of the conversation use it. |
| `deadline_ms` | integer | no | The turn is stopped after this long and ends with `timeout`. |
| `env` | object of strings | no | Environment variables for the tools this turn runs. A caller sets `WP_AGENT_SESSION_ID` to the conversation ID so what the tools do on the site, such as [asking for approval](runtime-sessions.md#approval-requests), is tied to the conversation. |
| `persist` | boolean | no, default `true` | `false`: the conversation is ephemeral. The implementation keeps no transcript on disk, doesn't restore or save it, and forgets it when the turn ends. |
| `tools` | string[] | no | The only tools this turn may run, by name; `[]` allows none. The implementation refuses any other call, and doesn't run commands or expand templates in the message. Without it, the turn has all the agent's tools. |
| `steer` | boolean | no, default `false` | `true`: deliver the message only into a running turn of the conversation. See [steer](#a-message-during-a-running-turn-steer). |

Unknown fields are rejected with `400`, and so is an invalid field.

The response is `200` with an NDJSON stream. Its last record is always one `turn_result`. Every record before it is an event:

| Record | Fields | Meaning |
|---|---|---|
| `{"type":"say","text":"…"}` | `text` | Text the agent wrote before it used tools: what it says it is about to do. |
| `{"type":"step","kind":"…","label":"…"}` | `kind`: `tool`, `thinking`, `compaction` or `retry`. `tool`: the tool name, when `kind` is `tool`. `label`: a short human-readable line, such as `Running wp option get blogname`, `Reading guide.md`, `Thinking`, `Compacting the conversation`, `Retrying the model request`. | A step the agent took. |
| `{"type":"turn_result","status":"…","reply":"…","error":"…"}` | `status`: `ok`, `error`, `aborted`, `timeout` or `steered`. `reply`: the text of the agent's final message. It is non-empty only when `status` is `ok`. `error`: present when `status` is `error`. | How the turn ended. |

Status values:
- **`ok`:** the agent finished its turn with a final message. A turn whose last message stopped for a tool call, was cut off at the length limit, or failed is not `ok`.
- **`error`:** the turn couldn't run or the model failed.
- **`aborted`:** a caller aborted the turn.
- **`timeout`:** `deadline_ms` passed.
- **`steered`:** see the next section.

Implementations may add fields to records, but never new `type` values. Callers ignore fields they don't know.

### A message during a running turn (steer)

When a turn arrives for a conversation that already has one running, the implementation delivers the new message into the running turn, the same way a user typing mid-turn would. It then answers the new request at once with a single `{"type":"turn_result","status":"steered","reply":""}`. The running turn's own result and reply cover both messages. If the running turn is ending and can no longer take a message, the new request waits for it and then runs as a turn of its own.

In a shared conversation, the authenticated speaker is the acting user for their turn, while the agent remains the runtime principal. The hosted caller must only steer a running turn with a message from the same speaker or one with equivalent turn authority. A message from a speaker with different authority must wait for a new turn under that speaker's authority. The `wca-turn/1` endpoint compares only `tools`: a message whose `tools` differ from the running turn's is never steered. It runs as a turn of its own, or with `steer: true` gets the `409` below. Any other difference in authority is the caller's to check.

A caller that must not start a new turn sends `steer: true`:
- If the conversation has a running turn that can take a message, the message is delivered into it, and the response is the usual `200` stream with the single record `{"type":"turn_result","status":"steered","reply":""}`.
- Otherwise, including when the running turn is ending and can no longer take a message, the response is `409` with `{"error":"no_running_turn"}`, and nothing runs, restores or saves.
- `persist`, `model`, `deadline_ms`, `env` and `system_prompt_append` are ignored, since they belong to the running turn. `images` are delivered with the message.

## `POST /v1/conversations/{conversation}/abort`

Returns `200 {"aborted": true}` when it stopped a running turn, and `{"aborted": false}` when the conversation had none. The aborted turn ends with `aborted`.

## `POST /v1/flush`

Waits until every pending session save has finished, then returns `200 {"flushed": true}`. A caller runs it before it pauses, snapshots or replaces the machine, so nothing in flight is lost.

## Session persistence

An implementation keeps each conversation's session in its own format, as an opaque file. The caller's **session store** keeps a copy elsewhere, so a conversation survives the machine being replaced. The installer configures the store as commands, and wca's store is `wp coding-agents session pull|push|list`, from the WP Coding Agents Integration plugin ([runtime sessions](runtime-sessions.md)):

| Command | Contract |
|---|---|
| restore `<session-id>` | Writes the session file to stdout. Exit `3`: no file to restore. Access denied and other store failures return a different non-zero exit. |
| save `<session-id>` | Reads the file from stdin and saves it under that ID. If the session does not exist, wca creates it under exactly that ID, owned by the current user in the site workspace. |
| list *(optional)* | Prints accessible session IDs with saved files, one per line. Not an authorization check. |

- **Restore:** before a conversation's first turn, when there is no local session, the implementation runs restore. Exit `3` starts a new conversation. Any other failure ends the turn with `error`, before anything is sent to the model. When list is configured, the implementation runs it once at startup, and a conversation missing from that list needs no restore.
- **Save:** after every turn that wrote to the session, whatever its status, the implementation saves the session. The save runs after `turn_result` is written, so it never delays the reply. The conversation shows `saving: true` until it finishes. Saves of one conversation run one at a time, latest last. A failed save is retried at the next save or flush. On SIGTERM, the implementation finishes pending saves before it exits.
- Ephemeral turns (`persist: false`) never restore or save.

## Conformance

[`tests/turn-contract/conformance.py`](../tests/turn-contract/conformance.py) in wp-coding-agents checks an implementation against this document. It is Python 3 with the standard library only. It needs a running implementation configured with:
- its fake session store, `conformance.py store <dir> restore|save|list`;
- a model that answers any message, and that takes at least 3 seconds on a message containing `[slow]`, so steering can be tested.

```
python3 conformance.py --socket <path> --session-dir <dir> --store-dir <dir>
```

It checks the status shape, the stream and result shapes, `ok` with a reply, `400` for invalid requests, steering, `steer: true` steering a running turn and answering `409` `no_running_turn` on an idle conversation without leaving a file, abort, ephemeral turns leaving no file, restore from the store before a first turn, save after a turn, and flush.

