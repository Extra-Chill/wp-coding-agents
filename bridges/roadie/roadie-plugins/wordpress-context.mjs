// WordPress decides who a chat actor is and what their seat may do; Roadie
// owns delivery. This plugin is a thin adapter over Data Machine's
// `datamachine/resolve-chat-person` ability (#711): the actor link lives on the
// WordPress user (`wp datamachine chat-identity link`), the role comes from the
// agent access grant, and memory comes from the registered memory store.
// wordpress-context.json only binds Roadie contexts to a site and agent.
// No display-name matching, owner fallback or global WP user mutation.
// Self-serve linking (#765, roadie#292): a person who signed in at the site
// links their own chat actor through `datamachine/link-chat-identity`; access is
// still decided only by the agent access grant.
import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  DEFAULT_LOOKUP_TIMEOUT_MS,
  abilityPhp,
  describeLookupFailure,
  lookupTimeoutMs,
  parseResolverStdout,
  runAbility as runSiteAbility,
  stripPhpDiagnostics,
} from './wordpress-ability.mjs'
import {
  AGENT_TOOLS_API_VERSION,
  abilityToolsFor,
  describeAbilityTools,
  runAbilityTool,
  ttlCache,
  warnOnce,
} from './wordpress-ability-tools.mjs'

// The WP-CLI helpers moved to wordpress-ability.mjs; re-exported for callers
// that import them from here.
export { abilityPhp, describeLookupFailure, lookupTimeoutMs, parseResolverStdout, stripPhpDiagnostics }

export const ABILITY = 'datamachine/resolve-chat-person'
export const LINK_ABILITY = 'datamachine/link-chat-identity'

let warnedPeople = false

function loadConfig(configPath) {
  const config = JSON.parse(fs.readFileSync(configPath, 'utf8'))
  if (config.version !== 1 || !config.contexts) throw new Error('Use version 1 with contexts in wordpress-context.json')
  if (config.people && !warnedPeople) {
    // Identity used to be mapped here. It now lives in Data Machine chat
    // identity links; a leftover `people` block grants nothing.
    warnedPeople = true
    console.warn('wordpress-context: `people` in wordpress-context.json is ignored; link chat actors with `wp datamachine chat-identity link` (#711)')
  }
  return config
}

export function resolveBinding(config, request) {
  // Hosts bind context IDs/project IDs, not a single channel-to-project pair.
  const key = request.contextId ?? request.projectId ?? config.defaultContext
  const binding = key ? config.contexts[key] : undefined
  if (!binding || typeof binding.sitePath !== 'string' || !path.isAbsolute(binding.sitePath) || typeof binding.agentSlug !== 'string' || !binding.agentSlug) return null
  const transport = binding.transport ?? ['wp']
  if (!Array.isArray(transport) || !transport.length || transport.some((arg) => typeof arg !== 'string' || !arg || arg.includes('\0'))) return null
  return { ...binding, transport }
}

// The binding for a turn's trusted conversation fields. In a thread the parent
// channel's binding applies.
function conversationBinding(config, request) {
  const channels = config.channelContexts ?? {}
  return resolveBinding(config, { ...request, contextId: request?.contextId ?? channels[request?.parentChannelId] ?? channels[request?.channelId] })
}

// Session rules for a team seat (Data Machine operator/viewer). In Roadie the
// `shell` capability only gates user-typed raw shell; the agent's own tools
// follow the host runtime config, which on a WordPress host includes the
// operator's credentials. A team member's agent therefore gets no shell, no
// file writes and no reads outside the session directory, and works through
// abilities instead. wp-config.php holds the database credentials.
//
// File access (#898, #906): the read tool and the read-only search tools
// grep, find and ls are scoped to wp-content (plugins, themes, mu-plugins),
// declared once below. The site root holds wp-config.php (database
// credentials) and .wp-coding-agents/*.env (the AI gateway key), so anything
// outside wp-content is denied, including a call with no path (Roadie
// evaluates it as the target `*`). The site-root AGENTS.md needs no rule: Pi
// injects it as a context file, not through the read tool. Rules are
// last-match-wins globs on the raw path, where `*` also spans `/`, so:
//   - only `wp-content`, `./wp-content` and absolute `/…/wp-content` forms are
//     allowed (absolute paths outside the session directory are still denied
//     by external_directory; Pi expands `~` and strips `@`, so those prefixes
//     match no allow rule);
//   - any `..` is denied, because Roadie matches the unnormalized path and
//     `wp-content/../wp-config.php` would otherwise match `wp-content/*`;
//   - inside wp-content, secret-looking paths are denied as defense in depth:
//     wp-config.php by name, `.env` files, `.git` metadata (remote URLs can
//     carry tokens) and Data Machine's file store
//     (uploads/datamachine-files: other people's memory, email attachments,
//     job packets; memory reaches the agent through the runtime instead).
// These denies match the path argument only: a recursive grep or find over a
// wp-content directory still descends into what lies below it.
export const TEAM_SEAT_FILE_TOOLS = Object.freeze(['read', 'grep', 'find', 'ls'])
export const TEAM_SEAT_ALLOWED_PATHS = Object.freeze(['wp-content', 'wp-content/*', './wp-content', './wp-content/*', '/*/wp-content', '/*/wp-content/*'])
export const TEAM_SEAT_DENIED_PATHS = Object.freeze([
  '*..*',
  '*wp-config.php',
  '*.env',
  '*/.env*',
  '*/.git',
  '*/.git/*',
  '*wp-content/uploads/datamachine-files',
  '*wp-content/uploads/datamachine-files/*',
])

// The scoped rule list for one file tool: deny all, allow wp-content, then
// deny the exceptions (last match wins).
export function scopedFileRules(tool) {
  return [
    `${tool}:deny`,
    ...TEAM_SEAT_ALLOWED_PATHS.map((pattern) => `${tool}:${pattern}:allow`),
    ...TEAM_SEAT_DENIED_PATHS.map((pattern) => `${tool}:${pattern}:deny`),
  ]
}

export const TEAM_SEAT_PERMISSIONS = Object.freeze([
  'bash:deny',
  'edit:deny',
  'external_directory:deny',
  ...TEAM_SEAT_FILE_TOOLS.flatMap(scopedFileRules),
])

const CAPABILITY_ORDER = ['sessions', 'shell', 'admin']

// Map the WordPress seat tier to Roadie's capabilities and session rules.
// An admin seat gets the full toolset (every Roadie capability, no rules); any
// other or unknown role is a team seat (fail closed to the restricted tier).
export function seatFor(role, capabilities = CAPABILITY_ORDER) {
  if (role === 'admin') return { capabilities: new Set(capabilities), permissions: [] }
  return { capabilities: new Set(capabilities.filter((value) => value === 'sessions')), permissions: [...TEAM_SEAT_PERMISSIONS] }
}

// Turn guidance for a team seat (#789). The shared instructions (AGENTS.md)
// route work through shell commands, which the seat's rules deny, so the
// speaker's turn says which tools do work: the person-scoped MCP servers named
// in the context, searched for an ability and then called by its name. The
// plugin cannot see whether the speaker has connected a server (Roadie keeps
// the tokens), so the not-connected case is stated as a conditional.
export const TEAM_SEAT_SECTION_ID = 'wordpress-team-seat-tools'

// Pi names an MCP tool `mcp__<scope>_<server>__<tool>`, folding anything
// outside [A-Za-z0-9_] to `_`.
const toolSegment = (name) => name.replace(/[^A-Za-z0-9_]/g, '_')

export function teamSeatGuidance(binding, toolNames = []) {
  const servers = mcpServersFor(binding)
  const lines = [
    '## Tools on this turn',
    '',
    "The current speaker holds a team seat. Follow this turn's tool guidance when shared instructions give shell, file-edit, or Roadie CLI steps. Use Roadie's chat tools to coordinate in chat. For code research, use the read-only `read`, `grep`, `find` and `ls` tools on permitted paths inside `wp-content` (plugins, themes, mu-plugins).",
    '',
  ]
  if (toolNames.length) lines.push(`The site also offers these tools to this speaker: ${toolNames.map((name) => `\`${name}\``).join(', ')}. Call them directly when a request matches their description.`, '')
  if (!servers.length) {
    lines.push('Answer from the conversation and the context provided. When a request needs the site itself, say so plainly and suggest asking a site admin.')
    return { id: TEAM_SEAT_SECTION_ID, content: lines.join('\n') }
  }
  const names = servers.map((server) => `\`${server.name}\``).join(', ')
  const patterns = servers.map((server) => `\`_${toolSegment(server.name)}__\``).join(', ')
  lines.push(
    `Work on the site through the speaker's own ${names} MCP tools (tool names contain ${patterns}). They run as the speaker's WordPress account, within that account's permissions:`,
    '',
    '1. Search the abilities first with the ability search tool, describing the task in a few words (for example "events calendar", "posts" or "wiki").',
    '2. Call the ability you picked by its exact name with the ability call tool, passing the input it describes.',
    '',
    'Use these tools for site content, events and calendar lookups, people and site data, and Intelligence knowledge and wiki retrieval (the `intelligence/*` abilities).',
    "To read a public web page: search abilities for 'web fetch', then pass the page URL to the matching ability.",
    'When the ability search tool is available, search abilities first, then explain any remaining limitations.',
    '',
    `If your tool list is missing all of the ${names} tools or a call requires an account connection, ask the speaker to run \`/connect\` in this chat and then send their request again.`,
  )
  return { id: TEAM_SEAT_SECTION_ID, content: lines.join('\n') }
}

// Per-person MCP servers for a context (Roadie person-MCP, roadie#152). Roadie
// registers each one with the speaker's own OAuth token (connected through
// Roadie's /connect) and scopes it to that speaker's turns. Entries mirror
// Roadie's own validation: names safe in tool ids, https (http on loopback).
const MCP_NAME = /^[a-z0-9][a-z0-9_-]{0,39}$/

// https, or http on loopback; never credentials in the URL.
export function safeUrl(value) {
  if (typeof value !== 'string') return null
  let url
  try { url = new URL(value) } catch { return null }
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
  if (url.username || url.password || !(url.protocol === 'https:' || (url.protocol === 'http:' && loopback))) return null
  return url
}

export function mcpServersFor(binding) {
  const servers = []
  for (const entry of Array.isArray(binding?.mcpServers) ? binding.mcpServers : []) {
    if (!entry || typeof entry.name !== 'string' || typeof entry.url !== 'string') continue
    const credential = entry.credential ?? entry.name
    if (!MCP_NAME.test(entry.name) || typeof credential !== 'string' || !MCP_NAME.test(credential)) continue
    if (!safeUrl(entry.url)) continue
    if (servers.some((server) => server.name === entry.name)) continue
    servers.push({ name: entry.name, url: entry.url, credential })
  }
  return servers
}

// Self-serve identity linking (#765). `selfLink.server` names one of the
// context's valid mcpServers; Roadie runs the OAuth device grant against that
// protected resource. `userinfoUrl` (default: the server's origin +
// /wp-json/wp/v2/users/me) tells which WordPress user the token belongs to.
// Anything invalid disables linking for the context rather than guessing.
export function selfLinkFor(binding) {
  const selfLink = binding?.selfLink
  if (!selfLink || typeof selfLink !== 'object' || typeof selfLink.server !== 'string') return null
  const server = mcpServersFor(binding).find((entry) => entry.name === selfLink.server)
  if (!server) return null
  const userinfo = selfLink.userinfoUrl === undefined ? new URL('/wp-json/wp/v2/users/me', new URL(server.url).origin) : safeUrl(selfLink.userinfoUrl)
  if (!userinfo) return null
  return { server, userinfoUrl: userinfo.href }
}

// Ask the site who the token belongs to. WordPress answers /wp/v2/users/me for
// the user its bearer authentication resolved. Every failure becomes a plain
// sentence for the person; the token never appears in one.
export async function fetchUserId(userinfoUrl, access, { timeoutMs = DEFAULT_LOOKUP_TIMEOUT_MS, fetchImpl = fetch } = {}) {
  if (!safeUrl(userinfoUrl)) throw new Error('Account linking is misconfigured on this site; ask an admin.')
  let response
  try {
    // No redirects: a bearer token is only ever sent to the configured URL.
    response = await fetchImpl(userinfoUrl, { headers: { authorization: `Bearer ${access}`, accept: 'application/json' }, redirect: 'error', signal: AbortSignal.timeout(timeoutMs) })
  } catch (error) {
    if (error?.name === 'TimeoutError' || error?.name === 'AbortError') throw new Error("The site didn't answer in time while checking your sign-in. Try again in a moment.")
    throw new Error("Couldn't reach the site to check your sign-in. Try again in a moment.")
  }
  if (response.status === 401 || response.status === 403) throw new Error("The site didn't accept that sign-in. Try linking again.")
  if (!response.ok) throw new Error(`The site couldn't confirm your sign-in (HTTP ${response.status}). Try again later.`)
  let body
  try { body = await response.json() } catch { body = null }
  const id = body?.id
  if (!Number.isSafeInteger(id) || id <= 0) throw new Error("The site's answer didn't name a WordPress account. Ask an admin.")
  return id
}

// the session directory and each of its ancestors. A section WordPress marks
// with a convention_path is skipped when the runtime will find that file on
// disk, so the model doesn't get the same text twice (#733). Without a copy on
// the path (a worktree outside the site, for example) it is still injected.
export function runtimeLoadsFile(directory, conventionPath) {
  if (typeof directory !== 'string' || !path.isAbsolute(directory)) return false
  if (typeof conventionPath !== 'string' || !conventionPath || path.isAbsolute(conventionPath)) return false
  for (let dir = path.resolve(directory); ; dir = path.dirname(dir)) {
    try {
      if (fs.statSync(path.join(dir, conventionPath)).isFile()) return true
    } catch {}
    if (path.dirname(dir) === dir) return false
  }
}

export function deliverableSections(sections, directory) {
  return sections
    .filter((section) => !section?.convention_path || !runtimeLoadsFile(directory, section.convention_path))
    .map(({ convention_path: _conventionPath, ...section }) => section)
}


// Ability sections are {name, layer, priority, content, convention_path?};
// Roadie sections are {id, title?, content}. Ids keep the shape the bridge has
// always used so pinned context stays stable across the switch.
export function roadieSections(sections) {
  if (!Array.isArray(sections)) throw new Error('WordPress context response has no sections')
  return sections.map((section) => {
    if (!section || typeof section.name !== 'string' || !section.name || typeof section.content !== 'string') throw new Error('WordPress context returned an invalid section')
    const layer = typeof section.layer === 'string' ? section.layer : ''
    const convention = typeof section.convention_path === 'string' && section.convention_path ? { convention_path: section.convention_path } : {}
    if (layer === 'runtime') return { id: section.name, content: section.content, ...convention }
    return { id: `wordpress-${layer}-${section.name}`, title: section.name, content: section.content, ...convention }
  })
}

// The ability runs inside WordPress through the configured transport
// (wordpress-ability.mjs abilityPhp): one public Abilities API call, no Data
// Machine class touched from here.
const runAbility = (binding, ability, input, options) => runSiteAbility(binding, ability, input, options, { label: 'WordPress context lookup failed', invalidJson: 'WordPress context returned invalid JSON' })

const resolvePerson = (binding, input, options) => runAbility(binding, ABILITY, input, options)

function actorInput(actor) {
  if (!actor || typeof actor.platform !== 'string' || !actor.platform || typeof actor.id !== 'string' || !actor.id) return null
  return { platform: actor.platform, actor_id: actor.id }
}

// Data Machine roles that may use ability tools; it enforces this again itself.
const mayUseAbilityTools = (role) => role === 'admin' || role === 'operator'

// The WordPress user id in a Roadie person id for this site, or 0. Roadie sets
// personId only for a platform-authenticated person.
function personUser(binding, personId) {
  const prefix = `wordpress:${binding.sitePath}:`
  const user = typeof personId === 'string' && personId.startsWith(prefix) ? Number(personId.slice(prefix.length)) : 0
  return Number.isSafeInteger(user) && user > 0 ? user : 0
}

function denied(actor, binding, reason) {
  // Quote individual fields to keep the warning on one line; never log the
  // full actor, binding or resolver response.
  const field = (value) => JSON.stringify(typeof value === 'string' && value ? value : '-')
  console.warn(`wordpress-context: person denied platform=${field(actor?.platform)} actor_id=${field(actor?.id)} agent_slug=${field(binding?.agentSlug)} reason=${field(reason)}`)
  return { allowed: false, capabilities: new Set(), permissions: [] }
}
const notLinked = (reason) => ({ linked: false, reason })

// roadie#292 `link_identity`: verify the token with the site, then link the
// actor to the user it names. The ability is admin-only and permits WP-CLI as
// the host operator (like resolve-chat-person), so the adapter supplies the
// verified user id itself: a person can only ever link the chat account they
// are using to the WordPress account they signed in as. An actor already
// linked to someone else is refused by Data Machine (chat_identity_conflict).
export async function linkIdentity(binding, link, { actor, token }) {
  const who = actorInput(actor)
  if (!who) return notLinked("Couldn't tell which chat account to link.")
  if (typeof token?.access !== 'string' || !token.access) return notLinked('The sign-in did not return a usable token. Try linking again.')
  let userId
  try {
    userId = await fetchUserId(link.userinfoUrl, token.access, { timeoutMs: lookupTimeoutMs(binding) })
  } catch (error) {
    return notLinked(error.message)
  }
  let result
  try {
    result = await runAbility(binding, LINK_ABILITY, { user_id: userId, ...who }, { errorsAsJson: true })
  } catch (error) {
    console.warn(`wordpress-context: identity link failed: ${error.message}`)
    return notLinked("Couldn't record the link on the site. Try again later or ask an admin.")
  }
  if (result.error) {
    if (result.error.code === 'chat_identity_conflict') return notLinked('This chat account is already linked to a different WordPress account. Ask an admin to unlink it first.')
    console.warn(`wordpress-context: identity link refused: ${result.error.code}`)
    return notLinked(`The site refused the link (${result.error.code}). Ask an admin.`)
  }
  if (result.success !== true || result.user_id !== userId) return notLinked('The site gave an unexpected answer while linking. Ask an admin.')
  return { linked: true }
}

export function register(roadie) {
  const configPath = process.env.WP_CODING_AGENTS_ROADIE_CONTEXT_CONFIG ?? fileURLToPath(new URL('../wordpress-context.json', import.meta.url))
  if (!fs.existsSync(configPath)) return
  // Roadie's `agent_tools` filter (#575) gives chosen abilities to the agent.
  // Without it, say so once and treat every context as having none.
  const toolsSupported = roadie.apiVersion >= AGENT_TOOLS_API_VERSION
  const configuredTools = (binding) => {
    const tools = abilityToolsFor(binding)
    if (!tools.length || toolsSupported) return tools
    warnOnce('`abilityTools` needs a newer Roadie with the agent_tools hook (roadie#575); no ability tools are offered')
    return []
  }
  const availableTools = async (binding) => (configuredTools(binding).length ? describeAbilityTools(binding) : [])
  // Who an actor is on an agent, kept briefly so listing tools does not wait on
  // WP-CLI each turn. It only decides what is offered: Data Machine resolves
  // the actor again on every call.
  const seats = ttlCache()
  const seatKey = (binding, who) => JSON.stringify([binding.sitePath, binding.transport, binding.agentSlug, who.platform, who.actor_id])
  const seatOf = (result) => (result.allowed === true ? { user: result.user_id, role: result.role } : { user: 0, role: '' })
  // Resolve fresh per callback. Roadie's own identity cache is opt-in TTL;
  // this provider does not retain users or context across conversations.
  roadie.addFilter('person', async (_person, { actor, context }) => {
    const config = loadConfig(configPath)
    const binding = resolveBinding(config, { contextId: config.channelContexts?.[context?.channelId] })
    const who = actorInput(actor)
    if (!binding) return denied(actor, binding, 'context_unconfigured')
    if (!who) return denied(actor, binding, 'no_actor')
    // Links are platform-scoped, so the server/guild never takes part.
    const result = await resolvePerson(binding, { agent_slug: binding.agentSlug, ...who, event: 'person' }, { withSections: false })
    const tools = configuredTools(binding)
    if (tools.length) seats.set(seatKey(binding, who), seatOf(result))
    if (result.allowed !== true) return denied(actor, binding, typeof result.reason === 'string' && result.reason ? result.reason : 'unknown')
    if (!Number.isSafeInteger(result.user_id) || result.user_id <= 0) return denied(actor, binding, 'invalid_user_id')
    const mcpServers = mcpServersFor(binding)
    const seat = seatFor(result.role)
    if (seat.permissions.length && mayUseAbilityTools(result.role)) seat.permissions.push(...tools.map((tool) => `${tool.name}:allow`))
    return { allowed: true, personId: `wordpress:${binding.sitePath}:${result.user_id}`, ...seat, ...(mcpServers.length ? { mcpServers } : {}) }
  })
  // roadie#292: offer self-serve linking only for contexts with `selfLink`.
  const selfLinkContext = (context) => {
    const config = loadConfig(configPath)
    const binding = resolveBinding(config, { contextId: config.channelContexts?.[context?.channelId] })
    const link = selfLinkFor(binding)
    return link ? { binding, link } : null
  }
  roadie.addFilter('identity_link_provider', async (provider, { actor, context }) => {
    const found = selfLinkContext(context)
    if (!found || !actorInput(actor)) return provider ?? null
    const { url, name, credential } = found.link.server
    return { url, name, credential }
  })
  roadie.addFilter('link_identity', async (result, { actor, context, token }) => {
    const found = selfLinkContext(context)
    if (!found) return result ?? notLinked("This site doesn't offer account linking here.")
    return linkIdentity(found.binding, found.link, { actor, token })
  })
  roadie.addFilter('context_sections', async (sections, request) => {
    const config = loadConfig(configPath)
    const binding = conversationBinding(config, request)
    if (!binding) return sections
    if (request.event === 'turn') {
      // Personal memory needs a platform-authenticated person (Roadie sets
      // personId only for those) whose actor still resolves to that user.
      const user = personUser(binding, request.personId)
      const who = actorInput(request.actor)
      if (!user || !who) return sections
      const result = await resolvePerson(binding, { agent_slug: binding.agentSlug, ...who, event: 'turn' })
      if (result.allowed !== true || result.user_id !== user) return sections
      const teamSeat = seatFor(result.role).permissions.length > 0
      const tools = teamSeat && mayUseAbilityTools(result.role) ? await availableTools(binding) : []
      const seat = teamSeat ? [teamSeatGuidance(binding, tools.map((tool) => tool.definition.name))] : []
      return [...sections, ...deliverableSections(roadieSections(result.sections), request.directory), ...seat]
    }
    // Shared context is pinned without a speaker: ask for agent-layer memory
    // only. Data Machine answers allowed:false, reason no_actor (#3615).
    const result = await resolvePerson(binding, { agent_slug: binding.agentSlug, platform: actorInput(request.actor)?.platform ?? '', actor_id: '', event: request.event })
    if (result.reason !== 'no_actor') throw new Error(`WordPress agent context unavailable (${result.reason || 'unexpected response'}); needs Data Machine with actorless resolve-chat-person (data-machine#3615)`)
    return [...sections, ...deliverableSections(roadieSections(result.sections), request.directory)]
  })
  roadie.addFilter('agent_tools', async (tools, request) => {
    const binding = conversationBinding(loadConfig(configPath), request)
    if (!binding || !configuredTools(binding).length) return tools
    const user = personUser(binding, request.personId)
    const who = actorInput(request.actor)
    if (!user || !who) return tools
    let seat
    try {
      seat = await seats.get(seatKey(binding, who), async () => seatOf(await resolvePerson(binding, { agent_slug: binding.agentSlug, ...who, event: 'person' }, { withSections: false })))
    } catch (error) {
      warnOnce(`ability tools are not offered while the speaker's access can't be checked: ${error.message}`)
      return tools
    }
    if (seat.user !== user || !mayUseAbilityTools(seat.role)) return tools
    const offered = await availableTools(binding)
    return [...tools, ...offered.map(({ definition, takesInput }) => ({
      ...definition,
      // It only makes the one configured call, so a sandboxed session may use it.
      sandboxSafe: true,
      // Site, agent, pinned input and speaker are taken from the config and the
      // turn's trusted context at call time, never from the arguments.
      async execute(args, context) {
        const current = conversationBinding(loadConfig(configPath), context)
        const configured = current && configuredTools(current).find((entry) => entry.name === definition.name)
        if (!configured) return 'This tool is not configured for this conversation.'
        const speaker = actorInput(context?.actor)
        if (!speaker || !personUser(current, context.personId)) return 'This tool needs a speaker whose chat account is linked to the site.'
        return runAbilityTool(current, configured, speaker, args, { takesInput })
      },
    }))]
  })
  // Name missing Roadie support at startup rather than on the first message.
  try { Object.values(loadConfig(configPath).contexts).forEach(configuredTools) } catch {}
}
