// Shared WP-CLI plumbing for the WordPress Roadie plugins
// (wordpress-context.mjs, wordpress-ability-tools.mjs and
// wordpress-platform.mjs).
// Every call runs `<transport> --path=<sitePath> eval '<php>' --allow-root`
// through the context binding, so remote control transports work unchanged.
// This module registers nothing; it is copied with the plugins but is not
// listed in ROADIE_PLUGINS.
import { execFile } from 'node:child_process'

export const DEFAULT_LOOKUP_TIMEOUT_MS = 12000

// wp-cli shares stdout with PHP's error reporter, so the host's PHP build can
// emit diagnostics before the resolver's JSON. This mirrors the capture
// contract lib/common.sh wp_cli_strip_php_diagnostics() established for
// scalar shell captures (#494, #563): drop recognized leading diagnostic
// lines, then require the remainder to be the whole payload. Unrecognized
// output still fails loudly rather than being searched for something JSON-ish.
const PHP_DIAGNOSTIC = /^(?:PHP )?(?:Deprecated|Warning|Notice|Fatal error|Parse error):\s/

export function stripPhpDiagnostics(stdout) {
  const lines = String(stdout ?? '').split('\n')
  while (lines.length && !lines[0].trim()) lines.shift()
  while (lines.length && PHP_DIAGNOSTIC.test(lines[0].trimStart())) {
    lines.shift()
    while (lines.length && !lines[0].trim()) lines.shift()
  }
  return lines.join('\n').trim()
}

export function parseResolverStdout(stdout) {
  const text = stripPhpDiagnostics(stdout)
  if (!text) throw new Error('WordPress context returned no output')
  let value
  try {
    value = JSON.parse(text)
  } catch (cause) {
    throw new Error('WordPress context returned invalid JSON', { cause })
  }
  if (!value || typeof value !== 'object') {
    throw new Error('WordPress context returned invalid JSON')
  }
  return value
}

// Local sites (for example a desktop WordPress app's WP-CLI) can boot slower
// than a server; a context may raise the bound with `lookupTimeoutMs`.
export function lookupTimeoutMs(binding) {
  const value = Number(binding?.lookupTimeoutMs)
  return Number.isFinite(value) && value >= 1000 && value <= 120000 ? Math.floor(value) : DEFAULT_LOOKUP_TIMEOUT_MS
}

// Roadie logs this message when a call fails. Name the actual failure
// (missing binary, timeout, exit status, PHP error) so an operator can fix it,
// without echoing stdout, which can carry memory content.
export function describeLookupFailure(error, stderr, timeout) {
  if (error?.code === 'ENOENT') return `command not found (${error.path ?? 'transport'}); check the context transport and the service PATH`
  if (error?.killed || error?.signal === 'SIGTERM') return `timed out after ${timeout}ms; raise lookupTimeoutMs on the context if the site is slow to boot`
  const detail = String(stderr ?? '').replace(/\s+/g, ' ').trim().slice(-300)
  const status = typeof error?.code === 'number' ? `exit ${error.code}` : (error?.signal ? `signal ${error.signal}` : 'failed')
  return detail ? `${status}: ${detail}` : status
}

// The ability runs inside WordPress through the configured transport. There is
// no generic ability CLI on every host, so this evaluates one public Abilities
// API call: no Data Machine class is touched from here. `withSections: false`
// drops memory from the output when only the admission decision is needed.
// `errorsAsJson` prints a WP_Error as {"error":{"code","message"}} (exit 0) so
// the caller can tell an expected refusal from a transport failure.
// `envelope` prints any other result as {"result": …}, so a scalar result, or
// one with its own `error` field, stays distinguishable.
export const ABILITY_NAME = /^[a-z0-9-]+\/[a-z0-9-]+$/

export function abilityPhp(ability, input, { withSections = true, errorsAsJson = false, envelope = false } = {}) {
  if (!ABILITY_NAME.test(ability)) throw new Error(`Invalid ability name: ${ability}`)
  const encoded = Buffer.from(JSON.stringify(input)).toString('base64')
  return [
    `$ability = function_exists( 'wp_get_ability' ) ? wp_get_ability( '${ability}' ) : null;`,
    `if ( ! $ability ) { fwrite( STDERR, 'The ${ability} ability is not registered.' . PHP_EOL ); exit( 1 ); }`,
    `$result = $ability->execute( json_decode( base64_decode( '${encoded}', true ), true ) );`,
    errorsAsJson
      ? `if ( is_wp_error( $result ) ) { echo wp_json_encode( array( 'error' => array( 'code' => $result->get_error_code(), 'message' => $result->get_error_message() ) ) ); return; }`
      : `if ( is_wp_error( $result ) ) { fwrite( STDERR, $result->get_error_code() . ': ' . $result->get_error_message() . PHP_EOL ); exit( 1 ); }`,
    ...(withSections ? [] : [`if ( is_array( $result ) ) { $result['sections'] = array(); }`]),
    `echo wp_json_encode( ${envelope ? "array( 'result' => $result )" : '$result'}, JSON_UNESCAPED_SLASHES | JSON_UNESCAPED_UNICODE );`,
  ].join(' ')
}

/**
 * Run `wp eval <php>` for a binding. Resolves with the raw stdout; rejects
 * with `<label>: <cause>` and attaches the partial stdout (`error.stdout`) so
 * a caller that streams progress can still read what completed.
 */
export function runWpEval(binding, php, { label = 'WordPress call failed', extraArgs = [], timeoutMs, maxBuffer = 1024 * 1024 } = {}) {
  const [command, ...prefix] = binding.transport
  const timeout = timeoutMs ?? lookupTimeoutMs(binding)
  return new Promise((resolve, reject) => {
    execFile(command, [...prefix, ...extraArgs, `--path=${binding.sitePath}`, 'eval', php, '--allow-root'], { timeout, maxBuffer }, (error, stdout, stderr) => {
      if (error) {
        const failure = new Error(`${label}: ${describeLookupFailure(error, stderr, timeout)}`, { cause: error })
        failure.stdout = String(stdout ?? '')
        reject(failure)
        return
      }
      resolve(String(stdout ?? ''))
    })
  })
}

/** One ability call through the binding's transport, parsed as JSON. */
export async function runAbility(binding, ability, input, options = {}, { label = 'WordPress call failed', invalidJson = 'WordPress call returned invalid JSON' } = {}) {
  const stdout = await runWpEval(binding, abilityPhp(ability, input, options), { label })
  try { return parseResolverStdout(stdout) } catch (cause) { throw new Error(cause instanceof Error ? cause.message : invalidJson, { cause }) }
}
