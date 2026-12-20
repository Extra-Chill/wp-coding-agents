// Records each Roadie thread's visible conversation in the site's Agents API
// conversation store (#1024, part 1). Roadie core emits thread and message
// actions (roadie#547); this plugin turns them into one conversation session
// per thread (`agents/create-conversation-session`) and one appended item per
// visible message (`agents/append-conversation-session`).
//
// Replies never wait on WordPress. Actions append to a local spool journal;
// background flushes checkpoint it and send one REST append per session page.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { resolveBinding } from './wordpress-context.mjs'

export const ACTIONS = Object.freeze(['thread_created', 'thread_renamed', 'message_received', 'message_sent'])
export const RECORD_CHANNEL_ABILITY = 'agents/record-channel'
export const CREATE_ABILITY = 'agents/create-conversation-session'
export const APPEND_ABILITY = 'agents/append-conversation-session'
export const LIST_ABILITY = 'agents/list-conversation-sessions'
export const TITLE_ABILITY = 'agents/update-conversation-session-title'
export const SESSION_CONTEXT = 'chat'
export const FLUSH_INTERVAL_MS = 5000
export const FLUSH_THRESHOLD = 50
export const MAX_BACKOFF_MS = 5 * 60 * 1000
export const MAX_TRACKED_IDS = 200
export const MAX_SPOOL_THREADS = 2000
const RECENT_MS = 14 * 24 * 60 * 60 * 1000
const MAX_CACHE_BYTES = 950_000
const PAGE_SIZE = 100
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

const emptySpool = () => ({ version: 1, queue: [], channels: {}, sessions: {}, titles: {}, appended: {} })

export function loadSpool(spoolPath) {
  let raw
  try { raw = fs.readFileSync(spoolPath, 'utf8') } catch (error) {
    if (error?.code === 'ENOENT') return emptySpool()
    throw error
  }
  // The first line is an atomic checkpoint; subsequent lines are enqueues.
  const lines = raw.split('\n')
  const spool = JSON.parse(lines[0])
  if (!spool || spool.version !== 1 || !Array.isArray(spool.queue)) throw new Error('Unrecognized recorder spool')
  for (let i = 1; i < lines.length; i++) {
    if (!lines[i]) continue
    try { spool.queue.push(JSON.parse(lines[i])) } catch (error) {
      if (i !== lines.length - 1) throw error
    }
  }
  spool.channels ??= {}
  spool.sessions ??= {}
  spool.titles ??= {}
  spool.appended ??= {}
  for (const [key, entry] of Object.entries(spool.appended)) {
    if (Array.isArray(entry)) spool.appended[key] = { ids: entry.slice(-MAX_TRACKED_IDS), last_active: Date.now() }
  }
  if (!raw.endsWith('\n')) saveSpool(spoolPath, spool)
  return spool
}

export function saveSpool(spoolPath, spool) {
  fs.mkdirSync(path.dirname(spoolPath), { recursive: true, mode: 0o700 })
  const temp = `${spoolPath}.${process.pid}.tmp`
  fs.writeFileSync(temp, `${JSON.stringify(spool)}\n`, { mode: 0o600 })
  fs.renameSync(temp, spoolPath)
}

function loadConfig(configPath) {
  let config
  try { config = JSON.parse(fs.readFileSync(configPath, 'utf8')) } catch {
    throw new Error('Could not read wordpress-context.json')
  }
  if (config?.version !== 1 || !config.contexts) throw new Error('Use version 1 with contexts in wordpress-context.json')
  return config
}

export function contextKeyFor(config, channelId) {
  return config.channelContexts?.[channelId] ?? config.defaultContext ?? null
}

export function recorderFor(config, contextKey, env = process.env) {
  if (!contextKey) return null
  const binding = resolveBinding(config, { contextId: contextKey })
  if (!binding || binding.recorder === false) return null
  const enabled = (setting) => setting === true || (setting && typeof setting === 'object' && !Array.isArray(setting))
  if (!enabled(binding.recorder) && !enabled(config.recorder) && env.WP_CODING_AGENTS_ROADIE_RECORDER !== '1') return null
  const { url, tokenEnv } = { ...config.recorder, ...binding.recorder }
  return { binding, url, token: nonEmpty(tokenEnv) && Object.hasOwn(env, tokenEnv) ? env[tokenEnv] : undefined }
}

function attachmentsOf(list) {
  return (Array.isArray(list) ? list : [])
    .filter((entry) => entry && nonEmpty(entry.url))
    .map((entry) => ({ url: entry.url, ...(nonEmpty(entry.name) ? { name: entry.name } : {}), ...(nonEmpty(entry.contentType) ? { content_type: entry.contentType } : {}) }))
}

async function runAbility(recorder, ability, input) {
  if (!nonEmpty(recorder.token)) throw new Error('WordPress recorder requires an agent token')
  let url
  try { url = new URL(recorder.url) } catch {}
  if (!url || !['https:', 'http:'].includes(url.protocol) || url.username || url.password || url.search || url.hash) {
    throw new Error('WordPress recorder requires a valid site URL without credentials')
  }
  let response
  try {
    response = await fetch(`${url.href.replace(/\/+$/, '')}/wp-json/wp-abilities/v1/abilities/${ability}/run`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${recorder.token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ input }),
      redirect: 'error',
      signal: AbortSignal.timeout(FLUSH_TIMEOUT_MS),
    })
  } catch {
    throw new Error(`WordPress recorder ${ability} request failed`)
  }
  // Never log a response body or transport exception: it can echo credentials.
  if (!response.ok) {
    await response.body?.cancel().catch(() => {})
    throw new Error(`WordPress recorder ${ability} failed (HTTP ${response.status})`)
  }
  try { return await response.json() } catch {
    throw new Error(`WordPress recorder ${ability} returned invalid JSON`)
  }
}

function pruneSpool(spool) {
  let bytes = 64
  const sessions = Object.entries(spool.sessions).reverse()
  for (const [index, [key, id]] of sessions.entries()) {
    const size = Buffer.byteLength(JSON.stringify(key)) + Buffer.byteLength(JSON.stringify(id)) + 2
    if (index >= MAX_SPOOL_THREADS || bytes + size > MAX_CACHE_BYTES) delete spool.sessions[key]
    else bytes += size
  }
  // The last title sent is only worth keeping while its session id is cached.
  for (const [key, title] of Object.entries(spool.titles)) {
    const size = Buffer.byteLength(JSON.stringify(key)) + Buffer.byteLength(JSON.stringify(title)) + 2
    if (!spool.sessions[key] || bytes + size > MAX_CACHE_BYTES) delete spool.titles[key]
    else bytes += size
  }
  for (const [index, [key, entry]] of Object.entries(spool.channels).reverse().entries()) {
    const size = Buffer.byteLength(JSON.stringify(key)) + Buffer.byteLength(JSON.stringify(entry)) + 2
    if (index >= MAX_SPOOL_THREADS || bytes + size > MAX_CACHE_BYTES) delete spool.channels[key]
    else bytes += size
  }
  const cutoff = Date.now() - RECENT_MS
  const recent = Object.entries(spool.appended).sort((a, b) => b[1].last_active - a[1].last_active)
  for (const [index, [key, entry]] of recent.entries()) {
    if (index >= MAX_SPOOL_THREADS || !(entry.last_active >= cutoff)) {
      delete spool.appended[key]
      continue
    }
    entry.ids = entry.ids.slice(-MAX_TRACKED_IDS)
    const size = Buffer.byteLength(JSON.stringify(key)) + Buffer.byteLength(JSON.stringify(entry)) + 2
    if (bytes + size > MAX_CACHE_BYTES) delete spool.appended[key]
    else bytes += size
  }
}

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
  const spool = loadSpool(spoolPath)
  const pendingIds = new Set()
  const pendingSessions = new Set()
  // Roadie also emits thread_created when adopting an old thread. Only skip
  // lookup for a thread created since the last snapshot began, on its first
  // attempt. Recovered journal entries always look up before creating.
  const freshThreads = new WeakSet()
  let freshSince = Date.now()
  // Keep a legacy queued append's session alive even if its cache entry ages out.
  const queueKey = (op) => `${op.context}\0${op.key}`
  const itemKey = (op) => `${queueKey(op)}\0${op.item.id}`
  const index = (op) => {
    if (op.op === 'session') pendingSessions.add(queueKey(op))
    if (op.op === 'append') pendingIds.add(itemKey(op))
  }
  for (const op of spool.queue) {
    if (op.op === 'append' && !op.session && spool.sessions[op.key]) op.sessionId = spool.sessions[op.key]
    index(op)
  }
  let journalExists = fs.existsSync(spoolPath)
  let timer = null
  let inFlight = null
  let failures = 0
  let stopped = false

  const enqueue = (op) => {
    if (!journalExists) {
      saveSpool(spoolPath, spool)
      journalExists = true
    }
    fs.appendFileSync(spoolPath, `${JSON.stringify(op)}\n`)
    spool.queue.push(op)
    index(op)
  }
  const touchSession = (key, id = spool.sessions[key]) => {
    if (id) {
      delete spool.sessions[key]
      spool.sessions[key] = id
    }
    return id
  }
  const isRecorded = (context, key, id) => {
    const entry = spool.appended[key]
    return (entry?.last_active >= Date.now() - RECENT_MS && entry.ids.includes(id)) || pendingIds.has(itemKey({ context, key, item: { id } }))
  }

  const backoffMs = () => Math.min(maxBackoffMs, intervalMs * 2 ** Math.max(0, failures - 1))

  const schedule = (delay) => {
    if (!autoFlush || stopped || !spool.queue.length || inFlight) return
    if (timer && delay === undefined) return
    if (timer) clearTimeout(timer)
    timer = setTimeout(() => { timer = null; flush().catch(() => {}) }, delay ?? (failures ? backoffMs() : intervalMs))
    timer.unref?.()
  }

  const afterEnqueue = () => {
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
      const channel = {
        name: nonEmpty(payload.channelName) ? payload.channelName : undefined,
        kind: ['channel', 'direct'].includes(payload.channelKind) ? payload.channelKind : undefined,
        server: nonEmpty(payload.server?.id) && payload.server.id !== payload.channelId
          ? { id: payload.server.id, name: nonEmpty(payload.server.name) ? payload.server.name : undefined }
          : undefined,
      }
      const known = touchSession(key)
      const details = channel.name || channel.server || channel.kind
      if (!details && (known || pendingSessions.has(queueKey({ context, key })))) return
      const createdBy = payload.createdBy && nonEmpty(payload.createdBy.id)
        ? { created_by: { id: payload.createdBy.id, ...(nonEmpty(payload.createdBy.displayName) ? { display_name: payload.createdBy.displayName } : {}) } }
        : {}
      const op = sessionOp(context, payload, { ...createdBy, ...(payload.createdAt ? { created_at: payload.createdAt } : {}) })
      op.channel = channel
      enqueue(op)
      const createdAt = Date.parse(payload.createdAt)
      if (payload.threadId !== payload.channelId && createdAt >= freshSince && createdAt <= Date.now()) freshThreads.add(op)
      afterEnqueue()
    },
    thread_renamed(payload) {
      const context = admit(payload, false)
      if (!context || !nonEmpty(payload.title?.trim())) return
      enqueue({ op: 'title', context, key: sessionKeyFor(payload.platform, payload.threadId), session: sessionOp(context, payload), title: payload.title.trim() })
      afterEnqueue()
    },
    message_received(payload) {
      const context = admit(payload, true)
      if (!context) return
      const key = sessionKeyFor(payload.platform, payload.threadId)
      const id = itemIdFor(payload.platform, payload.messageId)
      if (isRecorded(context, key, id)) return
      const author = payload.author ?? {}
      enqueue({
        op: 'append', context, key, session: sessionOp(context, payload),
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
      const key = sessionKeyFor(payload.platform, payload.threadId)
      const id = itemIdFor(payload.platform, payload.messageId)
      if (isRecorded(context, key, id)) return
      enqueue({
        op: 'append', context, key, session: sessionOp(context, payload),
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
  }

  /** Enqueue one Roadie action. Never throws and never waits on WordPress. */
  const handle = (action, payload) => {
    try { handlers[action]?.(payload) } catch (error) { logger.warn?.(`wordpress-recorder: ${action} not recorded: ${error instanceof Error ? error.message : String(error)}`) }
  }

  const channelOwner = async (recorder, op) => {
    const { platform: connector, channel_id: external_id } = op.metadata
    // Channel IDs are site-local, even when two contexts see the same connector.
    const key = JSON.stringify([recorder.url, op.scope])
    const cached = spool.channels[key]
    const { name, server } = op.channel ?? {}
    const kind = op.channel ? op.channel.kind ?? cached?.kind ?? 'channel' : undefined
    const changed = (name && name !== cached?.name) || (op.channel?.kind && kind !== cached?.kind)
      || (server && (server.id !== cached?.server?.id || (server.name && server.name !== cached?.server?.name)))
    let entry = cached
    if (!cached || changed) {
      if (server && (server.id !== cached?.server?.id || (server.name && server.name !== cached?.server?.name))) {
        await runAbility(recorder, RECORD_CHANNEL_ABILITY, { connector, external_id: server.id, name: server.name })
      }
      const result = await runAbility(recorder, RECORD_CHANNEL_ABILITY, {
        connector, external_id, name, kind, parent: server ? { external_id: server.id } : undefined,
      })
      const id = result?.channel?.id
      if (!(Number.isSafeInteger(id) && id > 0) && !(typeof id === 'string' && /^[1-9]\d*$/.test(id))) {
        throw new Error('WordPress recorder returned no channel id')
      }
      entry = { ...cached, id: String(id), ...(name && { name }), ...(kind && { kind }) }
      if (server) entry.server = server.id === cached?.server?.id && !server.name ? cached.server : server
    }
    delete spool.channels[key]
    spool.channels[key] = entry
    return { type: 'channel', key: entry.id }
  }

  const findSession = async (recorder, key, scope, session_owner) => {
    for (let offset = 0; ; offset += PAGE_SIZE) {
      const result = await runAbility(recorder, LIST_ABILITY, { session_owner, scope, context: SESSION_CONTEXT, limit: PAGE_SIZE, offset })
      if (!Array.isArray(result?.sessions)) throw new Error('WordPress recorder returned no session list')
      const match = result.sessions.find((row) => row?.metadata?.roadie_session_key === key && nonEmpty(row.session_id))
      if (match) return touchSession(key, match.session_id)
      if (result.sessions.length < PAGE_SIZE) return null
    }
  }

  const ensureSession = async (recorder, op, session_owner) => {
    const known = touchSession(op.key)
    if (known) return known
    if (!freshThreads.delete(op)) {
      const found = await findSession(recorder, op.key, op.scope, session_owner)
      if (found) return found
    }
    const parent = op.parent_key && (touchSession(op.parent_key) || await findSession(recorder, op.parent_key, op.scope, session_owner))
    const result = await runAbility(recorder, CREATE_ABILITY, {
      session_owner,
      agent: recorder.binding.agentSlug,
      context: SESSION_CONTEXT,
      scope: op.scope,
      metadata: op.metadata,
      ...(parent ? { parent_session_id: parent } : {}),
    })
    const id = result?.session?.session_id
    if (!nonEmpty(id)) throw new Error('WordPress recorder returned no session id')
    return touchSession(op.key, id)
  }

  // Group by first appearance, preserving message order within each thread.
  // Pending operations remain indexed until their request succeeds, including
  // while new actions arrive during the flush.
  const flushSnapshot = async () => {
    freshSince = Date.now()
    if (!spool.queue.length) return 0
    const config = loadConfig(configPath)
    const groups = new Map()
    for (const op of spool.queue) {
      const key = queueKey(op)
      if (!groups.has(key)) groups.set(key, { context: op.context, key: op.key, creates: [], appends: [], titles: [] })
      const group = groups.get(key)
      if (op.op === 'session') group.creates.push(op)
      if (op.op === 'append') group.appends.push(op)
      if (op.op === 'title') group.titles.push(op)
    }
    const done = new Set(spool.queue.filter((op) => !['session', 'append', 'title'].includes(op.op))) // Legacy edit/delete markers have no REST ability.
    try {
      for (const { context, key, creates, appends, titles } of groups.values()) {
        if (!creates.length && !appends.length && !titles.length) continue
        const recorder = recorderFor(config, context, env)
        if (!recorder) {
          for (const op of [...creates, ...appends, ...titles]) done.add(op)
          logger.warn?.('wordpress-recorder: dropped queued events for a context that is no longer recorded')
          continue
        }
        const first = appends[0]
        const session = creates[0] ?? first?.session ?? titles[0]?.session
        // Prefer the latest thread details over the bare message fallback.
        const channel = creates.findLast((op) => op.channel) ?? session
        const session_owner = channel ? await channelOwner(recorder, channel) : undefined
        const sessionId = touchSession(key) || (session ? await ensureSession(recorder, session, session_owner) : first?.sessionId)
        if (!sessionId) throw new Error('WordPress recorder has no session for a legacy queued append')
        for (const op of creates) done.add(op)
        for (const op of appends) if (!op.session) op.sessionId = sessionId
        for (let offset = 0; offset < appends.length; offset += PAGE_SIZE) {
          const page = appends.slice(offset, offset + PAGE_SIZE)
          const entry = spool.appended[key]
          const recent = new Set(entry?.last_active >= Date.now() - RECENT_MS ? entry.ids : [])
          const messages = []
          for (const { item } of page) {
            if (!recent.has(item.id)) messages.push(item)
            recent.add(item.id)
          }
          if (messages.length) {
            const result = await runAbility(recorder, APPEND_ABILITY, { session_id: sessionId, session_owner, messages })
            if (result?.session?.session_id !== sessionId) throw new Error('WordPress recorder returned no matching session after append')
          }
          spool.appended[key] = { ids: [...recent].slice(-MAX_TRACKED_IDS), last_active: Date.now() }
          for (const op of page) done.add(op)
        }
        // Only the latest name matters; a thread named at creation counts too.
        const title = titles.at(-1)?.title ?? creates.findLast((op) => nonEmpty(op.metadata?.title))?.metadata.title
        if (title && title !== spool.titles[key]) {
          await runAbility(recorder, TITLE_ABILITY, { session_id: sessionId, session_owner, title })
          spool.titles[key] = title
        }
        for (const op of titles) done.add(op)
      }
      return done.size
    } finally {
      spool.queue = spool.queue.filter((op) => !done.has(op))
      pendingSessions.clear()
      pendingIds.clear()
      for (const op of spool.queue) index(op)
    }
  }

  /** Flush the snapshot queued now, leaving concurrently enqueued events for the next flush. */
  const flush = () => {
    if (inFlight) return inFlight
    if (timer) { clearTimeout(timer); timer = null }
    inFlight = (async () => {
      try {
        let flushed
        try { flushed = await flushSnapshot() } finally {
          pruneSpool(spool)
          if (journalExists) saveSpool(spoolPath, spool)
        }
        failures = 0
        return { flushed }
      } catch (error) {
        failures++
        logger.warn?.(`wordpress-recorder: ${error.message}; ${spool.queue.length} event(s) kept, retrying in ${Math.round(backoffMs() / 1000)}s`)
        throw error
      } finally {
        inFlight = null
        schedule(!failures && spool.queue.length >= threshold ? 0 : undefined)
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
  } catch {
    // A spool that does not parse is set aside rather than blocking Roadie.
    const spoolPath = options.spoolPath ?? defaultSpoolPath()
    console.warn('wordpress-recorder: could not read the spool; moving it aside')
    try { fs.renameSync(spoolPath, `${spoolPath}.corrupt-${Date.now()}`) } catch {}
    recorder = createRecorder({ ...options, configPath })
  }
  for (const action of ACTIONS) roadie.addAction(action, (payload) => { recorder.handle(action, payload) })
  return recorder
}
