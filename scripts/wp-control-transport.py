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

# Plain calls are served by a warm WordPress worker when they can be (see WORKER_PROGRAM and the
# README); every other call, and every worker problem, runs the transport cold.

import fcntl
import hashlib
import json
import os
import secrets
import selectors
import shlex
import signal
import socket
import stat
import struct
import subprocess
import sys
import time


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

# Runs inside `wp eval` as a warm worker: WordPress boots once, then each request read from stdin
# (one JSON line: nonce and argv) runs in a forked child that owns the real stdout and stderr, so
# exit codes, fatals and shutdown hooks behave as in a cold `wp`. After the child, the worker writes
# `<nonce>-err <status>` to stderr, then `<nonce> <status>` to stdout (a transport that merges stderr
# into stdout carries both, in that order, on stdout): `exit=<code>`, `signal=<number>`, `stale` (code or
# autoloaded options changed since boot) or `ineligible` (the argv needs a cold boot). It exits after
# `stale` or `signal=`, and after an `exit=` whose command changed the fingerprint, so the daemon boots
# the replacement before the next call instead of running that call cold. It kills the running child and exits when stdin becomes readable mid-request
# (the daemon cancelled). A host that cannot fork, or an object cache that cannot drop its runtime
# copy, ends the program before the ready line, which the daemon reads as "no worker".
WORKER_PROGRAM = r"""
global $wpdb;
if ( ! function_exists( 'pcntl_fork' ) || ! function_exists( 'posix_kill' )
	|| ( wp_using_ext_object_cache() && ! ( function_exists( 'wp_cache_supports' ) && wp_cache_supports( 'flush_runtime' ) ) ) ) {
	exit( 0 );
}
$wp_control_fingerprint = static function () use ( $wpdb ) {
	clearstatcache();
	$parts = array();
	foreach ( get_included_files() as $file ) {
		$parts[] = $file . ':' . @filemtime( $file ) . ':' . @filesize( $file );
	}
	foreach ( array( WP_PLUGIN_DIR, WPMU_PLUGIN_DIR, get_theme_root() ) as $dir ) {
		$parts[] = $dir . ':' . @filemtime( $dir );
	}
	if ( ! $wpdb->db_connect( false ) ) {
		return null;
	}
	$wpdb->suppress_errors( true );
	$where = "autoload NOT IN ( 'no', 'off', 'auto-off' )";
	if ( defined( 'DB_ENGINE' ) && 'sqlite' === DB_ENGINE ) {
		// SQLite has no MD5() and a different GROUP_CONCAT, so hash the rows here.
		$rows    = $wpdb->get_results( "SELECT option_name, option_value FROM {$wpdb->options} WHERE $where ORDER BY option_name", ARRAY_N );
		$options = '' === $wpdb->last_error ? md5( serialize( $rows ) ) : null;
	} else {
		$wpdb->query( 'SET SESSION group_concat_max_len = 4294967295' );
		$options = $wpdb->get_var( "SELECT MD5( GROUP_CONCAT( option_name, '=', option_value ORDER BY option_name SEPARATOR '\n' ) ) FROM {$wpdb->options} WHERE $where" );
	}
	$wpdb->close();
	if ( ! $options ) {
		return null;
	}
	$parts[] = $options;
	return md5( implode( "\n", $parts ) );
};
$wp_control_baseline = $wp_control_fingerprint();
if ( null === $wp_control_baseline ) {
	exit( 0 );
}
fwrite( STDERR, "wp-control-worker ready stderr\n" );
fwrite( STDOUT, "wp-control-worker ready\n" );
while ( false !== ( $wp_control_line = fgets( STDIN ) ) ) {
	$wp_control_request = json_decode( $wp_control_line, true );
	$wp_control_argv    = $wp_control_request['argv'];
	list( $wp_control_args, $wp_control_assoc, $wp_control_runtime ) = WP_CLI::get_configurator()->parse_args( $wp_control_argv );
	if ( ! $wp_control_args || $wp_control_runtime || isset( $wp_control_assoc['help'] ) || 'help' === $wp_control_args[0]
		|| 0 === strpos( $wp_control_argv[0], '@' ) ) {
		$wp_control_status = 'ineligible';
	} elseif ( $wp_control_fingerprint() !== $wp_control_baseline ) {
		$wp_control_status = 'stale';
	} else {
		$wpdb->close();
		$wp_control_pair = stream_socket_pair( STREAM_PF_UNIX, STREAM_SOCK_STREAM, STREAM_IPPROTO_IP );
		$wp_control_pid  = pcntl_fork();
		if ( 0 === $wp_control_pid ) {
			// The child: fd 0 becomes /dev/null (the lowest free descriptor) so the command cannot
			// read the request pipe, then it runs the command the way WP-CLI's runner does.
			fclose( $wp_control_pair[0] );
			fclose( STDIN );
			$wp_control_stdin = fopen( '/dev/null', 'r' );
			$wpdb->db_connect();
			if ( wp_using_ext_object_cache() ) {
				wp_cache_flush_runtime();
			} else {
				wp_cache_flush();
			}
			$wp_control_found = WP_CLI::get_runner()->find_command_to_run( $wp_control_args );
			if ( is_array( $wp_control_found ) && $wp_control_found[0]->can_have_subcommands() ) {
				$wp_control_found[0]->show_usage();
				exit;
			}
			WP_CLI::get_runner()->run_command( $wp_control_args, $wp_control_assoc, array( 'back_compat_conversions' => true ) );
			exit;
		}
		$wp_control_status = 'stale';
		if ( $wp_control_pid > 0 ) {
			// The child's end of the pair closes when it exits; stdin turns readable only if the
			// daemon cancels. The timeout covers a child whose own children keep the pair open.
			fclose( $wp_control_pair[1] );
			$wp_control_status = null;
			while ( null === $wp_control_status ) {
				$wp_control_read  = array( STDIN, $wp_control_pair[0] );
				$wp_control_write = null;
				$wp_control_error = null;
				if ( false === @stream_select( $wp_control_read, $wp_control_write, $wp_control_error, 1 ) ) {
					$wp_control_read = array();
				}
				if ( in_array( STDIN, $wp_control_read, true ) ) {
					posix_kill( $wp_control_pid, SIGKILL );
					pcntl_waitpid( $wp_control_pid, $wp_control_wait );
					exit( 0 );
				}
				$wp_control_reaped = pcntl_waitpid( $wp_control_pid, $wp_control_wait, in_array( $wp_control_pair[0], $wp_control_read, true ) ? 0 : WNOHANG );
				if ( $wp_control_reaped === $wp_control_pid ) {
					$wp_control_status = pcntl_wifsignaled( $wp_control_wait ) ? 'signal=' . pcntl_wtermsig( $wp_control_wait ) : 'exit=' . pcntl_wexitstatus( $wp_control_wait );
				} elseif ( -1 === $wp_control_reaped ) {
					$wp_control_status = 'stale';
				}
			}
			fclose( $wp_control_pair[0] );
		}
	}
	fwrite( STDERR, $wp_control_request['nonce'] . '-err ' . $wp_control_status . "\n" );
	fwrite( STDOUT, $wp_control_request['nonce'] . ' ' . $wp_control_status . "\n" );
	if ( 'ineligible' !== $wp_control_status
		&& ( 0 !== strpos( $wp_control_status, 'exit=' ) || $wp_control_fingerprint() !== $wp_control_baseline ) ) {
		exit( 0 );
	}
}
"""
WORKER_READY = b"wp-control-worker ready\n"
WORKER_READY_STDERR = b"wp-control-worker ready stderr\n"
DAEMON_FLAG = "--worker-daemon"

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


def env_seconds(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


def socket_path(command: list) -> str:
    """One worker per transport, global args and working directory, in a directory only this user reads."""
    directory = os.environ.get("XDG_RUNTIME_DIR", "")
    if not directory:
        directory = os.path.join(os.path.expanduser("~"), ".cache", "wp-coding-agents", "wp-control")
        os.makedirs(directory, mode=0o700, exist_ok=True)
        os.chmod(directory, 0o700)
    key = hashlib.sha256(json.dumps([command, os.getcwd()]).encode("utf-8")).hexdigest()[:24]
    return os.path.join(directory, f"wp-control-{key}.sock")


def at_socket(sock: socket.socket, method: str, path: str) -> None:
    """Bind or connect, from the socket's directory when the path is too long for a socket address.

    The working directory is restored by path, which needs no read permission on it; the worker runs
    commands from it, so relative paths resolve as they do cold.
    """
    if len(os.fsencode(path)) < 100:
        getattr(sock, method)(path)
        return
    cwd = os.getcwd()
    try:
        os.chdir(os.path.dirname(path))
        getattr(sock, method)(os.path.basename(path))
    finally:
        os.chdir(cwd)


def stdin_is_dev_null() -> bool:
    try:
        stdin, null = os.fstat(0), os.stat(os.devnull)
    except OSError:
        return False
    return stat.S_ISCHR(stdin.st_mode) and stdin.st_rdev == null.st_rdev


def send_frame(conn: socket.socket, kind: bytes, data: bytes) -> None:
    conn.sendall(struct.pack(">cI", kind, len(data)) + data)


def call_worker(command: list, argv: list) -> None:
    """Serve the call from the warm worker and exit; return when the call should run cold.

    Only calls with stdin on /dev/null and no terminal on stdout or stderr qualify: anything else may
    read input, prompt, or format for a terminal, which the worker cannot reproduce.
    """
    if os.environ.get("WP_CONTROL_WORKER") == "0" or not argv or not stdin_is_dev_null() or os.isatty(1) or os.isatty(2):
        return
    try:
        path = socket_path(command)
    except OSError:
        return
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        at_socket(client, "connect", path)
    except OSError:
        client.close()
        start_daemon(path, command)
        return
    forwarded = False
    result = {"result": "cold"}
    with client:
        try:
            client.sendall(json.dumps({"argv": argv}).encode("utf-8") + b"\n")
            reader = client.makefile("rb")
            while True:
                header = reader.read(5)
                if len(header) < 5:
                    break
                kind, size = struct.unpack(">cI", header)
                data = reader.read(size)
                if len(data) < size:
                    break
                if kind == b"x":
                    result = json.loads(data)
                    break
                stream = sys.stdout.buffer if kind == b"o" else sys.stderr.buffer
                stream.write(data)
                stream.flush()
                forwarded = True
        except OSError:
            pass
    if result["result"] == "exit":
        raise SystemExit(result["code"])
    if result["result"] == "signal":
        signal.signal(result["signal"], signal.SIG_DFL)
        os.kill(os.getpid(), result["signal"])
        raise SystemExit(128 + result["signal"])
    if forwarded:
        fail("the warm worker stopped partway through this call; it was not rerun")


def start_daemon(path: str, command: list) -> None:
    try:
        subprocess.Popen(
            [sys.executable, os.path.realpath(__file__), DAEMON_FLAG, path, json.dumps(command)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except OSError:
        pass


class MarkedStream:
    """Passes a worker stream through until `<marker> <status>\\n`, dropping `<skip> <status>\\n` lines on the way.

    It holds back only a possible marker prefix. The marker is the last thing the worker writes for a
    request, so nothing follows it.
    """

    def __init__(self, marker: str, skip: str = ""):
        self.marker = marker.encode("ascii") + b" "
        self.markers = [self.marker] + ([skip.encode("ascii") + b" "] if skip else [])
        self.longest = max(len(m) for m in self.markers)
        self.pending = b""
        self.status = None

    def feed(self, data: bytes) -> bytes:
        self.pending += data
        out = b""
        while True:
            hits = [(self.pending.find(m), m) for m in self.markers]
            hits = [hit for hit in hits if hit[0] >= 0]
            if not hits:
                cut = max(0, len(self.pending) - self.longest + 1)
                out, self.pending = out + self.pending[:cut], self.pending[cut:]
                return out
            at, marker = min(hits)
            out, self.pending = out + self.pending[:at], self.pending[at:]
            end = self.pending.find(b"\n")
            if end < 0:
                return out
            if marker is self.marker:
                self.status = self.pending[len(marker):end].decode("ascii", "replace")
                self.pending = b""
                return out
            self.pending = self.pending[end + 1:]


class Worker:
    """One `wp eval WORKER_PROGRAM` process over the transport."""

    def __init__(self, command: list):
        self.process = subprocess.Popen(
            [*command, "eval", WORKER_PROGRAM], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE
        )
        self.started = time.monotonic()
        self.boot = {self.process.stdout.fileno(): b"", self.process.stderr.fileno(): b""}
        self.ready = False
        self.merged = False

    def boot_state(self):
        """True once the ready lines arrived and nothing else, False on any other output or exit, None while booting.

        The stderr ready line arrives on stdout, ahead of the stdout one, when the transport merges stderr
        into stdout; requests then expect both end markers on stdout.
        """
        out, err = self.boot[self.process.stdout.fileno()], self.boot[self.process.stderr.fileno()]
        separate, merged = (out, err) == (WORKER_READY, WORKER_READY_STDERR), (out, err) == (WORKER_READY_STDERR + WORKER_READY, b"")
        if separate or merged:
            self.ready, self.merged = True, merged
            return True
        if not WORKER_READY_STDERR.startswith(err) or not (WORKER_READY.startswith(out) or (WORKER_READY_STDERR + WORKER_READY).startswith(out)):
            return False
        return None

    def retire(self) -> None:
        try:
            self.process.stdin.close()
        except OSError:
            pass
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        self.process.stdout.close()
        self.process.stderr.close()


class ClientGone(Exception):
    pass


class Daemon:
    """Serves one request at a time from the warm worker; a connection that arrives meanwhile is closed, so it runs cold."""

    def __init__(self, server: socket.socket, command: list):
        self.server = server
        self.command = command
        self.max_age = env_seconds("WP_CONTROL_WORKER_MAX_AGE", 600)
        self.idle = env_seconds("WP_CONTROL_WORKER_IDLE", 600)
        self.worker = Worker(command)
        self.broken_at = None

    def run(self) -> None:
        last = time.monotonic()
        while True:
            now = time.monotonic()
            if now - last >= self.idle or (self.broken_at is not None and now - self.broken_at >= self.max_age):
                return
            # Between requests a ready worker writes nothing; it closes its output when it exits after a
            # command that changed the site, and the replacement then boots before the next call.
            watched = self.worker.process.stdout if self.worker.ready and self.broken_at is None else None
            with selectors.DefaultSelector() as selector:
                selector.register(self.server, selectors.EVENT_READ)
                if watched:
                    selector.register(watched, selectors.EVENT_READ)
                events = [key.fileobj for key, _ in selector.select(self.idle - (now - last))]
            if watched in events:
                os.read(watched.fileno(), 65536)
                self.replace()
            if self.server in events:
                conn, _ = self.server.accept()
                with conn:
                    self.serve(conn)
                last = time.monotonic()

    def replace(self) -> None:
        self.worker.retire()
        self.worker = Worker(self.command)

    def serve(self, conn: socket.socket) -> None:
        conn.settimeout(5)
        try:
            request = b""
            while not request.endswith(b"\n"):
                chunk = conn.recv(65536)
                if not chunk:
                    return
                request += chunk
            argv = json.loads(request)["argv"]
        except (OSError, ValueError, KeyError):
            return
        conn.settimeout(None)
        try:
            result = self.handle(conn, argv)
            send_frame(conn, b"x", json.dumps(result).encode("utf-8"))
        except ClientGone:
            self.replace()
        except OSError:
            pass

    def watch(self, selector: selectors.BaseSelector, conn: socket.socket, timeout=None) -> list:
        """Select, turning away other clients and raising ClientGone when this client disconnects."""
        events = []
        for key, _ in selector.select(timeout):
            if key.fileobj is self.server:
                self.server.accept()[0].close()
            elif key.fileobj is conn:
                if not conn.recv(1):
                    raise ClientGone()
            else:
                events.append(key.fileobj)
        return events

    def handle(self, conn: socket.socket, argv: list) -> dict:
        cold = {"result": "cold"}
        if self.broken_at is not None:
            return cold
        worker = self.worker
        # A worker that exits before its ready line is read below as broken, not restarted.
        if (worker.ready and worker.process.poll() is not None) or time.monotonic() - worker.started >= self.max_age:
            self.replace()
            return cold
        with selectors.DefaultSelector() as selector:
            selector.register(self.server, selectors.EVENT_READ)
            selector.register(conn, selectors.EVENT_READ)
            for fd in worker.boot:
                if not (worker.merged and fd == worker.process.stderr.fileno()):
                    selector.register(fd, selectors.EVENT_READ)
            # A call that arrives while the worker boots waits for it (a cold call would boot too).
            # Any output besides the ready line means a boot a cold call would print, so no worker.
            deadline = time.monotonic() + 30
            while not worker.ready:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    return cold
                try:
                    events = self.watch(selector, conn, remaining)
                except ClientGone:
                    return cold
                for fd in events:
                    data = os.read(fd, 65536)
                    if not data and fd == worker.process.stderr.fileno():
                        # A transport that merges stderr into stdout may close its stderr.
                        selector.unregister(fd)
                        continue
                    worker.boot[fd] += data if data else b"\0"
                if worker.boot_state() is False:
                    worker.retire()
                    self.broken_at = time.monotonic()
                    return cold

            nonce = f"wp-control-worker-{secrets.token_hex(16)}"
            try:
                worker.process.stdin.write(json.dumps({"nonce": nonce, "argv": argv}).encode("utf-8") + b"\n")
                worker.process.stdin.flush()
            except OSError:
                self.replace()
                return cold
            if worker.merged:
                if worker.process.stderr.fileno() in selector.get_map():
                    selector.unregister(worker.process.stderr.fileno())
                streams = {worker.process.stdout.fileno(): (MarkedStream(nonce, nonce + "-err"), b"o")}
            else:
                streams = {worker.process.stdout.fileno(): (MarkedStream(nonce), b"o"), worker.process.stderr.fileno(): (MarkedStream(nonce + "-err"), b"e")}
            while any(stream.status is None for stream, _ in streams.values()):
                for fd in self.watch(selector, conn):
                    stream, kind = streams[fd]
                    data = os.read(fd, 65536)
                    if not data:
                        self.replace()
                        return cold
                    out = stream.feed(data)
                    if out:
                        try:
                            send_frame(conn, kind, out)
                        except OSError:
                            raise ClientGone()
                    if stream.status is not None:
                        selector.unregister(fd)
        status = streams[worker.process.stdout.fileno()][0].status
        if status.startswith("exit="):
            return {"result": "exit", "code": int(status[5:])}
        if status == "ineligible":
            return cold
        self.replace()
        if status.startswith("signal="):
            return {"result": "signal", "signal": int(status[7:])}
        return cold


def run_daemon(path: str, command: list) -> None:
    lock = open(path + ".lock", "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    umask = os.umask(0o177)
    at_socket(server, "bind", path)
    os.umask(umask)
    server.listen(8)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    daemon = Daemon(server, command)
    try:
        daemon.run()
    finally:
        os.unlink(path)
        server.close()
        if daemon.broken_at is None:
            daemon.worker.retire()


if sys.argv[1:2] == [DAEMON_FLAG]:
    run_daemon(sys.argv[2], json.loads(sys.argv[3]))
    raise SystemExit(0)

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
call_worker([*transport, *global_args], sys.argv[1:])
command = [*transport, *global_args, *sys.argv[1:]]
os.execvpe(command[0], command, os.environ)
