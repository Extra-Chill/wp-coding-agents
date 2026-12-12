// Records each Roadie thread's visible conversation in the site's Agents API
// conversation store (#1024, part 1). Roadie core emits thread and message
// actions (roadie#547); this plugin turns them into one conversation session
// per thread (`agents/create-conversation-session`) and one appended item per
// visible message (`agents/append-conversation-session`).
//
// Replies never wait on WordPress: every action is queued in a durable spool
// file under the Roadie data dir and flushed in the background, at most every
// 5 seconds or as soon as 50 events are queued, in a single `wp eval` that
// runs every queued create and append in order. A failed flush keeps the
// queue and retries with backoff. Appends are idempotent on the item id
// (`<platform>:<messageId>`): the store does not dedupe, so the spool keeps
// the last appended ids of each session.
//
// Opt-in: `WP_CODING_AGENTS_ROADIE_RECORDER=1`, or `"recorder": true` (or an
// object) at the top of wordpress-context.json or on a context. Off by default.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { resolveBinding } from './wordpress-context.mjs'
import { runWpEval } from './wordpress-ability.mjs'

export const ACTIONS = Object.freeze(['thread_created', 'message_received', 'message_sent', 'message_edited', 'message_deleted'])
export const CREATE_ABILITY = 'agents/create-conversation-session'
export const APPEND_ABILITY = 'agents/append-conversation-session'
export const LIST_ABILITY = 'agents/list-conversation-sessions'
export const SESSION_CONTEXT = 'chat'
export const RESULT_PREFIX = 'ROADIE-RECORDER '
export const FLUSH_INTERVAL_MS = 5000
export const FLUSH_THRESHOLD = 50
export const MAX_BACKOFF_MS = 5 * 60 * 1000
export const MAX_TRACKED_IDS = 1000
// The batch travels as one argv element; Linux caps a single argument at
// 128 KiB, so a flush takes as many ops as fit in 64 KiB of JSON (about
// 86 KiB once base64-encoded, plus the PHP around it).
export const MAX_BATCH_BYTES = 64 * 1024
const FLUSH_TIMEOUT_MS = 60000
// WordPress itself is the thread store for the wordpress platform (#771).
const SKIPPED_PLATFORMS = new Set(['wordpress'])

const nonEmpty = (value) => typeof value === 'string' && value !== ''
export const sessionKeyFor = (platform, threadId) => `${platform}:${threadId}`
export const itemIdFor = (platform, messageId) => `${platform}:${messageId}`

export function defaultSpoolPath(env = process.env) {
  if (nonEmpty(env.WP_CODING_AGENTS_ROADIE_RECORDER_SPOOL)) return env.WP_CODING_AGENTS_ROADIE_RECORDER_SPOOL
  const dataDir = nonEmpty(env.ROADIE_DATA_DIR) ? env.ROADIE_DATA_DIR : path.join(os.homedir(), '.roadie')
  return path.join(dataDir, 'wordpress-recorder', 'spool.json')
}

const emptySpool = () => ({ version: 1, queue: [], sessions: {}, appended: {} })

export function loadSpool(spoolPath) {
  let raw
  try { raw = fs.readFileSync(spoolPath, 'utf8') } catch (error) {
    if (error?.code === 'ENOENT') return emptySpool()
    throw error
  }
  const spool = JSON.parse(raw)
  if (!spool || spool.version !== 1 || !Array.isArray(spool.queue)) throw new Error(`Unrecognized recorder spool at ${spoolPath}`)
  return { ...emptySpool(), ...spool, sessions: spool.sessions ?? {}, appended: spool.appended ?? {} }
}

export function saveSpool(spoolPath, spool) {
  fs.mkdirSync(path.dirname(spoolPath), { recursive: true, mode: 0o700 })
  const temp = `${spoolPath}.${process.pid}.tmp`
  fs.writeFileSync(temp, JSON.stringify(spool), { mode: 0o600 })
  fs.renameSync(temp, spoolPath)
}

function loadConfig(configPath) {
  const config = JSON.parse(fs.readFileSync(configPath, 'utf8'))
  if (config.version !== 1 || !config.contexts) throw new Error('Use version 1 with contexts in wordpress-context.json')
  return config
}

/** The context key a channel's events belong to, as wordpress-context.mjs binds it. */
export function contextKeyFor(config, channelId) {
  return config.channelContexts?.[channelId] ?? config.defaultContext ?? null
}

const recorderSetting = (value) => (value === true ? {} : (value && typeof value === 'object' ? value : null))

/**
 * Recorder settings for a context, or null when recording is off there.
 * `user` is the WordPress user to run as when the transport does not already
 * carry `--user` (the same owner runtime sessions use: the current user).
 */
export function recorderFor(config, contextKey, env = process.env) {
  if (!contextKey) return null
  const binding = resolveBinding(config, { contextId: contextKey })
  if (!binding) return null
  const forced = env.WP_CODING_AGENTS_ROADIE_RECORDER === '1'
  const local = recorderSetting(binding.recorder)
  const global = recorderSetting(config.recorder)
  if (!forced && !local && !global) return null
  if (binding.recorder === false) return forced ? { binding, user: env.WP_CODING_AGENTS_ROADIE_RECORDER_USER } : null
  const user = [env.WP_CODING_AGENTS_ROADIE_RECORDER_USER, local?.user, global?.user].find((value) => (typeof value === 'string' && value) || Number.isSafeInteger(value))
  return { binding, user: user === undefined ? undefined : String(user) }
}

function attachmentsOf(list) {
  return (Array.isArray(list) ? list : [])
    .filter((entry) => entry && nonEmpty(entry.url))
    .map((entry) => ({ url: entry.url, ...(nonEmpty(entry.name) ? { name: entry.name } : {}), ...(nonEmpty(entry.contentType) ? { content_type: entry.contentType } : {}) }))
}

// ---------------------------------------------------------------------------
// The batch: one `wp eval` that runs every queued op in order and prints one
// `ROADIE-RECORDER {json}` line per completed op, so a batch that dies midway
// still tells the recorder exactly what was written.
// ---------------------------------------------------------------------------

export function batchPhp(batch) {
  const encoded = Buffer.from(JSON.stringify(batch)).toString('base64')
  return `
$batch = json_decode( base64_decode( '${encoded}', true ), true );
$emit = function ( $line ) { echo '${RESULT_PREFIX}' . wp_json_encode( $line, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE ) . "\\n"; };
$fail = function ( $i, $code, $message ) use ( $emit ) { $emit( array( 'i' => $i, 'ok' => false, 'code' => $code, 'message' => $message ) ); fwrite( STDERR, $code . ': ' . $message . PHP_EOL ); exit( 1 ); };
$ability = function ( $name ) { return function_exists( 'wp_get_ability' ) ? wp_get_ability( $name ) : null; };
if ( ! is_array( $batch ) || ! is_array( $batch['ops'] ?? null ) ) { $fail( -1, 'roadie_recorder_bad_batch', 'The recorder batch did not decode.' ); }
if ( get_current_user_id() <= 0 ) { $fail( -1, 'roadie_recorder_no_user', 'Run the recorder as the owning WordPress user (--user=<user>).' ); }
$workspace = array( 'workspace_type' => 'site', 'workspace_id' => (string) get_current_blog_id() );
$sessions = is_array( $batch['sessions'] ?? null ) ? $batch['sessions'] : array();
$find = function ( $key, $scope ) use ( $ability ) {
	$list = $ability( '${LIST_ABILITY}' );
	if ( ! $list ) { return ''; }
	for ( $offset = 0, $page = 0; $page < 20; $offset += 100, $page++ ) {
		$result = $list->execute( array( 'scope' => $scope, 'context' => '${SESSION_CONTEXT}', 'limit' => 100, 'offset' => $offset ) );
		$rows = is_array( $result ) ? ( $result['sessions'] ?? array() ) : array();
		if ( ! is_array( $rows ) ) { return ''; }
		foreach ( $rows as $row ) {
			if ( is_array( $row ) && $key === ( $row['metadata']['roadie_session_key'] ?? null ) && ! empty( $row['session_id'] ) ) { return (string) $row['session_id']; }
		}
		if ( count( $rows ) < 100 ) { return ''; }
	}
	return '';
};
foreach ( $batch['ops'] as $i => $op ) {
	$key = (string) ( $op['key'] ?? '' );
	if ( 'session' === ( $op['op'] ?? '' ) ) {
		if ( empty( $sessions[ $key ] ) ) { $sessions[ $key ] = $find( $key, (string) $op['scope'] ); }
		if ( empty( $sessions[ $key ] ) ) {
			$create = $ability( '${CREATE_ABILITY}' );
			if ( ! $create ) { $fail( $i, 'roadie_recorder_no_ability', 'The ${CREATE_ABILITY} ability is not registered.' ); }
			$input = $workspace + array( 'context' => '${SESSION_CONTEXT}', 'scope' => (string) $op['scope'], 'metadata' => (object) ( $op['metadata'] ?? array() ) );
			$parent = (string) ( $op['parent_key'] ?? '' );
			if ( '' !== $parent && ! empty( $sessions[ $parent ] ) ) { $input['parent_session_id'] = (string) $sessions[ $parent ]; }
			$result = $create->execute( $input );
			if ( is_wp_error( $result ) ) { $fail( $i, $result->get_error_code(), $result->get_error_message() ); }
			$id = is_array( $result ) ? (string) ( $result['session']['session_id'] ?? '' ) : '';
			if ( '' === $id ) { $fail( $i, 'roadie_recorder_no_session_id', 'The conversation store returned no session id.' ); }
			$sessions[ $key ] = $id;
		}
		$emit( array( 'i' => $i, 'ok' => true, 'key' => $key, 'session_id' => (string) $sessions[ $key ] ) );
		continue;
	}
	if ( empty( $sessions[ $key ] ) ) { $fail( $i, 'roadie_recorder_unknown_session', 'No session for ' . $key . '.' ); }
	if ( 'append' === ( $op['op'] ?? '' ) ) {
		$append = $ability( '${APPEND_ABILITY}' );
		if ( ! $append ) { $fail( $i, 'roadie_recorder_no_ability', 'The ${APPEND_ABILITY} ability is not registered.' ); }
		$result = $append->execute( array( 'session_id' => (string) $sessions[ $key ], 'messages' => array( $op['item'] ) ) );
		if ( is_wp_error( $result ) ) { $fail( $i, $result->get_error_code(), $result->get_error_message() ); }
		$emit( array( 'i' => $i, 'ok' => true, 'key' => $key, 'id' => (string) ( $op['item']['id'] ?? '' ) ) );
		continue;
	}
	if ( 'mark' === ( $op['op'] ?? '' ) ) {
		// Edit/delete markers are best effort: a store without get_session
		// skips them rather than blocking every later message.
		$store = class_exists( 'AgentsAPI\\\\Core\\\\Database\\\\Chat\\\\WP_Agent_Conversation_Sessions' ) ? \\AgentsAPI\\Core\\Database\\Chat\\WP_Agent_Conversation_Sessions::get_store() : null;
		$session = ( $store && method_exists( $store, 'get_session' ) ) ? $store->get_session( (string) $sessions[ $key ] ) : null;
		if ( ! is_array( $session ) ) { $emit( array( 'i' => $i, 'ok' => true, 'key' => $key, 'skipped' => 'no_store' ) ); continue; }
		$metadata = is_array( $session['metadata'] ?? null ) ? $session['metadata'] : array();
		$kind = 'deleted' === ( $op['kind'] ?? '' ) ? 'deleted' : 'edited';
		$markers = is_array( $metadata[ $kind ] ?? null ) ? $metadata[ $kind ] : array();
		$markers[ (string) $op['item_id'] ] = $op['marker'];
		$metadata[ $kind ] = $markers;
		$saved = $store->update_session( (string) $sessions[ $key ], is_array( $session['messages'] ?? null ) ? $session['messages'] : array(), $metadata );
		$emit( array( 'i' => $i, 'ok' => true, 'key' => $key, 'skipped' => $saved ? '' : 'update_failed' ) );
		continue;
	}
	$emit( array( 'i' => $i, 'ok' => true, 'key' => $key, 'skipped' => 'unknown_op' ) );
}
`
}

/** The `ROADIE-RECORDER` result lines in a batch's stdout, in order. */
export function parseBatchResults(stdout) {
  const results = []
  for (const line of String(stdout ?? '').split('\n')) {
    const start = line.indexOf(RESULT_PREFIX)
    if (start === -1) continue
    try { results.push(JSON.parse(line.slice(start + RESULT_PREFIX.length))) } catch {}
  }
  return results
}

// ---------------------------------------------------------------------------
// The recorder: action handlers enqueue, a timer flushes.
// ---------------------------------------------------------------------------

export function createRecorder({
  configPath,
  spoolPath = defaultSpoolPath(),
  env = process.env,
  intervalMs = FLUSH_INTERVAL_MS,
  threshold = FLUSH_THRESHOLD,
  maxBackoffMs = MAX_BACKOFF_MS,
  logger = console,
  autoFlush = true,
} = {}) {
  let spool = loadSpool(spoolPath)
  let timer = null
  let inFlight = null
  let failures = 0
  let stopped = false

  const persist = () => saveSpool(spoolPath, spool)
  const queuedSession = (key) => spool.queue.some((op) => op.op === 'session' && op.key === key)
  const knownSession = (key) => Boolean(spool.sessions[key]) || queuedSession(key)
  const appendedIds = (key) => (spool.appended[key] ??= [])
  const isRecorded = (key, id) => appendedIds(key).includes(id) || spool.queue.some((op) => op.op === 'append' && op.item.id === id)

  const backoffMs = () => Math.min(maxBackoffMs, intervalMs * 2 ** Math.max(0, failures - 1))

  const schedule = (delay) => {
    if (!autoFlush || stopped || !spool.queue.length || inFlight) return
    if (timer && delay === undefined) return
    if (timer) clearTimeout(timer)
    timer = setTimeout(() => { timer = null; flush().catch(() => {}) }, delay ?? (failures ? backoffMs() : intervalMs))
    timer.unref?.()
  }

  const afterEnqueue = () => {
    persist()
    if (spool.queue.length >= threshold && !failures) schedule(0)
    else schedule()
  }

  const sessionOp = (context, payload, extra = {}) => ({
    op: 'session',
    context,
    key: sessionKeyFor(payload.platform, payload.threadId),
    scope: `${payload.platform}:${payload.channelId}`,
    ...(nonEmpty(payload.parentThreadId) ? { parent_key: sessionKeyFor(payload.platform, payload.parentThreadId) } : {}),
    metadata: {
      source: 'roadie',
      roadie_session_key: sessionKeyFor(payload.platform, payload.threadId),
      platform: payload.platform,
      channel_id: payload.channelId,
      thread_id: payload.threadId,
      title: nonEmpty(payload.title) ? payload.title : '',
      ...(nonEmpty(payload.parentThreadId) ? { parent_thread_id: payload.parentThreadId } : {}),
      ...extra,
    },
  })

  const ensureSession = (context, payload) => {
    const key = sessionKeyFor(payload.platform, payload.threadId)
    if (!knownSession(key)) spool.queue.push(sessionOp(context, payload))
    return key
  }

  // Validate, resolve the context and the opt-in; null means "not recorded".
  const admit = (payload, needsMessage) => {
    if (!payload || !nonEmpty(payload.platform) || !nonEmpty(payload.channelId) || !nonEmpty(payload.threadId)) return null
    if (SKIPPED_PLATFORMS.has(payload.platform)) return null
    if (needsMessage && !nonEmpty(payload.messageId)) return null
    const config = loadConfig(configPath)
    const context = contextKeyFor(config, payload.channelId)
    return recorderFor(config, context, env) ? context : null
  }

  const handlers = {
    thread_created(payload) {
      const context = admit(payload, false)
      if (!context) return
      const key = sessionKeyFor(payload.platform, payload.threadId)
      if (knownSession(key)) return
      const createdBy = payload.createdBy && nonEmpty(payload.createdBy.id)
        ? { created_by: { id: payload.createdBy.id, ...(nonEmpty(payload.createdBy.displayName) ? { display_name: payload.createdBy.displayName } : {}) } }
        : {}
      spool.queue.push(sessionOp(context, payload, { ...createdBy, ...(payload.createdAt ? { created_at: payload.createdAt } : {}) }))
      afterEnqueue()
    },
    message_received(payload) {
      const context = admit(payload, true)
      if (!context) return
      const key = ensureSession(context, payload)
      const id = itemIdFor(payload.platform, payload.messageId)
      if (isRecorded(key, id)) { persist(); return }
      const author = payload.author ?? {}
      spool.queue.push({
        op: 'append', context, key,
        item: {
          id,
          role: 'user',
          content: typeof payload.text === 'string' ? payload.text : '',
          metadata: {
            author_id: nonEmpty(author.id) ? author.id : '',
            author_display_name: nonEmpty(author.displayName) ? author.displayName : '',
            ...(author.isBot ? { author_is_bot: true } : {}),
            created_at: payload.createdAt ?? null,
            attachments: attachmentsOf(payload.attachments),
          },
        },
      })
      afterEnqueue()
    },
    message_sent(payload) {
      if (payload?.footer === true) return
      const context = admit(payload, true)
      if (!context) return
      const key = ensureSession(context, payload)
      const id = itemIdFor(payload.platform, payload.messageId)
      if (isRecorded(key, id)) { persist(); return }
      spool.queue.push({
        op: 'append', context, key,
        item: {
          id,
          role: 'assistant',
          content: typeof payload.text === 'string' ? payload.text : '',
          metadata: {
            ...(nonEmpty(payload.sessionId) ? { roadie_session_id: payload.sessionId } : {}),
            created_at: payload.createdAt ?? null,
            attachments: attachmentsOf(payload.attachments),
          },
        },
      })
      afterEnqueue()
    },
    message_edited(payload) {
      const context = admit(payload, true)
      if (!context) return
      const key = sessionKeyFor(payload.platform, payload.threadId)
      if (!knownSession(key)) return
      spool.queue.push({ op: 'mark', context, key, kind: 'edited', item_id: itemIdFor(payload.platform, payload.messageId), marker: { edited_at: payload.editedAt ?? null, text: typeof payload.text === 'string' ? payload.text : '' } })
      afterEnqueue()
    },
    message_deleted(payload) {
      const context = admit(payload, true)
      if (!context) return
      const key = sessionKeyFor(payload.platform, payload.threadId)
      if (!knownSession(key)) return
      spool.queue.push({ op: 'mark', context, key, kind: 'deleted', item_id: itemIdFor(payload.platform, payload.messageId), marker: { deleted_at: payload.deletedAt ?? null } })
      afterEnqueue()
    },
  }

  /** Enqueue one Roadie action. Never throws and never waits on WordPress. */
  const handle = (action, payload) => {
    try { handlers[action]?.(payload) } catch (error) { logger.warn?.(`wordpress-recorder: ${action} not recorded: ${error instanceof Error ? error.message : String(error)}`) }
  }

  // The next batch: queued ops of the first op's context, in order, up to the
  // argv budget. Appends already recorded (a replay that slipped in before
  // its first copy flushed) are dropped here.
  const takeBatch = () => {
    const context = spool.queue[0].context
    const ops = []
    let bytes = 0
    for (const op of spool.queue) {
      if (op.context !== context) break
      const size = Buffer.byteLength(JSON.stringify(op))
      if (ops.length && bytes + size > MAX_BATCH_BYTES) break
      ops.push(op)
      bytes += size
    }
    return { context, ops }
  }

  const commit = (ops, results) => {
    let done = 0
    for (const result of results) {
      if (result?.ok !== true || result.i !== done) break
      const op = ops[done]
      if (op.op === 'session' && nonEmpty(result.session_id)) spool.sessions[op.key] = result.session_id
      if (op.op === 'append') {
        const ids = appendedIds(op.key)
        ids.push(op.item.id)
        if (ids.length > MAX_TRACKED_IDS) ids.splice(0, ids.length - MAX_TRACKED_IDS)
      }
      done++
    }
    spool.queue.splice(0, done)
    return done
  }

  const flushOnce = async () => {
    if (!spool.queue.length) return { flushed: 0 }
    const config = loadConfig(configPath)
    const { context, ops } = takeBatch()
    const recorder = recorderFor(config, context, env)
    if (!recorder) {
      // The context is gone or recording was turned off: its queue cannot go anywhere.
      spool.queue = spool.queue.filter((op) => op.context !== context)
      persist()
      logger.warn?.(`wordpress-recorder: dropped ${ops.length} queued event(s) for context ${context}, which is no longer recorded`)
      return { flushed: 0, dropped: ops.length }
    }
    const keys = new Set(ops.flatMap((op) => [op.key, op.parent_key].filter(Boolean)))
    const sessions = Object.fromEntries([...keys].filter((key) => spool.sessions[key]).map((key) => [key, spool.sessions[key]]))
    const extraArgs = recorder.user && !recorder.binding.transport.some((arg) => arg.startsWith('--user')) ? [`--user=${recorder.user}`] : []
    let stdout
    let failure = null
    try {
      stdout = await runWpEval(recorder.binding, batchPhp({ sessions, ops }), { label: 'WordPress recorder flush failed', extraArgs, timeoutMs: Math.max(FLUSH_TIMEOUT_MS, recorder.binding.lookupTimeoutMs ?? 0) })
    } catch (error) {
      failure = error
      stdout = error.stdout ?? ''
    }
    const done = commit(ops, parseBatchResults(stdout))
    persist()
    if (!failure && done < ops.length) failure = new Error(`WordPress recorder flush stopped after ${done} of ${ops.length} event(s)`)
    if (failure) throw Object.assign(failure, { flushed: done })
    return { flushed: done }
  }

  /** Flush everything queued now; resolves with what was written, rejects when WordPress fails. */
  const flush = () => {
    if (inFlight) return inFlight
    if (timer) { clearTimeout(timer); timer = null }
    inFlight = (async () => {
      let flushed = 0
      try {
        while (spool.queue.length) {
          const result = await flushOnce()
          flushed += result.flushed
        }
        failures = 0
        return { flushed }
      } catch (error) {
        failures++
        logger.warn?.(`wordpress-recorder: ${error.message}; ${spool.queue.length} event(s) kept, retrying in ${Math.round(backoffMs() / 1000)}s`)
        throw error
      } finally {
        inFlight = null
        schedule()
      }
    })()
    return inFlight
  }

  const stop = () => {
    stopped = true
    if (timer) clearTimeout(timer)
    timer = null
  }

  schedule()
  return { handle, flush, stop, spool: () => spool, failures: () => failures, spoolPath }
}

export function register(roadie, options = {}) {
  const configPath = options.configPath ?? process.env.WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG ?? fileURLToPath(new URL('../wordpress-context.json', import.meta.url))
  if (!fs.existsSync(configPath)) return null
  let recorder
  try {
    recorder = createRecorder({ ...options, configPath })
  } catch (error) {
    // A spool that does not parse is set aside rather than blocking Roadie.
    const spoolPath = options.spoolPath ?? defaultSpoolPath()
    console.warn(`wordpress-recorder: ${error instanceof Error ? error.message : String(error)}; moving the spool aside`)
    try { fs.renameSync(spoolPath, `${spoolPath}.corrupt-${Date.now()}`) } catch {}
    recorder = createRecorder({ ...options, configPath })
  }
  for (const action of ACTIONS) roadie.addAction(action, (payload) => { recorder.handle(action, payload) })
  return recorder
}
