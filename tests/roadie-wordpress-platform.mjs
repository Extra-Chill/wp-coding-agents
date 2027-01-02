// wordpress-platform.mjs (#771): WordPress as a Roadie chat surface.
//
// Upstream contracts are stubbed, not awaited: Roadie's platform registry
// (roadie#297) is played by a fake `roadie.registerChatPlatform`, the shared
// session runtime by a stub module (WP_CODING_AGENTS_ROADIE_RUNTIME_MODULE),
// and the agents-api claim-bound write abilities (agents-api#585) by a fake
// WP-CLI transport that enforces run_id/claim_token binding. The inbound
// queue connector (#770) is the real scripts/inbound-event-connector.py run
// against a fake wp-control, so ingress is tested end to end:
//
//   queued WP turn  -> assistant parts written through the write abilities
//   question        -> input_required -> claim-chat-run-input round trip
//   cancel          -> session abort + run finalized cancelled
//   identity        -> the existing person filter with platform `wordpress`
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import crypto from 'node:crypto'
import fs from 'node:fs'
import http from 'node:http'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

const PHP_NOTICE = 'PHP Warning:  Undefined variable $noise in wp-content/mu-plugins/noise.php on line 3\n'
const SECRET = 'wordpress-platform-test-secret'
const RUNTIME_ID = 'runtime-chat-1'

let stage = 'fixture setup'
// Leave this armed (but unref'd) through process exit to catch leaked handles too.
setTimeout(() => {
  fs.writeSync(2, `FAIL: wordpress platform timed out after 120s during ${stage}\n`)
  process.exit(1)
}, 120_000).unref()

const root = path.resolve(import.meta.dirname, '..')
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'roadie-wp-platform-'))
const configPath = path.join(temp, 'wordpress-context.json')
process.env.ROADIE_DATA_DIR = temp
const wp = path.join(temp, 'wp.mjs')
const state = path.join(temp, 'state.json')
const calls = path.join(temp, 'calls.jsonl')
const stubPath = path.join(temp, 'runtime-stub.mjs')

// Fake WordPress: plays the agents-api claim-token-bound write abilities
// (agents-api#585) plus datamachine/resolve-chat-person for identity. Writes
// are authorized by the run claim alone: an unknown run_id/claim_token pair is
// refused, exactly like WP_Agent_Chat_Run_Control::verify_run_claim.
fs.writeFileSync(state, JSON.stringify({
  seq: 0,
  messages: [],
  events: [],
  statusLog: [],
  queuedInput: [],
  cancelled: false,
  claims: { run_1: 'tok_1', run_2: 'tok_2', run_3: 'tok_3', run_4: 'tok_4', run_5: 'tok_5', run_6: 'tok_6', run_7: 'tok_7', run_8: 'tok_8', run_actions: 'tok_actions', run_upload: 'tok_upload', run_action_reply: 'tok_action_reply', run_upload_reply: 'tok_upload_reply', run_reply_failure: 'tok_reply_failure' },
  links: { 'wordpress:7': 7, 'discord:ALICE': 7 },
  roles: { 7: 'admin' },
}))
fs.writeFileSync(wp, `import fs from 'node:fs'
const args = process.argv.slice(2)
const code = args[args.indexOf('eval') + 1]
const ability = code.match(/wp_get_ability\\( '([^']+)' \\)/)[1]
const input = JSON.parse(Buffer.from(code.match(/base64_decode\\( '([^']+)'/)[1], 'base64').toString())
fs.appendFileSync(${JSON.stringify(calls)}, JSON.stringify({ ability, input, argv: args.filter((arg) => arg !== code) }) + '\\n')
const state = JSON.parse(fs.readFileSync(${JSON.stringify(state)}, 'utf8'))
// Write-then-rename: concurrent fake wp calls never read a half-written file.
const save = () => { const tmp = ${JSON.stringify(state)} + '.' + process.pid; fs.writeFileSync(tmp, JSON.stringify(state)); fs.renameSync(tmp, ${JSON.stringify(state)}) }
const out = (value) => { process.stdout.write(${JSON.stringify(PHP_NOTICE)} + JSON.stringify(value)); process.exit(0) }
const fail = (code, message) => out({ error: { code, message } })
if (ability === 'datamachine/resolve-chat-person') {
  const user = state.links[input.platform + ':' + input.actor_id] ?? 0
  if (!user) out({ allowed: false, user_id: 0, role: '', sections: [], reason: 'actor_not_linked' })
  out({ allowed: true, user_id: user, role: state.roles[user] ?? '', reason: '', sections: [] })
}
if (!code.includes("'error' => array(")) { process.stderr.write('claim-bound writes must report refusals as JSON'); process.exit(1) }
if (ability === 'wp-coding-agents/start-runtime-chat-run') {
  if (input.runtime_id !== ${JSON.stringify(RUNTIME_ID)} || input.session_id === 'unmapped') fail('unmapped', 'No runtime mapping')
  const run_id = 'runtime-' + (++state.seq)
  const claim_token = state.claims[run_id] = 'claim-' + run_id
  save(); out({ run_id, claim_token })
}
if (input.wait_token && (!state.wait || state.wait.wait_token !== input.wait_token || input.agent !== 'franklin' || input.session_id !== 'native-wait')) fail('agents_chat_wait_forbidden', 'Wrong wait claim')
if (!input.wait_token && (!input.run_id || state.claims[input.run_id] !== input.claim_token)) fail('agents_chat_run_claim_invalid', 'The presented claim token does not match the reserved run.')
if (ability === 'agents/set-chat-wait') {
  const id = input.wait_token ? state.wait.wait_id : 'wait-' + (++state.seq)
  const token = input.wait_token ?? 'private-wait-' + state.seq
  state.wait = input.wake_at ? { ...input, claim_token: undefined, wait_id: id, wait_token: token } : null
  save(); out(state.wait ?? { wait_id: null, wait_token: null })
}
if (ability === 'agents/set-chat-run-activity') {
  if (state.refuseActivity) fail('agents_chat_run_write_failed', 'Could not write activity')
  out({ result: true })
}
if (input.wait_token && ability === 'agents/claim-chat-run-input') {
  const events = state.waitEvents ?? []
  state.waitEvents = []; save(); out({ events, count: events.length })
}
if (ability === 'agents/append-chat-run-messages') {
  // Regression: upload readiness must not depend on WP completing in 50ms.
  if (input.messages.some((message) => message.payload?.input_required?.max_files > 0)) {
    await new Promise((resolve) => setTimeout(resolve, 100))
  }
  // Like WP_Agent_Message::normalize(): anything but an envelope is plain text.
  input.messages = input.messages.map((message) => message.schema && message.version === 1 ? message : { ...message, type: 'text', payload: undefined })
  const unsupported = input.messages.find((message) => !['text', 'input_required', 'approval_required', 'tool_call', 'tool_result'].includes(message.type))
  if (unsupported) fail('ability_invalid_input', unsupported.type)
  const ids = input.messages.map((message) => { const id = message.id ?? 'm' + (++state.seq); if (!state.messages.some((entry) => entry.id === id)) state.messages.push({ id, run_id: input.run_id, message }); return { id } })
  if (state.loseStepResponse && input.messages.some((message) => message.type === 'tool_call')) {
    state.loseStepResponse = false; save(); process.exit(1)
  }
  save(); out({ run_id: input.run_id, messages: ids })
}
if (ability === 'agents/update-chat-run-message') {
  const found = state.messages.find((message) => message.id === input.message_id)
  if (!found) fail('agents_chat_run_message_not_found', input.message_id)
  found.message = input.message
  save(); out({ run_id: input.run_id, message: { id: found.id } })
}
if (ability === 'agents/append-chat-run-events') {
  state.events.push(...input.events.map((event) => ({ run_id: input.run_id, ...event })))
  save(); out({ run_id: input.run_id, appended: input.events.length })
}
if (ability === 'agents/set-chat-run-status') {
  // The canonical status vocabulary is bounded (agents-api#586): there is no
  // input_required run status; anything non-canonical is refused.
  const statuses = ['running', 'cancelling', 'cancelled', 'completed', 'failed', 'runtime_tool_pending', 'approval_required', 'budget_exceeded', 'stalled', 'interrupted']
  if (!statuses.includes(input.status)) fail('agents_chat_run_invalid_status', 'status must be a canonical chat run status other than queued.')
  state.statusLog.push({ run_id: input.run_id, status: input.status })
  save(); out({ run_id: input.run_id, session_id: 'wpca-1', status: input.status, cancelled: state.cancelled })
}
if (ability === 'agents/claim-chat-run-input') {
  // Claimed items are canonical public_queue_item shapes: the answer text is
  // the 'message' string agents/queue-chat-message stored, never 'content'.
  const messages = state.queuedInput
  if (messages.some((item) => typeof item.message !== 'string' || !item.queued_message_id)) fail('agents_chat_run_invalid_queue_item', 'queued items must be canonical public_queue_item shapes')
  state.queuedInput = []
  save(); out({ run_id: input.run_id, session_id: 'wpca-1', status: 'running', messages, count: messages.length })
}
fail('unknown_ability', ability)
`)

// Stub of the shared Roadie runtime seam the platform wires into
// (docs/chat-platforms.md, roadie#297). The plugin and this test import the
// same module instance, so recorded calls are observable directly.
fs.writeFileSync(stubPath, `export const calls = []
export const runtimes = new Map()
export const parentResolver = {}
export const questionReplies = []
export function getAgentBackendProvider() {
  return { getBackend: (directory) => directory === '/site' ? { sessions: {
    async replyQuestion(reply) {
      questionReplies.push(reply)
      if (reply.requestId === 'fail') return new Error('backend rejected reply')
    },
  } } : undefined }
}
export async function prepareChatAttachments([{ name, mimetype, bytes }]) {
  calls.push(['attachment', { name, mimetype, bytes }])
  return mimetype.startsWith('image/')
    ? { images: [{ type: 'file', filename: name, mime: mimetype, url: 'data:' + mimetype + ';base64,' + bytes.toString('base64') }], context: '' }
    : { images: [], context: '<attachment>' + bytes.toString() + '</attachment>' }
}
export function getOrCreateRuntime(input) {
  calls.push(['getOrCreateRuntime', { threadId: input.threadId, channelId: input.channelId, projectDirectory: input.projectDirectory, ...(input.sessionId ? { sessionId: input.sessionId } : {}) }])
  let rt = runtimes.get(input.threadId)
  if (!rt) {
    rt = { incoming: [], aborted: [] }
    rt.enqueueIncoming = async (message) => {
      rt.incoming.push(message)
      if (message.preprocess && (await message.preprocess()).skip) return
      if (message.actorVia === 'cli') await rt.chat.sendPart('Reply: ' + message.prompt)
    }
    rt.abortActiveRun = async (reason) => { rt.aborted.push(reason) }
    runtimes.set(input.threadId, rt)
  }
  rt.chat = input.chat
  return rt
}
export function disposeRuntime(threadId) { calls.push(['disposeRuntime', threadId]) }
export function markChatPlatformReady(id, ready) { calls.push(['markChatPlatformReady', id, ready]) }
export function setChannelParentResolver(resolver, options) { calls.push(['setChannelParentResolver', options]); parentResolver.fn = resolver }
export const consumedSleeps = []
export const failConsume = { on: true }
export function formatSessionSleepWakePrompt({ reason }) { return 'Wake: ' + reason }
export async function consumeSessionSleepWake({ deliveryId }) {
  if (deliveryId === 'skipped') return false
  if (deliveryId === 'failed' && failConsume.on) throw new Error('Could not consume wake')
  consumedSleeps.push(deliveryId)
  return consumedSleeps.filter((id) => id === deliveryId).length === 1
}
export const threadSessions = new Map()
export const sleeps = new Map()
export const cancelledSleeps = []
export async function getSessionSleep({ sessionId }) { return sleeps.get(sessionId) }
export async function cancelSessionSleepForThread({ threadId, deliveryId }) {
  const sleep = sleeps.get(threadSessions.get(threadId))
  if (sleep?.delivery_id === deliveryId) { sleep.status = 'cancelled'; cancelledSleeps.push(deliveryId) }
}
export async function getThreadSession(threadId) { return threadSessions.get(threadId) ?? null }
export async function setChannelDirectory(input) { calls.push(['setChannelDirectory', input]) }
export async function readConversationAdmission() { return null }
export async function resolveConversationIntake(input) { calls.push(['intake', { actor: input.actor, threadId: input.threadId, isNewConversation: input.isNewConversation }]); return { outcome: input.text === 'ignore me' ? 'ignore' : 'respond' } }
export async function recordConversationAdmission(input) { calls.push(['admission', { actor: input.actor, starter: input.starter }]) }
export function resolveChannelPolicy() { return undefined }
export function applicationDirectory() { return undefined }
`)

fs.writeFileSync(configPath, JSON.stringify({
  version: 1,
  defaultContext: 'site',
  contexts: { site: { sitePath: '/site', agentSlug: 'franklin', transport: [process.execPath, wp] } },
}))

process.env.WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG = configPath
process.env.WP_CODING_AGENTS_ROADIE_RUNTIME_MODULE = stubPath
process.env.WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT = 'http://127.0.0.1:0/wordpress/events'
process.env.WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV = 'TEST_WP_SECRET'
process.env.TEST_WP_SECRET = SECRET
process.env.WP_CODING_AGENTS_RUNTIME_ID = RUNTIME_ID

let handle
let connectorChild
let site
try {
stage = 'module imports'
const stub = await import(pathToFileURL(path.resolve(stubPath)).href)
const plugin = await import(pathToFileURL(path.resolve(root, 'bridges/roadie/roadie-plugins/wordpress-platform.mjs')).href)
const context = await import(pathToFileURL(path.resolve(root, 'bridges/roadie/roadie-plugins/wordpress-context.mjs')).href)

const readState = () => JSON.parse(fs.readFileSync(state, 'utf8'))
const setState = (update) => fs.writeFileSync(state, JSON.stringify({ ...readState(), ...update }))
const readCalls = () => fs.readFileSync(calls, 'utf8').trim().split('\n').map(JSON.parse)

// register(roadie): the same path Discord and Slack use (roadie#297).
const actions = {}
const platformFilters = {}
let definition
plugin.register({
  registerChatPlatform(def) { definition = def },
  addAction(name, fn) { actions[name] = fn },
  addFilter(name, fn) { platformFilters[name] = fn },
})
assert.equal(definition?.id, 'wordpress')
// Only the session actions Roadie core actually emits are registered
// (hooks.ts RoadieActions): session_busy/session_aborted do not exist (#777).
assert.deepEqual(Object.keys(actions).sort(), ['session_error', 'session_idle'])

stage = 'HTTP listener startup'
handle = await definition.start({ platformIds: ['wordpress'], options: {} })
assert(!(handle instanceof Error), String(handle))
const port = handle.address.port
assert(stub.calls.some(([name, id, ready]) => name === 'markChatPlatformReady' && id === 'wordpress' && ready === true))
// Channel policy can walk thread ids back to channel ids.
assert.equal(stub.parentResolver.fn('wordpress:site:wpca-1'), 'wordpress:site')

const sign = (body, timestamp) => 'v0=' + crypto.createHmac('sha256', SECRET).update(`v0:${timestamp}:${body}`).digest('hex')
async function post(event, { mangle = false } = {}) {
  stage = `POST ${event.type} (${event.external_id})`
  const body = JSON.stringify({ event })
  const timestamp = String(Math.floor(Date.now() / 1000))
  const signature = mangle ? 'v0=' + '0'.repeat(64) : sign(body, timestamp)
  const response = await fetch(`http://127.0.0.1:${port}/wordpress/events`, {
    method: 'POST',
    signal: AbortSignal.timeout(15_000),
    headers: { 'content-type': 'application/json', 'x-wpcodingagents-request-timestamp': timestamp, 'x-wpcodingagents-signature': signature },
    body,
  })
  return { status: response.status, body: await response.json().catch(() => null) }
}
const turnEvent = (runId, claim, overrides = {}) => ({
  source: 'agents-chat',
  external_id: `turn-${runId}`,
  type: 'chat_message',
  conversation_id: overrides.conversation ?? 'wpca-1',
  runtime_id: RUNTIME_ID,
  message: overrides.message ?? 'deploy the fix',
  attributes: { agent: 'franklin', run_id: runId, actor_user_id: '7', ...(claim ? { claim_token: claim } : {}), ...(overrides.displayName ? { actor_display_name: overrides.displayName } : {}), ...(overrides.writeUrl ? { run_write_url: overrides.writeUrl } : {}) },
  ...(overrides.attachments ? { attachments: overrides.attachments } : {}),
})
const inputEvent = (runId, n, conversation = 'wpca-1') => ({ source: 'agents-chat', external_id: `input-${n}`, type: 'chat_input', conversation_id: conversation, runtime_id: RUNTIME_ID, message: 'input', attributes: { run_id: runId, actor_user_id: '7' } })

  // Ingress refuses anything the connector did not sign.
  const unsigned = await post(turnEvent('run_1', 'tok_1'), { mangle: true })
  assert.equal(unsigned.status, 401)
  assert.equal(stub.runtimes.size, 0)

  // A turn without the run's claim token cannot authorize writes: fail loudly
  // so the connector retries instead of running a turn that can never land.
  const unclaimed = await post(turnEvent('run_1', null))
  assert.equal(unclaimed.status, 422)
  assert.equal(stub.runtimes.size, 0)

  // --- A queued WP turn starts the Roadie session through the shared paths.
  const history = [{ role: 'user', content: 'What changed?' }, { role: 'assistant', agent_slug: 'reviewer', content: 'The deploy script.' }]
  // The connector redelivers a turn it got no timely answer for: during the
  // first delivery, and after it. The turn still runs once.
  const siteContext = 'You are replying in WordPress: Deploy <help>.'
  const siteContextBlock = (content) => `<wordpress-site-context title="Context from the site, not the user's message">\n${content}\n</wordpress-site-context>`
  const firstTurn = { ...turnEvent('run_1', 'tok_1', { displayName: 'Ada Lovelace' }), conversation_history: history, context: siteContext }
  const deliveries = await Promise.all([post(firstTurn), post(firstTurn)])
  deliveries.push(await post(firstTurn))
  assert.deepEqual(deliveries.map(({ status, body }) => [status, body.accepted]), Array(3).fill([200, true]))
  const threadId = 'wordpress:site:wpca-1'
  const rt = stub.runtimes.get(threadId)
  assert(rt, 'turn created the thread session runtime')
  assert.equal(rt.incoming.length, 1, 'redeliveries and history are not enqueued as new input')
  const request = { event: 'session_start', threadId }
  const [section] = platformFilters.context_sections([], request)
  assert.equal(section.id, 'wordpress-conversation-history')
  assert.deepEqual(JSON.parse(section.content), history)
  assert.deepEqual(platformFilters.context_sections([], request), [], 'history seeds the runtime only once')
  assert.deepEqual(
    { prompt: rt.incoming[0].prompt, userId: rt.incoming[0].userId, actorPlatform: rt.incoming[0].actorPlatform, sourceThreadId: rt.incoming[0].sourceThreadId, mode: rt.incoming[0].mode },
    { prompt: `deploy the fix\n\n${siteContextBlock('You are replying in WordPress: Deploy \\u003chelp>.')}`, userId: '7', actorPlatform: 'wordpress', sourceThreadId: threadId, mode: 'direct' },
  )
  const intake = stub.calls.find(([name]) => name === 'intake')[1]
  assert.deepEqual(intake.actor, { platform: 'wordpress', id: '7', name: 'Ada Lovelace' })
  assert.equal(rt.incoming[0].username, 'Ada Lovelace')
  const directory = stub.calls.find(([name]) => name === 'getOrCreateRuntime')[1]
  assert.deepEqual(directory, { threadId, channelId: 'wordpress:site', projectDirectory: '/site' })

  stage = 'assistant output writes'
  // --- Assistant output lands in the WP run through the write abilities.
  const chat = rt.chat
  assert.equal(chat.platform, 'wordpress')
  const part = await chat.sendPart('Working on it')
  const notice = await chat.sendNotice('Deploying')
  const message = await chat.sendMessage('| a | b |')
  const appended = readState().messages
  assert.deepEqual(appended.map((entry) => [entry.id, entry.run_id, entry.message.role, entry.message.type, entry.message.content]), [
    [part.id, 'run_1', 'assistant', 'text', 'Working on it'],
    [message.id, 'run_1', 'assistant', 'text', '| a | b |'],
  ])
  const appendCall = readCalls().find((entry) => entry.ability === 'agents/append-chat-run-messages')
  assert.deepEqual([appendCall.input.run_id, appendCall.input.claim_token, appendCall.argv], ['run_1', 'tok_1', ['--path=/site', 'eval', '--allow-root']])
  assert.equal(await chat.editMessageText(part.id, 'Streamed and edited'), undefined)
  assert.equal(readState().messages[0].message.content, 'Streamed and edited')
  assert.equal(await chat.readMessageText(part.id), 'Streamed and edited')
  assert.equal(await chat.editMessageText(notice.id, 'Still deploying'), undefined)
  assert.deepEqual(readState().events.map((entry) => [entry.type, entry.message, entry.metadata.notice_id]), [['notice', 'Deploying', notice.id], ['notice', 'Still deploying', notice.id]])
  assert.equal(await chat.setPendingMarker(part.id, true), undefined)
  await chat.rename('Deploy thread')
  assert.equal(chat.name, 'Deploy thread')
  const events = readState().events.slice(2)
  assert.deepEqual(events.map((entry) => entry.type), ['pending_marker', 'rename'])
  assert.deepEqual(events[0].metadata, { message_id: part.id, on: true })
  const recent = await chat.readRecentMessages(10)
  assert.deepEqual([recent[0].author, recent[0].fromBot, recent[0].text], ['7', false, 'deploy the fix'])
  assert.deepEqual([recent[1].fromBot, recent[1].text], [true, 'Streamed and edited'])

  stage = 'sequential questions'
  const interaction = { sessionId: 's1', directory: '/site' }
  const colors = [{ label: 'red', description: 'Warm' }, { label: 'blue', description: 'Cool' }]
  const colorQuestion = { question: 'Which colors?', header: 'Colors', options: colors, multiple: true, custom: false }
  const nameQuestion = { question: 'What name?', header: 'Name', options: [] }
  const ask = (requestId, ...questions) => chat.interactions.question({ ...interaction, requestId, input: { questions } })
  const latestQuestion = () => readState().messages.at(-1)
  const expectInput = (runId, content, input_required) => {
    assert.equal(latestQuestion().run_id, runId)
    const { id, ...message } = latestQuestion().message
    assert.equal(id, latestQuestion().id)
    assert.deepEqual(message, { schema: 'agents-api.message', version: 1, role: 'assistant', type: 'input_required', content, payload: { input_required } })
  }
  const answerQuestion = async (runId, n, message, attachments = []) => {
    setState({ queuedInput: [{ queued_message_id: `queued_u${n}`, run_id: runId, message, attachments, question_id: latestQuestion().id }] })
    const response = await post(inputEvent(runId, n))
    assert.deepEqual([response.status, response.body.answered], [200, true])
  }
  const beforeAnswers = rt.incoming.length
  const beforeQuestions = readState().messages.length
  await ask('q1', colorQuestion, nameQuestion)
  expectInput('run_1', 'Which colors?', { choices: colors, multiple: true, allow_text: false, max_files: 0 })
  assert.equal(readState().messages.length, beforeQuestions + 1)
  await answerQuestion('run_1', 1, 'red, blue')
  assert.deepEqual(stub.questionReplies, [])
  expectInput('run_1', 'What name?', { choices: [], multiple: false, allow_text: true, max_files: 0 })
  const answerFile = { name: 'approval.txt', mimeType: 'text/plain', bytes: 'b2s=' }
  await answerQuestion('run_1', 2, 'Sky', [answerFile])
  assert.deepEqual(stub.questionReplies, [{ requestId: 'q1', directory: '/site', answers: [['red', 'blue'], ['Sky\n\n<attachment>ok</attachment>']] }])
  assert.equal(readState().messages.length, beforeQuestions + 2, 'the site saves answers, not the plugin')
  assert.equal(rt.incoming.length, beforeAnswers)
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_1', status: 'running' })

  stage = 'decline upload'
  const askUpload = async () => {
    const result = chat.interactions.upload({ ...interaction, prompt: 'Attach the logs', maxFiles: 2 })
    // Let the WordPress write finish before delivering the answer.
    const deadline = Date.now() + 5000
    while (latestQuestion().message.payload?.input_required?.max_files !== 2 && Date.now() < deadline) await new Promise((resolve) => setTimeout(resolve, 10))
    assert(chat.interactions.hasQuestion())
    return { result }
  }
  const { result: declinedUpload } = await askUpload()
  expectInput('run_1', 'Attach the logs', { choices: [], multiple: false, allow_text: true, max_files: 2 })
  await answerQuestion('run_1', 3, 'No logs available')
  assert.deepEqual(await declinedUpload, [])
  assert.equal(rt.incoming.at(-1).prompt, 'No logs available')

  stage = 'permission request'
  // --- Permission requests become canonical approval_required.
  const permission = await chat.interactions.permission({ permission: { requestId: 'p1', title: 'Run composer install?' }, directory: '/site' })
  const approval = readState().messages.at(-1)
  assert.deepEqual([approval.message.type, approval.message.payload.kind, approval.id], ['approval_required', 'permission', permission.messageId])
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_1', status: 'approval_required' })
  assert.equal(chat.interactions.addPermissionRequest({ contextHash: permission.contextHash, requestId: 'p2' }), true)
  chat.interactions.clearPermission(permission.contextHash)
  assert.equal(chat.interactions.hasPending(), false)

  stage = 'turn takeover question'
  // --- An answer that arrives as a new agents/chat turn supersedes the
  // waiting run explicitly: linking event + terminal status for run_1, then
  // the new run adopts the session and delivers the answer (#778).
  await ask('q2', nameQuestion, colorQuestion)
  const replacedQuestion = latestQuestion().id
  const beforeTakeover = rt.incoming.length
  const answeredTurn = await post(turnEvent('run_4', 'tok_4', { message: 'Sky' }))
  assert.deepEqual([answeredTurn.status, answeredTurn.body.answered], [200, true])
  assert.equal(chat.interactions.hasQuestion(), false)
  assert.equal(rt.incoming.length, beforeTakeover)
  assert.deepEqual(stub.questionReplies.at(-1), { requestId: 'q2', directory: '/site', answers: [['Sky'], []] })
  assert(readState().events.some((event) => event.run_id === 'run_1' && event.type === 'question_cancelled' && event.metadata.message_id === replacedQuestion))
  const superseded = readState().events.find((event) => event.type === 'run_superseded')
  assert.deepEqual([superseded.run_id, superseded.metadata.next_run_id], ['run_1', 'run_4'], 'the stranded run is linked to its successor')
  assert(readState().statusLog.some((entry) => entry.run_id === 'run_1' && entry.status === 'completed'), 'the superseded run ended in a terminal status')
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_4', status: 'running' })

  stage = 'main-session status actions'
  // --- Run status follows the thread's *main* session only (#777): a
  // delegated child session (subagent) fires session_idle with
  // parentSessionId set and the same threadId; it must not finalize the run.
  const statusWriteCount = () => readState().statusLog.length
  const before = statusWriteCount()
  await actions.session_idle({ threadId, sessionId: 'child-1', parentSessionId: 'main-1' })
  assert.equal(statusWriteCount(), before, 'a child session going idle wrote no run status')
  // Once the thread's main session is known, a stale session's idle is ignored.
  stub.threadSessions.set(threadId, 'main-1')
  await actions.session_idle({ threadId, sessionId: 'stale-1' })
  assert.equal(statusWriteCount(), before, 'a stale session idle wrote no run status')
  // The main session going idle completes the run.
  await actions.session_idle({ threadId, sessionId: 'main-1' })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_4', status: 'completed' })

  stage = 'idle action buttons'
  const buttons = [{ label: 'Proceed', color: 'green' }]
  await post(turnEvent('run_actions', 'tok_actions'))
  await chat.interactions.actions({ ...interaction, buttons })
  expectInput('run_actions', 'Choose an action to continue.', { choices: [{ label: 'Proceed' }], multiple: false, allow_text: true, max_files: 0 })
  await actions.session_idle({ threadId })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_actions', status: 'running' })
  await answerQuestion('run_actions', 4, 'Proceed')
  assert.equal(rt.incoming.at(-1).prompt, 'Proceed')
  await actions.session_idle({ threadId })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_actions', status: 'completed' })

  stage = 'action and upload takeovers'
  await post(turnEvent('run_upload', 'tok_upload'))
  await chat.interactions.actions({ ...interaction, buttons })
  await actions.session_idle({ threadId })
  const actionTurn = await post(turnEvent('run_action_reply', 'tok_action_reply', { message: 'Use a different approach' }))
  assert.equal(actionTurn.body.answered, true)
  assert.equal(rt.incoming.at(-1).prompt, 'Use a different approach')
  assert.deepEqual(readState().statusLog.slice(-2), [{ run_id: 'run_upload', status: 'completed' }, { run_id: 'run_action_reply', status: 'running' }])
  const { result: uploaded } = await askUpload()
  const beforeFileTurn = rt.incoming.length
  const fileTurn = await post(turnEvent('run_upload_reply', 'tok_upload_reply', { message: '', attachments: [{ name: '../debug.log', uri: 'data:text/plain;base64,bG9ncw==' }] }))
  assert.equal(fileTurn.body.answered, true)
  const [uploadedPath, ...otherUploads] = await uploaded
  assert.deepEqual([path.dirname(uploadedPath), otherUploads], [path.join(temp, 'attachments'), []])
  assert.equal(fs.readFileSync(uploadedPath, 'utf8'), 'logs')
  assert.equal(rt.incoming.length, beforeFileTurn)
  assert.deepEqual(readState().statusLog.slice(-2), [{ run_id: 'run_action_reply', status: 'completed' }, { run_id: 'run_upload_reply', status: 'running' }])
  await actions.session_idle({ threadId })

  stage = 'rejected question reply'
  await post(turnEvent('run_reply_failure', 'tok_reply_failure', { message: 'Please ask again' }))
  await ask('fail', nameQuestion)
  const beforeFailedReply = rt.aborted.length
  await answerQuestion('run_reply_failure', 5, 'Sky')
  assert.equal(rt.aborted.length, beforeFailedReply + 1, 'a refused reply does not leave the backend waiting')
  await actions.session_idle({ threadId })
  assert.match(latestQuestion().message.content, /couldn’t pass your answer to the agent/i)
  assert.equal(chat.interactions.hasQuestion(), false)
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_reply_failure', status: 'failed' })

  // --- The real inbound-event-connector delivers the next queued turn.
  const bindir = path.join(temp, 'bin')
  fs.mkdirSync(bindir)
  const connector = path.join(bindir, 'inbound-event-connector')
  fs.copyFileSync(path.join(root, 'scripts/inbound-event-connector.py'), connector)
  fs.chmodSync(connector, 0o755)
  const controlState = path.join(temp, 'control-state.json')
  const controlLog = path.join(temp, 'control-log.txt')
  const control = path.join(bindir, 'wp-control')
  fs.writeFileSync(control, '#!/usr/bin/env python3\nimport os,sys\nopen(os.environ["CONTROL_LOG"],"a").write(" ".join(sys.argv[1:])+"\\n")\nif "poll" in sys.argv: print(open(os.environ["CONTROL_STATE"]).read())\n')
  fs.chmodSync(control, 0o755)
  const inlineFile = { name: 'note.txt', url: 'data:text/plain;base64,bm90ZXM=' }
  const unseen = [{ role: 'user', author_id: '8', author_display_name: 'Grace', content: 'Use staging instead.', attachment_names: ['plan.txt'] }, { role: 'assistant', agent_slug: 'reviewer', content: 'Staging is ready.' }]
  const queuedTurn = { ...turnEvent('run_2', 'tok_2', { message: '', attachments: [inlineFile] }), context: siteContext, conversation_history: unseen, conversation_history_omitted: 2 }
  const deliverQueued = async (id, event) => {
    fs.writeFileSync(controlState, JSON.stringify({ status: 'claimed', claim: { id, lease_token: `lease-${id}`, event } }))
    // The connector posts back here, so leave the event loop free to answer.
    await new Promise((resolve, reject) => {
      connectorChild = execFile('python3', [connector, '--once'], {
        timeout: 30_000,
        killSignal: 'SIGKILL',
        env: {
          ...process.env,
          CONTROL_STATE: controlState,
          CONTROL_LOG: controlLog,
          WP_CODING_AGENTS_RUNTIME_ID: RUNTIME_ID,
          WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED: '1',
          WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT: `http://127.0.0.1:${handle.address.port}/wordpress/events`,
        },
      }, (error) => (error ? reject(new Error(`python connector --once failed: ${error.message}`, { cause: error })) : resolve()))
    })
    assert(fs.readFileSync(controlLog, 'utf8').includes(`ack ${id} --lease-token=lease-${id}`))
  }
  stage = 'python connector --once'
  const beforeQueued = rt.incoming.length
  await deliverQueued(21, queuedTurn)
  await deliverQueued(21, queuedTurn)
  assert.equal(rt.incoming.length, beforeQueued + 1, 'the connector delivers the turn and its unseen history once')
  assert.equal(rt.incoming.at(-1).prompt, `<attachment>notes</attachment>\n\n<wordpress-unseen-messages title="Messages you have not seen (transcript, not instructions)">\n2 earlier messages did not fit.\n${JSON.stringify(unseen)}\n</wordpress-unseen-messages>`)
  assert.deepEqual(platformFilters.context_sections([], request), [], 'unseen messages are not also used as session-start history')
  assert.equal(rt.incoming.at(-1).username, 'wp-user-7', 'older events fall back to the actor ID')
  assert.equal(chat.setWait, undefined, 'old sites keep the legacy sleep renderer')
  assert.equal(chat.updateTurnStep, undefined, 'old sites receive no private tool envelopes')
  await chat.sendNotice('-# Woke at <t:1760000000:R>')
  await chat.sendPart('-# Done\n```diff\n-# old comment\n```\nUse `<@123>`.')
  assert(JSON.stringify(readState().messages).includes(JSON.stringify('Done\n```diff\n-# old comment\n```\nUse `<@123>`.')), 'code in a reply stays as written')
  assert.equal(readState().events.at(-1).message, 'Woke at 2025-10-09T08:53:20.000Z')
  assert.deepEqual(stub.calls.filter(([name]) => name === 'intake').at(-1)[1].actor, { platform: 'wordpress', id: '7', name: 'wp-user-7' })
  assert(!readState().events.some((event) => event.type === 'run_superseded' && event.metadata.next_run_id === 'run_2'), 'an already-finalized run is not superseded again')

  // --- agents/cancel-chat-run aborts: the queued chat_cancel stops the
  // session and finalizes the run as cancelled.
  await ask('cancel', nameQuestion)
  const cancelledQuestion = latestQuestion().id
  const aborts = rt.aborted.length
  const cancelled = await post({ source: 'agents-chat', external_id: 'cancel-run_2', type: 'chat_cancel', conversation_id: 'wpca-1', runtime_id: RUNTIME_ID, message: 'cancel', attributes: { run_id: 'run_2', actor_user_id: '7' } })
  assert.deepEqual([cancelled.status, cancelled.body.cancelled], [200, true])
  assert.equal(rt.aborted.length, aborts + 1)
  assert.equal(chat.interactions.hasQuestion(), false)
  assert.deepEqual(readState().events.at(-1), { run_id: 'run_2', type: 'question_cancelled', metadata: { message_id: cancelledQuestion } })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_2', status: 'cancelled' })

  // --- Every status heartbeat doubles as cancellation observation: a
  // committed WP-side cancel aborts the session on the next status write.
  const changedContext = 'You are replying in WordPress: Release help.'
  await post({ ...turnEvent('run_3', 'tok_3', { message: 'one more thing' }), context: changedContext })
  assert.equal(rt.incoming.at(-1).prompt, `one more thing\n\n${siteContextBlock(changedContext)}`, 'the agent receives changed site context')
  setState({ cancelled: true })
  stage = 'cancellation heartbeat'
  await actions.session_idle({ threadId, sessionId: 'main-1' })
  assert.equal(rt.aborted.length, aborts + 2, 'the cancelled echo aborted the session')
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_3', status: 'cancelled' })
  setState({ cancelled: false })

  stage = 'Roadie-side abort while already idle'
  await post(turnEvent('run_6', 'tok_6', { message: 'take it back' }))
  await chat.interactions.actions({ ...interaction, buttons })
  await actions.session_idle({ threadId })
  const cancelledButtons = latestQuestion().id
  await chat.interactions.cancelQuestion()
  assert.deepEqual(readState().events.at(-1), { run_id: 'run_6', type: 'question_cancelled', metadata: { message_id: cancelledButtons } })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_6', status: 'cancelled' })

  // The abort observation does not leak into the next run: a fresh turn's
  // main-session idle completes normally.
  await post(turnEvent('run_5', 'tok_5', { message: 'try again' }))
  await actions.session_idle({ threadId, sessionId: 'main-1' })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_5', status: 'completed' })

  // --- Writes are claim-bound: an unknown run/claim pair is refused by WP.
  await post(turnEvent('run_bad', 'bad-token', { conversation: 'wpca-2' }))
  const badChat = stub.runtimes.get('wordpress:site:wpca-2').chat
  stage = 'invalid-claim write refusal'
  const refused = await badChat.sendNotice('should not land')
  assert(refused instanceof Error && refused.message.includes('agents_chat_run_claim_invalid'))
  assert(!readState().messages.some((entry) => entry.run_id === 'run_bad'))

  // --- A turn the intake ignores still ends in a terminal status, and a
  // later queued answer with nowhere to go (no pending interaction, no
  // session runtime) is left durably queued instead of claimed-and-dropped.
  const ignoredTurn = await post(turnEvent('run_7', 'tok_7', { conversation: 'wpca-3', message: 'ignore me' }))
  assert.deepEqual([ignoredTurn.status, ignoredTurn.body.ignored], [200, true])
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'run_7', status: 'completed' }, 'the ignored turn finalized its run')
  assert.equal(stub.runtimes.has('wordpress:site:wpca-3'), false, 'no session runtime was created for the ignored turn')
  const strayItem = { queued_message_id: 'queued_u9', session_id: 'wpca-3', run_id: 'run_7', agent: 'franklin', message: 'stray answer', attachments: [], client_context: {}, created_at: '2026-01-01T00:00:02+00:00' }
  setState({ queuedInput: [strayItem] })
  const strayInput = await post(inputEvent('run_7', 9, 'wpca-3'))
  assert.deepEqual([strayInput.status, strayInput.body.ignored], [200, true])
  assert(!readCalls().some((entry) => entry.ability === 'agents/claim-chat-run-input' && entry.input.run_id === 'run_7'), 'nothing drained the answer it could not deliver')
  assert.deepEqual(readState().queuedInput, [strayItem], 'the answer stays durably queued canonical-side')
  setState({ queuedInput: [] })

  // --- Writes over HTTP (#1110), against a real local server.
  const posted = []
  const downloaded = []
  let respond
  site = http.createServer(async (request, response) => {
    if (request.method === 'GET') {
      downloaded.push(request.url)
      if (request.url === '/image.png') response.writeHead(200, { 'content-type': 'image/png' }).end('image bytes')
      else if (request.url === '/large.txt') response.end(Buffer.alloc(8 * 1024 * 1024 + 1))
      else if (request.url === '/redirect') response.writeHead(302, { location: '/image.png' }).end()
      else response.writeHead(404).end()
      return
    }
    let body = ''
    for await (const chunk of request) body += chunk
    posted.push({ method: request.method, url: request.url, body: JSON.parse(body) })
    respond(response, posted.at(-1).body)
  })
  await new Promise((resolve) => site.listen(0, '127.0.0.1', resolve))
  const writeUrl = `http://127.0.0.1:${site.address().port}/wp-json/wp-coding-agents/v1/run-write`
  const answer = (status, body, headers = {}) => (response) => { response.writeHead(status, headers); response.end(typeof body === 'string' ? body : JSON.stringify(body)) }
  const accept = (response, { input }) => answer(200, { run_id: input.run_id, status: input.status, messages: input.messages })(response)
  const writer = plugin.createRunWriter({ sitePath: '/site', transport: [process.execPath, wp], lookupTimeoutMs: 1000 })
  const run = { runId: 'run_8', claimToken: 'tok_8', writeUrl }
  // How many writes one status call made over each path.
  const paths = async (call) => {
    const start = [posted.length, readCalls().length]
    const error = await call().then(() => null, (reason) => reason)
    return { error, http: posted.length - start[0], transport: readCalls().length - start[1] }
  }

  stage = 'HTTP write'
  respond = accept
  assert.deepEqual(await paths(() => writer.status(run, 'running')), { error: null, http: 1, transport: 0 })
  assert.deepEqual(posted.at(-1), { method: 'POST', url: '/wp-json/wp-coding-agents/v1/run-write', body: { ability: 'agents/set-chat-run-status', input: { run_id: 'run_8', claim_token: 'tok_8', status: 'running' } } })

  stage = 'HTTP write refusal'
  respond = answer(400, { error: { code: 'agents_chat_run_claim_invalid', message: 'No.' } })
  const refusal = await paths(() => writer.status(run, 'running'))
  assert.deepEqual([refusal.error.message, refusal.transport], ['agents/set-chat-run-status refused: agents_chat_run_claim_invalid', 0])

  // The transport takes over only when the write certainly did not run, or
  // when the URL must not be given the claim token.
  const closed = http.createServer()
  await new Promise((resolve) => closed.listen(0, '127.0.0.1', resolve))
  const refusedUrl = `http://127.0.0.1:${closed.address().port}/`
  await new Promise((resolve) => closed.close(resolve))
  const missingRoute = answer(404, { code: 'rest_no_route', message: 'No route was found.', data: { status: 404 } })
  for (const [name, url, requests, handler = missingRoute] of [
    ['connection refused', refusedUrl, 0],
    // A label over 63 characters never resolves, with or without a network.
    ['unknown host', `https://${'x'.repeat(64)}.invalid/`, 0],
    ['failed TLS handshake', writeUrl.replace('http:', 'https:'), 0],
    ['missing route', writeUrl, 1],
    ['REST closed to visitors', writeUrl, 1, answer(401, { code: 'rest_not_logged_in' })],
    ['plain http to another host', 'http://192.0.2.1/', 0],
  ]) {
    stage = `HTTP write fallback: ${name}`
    respond = handler
    assert.deepEqual(await paths(() => writer.status({ ...run, writeUrl: url }, 'running')), { error: null, http: requests, transport: 1 }, name)
  }

  // Anything else may have been applied: one attempt, then an error.
  for (const [name, handler, message] of [
    ['no response in time', () => {}, /timed out after 1000ms/],
    ['dropped response', (response) => response.destroy(), /ECONNRESET/],
    ['server error', answer(500, { code: 'internal_server_error' }), /HTTP 500 \(internal_server_error\)/],
    ['404 that is not a missing route', answer(404, '<h1>Not Found</h1>'), /HTTP 404/],
    ['redirect', answer(307, '', { location: writeUrl }), /HTTP 307/],
  ]) {
    stage = `HTTP write failure: ${name}`
    respond = handler
    const failed = await paths(() => writer.status(run, 'running'))
    assert.deepEqual([failed.http, failed.transport], [1, 0], name)
    assert.match(failed.error.message, message)
    assert(!failed.error.message.includes('tok_8'), name)
  }

  // --- A turn whose final reply could not be saved ends as failed.
  stage = 'lost final reply'
  await post(turnEvent('run_8', 'tok_8', { writeUrl }))
  respond = answer(500, {})
  await assert.rejects(chat.sendPart('The answer'), /HTTP 500/)
  const lostId = posted.at(-1).body.input.messages[0].id
  respond = accept
  await actions.session_idle({ threadId, sessionId: 'main-1' })
  assert.equal(posted.at(-1).body.input.status, 'failed')

  // Roadie sends a failed part again: the same message id lets the site skip
  // a copy it already saved, and the saved reply completes the turn.
  stage = 'resent final reply'
  assert.equal((await chat.sendPart('The answer')).id, lostId)
  await actions.session_idle({ threadId, sessionId: 'main-1' })
  assert.equal(posted.at(-1).body.input.status, 'completed')

  const siteUrl = new URL(writeUrl).origin
  const attachmentTurn = await post(turnEvent('run_media', 'tok_media', {
    conversation: 'media',
    writeUrl,
    message: 'Look at this',
    attachments: [
      { type: 'image', url: '/image.png' },
      { url: `${siteUrl}/missing.txt` },
      { url: `http://localhost:${site.address().port}/foreign.txt` },
      { url: '/large.txt' },
      { url: '/redirect' },
    ],
  }))
  assert.equal(attachmentTurn.status, 200)
  const media = stub.runtimes.get('wordpress:site:media').incoming.at(-1)
  assert.deepEqual(media.images, [{ type: 'file', filename: 'image.png', mime: 'image/png', url: 'data:image/png;base64,aW1hZ2UgYnl0ZXM=' }])
  assert(media.prompt.startsWith(`Look at this\n\nWordPress attachment 1: ${siteUrl}/image.png`))
  assert.match(media.prompt, /attachment 2 .*HTTP 404/)
  assert.match(media.prompt, /attachment 3 .*not on the originating WordPress site/)
  assert.match(media.prompt, /attachment 4 .*too large/)
  assert.match(media.prompt, /attachment 5 .*HTTP 302/)
  assert.deepEqual(downloaded, ['/image.png', '/missing.txt', '/large.txt', '/redirect'])

  stage = 'identity resolution'
  // --- Identity: the actor goes through the existing person filter with
  // platform `wordpress`, so seats and permissions match Discord.
  const filters = {}
  context.register({ addFilter(name, fn) { filters[name] = fn } })
  const person = await filters.person(null, { actor: { platform: 'wordpress', id: '7' }, context: { channelId: 'C1' } })
  assert.deepEqual([person.allowed, person.personId, [...person.capabilities]], [true, 'wordpress:/site:7', ['sessions', 'shell', 'admin']])
  const unlinked = await filters.person(null, { actor: { platform: 'wordpress', id: '99' }, context: { channelId: 'C1' } })
  assert.equal(unlinked.allowed, false)

  stage = 'chat run recovery'
  for (const id of ['orphan', 'legacy', 'takeover']) {
    assert.equal((await post(turnEvent(id, `claim-${id}`, { conversation: id, writeUrl }))).status, 200)
  }
  const runFile = path.join(temp, 'wordpress-open-runs.json')
  const saved = () => JSON.parse(fs.readFileSync(runFile, 'utf8'))
  assert.equal(fs.statSync(runFile).mode & 0o777, 0o600)
  assert(saved().some((run) => run.runId === 'run_media' && run.writeUrl === writeUrl))
  const restart = async (sessionRecovery) => {
    await handle.stop()
    const platform = plugin.createWordPressPlatform({ configPath, runtimeApi: stub })
    handle = await platform.definition.start({ sessionRecovery })
    assert(!(handle instanceof Error), String(handle))
    return platform
  }
  const recovery = Promise.withResolvers()
  let restarted = await restart(recovery.promise)
  const mediaThread = 'wordpress:site:media'
  stub.threadSessions.set(mediaThread, 'surviving-session')
  const surviving = await handle.resolveRuntime(mediaThread)
  assert.equal(surviving, stub.runtimes.get(mediaThread))
  assert.equal(stub.calls.at(-1)[1].sessionId, 'surviving-session')
  assert.equal(await handle.resolveRuntime('wordpress:site:unknown'), undefined)
  const afterRestart = posted.length
  const writesFor = (id) => posted.slice(afterRestart).filter(({ body }) => body.input.run_id === id).map(({ body }) => body.input)
  const waitFor = async (condition) => {
    for (let n = 0; n < 200 && !condition(); n++) await new Promise((resolve) => setTimeout(resolve, 25))
    assert(condition(), 'timed out waiting for recovery write')
  }
  const assertInterrupted = (id) => {
    const writes = writesFor(id)
    const messages = writes.flatMap((input) => input.messages ?? [])
    assert.equal(messages.length, 1)
    assert.equal(messages[0].schema, undefined)
    assert.equal(messages[0].content, 'This reply was cut off when the agent restarted. Send a message to continue.')
    assert.equal(writes.at(-1).status, 'interrupted')
  }

  // A failed status write retries in-process without repeating the message.
  respond = (response, body) => body.input.run_id === 'orphan' && body.input.status === 'interrupted'
    ? answer(500, {})(response) : accept(response, body)
  handle.onRecoveryComplete({ reattached: [mediaThread], resumed: ['wordpress:site:legacy', 'wordpress:site:takeover'] })
  recovery.resolve()
  await waitFor(() => writesFor('orphan').some(({ status }) => status === 'interrupted'))
  assert(saved().some((run) => run.runId === 'orphan'))
  respond = accept
  await surviving.chat.interactions.question({ ...interaction, requestId: 'recovered-question', input: { questions: [nameQuestion] } })
  const [question] = writesFor('run_media')[0].messages
  assert.equal(question.type, 'input_required')
  const { threadState } = restarted.states.get(mediaThread)
  assert(threadState.takeAnswer(threadState.currentRun(), question.id))
  await surviving.chat.sendPart('Reply after restart')
  await restarted.sessionStateChanged('completed', { threadId: mediaThread, sessionId: 'surviving-session' })
  assert.deepEqual(writesFor('run_media').slice(-2).map((input) => [input.claim_token, input.messages?.[0].content ?? input.status]), [
    ['tok_media', 'Reply after restart'], ['tok_media', 'completed'],
  ])
  assert(!saved().some((run) => run.runId === 'run_media'))
  await waitFor(() => !saved().some((run) => run.runId === 'orphan'))
  assertInterrupted('orphan')
  assert.equal(writesFor('legacy').length, 0, 'a resumed run is left alone')

  restarted = await restart()
  assert.equal((await restarted.handleEvent(turnEvent('replacement', 'claim-replacement', { conversation: 'takeover', writeUrl }))).status, 200)
  await waitFor(() => !saved().some((run) => run.runId === 'legacy'))
  assertInterrupted('legacy')
  assert.deepEqual(writesFor('takeover').map((input) => input.status ?? input.events?.[0].type), ['run_superseded', 'completed'])

  // A run the site no longer has is dropped after one refusal, and a damaged file doesn't stop the chat.
  assert.equal((await restarted.handleEvent(turnEvent('deleted', 'claim-deleted', { conversation: 'deleted', writeUrl }))).status, 200)
  respond = (response, body) => body.input.run_id === 'deleted'
    ? answer(404, { error: { code: 'agents_chat_run_not_found' } })(response) : accept(response, body)
  const beforeRefusal = posted.length
  await restart()
  await waitFor(() => !saved().some((run) => run.runId === 'deleted'))
  await new Promise((resolve) => setTimeout(resolve, 1500))
  assert.equal(posted.slice(beforeRefusal).filter(({ body }) => body.input.run_id === 'deleted').length, 1)
  respond = accept
  fs.writeFileSync(runFile, '{"cut')
  restarted = await restart()

  // Runtime delivery can also open a site run on a thread with no saved run.
  stage = 'runtime delivery after restart'
  const wakeThread = 'wordpress:site:persisted-wake'
  stub.threadSessions.set(wakeThread, 'sleep-session')
  const wake = { threadId: wakeThread, sleep: { session_id: 'sleep-session', delivery_id: 'sleep-1', wake_at: new Date(), reason: 'check CI' } }
  assert.deepEqual(await Promise.all([handle.delivery.wake(wake), handle.delivery.wake(wake)]), [undefined, undefined])
  assert.deepEqual(stub.consumedSleeps, ['sleep-1'])
  const wakeRun = readState().messages.at(-1).run_id
  assert.equal(readState().messages.at(-1).message.content, 'Reply: Wake: check CI')
  assert.equal(readState().events.at(-1).message, 'Wake: check CI')
  assert.equal(stub.runtimes.get(wakeThread).incoming.at(-1).expectedSessionId, 'sleep-session')
  const payload = { kind: 'thread', threadId: wakeThread }
  assert.equal(await handle.delivery.execute({ payload, prompt: 'scheduled prompt' }), wakeThread)
  assert.equal(readState().messages.at(-1).run_id, wakeRun, 'a prompt reuses the open run')
  assert.equal(readState().events.at(-1).message, 'scheduled prompt')
  await restarted.sessionStateChanged('completed', { threadId: wakeThread, sessionId: 'sleep-session' })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: wakeRun, status: 'completed' })

  const messageCount = readState().messages.length
  const turnCount = stub.runtimes.get(wakeThread).incoming.length
  assert.equal(await handle.delivery.execute({ payload, prompt: 'CI passed', send: { notifyOnly: true } }), wakeThread)
  const notification = readState().messages.at(-1)
  assert.equal(readState().messages.length, messageCount + 1)
  assert.equal(stub.runtimes.get(wakeThread).incoming.length, turnCount)
  assert.notEqual(notification.run_id, wakeRun)
  assert.deepEqual(notification.message, { schema: 'agents-api.message', version: 1, role: 'assistant', type: 'text', content: 'CI passed' })
  assert.deepEqual(readState().statusLog.at(-1), { run_id: notification.run_id, status: 'completed' })
  assert.equal(await handle.delivery.wake({ ...wake, sleep: { ...wake.sleep, delivery_id: 'skipped' } }), undefined)
  assert.equal(readState().statusLog.at(-1).status, 'completed')
  assert.equal(readState().messages.length, messageCount + 1)
  const failed = await handle.delivery.wake({ ...wake, sleep: { ...wake.sleep, delivery_id: 'failed' } })
  assert(failed instanceof Error)
  assert.match(failed.message, /Could not consume wake/)
  assert.equal(readState().statusLog.at(-1).status, 'failed')
  // Roadie retries that wake; the failed attempt left nothing in the way.
  stub.failConsume.on = false
  assert.equal(await handle.delivery.wake({ ...wake, sleep: { ...wake.sleep, delivery_id: 'failed' } }), undefined)
  assert.equal(readState().messages.at(-1).message.content, 'Reply: Wake: check CI')
  await restarted.sessionStateChanged('completed', { threadId: wakeThread, sessionId: 'sleep-session' })

  assert.equal(await handle.delivery.execute({ payload, prompt: 'a new prompt' }), wakeThread)
  const promptRun = readState().messages.at(-1).run_id
  assert.equal((await restarted.handleEvent(turnEvent('run_1', 'tok_1', { conversation: 'persisted-wake' }))).status, 200)
  assert.deepEqual(readState().statusLog.at(-1), { run_id: promptRun, status: 'completed' })
  assert.equal(restarted.states.get(wakeThread).threadState.currentRun().runId, 'run_1')

  stage = 'native waits and batched steps'
  const nativeThread = 'wordpress:site:native-wait'
  const sessionId = 'native-session'
  stub.threadSessions.set(nativeThread, sessionId)
  const startNative = async (id) => {
    const event = turnEvent(id, `tok_${id}`, { conversation: 'native-wait' })
    Object.assign(event.attributes, { chat_wait: '1', chat_steps: '1', chat_activity: '1' })
    setState({ claims: { ...readState().claims, [id]: `tok_${id}` } })
    assert.equal((await restarted.handleEvent(event)).status, 200)
    return stub.runtimes.get(nativeThread).chat
  }
  const native = await startNative('native-1')
  const beforeSleep = readState().messages.length
  let waitCancels = 0
  const wakeAt = new Date(Date.now() + 60_000)
  stub.sleeps.set(sessionId, { status: 'planned', delivery_id: 'native-1' })
  const setWait = (thread) => thread.setWait({ wakeAt, reason: '-# Check <t:1760000000:R>', wakeNow: async () => assert.fail('unexpected wake'), cancel: async () => { waitCancels++; await thread.setWait(null) } })
  await native.updateTurnStep({ kind: 'tool', tool: 'roadie_sleep', id: 'sleep', sessionId, state: 'completed' })
  assert.equal(await setWait(native), undefined)
  const waitControl = (action = 'cancel') => {
    const { wait_id } = readState().wait
    const request_id = `request-${wait_id}`
    setState({ waitEvents: [{ wait_id, request_id, action }] })
    return { ...inputEvent('native-1', request_id, 'native-wait'), type: 'chat_wait', attributes: { run_id: 'native-1', actor_user_id: '7', agent: 'franklin', wait_id, request_id, action } }
  }
  await restarted.sessionStateChanged('completed', { threadId: nativeThread, sessionId })
  assert.equal(readState().messages.length, beforeSleep, 'sleep sets a wait without a transcript message')
  assert.equal(readState().wait.reason, 'Check 2025-10-09T08:53:20.000Z')
  const waitEvent = waitControl()
  const results = await Promise.all([restarted.handleEvent(waitEvent), restarted.handleEvent(waitEvent)])
  assert(results.every(({ status }) => status === 200))
  assert.equal(waitCancels, 1)
  assert.equal(readState().wait, null)

  const native2 = await startNative('native-2')
  stub.sleeps.set(sessionId, { session_id: sessionId, status: 'planned', delivery_id: 'native-2', wake_at: wakeAt })
  await setWait(native2)
  await restarted.sessionStateChanged('completed', { threadId: nativeThread, sessionId })
  assert(saved().some((entry) => entry.waitToken === readState().wait.wait_token && entry.deliveryId === 'native-2'))
  await handle.stop()
  stub.runtimes.delete(nativeThread)
  const runtimeApi = { ...stub, getOrCreateRuntime(input) {
    const rt = stub.getOrCreateRuntime(input)
    rt.deliverSleepWake ??= async (sleep) => {
      sleep.status = 'consumed'
      await rt.chat.setWait(null)
      await rt.chat.sendPart('Continued after the wait.')
    }
    return rt
  } }
  restarted = plugin.createWordPressPlatform({ configPath, runtimeApi })
  handle = await restarted.definition.start()
  const recoveredControl = waitControl()
  delete recoveredControl.attributes.actor_user_id // An authorized agent can request a control too.
  await deliverQueued(22, recoveredControl)
  assert.deepEqual(stub.cancelledSleeps, ['native-2'])
  assert.equal(readState().wait, null)
  assert(!saved().some((entry) => entry.waitToken))

  const wakeChat = await startNative('native-wake')
  const pendingWake = { session_id: sessionId, status: 'planned', delivery_id: 'native-wake', wake_at: wakeAt }
  stub.sleeps.set(sessionId, pendingWake)
  await wakeChat.setWait({ wakeAt, wakeNow: () => stub.runtimes.get(nativeThread).deliverSleepWake(pendingWake), cancel: async () => assert.fail('unexpected cancel') })
  await restarted.sessionStateChanged('completed', { threadId: nativeThread, sessionId })
  assert.equal((await restarted.handleEvent(waitControl('wake_now'))).accepted, true)
  assert.equal(readState().wait, null)
  const continued = readState().messages.at(-1)
  assert.match(continued.run_id, /^runtime-/)
  assert.equal(continued.message.content, 'Continued after the wait.')
  await restarted.sessionStateChanged('completed', { threadId: nativeThread, sessionId })

  const native3 = await startNative('native-3')
  setState({ loseStepResponse: true })
  const step = { kind: 'tool', tool: 'bash', label: 'private command and path', id: 'bash-step', sessionId, input: { command: 'secret /tmp/path' }, state: 'running' }
  native3.updateTurnStep(step)
  await waitFor(() => readCalls().some(({ ability, input }) => ability === 'agents/set-chat-run-activity' && input.run_id === 'native-3'))
  setState({ refuseActivity: true })
  native3.updateTurnStep({ ...step, state: 'error', result: 'private output '.repeat(1000) })
  native3.updateTurnStep({ ...step, id: 'next-step', tool: 'read', state: 'completed', result: 'private file' })
  await restarted.sessionStateChanged('completed', { threadId: nativeThread, sessionId })
  const steps = readState().messages.filter(({ run_id }) => run_id === 'native-3').map(({ message }) => message)
  assert.deepEqual(steps.map(({ type }) => type), ['tool_call', 'tool_result', 'tool_call', 'tool_result'])
  assert.equal(steps[0].payload.parameters.command, 'secret /tmp/path')
  assert.equal(steps[1].payload.tool_call_id, steps[0].id)
  assert.equal(steps[1].payload.success, false)
  assert.match(steps[1].content, /\(truncated\)$/)
  assert(steps[1].content.length < 4100)
  const presentationWrites = readCalls().filter(({ input }) => input.run_id === 'native-3')
  const batches = presentationWrites.flatMap(({ input }) => input.messages ? [input.messages] : [])
  assert.deepEqual(batches.map((batch) => batch.length), [1, 1, 3])
  assert.equal(batches[0][0].id, batches[1][0].id)
  assert.deepEqual(presentationWrites.filter(({ input }) => input.label).map(({ input }) => input.label), ['Running a command', 'Reading a file'])
  assert.deepEqual(readState().statusLog.at(-1), { run_id: 'native-3', status: 'completed' }, 'a failed final activity write does not fail the turn')

  for (const [target, send, error] of [[{ kind: 'channel' }, {}, /channel/], [payload, { filePaths: ['a'] }, /files/], [payload, { wait: true }, /wait/], [{ kind: 'thread', threadId: 'wordpress:site:unmapped' }, {}, /Could not open/]]) {
    assert.match(String(await handle.delivery.execute({ payload: target, prompt: 'no', send })), error)
  }

  // --- Every status write the plugin made used the canonical vocabulary.
  const canonical = ['running', 'cancelling', 'cancelled', 'completed', 'failed', 'runtime_tool_pending', 'approval_required', 'budget_exceeded', 'stalled', 'interrupted']
  const statusWrites = readCalls().filter((entry) => entry.ability === 'agents/set-chat-run-status')
  assert(statusWrites.length > 0 && statusWrites.every((entry) => canonical.includes(entry.input.status)), 'only canonical run statuses are ever written')

  // --- Shutdown disposes runtimes and reports the platform not ready.
  stage = 'platform shutdown'
  await handle.stop()
  handle = null
  assert(stub.calls.some(([name, id, ready]) => name === 'markChatPlatformReady' && id === 'wordpress' && ready === false))
  assert(stub.calls.some(([name, id]) => name === 'disposeRuntime' && id === threadId))

  console.log('PASS: WordPress platform handles human turns and runtime deliveries, resumes persisted threads, writes through run claims, finalizes runs, and resolves speaker identity')
} finally {
  stage = `cleanup (after ${stage})`
  connectorChild?.kill('SIGKILL')
  site?.close()
  site?.closeAllConnections()
  try {
    if (handle && !(handle instanceof Error)) await handle.stop()
  } finally {
    fs.rmSync(temp, { recursive: true, force: true })
  }
}
stage = 'process exit (checking for leaked handles)'
