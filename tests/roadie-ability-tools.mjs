// `abilityTools` in wordpress-context.json: chosen abilities offered through
// Roadie's `agent_tools` filter (roadie#575) and run with Data Machine's
// `datamachine/run-chat-agent-ability` (data-machine#4598). Both sides are
// fakes written to those contracts. The PHP the adapter generates really runs,
// against a stub Abilities API.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'roadie-ability-tools-'))
const configPath = path.join(temp, 'wordpress-context.json')
const statePath = path.join(temp, 'state.json')
const callsPath = path.join(temp, 'calls.jsonl')
const wp = path.join(temp, 'wp.php')

fs.writeFileSync(wp, `<?php
class WP_Error { function __construct(public $c, public $m) {} function get_error_code() { return $this->c; } function get_error_message() { return $this->m; } }
function is_wp_error($v) { return $v instanceof WP_Error; }
function wp_json_encode($v, $f = 0) { return json_encode($v, $f); }
$state = json_decode(file_get_contents(${JSON.stringify(statePath)}), true);
class Ability {
  function __construct(public $name, public $def) {}
  function get_description() { return $this->def['description']; }
  function get_input_schema() { return $this->def['input_schema']; }
  function execute($in) {
    global $state;
    file_put_contents(${JSON.stringify(callsPath)}, json_encode(array('ability' => $this->name, 'input' => $in)) . "\\n", FILE_APPEND);
    $who = $state['links'][$in['platform'] . ':' . $in['actor_id']] ?? 0;
    $role = $state['roles'][$who] ?? null;
    if ('datamachine/resolve-chat-person' === $this->name) {
      return array('allowed' => null !== $role, 'user_id' => $who, 'role' => (string) $role, 'sections' => array(), 'reason' => '');
    }
    if (!in_array($role, array('admin', 'operator'), true)) return new WP_Error('chat_person_denied', 'No operator access.');
    if (!empty($state['crash'])) { fwrite(STDERR, 'PHP Fatal error: ' . json_encode($in)); exit(255); }
    return array_key_exists('result', $state) ? $state['result'] : array('success' => true, 'message' => 'Saved.');
  }
}
function wp_has_ability($n) { return isset($GLOBALS['state']['abilities'][$n]); }
function wp_get_ability($n) { return wp_has_ability($n) ? new Ability($n, $GLOBALS['state']['abilities'][$n]) : null; }
echo "PHP Deprecated:  noise in x.php on line 1\\n";
eval($argv[array_search('eval', $argv) + 1]);
`)

const bare = { description: '', input_schema: [] }
const memory = {
  description: 'Write to the current agent\'s memory.',
  input_schema: {
    type: 'object',
    properties: { file: { type: 'string', default: 'MEMORY.md' }, section: { type: 'string' }, content: { type: 'string' }, extra: { type: 'object', properties: [] } },
    required: ['file', 'section', 'content'],
  },
}
const abilities = {
  'datamachine/resolve-chat-person': bare,
  'datamachine/run-chat-agent-ability': bare,
  'datamachine/write-self-memory': memory,
  'site/no-input': { description: 'Takes nothing.', input_schema: [] },
}
const site = { links: { 'discord:ADMIN': 1, 'discord:OP': 2, 'discord:VIEW': 3 }, roles: { 1: 'admin', 2: 'operator', 3: 'viewer' }, abilities }
const setState = (update = {}) => fs.writeFileSync(statePath, JSON.stringify({ ...site, ...update }))
const calls = () => (fs.existsSync(callsPath) ? fs.readFileSync(callsPath, 'utf8').trim().split('\n').filter(Boolean).map((line) => JSON.parse(line)) : [])
const runs = () => calls().filter((call) => call.ability === 'datamachine/run-chat-agent-ability').map((call) => call.input)
const lookups = () => calls().filter((call) => call.ability === 'datamachine/resolve-chat-person').length
const clearCalls = () => fs.rmSync(callsPath, { force: true })

const remember = { name: 'remember', ability: 'datamachine/write-self-memory', input: { file: 'MEMORY.md' } }
// Each scenario gets its own site path, so nothing is shared through the cache.
let sites = 0
function setConfig(abilityTools, extra = {}) {
  const context = { sitePath: `/site${++sites}`, agentSlug: 'franklin', transport: ['php', wp], abilityTools }
  fs.writeFileSync(configPath, JSON.stringify({
    version: 1,
    defaultContext: 'main',
    contexts: { main: context, other: { ...context, agentSlug: 'other' }, plain: { ...context, abilityTools: undefined } },
    channelContexts: { PARENT: 'other', PLAIN: 'plain' },
    ...extra,
  }))
  return context.sitePath
}

process.env.WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG = configPath
const load = async (apiVersion = 2) => {
  const filters = {}
  const module = await import('../bridges/roadie/roadie-plugins/wordpress-context.mjs')
  module.register({ apiVersion, addFilter: (name, fn) => { filters[name] = fn } })
  return filters
}
const warnings = []
const realWarn = console.warn
const realNow = Date.now
console.warn = (...args) => warnings.push(args.join(' '))
const users = { ADMIN: 1, OP: 2, VIEW: 3 }
const speaker = (sitePath, id, extra = {}) => ({ sessionId: 's', channelId: 'C', directory: '/d', actor: { platform: 'discord', id }, personId: `wordpress:${sitePath}:${users[id]}`, ...extra })

try {
  setState()
  let at = setConfig([remember, { name: 'ping', ability: 'site/no-input' }])
  let filters = await load()
  const offer = (request) => filters.agent_tools([{ name: 'prior' }], request)
  const names = (tools) => tools.map((tool) => tool.name)

  // The definition is the site's own, minus the pinned field.
  let tools = await offer(speaker(at, 'OP'))
  assert.deepEqual(names(tools), ['prior', 'remember', 'ping'])
  const tool = tools[1]
  assert.equal(tool.description, memory.description)
  assert.deepEqual(tool.inputSchema, {
    type: 'object',
    properties: { section: { type: 'string' }, content: { type: 'string' }, extra: { type: 'object', properties: {} } },
    required: ['section', 'content'],
  })
  assert.equal(tool.sandboxSafe, true)
  assert.deepEqual(Object.keys(tool).sort(), ['description', 'execute', 'inputSchema', 'name', 'sandboxSafe'])
  assert.deepEqual(tools[2].inputSchema, { type: 'object', properties: {} })

  // The pin wins, and identity comes from the context, not the arguments.
  const text = await tool.execute({ file: 'SOUL.md', section: 'S', content: "it's ü", agent_slug: 'x', actor_id: 'ADMIN' }, speaker(at, 'OP'))
  assert.equal(text, '{"success":true,"message":"Saved."}')
  assert.deepEqual(runs(), [{
    agent_slug: 'franklin', platform: 'discord', actor_id: 'OP', ability: 'datamachine/write-self-memory',
    input: { file: 'MEMORY.md', section: 'S', content: "it's ü", agent_slug: 'x', actor_id: 'ADMIN' },
  }])
  // An ability without a schema is called without input.
  await tools[2].execute({}, speaker(at, 'OP'))
  assert.equal('input' in runs()[1], false)

  // Later turns read the cache; it expires.
  clearCalls()
  setState({ abilities: { ...abilities, 'datamachine/write-self-memory': { ...memory, description: 'Changed.' } } })
  assert.equal((await offer(speaker(at, 'OP')))[1].description, memory.description)
  assert.equal(lookups(), 0, 'a turn within the cache time does not call WP-CLI')
  Date.now = () => realNow() + 6 * 60 * 1000
  assert.equal((await offer(speaker(at, 'OP')))[1].description, 'Changed.')
  assert.equal(lookups(), 1)
  Date.now = realNow
  setState()

  // Who: operator and admin only, and only an authenticated, matching person.
  assert.deepEqual(names(await offer(speaker(at, 'ADMIN'))), ['prior', 'remember', 'ping'])
  assert.deepEqual(names(await offer(speaker(at, 'VIEW'))), ['prior'])
  assert.deepEqual(names(await offer(speaker(at, 'OP', { personId: undefined }))), ['prior'])
  assert.deepEqual(names(await offer(speaker(at, 'OP', { actor: undefined }))), ['prior'])
  assert.deepEqual(names(await offer(speaker(at, 'OP', { personId: `wordpress:${at}:1` }))), ['prior'])
  assert.deepEqual(names(await offer(speaker(at, 'OP', { personId: 'wordpress:/elsewhere:2' }))), ['prior'])
  clearCalls()
  assert.match(await tool.execute({}, speaker(at, 'OP', { personId: undefined })), /linked to the site/)
  assert.match(await tool.execute({}, undefined), /linked to the site/)
  assert.equal(runs().length, 0)

  // Context: a thread uses its parent channel's binding, then the default.
  const thread = speaker(at, 'OP', { channelId: 'THREAD', parentChannelId: 'PARENT' })
  await (await offer(thread))[1].execute({ section: 'S' }, thread)
  assert.equal(runs().at(-1).agent_slug, 'other')
  assert.deepEqual(names(await offer(speaker(at, 'OP', { channelId: 'THREAD', parentChannelId: 'PLAIN' }))), ['prior'], 'off by default')
  await tool.execute({ section: 'S' }, speaker(at, 'OP', { channelId: 'THREAD', parentChannelId: 'UNBOUND' }))
  assert.equal(runs().at(-1).agent_slug, 'franklin')
  assert.match(await tool.execute({}, speaker(at, 'OP', { channelId: 'PLAIN' })), /not configured/)

  // Refusals are readable; results of any type are text.
  const call = (args = { section: 'S', content: 'private-note' }, id = 'OP') => tool.execute(args, speaker(at, id))
  assert.equal(await call(undefined, 'VIEW'), 'The site refused this call: No operator access. (chat_person_denied)')
  setState({ result: { success: false, error: 'Durable facts are denied.', error_code: 'policy' } })
  assert.equal(await call(), 'The site refused this call: Durable facts are denied. (policy)')
  setState({ result: 'plain private-result' })
  assert.equal(await call(), 'plain private-result')
  setState({ result: null })
  assert.equal(await call(), 'null')
  clearCalls()
  assert.match(await call({ content: 'x'.repeat(100000) }), /too long/)
  assert.equal(runs().length, 0)
  assert.deepEqual(warnings, [], 'normal calls and refusals log nothing')
  setState({ crash: true })
  assert.match(await call(), /unknown whether the call took effect/)
  assert.deepEqual(warnings, ['wordpress-context: ability tool remember failed: exit 255'])
  setState()

  // Seats: an operator's rules and guidance name the tools; others' do not.
  const seat = (id) => filters.person(null, { actor: { platform: 'discord', id }, context: { channelId: 'C' } })
  assert.deepEqual((await seat('OP')).permissions.slice(-2), ['remember:allow', 'ping:allow'])
  assert((await seat('VIEW')).permissions.every((rule) => !rule.startsWith('remember')))
  assert.deepEqual((await seat('ADMIN')).permissions, [])
  const guidance = async (id) => (await filters.context_sections([], { event: 'turn', ...speaker(at, id) })).at(-1)?.content ?? ''
  assert.match(await guidance('OP'), /offers these tools to this speaker: `remember`, `ping`/)
  assert.doesNotMatch(await guidance('VIEW'), /remember/)
  assert.equal(await guidance('ADMIN'), '')
  // The person lookup refreshes the access the tool list relies on.
  setState({ roles: { 2: 'viewer' } })
  await seat('OP')
  assert.deepEqual(names(await offer(speaker(at, 'OP'))), ['prior'])
  setState()

  // Invalid entries are dropped and named; the valid one stays.
  const only = async (list, expected, pattern) => {
    warnings.length = 0
    at = setConfig(list)
    assert.deepEqual(names(await offer(speaker(at, 'OP'))), ['prior', ...expected], JSON.stringify(list))
    await offer(speaker(at, 'OP'))
    assert.equal(warnings.length, 1, `one warning: ${warnings.join(' | ')}`)
    assert.match(warnings[0], pattern)
  }
  await only([remember, { name: 'all', ability: 'datamachine/*' }], ['remember'], /one full ability name/)
  await only([remember, { ...remember, name: 'bash' }], ['remember'], /bash is reserved/)
  await only([remember, { ...remember, name: 'roadie_x' }], ['remember'], /reserved/)
  await only([remember, { ...remember, name: 'Bad-Name' }], ['remember'], /must match/)
  await only([remember, { ...remember, name: 'loose', input: 'MEMORY.md' }], ['remember'], /must be an object/)
  await only([remember, remember], ['remember'], /already used/)
  await only({ remember }, [], /must be a list/)
  // A misspelled pin must not leave the real field to the agent.
  await only([{ ...remember, input: { File: 'MEMORY.md' } }], [], /no input field named File/)

  // Missing support: that tool is absent, one warning, the rest works.
  await only([remember, { name: 'gone', ability: 'site/gone' }], ['remember'], /site\/gone is not registered/)
  const { 'datamachine/run-chat-agent-ability': _run, ...older } = abilities
  setState({ abilities: older })
  await only([remember, { name: 'ping', ability: 'site/no-input' }], [], /does not provide datamachine\/run-chat-agent-ability/)
  assert.equal((await seat('OP')).allowed, true)
  assert.doesNotMatch(await guidance('OP'), /remember/)
  setState()

  warnings.length = 0
  at = setConfig([remember])
  filters = await load(1)
  assert.equal(warnings.length, 1)
  assert.match(warnings[0], /needs a newer Roadie/)
  assert.deepEqual(names(await offer(speaker(at, 'OP'))), ['prior'])
  assert((await seat('OP')).permissions.every((rule) => !rule.startsWith('remember')))
  assert.doesNotMatch(await guidance('OP'), /remember/)
  assert.equal(warnings.length, 1, 'said once')

  console.log('PASS: ability tools: site-owned definition, pinned input, operator/admin only, trusted speaker and binding, thread parent, caching, seat rules and guidance, readable refusals, no input or result logged, missing support')
} finally {
  Date.now = realNow
  console.warn = realWarn
  fs.rmSync(temp, { recursive: true, force: true })
}
