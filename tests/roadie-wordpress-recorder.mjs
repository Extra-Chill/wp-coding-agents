import assert from 'node:assert/strict'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import * as plugin from '../bridges/roadie/roadie-plugins/wordpress-recorder.mjs'

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'roadie-wp-recorder-'))
const configPath = path.join(temp, 'wordpress-context.json')
const spoolPath = path.join(temp, 'spool.json')
const token = 'datamachine_testRecorder'
const auth = `Bearer ${token}`
const env = { TEST_RECORDER_TOKEN: token }
const requests = []
const sessions = new Map()
const channels = new Map()
const channelRequests = () => requests.filter(({ ability }) => ability === 'agents/record-channel')
const logs = []
let failAt = -1
let serverError
const prefix = '/site/wp-json/wp-abilities/v1/abilities/'
const server = http.createServer(async (req, res) => {
  const reply = (status, data) => res.writeHead(status, { 'Content-Type': 'application/json' }).end(JSON.stringify(data))
  try {
    assert.equal(req.headers.authorization, auth)
    assert.equal(req.headers['content-type'], 'application/json')
    assert.equal(req.method, 'POST')
    assert.ok(req.url.startsWith(prefix) && req.url.endsWith('/run'))
    const ability = req.url.slice(prefix.length, -'/run'.length)
    let body = ''
    for await (const chunk of req) body += chunk
    const { input, ...rest } = JSON.parse(body)
    assert.deepEqual(rest, {})
    requests.push({ ability, input })
    if (requests.length === failAt) return reply(500, { message: `Server echoed ${token} and ${auth}` })
    if (ability === 'agents/record-channel') {
      const key = `${input.connector}:${input.external_id}`
      const channel = { id: channels.get(key)?.id ?? (channels.size + 1), ...channels.get(key), ...input }
      channels.set(key, channel)
      return reply(200, { channel })
    }
    if (ability === plugin.CREATE_ABILITY) {
      assert.equal(input.session_owner.type, 'channel')
      assert.equal(input.session_owner.key, String(channels.get(input.scope).id))
      assert.equal(input.agent, 'franklin')
      const session_id = `session-${sessions.size + 1}`
      const session = { ...input, session_id, messages: [] }
      sessions.set(session_id, session)
      return reply(200, { session })
    }
    if (ability === plugin.LIST_ABILITY) {
      assert.equal(input.context, 'chat')
      assert.deepEqual(input.session_owner, { type: 'channel', key: String(channels.get(input.scope).id) })
      const rows = [...sessions.values()].filter((row) => row.scope === input.scope && row.session_owner.key === input.session_owner.key)
      return reply(200, { sessions: rows.slice(input.offset, input.offset + input.limit) })
    }
    if (ability === plugin.TITLE_ABILITY) {
      const session = sessions.get(input.session_id)
      assert.deepEqual(input.session_owner, session.session_owner)
      session.title = input.title
      return reply(200, { session: { session_id: session.session_id, title: input.title } })
    }
    assert.equal(ability, plugin.APPEND_ABILITY)
    const session = sessions.get(input.session_id)
    assert.ok(session)
    if (input.session_owner) assert.deepEqual(input.session_owner, session.session_owner)
    assert.ok(input.messages.length > 0 && input.messages.length <= 100)
    for (const message of input.messages) {
      if (!session.messages.some(({ id }) => id === message.id)) session.messages.push(message)
    }
    return reply(200, { session: { session_id: session.session_id } })
  } catch (error) {
    serverError ??= error
    return reply(500, {})
  }
})
await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
const settings = { url: `http://127.0.0.1:${server.address().port}/site/`, tokenEnv: 'TEST_RECORDER_TOKEN' }
const writeConfig = (recorder) => fs.writeFileSync(configPath, JSON.stringify({
  version: 1,
  defaultContext: 'site',
  contexts: { site: { sitePath: '/srv/site', agentSlug: 'franklin', recorder } },
}))
const start = (options = {}) => {
  const listeners = new Map()
  const recorder = plugin.register({ addAction: (action, fn) => listeners.set(action, fn) }, {
    configPath, spoolPath, env, autoFlush: false, logger: { warn: (message) => logs.push(message) }, ...options,
  })
  assert.deepEqual([...listeners.keys()], plugin.ACTIONS)
  return { recorder, emit: (action, payload) => listeners.get(action)?.(payload) }
}
const thread = (threadId, extra = {}) => ({ platform: 'discord', channelId: 'C1', threadId, createdAt: new Date().toISOString(), ...extra })
const message = (threadId, messageId, extra = {}) => ({ ...thread(threadId), messageId, text: messageId, ...extra })
const ids = (request) => request.input.messages.map(({ id }) => id)
const readSpool = () => plugin.loadSpool(spoolPath)

try {
  writeConfig()
  let { recorder, emit } = start()
  emit('message_received', message('T1', 'ignored'))
  await recorder.flush()
  assert.equal(requests.length, 0)
  assert.equal(fs.existsSync(spoolPath), false)
  recorder.stop()

  writeConfig(settings)
  ;({ recorder, emit } = start())
  const details = { channelName: 'Deployments', server: { id: 'G1', name: 'Engineering' } }
  emit('thread_created', thread('T1', { title: 'Deploy help', ...details }))
  emit('message_received', message('T1', 'm1', {
    author: { id: 'U1', displayName: 'Alice' },
    attachments: [{ url: 'https://cdn.test/a.png', contentType: 'image/png' }],
  }))
  emit('message_sent', message('T1', 'm2', { sessionId: 'pi-1' }))
  emit('message_sent', message('T1', 'footer', { footer: true }))
  emit('message_received', message('T1', 'm3'))
  assert.equal(requests.length, 0, 'actions only enqueue')
  assert.equal(readSpool().queue.length, 4, 'actions are journaled before a flush')
  assert.deepEqual(await recorder.flush(), { flushed: 4 })
  assert.deepEqual(requests.map(({ ability }) => ability), ['agents/record-channel', 'agents/record-channel', plugin.CREATE_ABILITY, plugin.APPEND_ABILITY, plugin.TITLE_ABILITY])
  assert.deepEqual(channelRequests().map(({ input }) => input), [
    { connector: 'discord', external_id: 'G1', name: 'Engineering' },
    { connector: 'discord', external_id: 'C1', name: 'Deployments', kind: 'channel', parent: { external_id: 'G1' } },
  ])
  const [, , create, append] = requests
  assert.deepEqual(create.input.session_owner, { type: 'channel', key: '2' })
  assert.equal(create.input.agent, 'franklin')
  assert.equal(create.input.scope, 'discord:C1')
  assert.equal(create.input.context, 'chat')
  assert.equal(create.input.metadata.roadie_session_key, 'discord:T1')
  assert.equal(create.input.metadata.title, 'Deploy help')
  assert.equal(sessions.get(append.input.session_id).title, 'Deploy help', 'a thread named at creation is titled')
  assert.deepEqual(ids(append), ['discord:m1', 'discord:m2', 'discord:m3'])
  assert.deepEqual(append.input.messages.map(({ role }) => role), ['user', 'assistant', 'user'])
  assert.equal(append.input.messages[0].metadata.author_id, 'U1')
  assert.equal(append.input.messages[0].metadata.attachments[0].content_type, 'image/png')
  assert.equal(append.input.messages[1].metadata.roadie_session_id, 'pi-1')
  recorder.stop()

  ;({ recorder, emit } = start())
  emit('thread_created', thread('T1'))
  emit('message_received', message('T1', 'm1'))
  emit('message_sent', message('T1', 'm2'))
  emit('message_received', message('T1', 'wp', { platform: 'wordpress' }))
  await recorder.flush()
  assert.equal(requests.length, 5, 'replays after restart send nothing')

  emit('thread_created', thread('T2', { parentThreadId: 'T1', ...details }))
  await recorder.flush()
  assert.equal(requests.at(-1).input.parent_session_id, append.input.session_id)
  assert.equal(channelRequests().length, 2, 'a second thread reuses the persisted channel')

  emit('thread_created', thread('T2', { ...details, channelName: 'Release engineering' }))
  await recorder.flush()
  assert.equal(channelRequests().length, 3, 'a rename re-records only the channel')
  assert.equal(channelRequests().at(-1).input.name, 'Release engineering')

  emit('thread_created', thread('T2', { channelName: 'Release engineering', server: { id: 'G2', name: 'Operations' } }))
  await recorder.flush()
  assert.deepEqual(channelRequests().slice(-2).map(({ input }) => input), [
    { connector: 'discord', external_id: 'G2', name: 'Operations' },
    { connector: 'discord', external_id: 'C1', name: 'Release engineering', kind: 'channel', parent: { external_id: 'G2' } },
  ])

  emit('thread_created', thread('T-dm', { channelId: 'C-dm', channelKind: 'direct' }))
  await recorder.flush()
  assert.deepEqual(channelRequests().at(-1).input, { connector: 'discord', external_id: 'C-dm', kind: 'direct' })

  emit('message_received', message('T-bare', 'bare', { channelId: 'C-bare' }))
  await recorder.flush()
  assert.deepEqual(channelRequests().at(-1).input, { connector: 'discord', external_id: 'C-bare' })
  assert.deepEqual(requests.slice(-4).map(({ ability }) => ability), ['agents/record-channel', plugin.LIST_ABILITY, plugin.CREATE_ABILITY, plugin.APPEND_ABILITY])

  const startRename = requests.length
  emit('thread_renamed', { platform: 'discord', channelId: 'C1', threadId: 'T1', title: 'Deploy help, take two', renamedAt: new Date().toISOString() })
  emit('thread_renamed', { platform: 'discord', channelId: 'C1', threadId: 'T1', title: 'Deploy fixed', renamedAt: new Date().toISOString() })
  await recorder.flush()
  assert.deepEqual(requests.slice(startRename).map(({ ability, input }) => [ability, input.title]), [[plugin.TITLE_ABILITY, 'Deploy fixed']], 'only the latest rename is sent')
  assert.equal(sessions.get(append.input.session_id).title, 'Deploy fixed')
  emit('thread_renamed', { platform: 'discord', channelId: 'C1', threadId: 'T1', title: 'Deploy fixed', renamedAt: new Date().toISOString() })
  await recorder.flush()
  assert.equal(requests.length, startRename + 1, 'an unchanged title is not resent')
  emit('thread_renamed', { platform: 'discord', channelId: 'C1', threadId: 'T-named', title: 'Named before recording', renamedAt: new Date().toISOString() })
  await recorder.flush()
  assert.deepEqual(requests.slice(startRename + 1).map(({ ability }) => ability), [plugin.LIST_ABILITY, plugin.CREATE_ABILITY, plugin.TITLE_ABILITY])
  assert.equal(sessions.get(requests.at(-1).input.session_id).title, 'Named before recording', 'a rename before the session exists titles the new session')

  const startTwo = requests.length
  emit('message_received', message('T1', 'm4'))
  emit('message_received', message('T2', 'm5'))
  emit('message_sent', message('T1', 'm6'))
  await recorder.flush()
  const two = requests.slice(startTwo)
  assert.deepEqual(two.map(({ ability }) => ability), [plugin.APPEND_ABILITY, plugin.APPEND_ABILITY])
  assert.deepEqual(two.map(ids), [['discord:m4', 'discord:m6'], ['discord:m5']])

  emit('thread_created', thread('T3'))
  await recorder.flush()
  const startFailure = requests.length
  failAt = startFailure + 2
  emit('message_received', message('T1', 'commit'))
  emit('message_received', message('T2', 'retry'))
  emit('message_received', message('T1', 'commit-also'))
  emit('message_received', message('T3', 'not-attempted'))
  await assert.rejects(recorder.flush(), /HTTP 500/)
  assert.equal(recorder.failures(), 1)
  assert.deepEqual(requests.slice(startFailure).map(ids), [['discord:commit', 'discord:commit-also'], ['discord:retry']])
  assert.deepEqual(readSpool().queue.map(({ item }) => item.id), ['discord:retry', 'discord:not-attempted'])
  assert.equal(sessions.get(append.input.session_id).messages.at(-1).id, 'discord:commit-also')
  recorder.stop()

  // Simulate a truncated final enqueue, then restart and add another event.
  fs.appendFileSync(spoolPath, '{"op":')
  ;({ recorder, emit } = start())
  emit('message_sent', message('T2', 'retry-also'))
  assert.deepEqual(await recorder.flush(), { flushed: 3 })
  assert.deepEqual(requests.slice(-2).map(ids), [['discord:retry', 'discord:retry-also'], ['discord:not-attempted']])
  assert.equal(readSpool().queue.length, 0)

  const startPages = requests.length
  for (let i = 0; i < 201; i++) emit('message_received', message('T1', `page-${i}`))
  await recorder.flush()
  assert.deepEqual(requests.slice(startPages).map(({ input }) => input.messages.length), [100, 100, 1])
  assert.equal(readSpool().appended['discord:T1'].ids.length, plugin.MAX_TRACKED_IDS)
  assert.equal(readSpool().appended['discord:T1'].ids[0], 'discord:page-1')
  recorder.stop()

  // An expired recent-id entry and an evicted session both fall back to WP.
  const seeded = readSpool()
  seeded.appended['discord:T1'].last_active = Date.now() - 15 * 86400_000
  seeded.appended['discord:old'] = { ids: ['discord:old-id'], last_active: Date.now() - 15 * 86400_000 }
  for (let i = 0; i < 5000; i++) {
    const key = `discord:seed-${i}`
    seeded.sessions[key] = `seeded-${i}`
    seeded.appended[key] = { ids: Array.from({ length: 200 }, (_, j) => `discord:seeded-id-${i}-${j}`), last_active: Date.now() }
  }
  plugin.saveSpool(spoolPath, seeded)
  ;({ recorder, emit } = start())
  emit('thread_created', thread('seed-0')) // touch the oldest seeded session
  await recorder.flush()
  const pruned = readSpool()
  assert.equal(Object.keys(pruned.sessions).length, plugin.MAX_SPOOL_THREADS)
  assert.ok(pruned.sessions['discord:seed-0'])
  assert.equal(pruned.appended['discord:old'], undefined)
  assert.equal(pruned.appended['discord:T1'], undefined)
  assert.ok(fs.statSync(spoolPath).size < 1_000_000)
  const startLookup = requests.length
  emit('thread_created', thread('T1', { createdAt: '2026-01-01T00:00:00Z' }))
  emit('message_received', message('T1', 'm1'))
  await recorder.flush()
  assert.deepEqual(requests.slice(startLookup).map(({ ability }) => ability), [plugin.LIST_ABILITY, plugin.APPEND_ABILITY])
  assert.equal(sessions.get(append.input.session_id).messages.filter(({ id }) => id === 'discord:m1').length, 1, 'the server skips ids outside the client cache')

  const startCreateFailure = requests.length
  failAt = startCreateFailure + 2
  emit('thread_created', thread('T4'))
  emit('message_received', message('T4', 'after-create'))
  await assert.rejects(recorder.flush(), /HTTP 500/)
  assert.deepEqual(readSpool().queue.map(({ op }) => op), ['append'])
  assert.ok(readSpool().sessions['discord:T4'])
  assert.deepEqual(await recorder.flush(), { flushed: 1 })
  assert.deepEqual(requests.slice(startCreateFailure).map(({ ability }) => ability), [plugin.CREATE_ABILITY, plugin.APPEND_ABILITY, plugin.APPEND_ABILITY])

  recorder.stop()
  // Upgrade from a single JSON spool, including a legacy append whose
  // session creation was already committed before the upgrade.
  const legacy = readSpool()
  legacy.appended['discord:T4'] = legacy.appended['discord:T4'].ids
  legacy.queue.push({ op: 'append', context: 'site', key: 'discord:T4', item: { id: 'discord:legacy', role: 'user', content: 'legacy' } })
  fs.writeFileSync(spoolPath, JSON.stringify(legacy))
  ;({ recorder, emit } = start())
  emit('message_received', message('T4', 'after-create'))
  assert.deepEqual(await recorder.flush(), { flushed: 1 })
  assert.deepEqual(ids(requests.at(-1)), ['discord:legacy'])

  for (const secret of [token, auth]) {
    assert.ok(!fs.readFileSync(spoolPath, 'utf8').includes(secret))
    assert.ok(!logs.some((line) => line.includes(secret)))
    assert.ok(!fs.readFileSync(configPath, 'utf8').includes(secret))
  }
  assert.equal(serverError, undefined)
  recorder.stop()
  console.log('PASS: Roadie WordPress recorder')
} finally {
  await new Promise((resolve) => server.close(resolve))
  fs.rmSync(temp, { recursive: true, force: true })
}
