import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { pathToFileURL } from 'node:url'

// The recorder (#1024) turns Roadie thread/message actions (roadie#547) into
// Agents API conversation sessions through one batched `wp eval` per flush.
// A fake `wp` records the PHP it receives, decodes the batch from it and plays
// the conversation store, printing one ROADIE-RECORDER line per op the way
// the real batch does.
const PHP_NOTICE = 'PHP Deprecated:  Something in phar:///wp/vendor/x.php on line 1\n\n'
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'roadie-wp-recorder-'))
const configPath = path.join(temp, 'wordpress-context.json')
const spoolPath = path.join(temp, 'data', 'wordpress-recorder', 'spool.json')
const wp = path.join(temp, 'wp.mjs')
const calls = path.join(temp, 'calls.jsonl')
const store = path.join(temp, 'store.json')
const failFlag = path.join(temp, 'fail')

fs.writeFileSync(store, JSON.stringify({ next: 1, sessions: {} }))
fs.writeFileSync(wp, `import fs from 'node:fs'
const args = process.argv.slice(2)
const php = args[args.indexOf('eval') + 1]
const batch = JSON.parse(Buffer.from(php.match(/base64_decode\\( '([^']+)'/)[1], 'base64'))
fs.appendFileSync(${JSON.stringify(calls)}, JSON.stringify({ argv: args.filter((arg) => arg !== php), php, batch }) + '\\n')
if (fs.existsSync(${JSON.stringify(failFlag)})) { process.stderr.write('PHP Fatal error: database went away'); process.exit(255) }
const state = JSON.parse(fs.readFileSync(${JSON.stringify(store)}, 'utf8'))
const sessions = { ...batch.sessions }
process.stdout.write(${JSON.stringify(PHP_NOTICE)})
batch.ops.forEach((op, i) => {
  if (op.op === 'session') {
    if (!sessions[op.key]) {
      const id = 'sess-' + state.next++
      state.sessions[id] = { scope: op.scope, metadata: op.metadata, parent_session_id: op.parent_key ? sessions[op.parent_key] ?? null : null, messages: [] }
      sessions[op.key] = id
    }
    process.stdout.write('ROADIE-RECORDER ' + JSON.stringify({ i, ok: true, key: op.key, session_id: sessions[op.key] }) + '\\n')
  } else if (op.op === 'append') {
    state.sessions[sessions[op.key]].messages.push(op.item)
    process.stdout.write('ROADIE-RECORDER ' + JSON.stringify({ i, ok: true, key: op.key, id: op.item.id }) + '\\n')
  } else {
    const session = state.sessions[sessions[op.key]]
    session.metadata[op.kind] = { ...session.metadata[op.kind], [op.item_id]: op.marker }
    process.stdout.write('ROADIE-RECORDER ' + JSON.stringify({ i, ok: true, key: op.key }) + '\\n')
  }
})
fs.writeFileSync(${JSON.stringify(store)}, JSON.stringify(state))
`)

const writeConfig = (extra = {}) => fs.writeFileSync(configPath, JSON.stringify({
  version: 1,
  defaultContext: 'site',
  contexts: { site: { sitePath: '/srv/site', agentSlug: 'franklin', transport: [process.execPath, wp], ...extra } },
}))
writeConfig()

const plugin = await import(pathToFileURL(path.resolve(import.meta.dirname, '../bridges/roadie/roadie-plugins/wordpress-recorder.mjs')))
const readCalls = () => (fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean).map((line) => JSON.parse(line)) : [])
const readStore = () => JSON.parse(fs.readFileSync(store, 'utf8'))
const quiet = { warn() {} }

// A fake Roadie action bus: the plugin subscribes with addAction, the test
// fires actions the way Roadie core would.
function bus() {
  const listeners = new Map()
  return {
    addAction: (name, fn) => { listeners.set(name, [...(listeners.get(name) ?? []), fn]) },
    addFilter: () => { throw new Error('the recorder registers no filters') },
    emit: (name, payload) => { for (const fn of listeners.get(name) ?? []) fn(payload) },
    listeners,
  }
}
const start = (options = {}) => {
  const roadie = bus()
  const recorder = plugin.register(roadie, { configPath, spoolPath, env: { WP_CODING_AGENTS_ROADIE_RECORDER: '1' }, autoFlush: false, logger: quiet, ...options })
  return { roadie, recorder }
}

const thread = { platform: 'discord', channelId: 'C1', threadId: 'T1' }
const received = (messageId, text, extra = {}) => ({ ...thread, messageId, author: { id: 'U1', displayName: 'Alice', isBot: false }, text, attachments: [], createdAt: '2026-01-01T00:00:00Z', ...extra })
const sent = (messageId, text, extra = {}) => ({ ...thread, messageId, sessionId: 'pi-1', text, attachments: [], footer: false, createdAt: '2026-01-01T00:00:01Z', ...extra })

{
  // Off by default: no env opt-in and no recorder key records nothing.
  const roadie = bus()
  const recorder = plugin.register(roadie, { configPath, spoolPath: path.join(temp, 'off.json'), env: {}, autoFlush: false, logger: quiet })
  assert.deepEqual([...roadie.listeners.keys()].sort(), [...plugin.ACTIONS].sort())
  roadie.emit('message_received', received('m0', 'ignored'))
  assert.equal(recorder.spool().queue.length, 0)
  assert.equal(fs.existsSync(path.join(temp, 'off.json')), false)
  // The context config opts in without the env variable.
  writeConfig({ recorder: true })
  roadie.emit('message_received', received('m0', 'recorded'))
  assert.equal(recorder.spool().queue.length, 2)
  writeConfig()
  // No config file, no plugin.
  assert.equal(plugin.register(bus(), { configPath: path.join(temp, 'missing.json'), spoolPath }), null)
}

{
  // Three messages in one thread: 1 create and 3 appends, in order, in a
  // single flush; the footer is skipped; replies never touched WordPress.
  const { roadie, recorder } = start()
  roadie.emit('thread_created', { ...thread, title: 'Deploy help', createdBy: { id: 'U1', displayName: 'Alice' }, createdAt: '2026-01-01T00:00:00Z' })
  roadie.emit('message_received', received('m1', 'hello', { attachments: [{ url: 'https://cdn.test/a.png', name: 'a.png', contentType: 'image/png' }, { name: 'no-url' }] }))
  roadie.emit('message_sent', sent('m2', 'hi there'))
  roadie.emit('message_sent', sent('m-footer', '_model · 3s_', { footer: true }))
  roadie.emit('message_received', received('m3', 'thanks'))
  assert.equal(readCalls().length, 0, 'actions only enqueue')
  assert.equal(JSON.parse(fs.readFileSync(spoolPath, 'utf8')).queue.length, 4, 'queue is durable before any flush')

  assert.deepEqual(await recorder.flush(), { flushed: 4 })
  const all = readCalls()
  assert.equal(all.length, 1, 'one wp eval per flush')
  const [call] = all
  assert.deepEqual(call.argv, ['--path=/srv/site', 'eval', '--allow-root'])
  assert.deepEqual(call.batch.ops.map((op) => op.op), ['session', 'append', 'append', 'append'])
  assert.deepEqual(call.batch.ops.slice(1).map((op) => [op.item.id, op.item.role, op.item.content]), [
    ['discord:m1', 'user', 'hello'],
    ['discord:m2', 'assistant', 'hi there'],
    ['discord:m3', 'user', 'thanks'],
  ])
  for (const ability of [plugin.CREATE_ABILITY, plugin.APPEND_ABILITY]) assert.ok(call.php.includes(`'${ability}'`), `batch calls ${ability}`)
  assert.ok(call.php.includes("'workspace_type' => 'site'") && call.php.includes('get_current_blog_id()'), 'site workspace like runtime sessions')
  assert.ok(call.php.includes('get_current_user_id()'), 'owner is the current user like runtime sessions')
  const session = call.batch.ops[0]
  assert.equal(session.key, 'discord:T1')
  assert.equal(session.scope, 'discord:C1')
  assert.equal(session.parent_key, undefined)
  assert.equal(session.metadata.platform, 'discord')
  assert.equal(session.metadata.channel_id, 'C1')
  assert.equal(session.metadata.thread_id, 'T1')
  assert.equal(session.metadata.title, 'Deploy help')
  assert.deepEqual(session.metadata.created_by, { id: 'U1', display_name: 'Alice' })
  assert.deepEqual(call.batch.ops[1].item.metadata, { author_id: 'U1', author_display_name: 'Alice', created_at: '2026-01-01T00:00:00Z', attachments: [{ url: 'https://cdn.test/a.png', name: 'a.png', content_type: 'image/png' }] })
  assert.equal(call.batch.ops[2].item.metadata.roadie_session_id, 'pi-1')
  assert.ok(!JSON.stringify(call.batch).includes('m-footer'), 'footer skipped')

  const stored = readStore().sessions['sess-1']
  assert.deepEqual(stored.messages.map((message) => message.id), ['discord:m1', 'discord:m2', 'discord:m3'])
  assert.deepEqual(recorder.spool().sessions, { 'discord:T1': 'sess-1' })
  assert.equal(recorder.spool().queue.length, 0)
  // An empty queue does not start WP-CLI.
  assert.deepEqual(await recorder.flush(), { flushed: 0 })
  assert.equal(readCalls().length, 1)
  recorder.stop()
}

{
  // A restart: the spool remembers the session and the appended ids, so a
  // replayed messageId adds nothing; a new message reuses the same session.
  const { roadie, recorder } = start()
  roadie.emit('thread_created', { ...thread, title: 'again', createdAt: 'x' })
  roadie.emit('message_received', received('m1', 'hello'))
  roadie.emit('message_sent', sent('m2', 'hi there'))
  assert.equal(recorder.spool().queue.length, 0, 'replays queue nothing')
  roadie.emit('message_received', received('m4', 'one more'))
  roadie.emit('message_received', received('m4', 'one more'))
  assert.equal(recorder.spool().queue.length, 1, 'a duplicate in the queue is dropped too')
  await recorder.flush()
  const last = readCalls().at(-1)
  assert.deepEqual(last.batch.ops.map((op) => op.op), ['append'])
  assert.deepEqual(last.batch.sessions, { 'discord:T1': 'sess-1' })
  assert.deepEqual(readStore().sessions['sess-1'].messages.map((message) => message.id), ['discord:m1', 'discord:m2', 'discord:m3', 'discord:m4'])
  assert.equal(Object.keys(readStore().sessions).length, 1)

  // Edits and deletes are metadata markers keyed by item id.
  roadie.emit('message_edited', { ...thread, messageId: 'm1', text: 'hello!', editedAt: 'e1' })
  roadie.emit('message_deleted', { ...thread, messageId: 'm3', deletedAt: 'd1' })
  roadie.emit('message_deleted', { platform: 'discord', channelId: 'C1', threadId: 'never-seen', messageId: 'z', deletedAt: 'd' })
  await recorder.flush()
  const marked = readStore().sessions['sess-1'].metadata
  assert.deepEqual(marked.edited, { 'discord:m1': { edited_at: 'e1', text: 'hello!' } })
  assert.deepEqual(marked.deleted, { 'discord:m3': { deleted_at: 'd1' } })
  recorder.stop()
}

{
  // A fork: the child thread's session carries the parent's session id.
  const { roadie, recorder } = start()
  roadie.emit('thread_created', { ...thread, threadId: 'T2', parentThreadId: 'T1', title: 'Fork', createdAt: 'y' })
  roadie.emit('message_received', received('m5', 'in the fork', { threadId: 'T2' }))
  await recorder.flush()
  const last = readCalls().at(-1)
  assert.equal(last.batch.ops[0].parent_key, 'discord:T1')
  assert.equal(last.batch.ops[0].metadata.parent_thread_id, 'T1')
  assert.deepEqual(last.batch.sessions, { 'discord:T1': 'sess-1' }, 'the parent session id travels with the batch')
  assert.ok(last.php.includes("$input['parent_session_id']"))
  assert.equal(readStore().sessions['sess-2'].parent_session_id, 'sess-1')
  recorder.stop()
}

{
  // A failing wp keeps the spool (across a restart) and a later flush succeeds.
  const { roadie, recorder } = start()
  roadie.emit('thread_created', { ...thread, threadId: 'T3', title: 'Flaky', createdAt: 'z' })
  roadie.emit('message_received', received('m6', 'first', { threadId: 'T3' }))
  fs.writeFileSync(failFlag, '')
  await assert.rejects(recorder.flush(), /WordPress recorder flush failed: exit 255: PHP Fatal error: database went away/)
  assert.equal(recorder.failures(), 1)
  assert.equal(JSON.parse(fs.readFileSync(spoolPath, 'utf8')).queue.length, 2, 'spool kept')
  roadie.emit('message_sent', sent('m7', 'reply', { threadId: 'T3' }))
  recorder.stop()

  const restarted = start()
  assert.equal(restarted.recorder.spool().queue.length, 3, 'queue survives the restart')
  fs.rmSync(failFlag)
  assert.deepEqual(await restarted.recorder.flush(), { flushed: 3 })
  assert.equal(restarted.recorder.failures(), 0)
  assert.deepEqual(readStore().sessions['sess-3'].messages.map((message) => message.id), ['discord:m6', 'discord:m7'])
  assert.equal(restarted.recorder.spool().queue.length, 0)
  restarted.recorder.stop()
}

{
  // A batch that dies midway commits only what it reported done: the next
  // flush resumes after the last written op, with no duplicate.
  const midway = path.join(temp, 'midway.mjs')
  fs.writeFileSync(midway, `const args = process.argv.slice(2)
const php = args[args.indexOf('eval') + 1]
const batch = JSON.parse(Buffer.from(php.match(/base64_decode\\( '([^']+)'/)[1], 'base64'))
process.stdout.write('ROADIE-RECORDER ' + JSON.stringify({ i: 0, ok: true, key: batch.ops[0].key, session_id: 'sess-mid' }) + '\\n')
process.exit(1)
`)
  writeConfig({ transport: [process.execPath, midway] })
  const midSpool = path.join(temp, 'midway-spool.json')
  const { roadie, recorder } = start({ spoolPath: midSpool })
  roadie.emit('message_received', received('m8', 'partial', { threadId: 'T4' }))
  await assert.rejects(recorder.flush(), /flush failed/)
  assert.deepEqual(recorder.spool().sessions, { 'discord:T4': 'sess-mid' })
  assert.deepEqual(recorder.spool().queue.map((op) => op.op), ['append'])
  recorder.stop()
  writeConfig()
}

{
  // Timers: flushes run in the background, at the interval or at the
  // threshold, and a failure retries with backoff.
  const timedSpool = path.join(temp, 'timed-spool.json')
  const before = readCalls().length
  const { roadie, recorder } = start({ spoolPath: timedSpool, autoFlush: true, intervalMs: 80, threshold: 3 })
  roadie.emit('message_received', received('t1', 'a', { threadId: 'T5' }))
  await new Promise((resolve) => setTimeout(resolve, 20))
  assert.equal(readCalls().length, before, 'no flush before the interval')
  await new Promise((resolve) => setTimeout(resolve, 400))
  assert.equal(readCalls().length, before + 1, 'interval flush')
  roadie.emit('message_received', received('t2', 'b', { threadId: 'T5' }))
  roadie.emit('message_received', received('t3', 'c', { threadId: 'T5' }))
  roadie.emit('message_received', received('t4', 'd', { threadId: 'T5' }))
  await new Promise((resolve) => setTimeout(resolve, 40))
  assert.equal(readCalls().length, before + 2, 'threshold flush without waiting for the interval')
  assert.equal(readCalls().at(-1).batch.ops.length, 3)

  fs.writeFileSync(failFlag, '')
  roadie.emit('message_received', received('t5', 'e', { threadId: 'T5' }))
  await new Promise((resolve) => setTimeout(resolve, 300))
  assert.ok(recorder.failures() >= 1, 'the background flush failed')
  fs.rmSync(failFlag)
  for (let i = 0; i < 40 && recorder.failures(); i++) await new Promise((resolve) => setTimeout(resolve, 50))
  assert.equal(recorder.failures(), 0, 'a backoff retry succeeded')
  assert.equal(recorder.spool().queue.length, 0)
  recorder.stop()
}

{
  // The batch PHP itself, under PHP with stub abilities: one line per op, a
  // parent id resolved from the batch, a WP_Error stops the batch with exit 1.
  let php = null
  try { php = execFileSync('php', ['-v'], { encoding: 'utf8' }) && 'php' } catch {}
  if (php) {
    const stub = path.join(temp, 'stub.php')
    fs.writeFileSync(stub, `<?php
class WP_Error { function __construct(public $c, public $m) {} function get_error_code() { return $this->c; } function get_error_message() { return $this->m; } }
function is_wp_error($v) { return $v instanceof WP_Error; }
function wp_json_encode($v, $f = 0) { return json_encode($v, $f); }
function get_current_user_id() { return (int) getenv('USER_ID'); }
function get_current_blog_id() { return 7; }
function wp_get_ability($name) { return new class($name) { function __construct(public $name) {} function execute($in) {
  file_put_contents(getenv('LOG'), json_encode(array($this->name, $in)) . "\\n", FILE_APPEND);
  if (getenv('FAIL') === $this->name) { return new WP_Error('nope', 'refused'); }
  if ($this->name === 'agents/list-conversation-sessions') { return array('sessions' => array(array('session_id' => 'found-1', 'metadata' => array('roadie_session_key' => 'slack:OLD')))); }
  if ($this->name === 'agents/create-conversation-session') { return array('session' => array('session_id' => 'new-1')); }
  return array('session' => array('session_id' => $in['session_id']));
} }; }
eval(file_get_contents(getenv('SNIPPET')));
`)
    const ops = [
      { op: 'session', key: 'slack:T9', scope: 'slack:C9', parent_key: 'slack:P', metadata: { thread_id: 'T9' } },
      { op: 'append', key: 'slack:T9', item: { id: 'slack:1', role: 'user', content: 'hi' } },
      { op: 'session', key: 'slack:OLD', scope: 'slack:C9', metadata: {} },
      { op: 'mark', key: 'slack:T9', kind: 'edited', item_id: 'slack:1', marker: {} },
    ]
    const runBatch = (env) => {
      const log = path.join(temp, `php-${Math.random()}.log`)
      fs.writeFileSync(path.join(temp, 'snippet.php'), plugin.batchPhp({ sessions: { 'slack:P': 'parent-1' }, ops }))
      let stdout
      let status = 0
      try {
        stdout = execFileSync('php', [stub], { env: { ...process.env, SNIPPET: path.join(temp, 'snippet.php'), LOG: log, USER_ID: '3', ...env }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })
      } catch (error) { stdout = error.stdout; status = error.status }
      const abilityCalls = fs.existsSync(log) ? fs.readFileSync(log, 'utf8').trim().split('\n').map((line) => JSON.parse(line)) : []
      return { status, results: plugin.parseBatchResults(stdout), abilityCalls }
    }
    const ok = runBatch({})
    assert.equal(ok.status, 0)
    assert.deepEqual(ok.results.map((result) => [result.i, result.ok, result.session_id ?? result.id ?? result.skipped]), [[0, true, 'new-1'], [1, true, 'slack:1'], [2, true, 'found-1'], [3, true, 'no_store']])
    const create = ok.abilityCalls.find(([name]) => name === plugin.CREATE_ABILITY)[1]
    assert.deepEqual(create, { workspace_type: 'site', workspace_id: '7', context: 'chat', scope: 'slack:C9', metadata: { thread_id: 'T9' }, parent_session_id: 'parent-1' })
    assert.deepEqual(ok.abilityCalls.find(([name]) => name === plugin.APPEND_ABILITY)[1], { session_id: 'new-1', messages: [{ id: 'slack:1', role: 'user', content: 'hi' }] })
    const failed = runBatch({ FAIL: plugin.APPEND_ABILITY })
    assert.equal(failed.status, 1)
    assert.deepEqual(failed.results.map((result) => [result.i, result.ok]), [[0, true], [1, false]])
    const anonymous = runBatch({ USER_ID: '0' })
    assert.equal(anonymous.status, 1)
    assert.equal(anonymous.results[0].code, 'roadie_recorder_no_user')
    assert.equal(anonymous.abilityCalls.length, 0)
  } else {
    console.log('SKIP: php not available; batch PHP not executed')
  }
}

{
  // The configured owner rides along as --user unless the transport has one.
  writeConfig({ recorder: { user: 'agent' } })
  const { roadie, recorder } = start({ spoolPath: path.join(temp, 'user-spool.json'), env: {} })
  roadie.emit('message_received', received('u1', 'as agent', { threadId: 'T6' }))
  await recorder.flush()
  assert.ok(readCalls().at(-1).argv.includes('--user=agent'))
  recorder.stop()
  // The wordpress platform is its own store and is never recorded.
  roadie.emit('message_received', received('w1', 'x', { platform: 'wordpress' }))
  assert.equal(recorder.spool().queue.length, 0)
  writeConfig()
}

console.log('PASS: Roadie WordPress recorder')
