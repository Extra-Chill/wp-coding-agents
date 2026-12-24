// Offers host-chosen WordPress abilities as agent tools (`abilityTools` in
// wordpress-context.json) through Roadie's `agent_tools` filter (roadie#575).
// The description and input schema come from the registered ability; the call
// goes through Data Machine's `datamachine/run-chat-agent-ability`
// (data-machine#4598), which resolves the chat actor again and enforces access.
// Nothing about any particular ability belongs here. Used by
// wordpress-context.mjs; it registers nothing itself.
import { ABILITY_NAME, abilityPhp, parseResolverStdout, runWpEval } from './wordpress-ability.mjs'

export const RUN_ABILITY = 'datamachine/run-chat-agent-ability'
// `agent_tools` arrived after plugin API version 1.
export const AGENT_TOOLS_API_VERSION = 2
export const CACHE_TTL_MS = 5 * 60 * 1000
// A failed lookup is retried sooner, but not on every turn.
export const FAILURE_TTL_MS = 30 * 1000
// Roadie gives a tool call 60 s; stop first so the agent gets our message.
const CALL_TIMEOUT_MS = 55000
// The input travels in one process argument, which Linux caps at 128 KiB.
const MAX_INPUT_BYTES = 80000
const MAX_RESULT_CHARS = 64 * 1024

const TOOL_NAME = /^[a-z][a-z0-9_]{0,39}$/
// A team seat gets `<name>:allow`, so a name must never be one that Roadie's
// permission rules already use for something else.
const RESERVED_NAMES = new Set(['bash', 'read', 'write', 'edit', 'grep', 'find', 'ls', 'glob', 'list', 'patch', 'external_directory', 'webfetch', 'websearch', 'task', 'question', 'skill', 'doom_loop'])

const isObject = (value) => value !== null && typeof value === 'object' && !Array.isArray(value)

const warned = new Set()
export function warnOnce(message) {
  if (warned.has(message)) return
  warned.add(message)
  console.warn(`wordpress-context: ${message}`)
}

/** The valid `abilityTools` entries of a binding. An invalid one is dropped, never loosened. */
export function abilityToolsFor(binding) {
  const configured = binding?.abilityTools
  if (configured === undefined) return []
  if (!Array.isArray(configured)) {
    warnOnce('`abilityTools` must be a list; no ability tools are offered')
    return []
  }
  const tools = []
  configured.forEach((entry, index) => {
    const skip = (reason) => warnOnce(`abilityTools[${index}] for agent ${binding.agentSlug} is skipped: ${reason}`)
    if (!isObject(entry)) return skip('it is not an object')
    if (typeof entry.name !== 'string' || !TOOL_NAME.test(entry.name)) return skip('`name` must match ^[a-z][a-z0-9_]{0,39}$')
    if (entry.name.startsWith('roadie_') || entry.name.startsWith('mcp__') || RESERVED_NAMES.has(entry.name)) return skip(`the name ${entry.name} is reserved`)
    if (typeof entry.ability !== 'string' || !ABILITY_NAME.test(entry.ability)) return skip('`ability` must be one full ability name')
    if (entry.input !== undefined && !isObject(entry.input)) return skip('`input` must be an object')
    if (tools.some((tool) => tool.name === entry.name)) return skip(`the name ${entry.name} is already used`)
    tools.push({ name: entry.name, ability: entry.ability, input: entry.input ?? {} })
  })
  return tools
}

// PHP encodes an empty array as [], but these schema keywords hold objects.
function normalizeSchema(value) {
  if (Array.isArray(value)) return value.map(normalizeSchema)
  if (!isObject(value)) return value
  return Object.fromEntries(Object.entries(value).map(([key, child]) => [
    key,
    ['properties', 'patternProperties', 'definitions', '$defs'].includes(key) && Array.isArray(child) && !child.length ? {} : normalizeSchema(child),
  ]))
}

function withoutKeys(schema, pinned) {
  const out = { ...schema }
  if (isObject(out.properties)) out.properties = Object.fromEntries(Object.entries(out.properties).filter(([key]) => !pinned.includes(key)))
  if (Array.isArray(out.required)) {
    out.required = out.required.filter((key) => !pinned.includes(key))
    if (!out.required.length) delete out.required
  }
  for (const keyword of ['allOf', 'anyOf', 'oneOf']) {
    if (Array.isArray(out[keyword])) out[keyword] = out[keyword].map((part) => (isObject(part) ? withoutKeys(part, pinned) : part))
  }
  return out
}

/**
 * The schema the agent sees: the ability's own, minus the pinned fields.
 * Throws when a pin names a field the ability does not define: a misspelled
 * pin would silently leave the real field to the agent.
 */
export function pinnedSchema(inputSchema, pinnedInput) {
  const raw = Array.isArray(inputSchema) && !inputSchema.length ? {} : (inputSchema ?? {})
  if (!isObject(raw)) throw new Error('its input schema is not an object')
  const schema = normalizeSchema(raw)
  const types = [schema.type ?? 'object'].flat()
  if (!types.includes('object')) throw new Error('its input is not an object')
  const pinned = Object.keys(pinnedInput)
  const unknown = pinned.filter((key) => !Object.hasOwn(schema.properties ?? {}, key))
  if (unknown.length) throw new Error(`it has no input field named ${unknown.join(', ')} to pin`)
  const visible = withoutKeys(schema, pinned)
  return { ...visible, type: 'object', properties: visible.properties ?? {} }
}

/** Promise cache with expiry; concurrent callers share one lookup. */
export function ttlCache() {
  const entries = new Map()
  const set = (key, value, ttl = CACHE_TTL_MS) => {
    const now = Date.now()
    for (const [other, entry] of entries) if (entry.expires <= now) entries.delete(other)
    entries.set(key, { value: Promise.resolve(value), expires: now + ttl })
  }
  return {
    set,
    get(key, load) {
      const entry = entries.get(key)
      if (entry && entry.expires > Date.now()) return entry.value
      const value = load()
      const pending = { value, expires: Infinity }
      entries.set(key, pending)
      value.then(
        () => { pending.expires = Date.now() + CACHE_TTL_MS },
        () => { pending.expires = Date.now() + FAILURE_TTL_MS },
      )
      return value
    },
  }
}

export function describePhp(abilities) {
  for (const ability of abilities) if (!ABILITY_NAME.test(ability)) throw new Error(`Invalid ability name: ${ability}`)
  const names = abilities.map((ability) => `'${ability}'`).join(', ')
  return [
    // wp_get_ability() raises a notice for an unknown name; ask first.
    `$get = function ( $name ) { if ( ! function_exists( 'wp_get_ability' ) || ( function_exists( 'wp_has_ability' ) && ! wp_has_ability( $name ) ) ) { return null; } return wp_get_ability( $name ); };`,
    `$out = array( 'run' => (bool) $get( '${RUN_ABILITY}' ), 'abilities' => array() );`,
    `foreach ( array( ${names} ) as $name ) { $ability = $get( $name ); $out['abilities'][ $name ] = $ability ? array( 'description' => $ability->get_description(), 'input_schema' => $ability->get_input_schema() ) : null; }`,
    `echo wp_json_encode( $out, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE );`,
  ].join(' ')
}

const descriptions = ttlCache()

/**
 * The binding's configured tools that the site can run, as
 * { definition: { name, description, inputSchema }, takesInput }. Everything
 * missing is absent and warned about once; this never rejects.
 */
export async function describeAbilityTools(binding) {
  const tools = abilityToolsFor(binding)
  if (!tools.length) return []
  const names = [...new Set(tools.map((tool) => tool.ability))].sort()
  const listed = tools.map((tool) => tool.name).join(', ')
  let site
  try {
    site = await descriptions.get(JSON.stringify([binding.sitePath, binding.transport, names]), async () => (
      parseResolverStdout(await runWpEval(binding, describePhp(names), { label: 'lookup failed' }))
    ))
  } catch (error) {
    warnOnce(`ability tools (${listed}) are not offered until the site answers: ${error.message}`)
    return []
  }
  if (site.run !== true) {
    warnOnce(`ability tools (${listed}) are not offered: ${binding.sitePath} does not provide ${RUN_ABILITY}; update Data Machine`)
    return []
  }
  return tools.flatMap((tool) => {
    const ability = site.abilities?.[tool.ability]
    if (!ability) {
      warnOnce(`ability tool ${tool.name} is not offered: ${tool.ability} is not registered on ${binding.sitePath}`)
      return []
    }
    try {
      return [{
        definition: { name: tool.name, description: String(ability.description ?? ''), inputSchema: pinnedSchema(ability.input_schema, tool.input) },
        // WordPress refuses any input, even an empty one, for an ability without a schema.
        takesInput: Object.keys(ability.input_schema ?? {}).length > 0,
      }]
    } catch (error) {
      warnOnce(`ability tool ${tool.name} is not offered: ${tool.ability}: ${error.message}`)
      return []
    }
  })
}

const refused = (message, code) => {
  const text = [typeof message === 'string' && message, typeof code === 'string' && code && `(${code})`].filter(Boolean).join(' ')
  return `The site refused this call: ${text || 'no reason given'}`
}

/**
 * Run one configured tool for the authenticated actor and return the text the
 * agent sees. Pinned fields override whatever the agent sent. Only the kind of
 * a failure is logged: stderr can echo the input, stdout carries the result.
 */
export async function runAbilityTool(binding, tool, who, args, { takesInput = true } = {}) {
  const input = { ...(isObject(args) ? args : {}), ...tool.input }
  const request = { agent_slug: binding.agentSlug, ...who, ability: tool.ability, ...(takesInput ? { input } : {}) }
  if (Buffer.byteLength(JSON.stringify(request)) > MAX_INPUT_BYTES) return 'This input is too long for one call. Nothing was sent; shorten it and try again.'
  let answer
  try {
    const stdout = await runWpEval(binding, abilityPhp(RUN_ABILITY, request, { errorsAsJson: true, envelope: true }), { timeoutMs: CALL_TIMEOUT_MS })
    answer = parseResolverStdout(stdout)
  } catch (error) {
    const cause = error?.cause
    if (cause?.code === 'ENOENT') {
      console.warn(`wordpress-context: ability tool ${tool.name} could not run: transport command not found`)
      return "The site can't be reached from this host, so nothing was done. Ask an admin to check the site connection."
    }
    const timedOut = cause?.killed === true
    console.warn(`wordpress-context: ability tool ${tool.name} failed: ${timedOut ? `timed out after ${CALL_TIMEOUT_MS}ms` : typeof cause?.code === 'number' ? `exit ${cause.code}` : 'no usable answer'}`)
    return `The site ${timedOut ? "didn't answer in time" : "didn't give a usable answer"}, so it is unknown whether the call took effect. Check before trying again.`
  }
  if (answer.error) return refused(answer.error.message, answer.error.code)
  const { result } = answer
  // Many abilities report a refusal as a result instead of a WP_Error.
  if (isObject(result) && result.success === false) return refused(result.error ?? result.message, result.error_code)
  const text = typeof result === 'string' ? result : JSON.stringify(result ?? null)
  return text.length > MAX_RESULT_CHARS ? `${text.slice(0, MAX_RESULT_CHARS)}\n[truncated]` : text
}
