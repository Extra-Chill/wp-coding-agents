#!/usr/bin/env python3
"""Execute the environment-supplied external WordPress control transport.

Usage:
  wp-control <wp-cli args...>   Run one WP-CLI command (one WordPress boot).
  wp-control --batch            Run the WP-CLI commands read from stdin in one WordPress boot.

Batch mode reads one command per line, written as WP-CLI arguments without the
leading `wp` (for example `option get blogname`). Lines are split with shell-word
rules, so quoting works; blank lines and lines starting with `#` are skipped. For
each command it prints `== wp <command> (exit <code>)`, then the command's stdout,
then its stderr. A failing command is reported and the batch continues; the batch
exits 1 if any command failed, or with the transport's code if WordPress could not
boot.

Limits: the commands share one PHP process, so a command that relies on a
fresh process or reads its own stdin does not belong in a batch.
"""

import json
import os
import secrets
import shlex
import subprocess
import sys


def fail(message: str) -> None:
    print(f"wp-control: {message}", file=sys.stderr)
    raise SystemExit(2)


# Runs inside `wp eval`. The commands arrive as JSON on stdin so they never land in an argv.
BATCH_PROGRAM = r"""
$wp_control_batch = json_decode( stream_get_contents( STDIN ), true );
if ( ! is_array( $wp_control_batch ) || ! isset( $wp_control_batch['nonce'], $wp_control_batch['commands'] ) ) {
	fwrite( STDERR, "wp-control --batch: malformed batch input\n" );
	exit( 2 );
}
$wp_control_failed = 0;
foreach ( $wp_control_batch['commands'] as $wp_control_command ) {
	// runcommand() takes one string and splits it with WP-CLI's parser. WP-CLI 2.x strips a pair of
	// outer quotes and unescapes nothing; 3.x also unescapes the wrapping quote. Try a quote the
	// value does not contain (exact on both), then escaped quotes (exact on 3.x), and keep the first
	// string that parses back to the same arguments. A command neither carries is reported, not run
	// with different arguments.
	$wp_control_string = null;
	foreach ( array( 'absent', 'escaped' ) as $wp_control_style ) {
		$wp_control_parts = array();
		foreach ( $wp_control_command['argv'] as $wp_control_arg ) {
			$wp_control_prefix = preg_match( '/^(--[^\s=]+=)(.*)$/s', $wp_control_arg, $wp_control_match ) ? $wp_control_match[1] : '';
			$wp_control_value  = '' === $wp_control_prefix ? $wp_control_arg : $wp_control_match[2];
			if ( preg_match( '/^[^\s"\']+$/', $wp_control_value ) ) {
				$wp_control_parts[] = $wp_control_arg;
			} elseif ( 'absent' === $wp_control_style ) {
				$wp_control_quote   = false === strpos( $wp_control_value, '"' ) ? '"' : "'";
				$wp_control_parts[] = $wp_control_prefix . $wp_control_quote . $wp_control_value . $wp_control_quote;
			} else {
				$wp_control_parts[] = $wp_control_prefix . '"' . str_replace( '"', '\\"', $wp_control_value ) . '"';
			}
		}
		$wp_control_candidate = implode( ' ', $wp_control_parts );
		if ( WP_CLI\Utils\parse_str_to_argv( $wp_control_candidate ) === $wp_control_command['argv'] ) {
			$wp_control_string = $wp_control_candidate;
			break;
		}
	}
	if ( null === $wp_control_string ) {
		$wp_control_failed++;
		echo '== wp ' . $wp_control_command['line'] . " (exit 2)\n";
		echo "wp-control --batch: these arguments cannot pass through WP-CLI's command string intact; run this command with plain wp-control\n";
		continue;
	}
	$wp_control_result = WP_CLI::runcommand(
		$wp_control_string,
		array(
			'launch'     => false,
			'return'     => 'all',
			'exit_error' => false,
			'parse'      => false,
		)
	);
	$wp_control_code = (int) $wp_control_result->return_code;
	if ( 0 !== $wp_control_code ) {
		$wp_control_failed++;
	}
	echo '== wp ' . $wp_control_command['line'] . ' (exit ' . $wp_control_code . ")\n";
	if ( '' !== $wp_control_result->stdout ) {
		echo $wp_control_result->stdout . "\n";
	}
	if ( '' !== $wp_control_result->stderr ) {
		echo $wp_control_result->stderr . "\n";
	}
}
echo $wp_control_batch['nonce'] . ' failed=' . $wp_control_failed . "\n";
"""

BATCH_HELP = __doc__


def read_batch_commands() -> list:
    commands = []
    for number, raw in enumerate(sys.stdin.read().splitlines(), start=1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        try:
            argv = shlex.split(line)
        except ValueError as exc:
            fail(f"--batch line {number}: {exc}")
        if argv and argv[0] == "wp":
            fail(f"--batch line {number}: write commands without the leading `wp`")
        commands.append({"line": line, "argv": argv})
    return commands


def run_batch(command: list) -> int:
    commands = read_batch_commands()
    if not commands:
        return 0
    nonce = f"wp-control-batch-{secrets.token_hex(16)}"
    payload = json.dumps({"nonce": nonce, "commands": commands}).encode("utf-8")
    sentinel = f"{nonce} failed="
    try:
        process = subprocess.Popen(
            [*command, "eval", BATCH_PROGRAM], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=os.environ
        )
    except OSError as exc:
        fail(f"could not run the control transport: {exc}")
    try:
        process.stdin.write(payload)
        process.stdin.close()
    except BrokenPipeError:
        pass
    failed = None
    out = sys.stdout.buffer
    for raw in process.stdout:
        text = raw.decode("utf-8", "replace").rstrip("\r\n")
        position = text.find(sentinel)
        if position >= 0:
            # Output not captured per command may share the status line; keep it.
            if position:
                out.write(text[:position].encode("utf-8") + b"\n")
            try:
                failed = int(text[position + len(sentinel):])
            except ValueError:
                failed = 1
            continue
        out.write(raw)
        out.flush()
    out.flush()
    code = process.wait()
    if code != 0:
        return code
    if failed is None:
        print("wp-control: --batch did not complete inside WordPress", file=sys.stderr)
        return 1
    return 1 if failed else 0


batch = bool(sys.argv[1:]) and sys.argv[1] == "--batch"
if batch and sys.argv[2:] in (["--help"], ["-h"]):
    print(BATCH_HELP.strip())
    raise SystemExit(0)
if batch and sys.argv[2:]:
    fail("--batch takes no other arguments; write the commands on stdin, one per line")

try:
    transport = json.loads(os.environ.get("WP_CONTROL_TRANSPORT_JSON", ""))
except json.JSONDecodeError:
    fail("WP_CONTROL_TRANSPORT_JSON is not valid JSON")

if not isinstance(transport, list) or not transport or any(not isinstance(value, str) or not value for value in transport):
    fail("WP_CONTROL_TRANSPORT_JSON must be a non-empty argv array")

profile_path = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "wordpress.json")
try:
    with open(profile_path, encoding="utf-8") as stream:
        profile = json.load(stream)
except (OSError, json.JSONDecodeError):
    profile = {}

wordpress_path = os.environ.get("WORDPRESS_PATH", "") or profile.get("wordpress_path", "")
if not wordpress_path:
    fail("WORDPRESS_PATH is required")

wordpress_user = os.environ.get("WORDPRESS_USER", "") or profile.get("wordpress_user", "")
global_args = []
if wordpress_user:
    global_args.append(f"--user={wordpress_user}")
global_args.append(f"--path={wordpress_path}")
if batch:
    raise SystemExit(run_batch([*transport, *global_args]))
command = [*transport, *global_args, *sys.argv[1:]]
os.execvpe(command[0], command, os.environ)
