#!/usr/bin/env python3
"""Conformance check for the wp-coding-agents turn contract (wca-turn/1).

See docs/turn-contract.md. Python 3, standard library only.

Two modes:

  conformance.py store <dir> restore|save|list [conversation]
      The fake session store an implementation is started with for the check.
      Sessions are opaque files at <dir>/<conversation>.session.
        restore <conversation>  print the stored session; exit 3 when none is stored
        save <conversation>     store stdin atomically
        list                    print stored conversation IDs, one per line

  conformance.py --socket <path> --session-dir <dir> --store-dir <dir> [--timeout 60]
      Run the checks against a running implementation over HTTP/1.1 on its
      Unix socket. Prints "ok - <name>" or "not ok - <name>: <reason>" per check
      and exits non-zero when any check fails.
"""

import argparse
import http.client
import json
import os
import re
import secrets
import shutil
import socket
import sys
import tempfile
import threading

CONTRACT = "wca-turn/1"
CONVERSATION_ID = re.compile(r"^[A-Za-z0-9._:-]{1,191}$")
STEP_KINDS = ("tool", "thinking", "compaction", "retry")
TURN_STATUSES = ("ok", "error", "aborted", "timeout", "steered")
EXIT_NOT_STORED = 3


# --------------------------------------------------------------------------
# Fake session store
# --------------------------------------------------------------------------


def store_main(argv):
    if len(argv) < 2 or argv[1] not in ("restore", "save", "list"):
        sys.stderr.write("usage: conformance.py store <dir> restore|save|list [conversation]\n")
        return 2
    directory, action = argv[0], argv[1]

    if action == "list":
        if not os.path.isdir(directory):
            return 0
        for name in sorted(os.listdir(directory)):
            if name.endswith(".session") and not name.startswith("."):
                sys.stdout.write(name[: -len(".session")] + "\n")
        return 0

    if len(argv) != 3:
        sys.stderr.write("store %s needs a conversation ID\n" % action)
        return 2
    conversation = argv[2]
    if not CONVERSATION_ID.match(conversation):
        sys.stderr.write("invalid conversation ID: %r\n" % conversation)
        return 2
    path = os.path.join(directory, conversation + ".session")

    if action == "restore":
        try:
            with open(path, "rb") as handle:
                data = handle.read()
        except FileNotFoundError:
            sys.stderr.write("no stored session for %s\n" % conversation)
            return EXIT_NOT_STORED
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
        return 0

    # save
    os.makedirs(directory, exist_ok=True)
    data = sys.stdin.buffer.read()
    fd, tmp = tempfile.mkstemp(prefix="." + conversation + ".", suffix=".tmp", dir=directory)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise
    return 0


# --------------------------------------------------------------------------
# HTTP over a Unix socket
# --------------------------------------------------------------------------


class UnixHTTPConnection(http.client.HTTPConnection):
    """http.client connection whose transport is an AF_UNIX socket."""

    def __init__(self, path, timeout):
        super().__init__("localhost", timeout=timeout)
        self.unix_path = path

    def connect(self):
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(self.timeout)
        sock.connect(self.unix_path)
        self.sock = sock


class CheckFailed(Exception):
    pass


class Client:
    def __init__(self, socket_path, timeout):
        self.socket_path = socket_path
        self.timeout = timeout

    def _send(self, method, path, body=None):
        conn = UnixHTTPConnection(self.socket_path, self.timeout)
        headers = {}
        payload = None
        if body is not None:
            payload = body if isinstance(body, bytes) else json.dumps(body).encode("utf-8")
            headers["content-type"] = "application/json"
        conn.request(method, path, body=payload, headers=headers)
        return conn, conn.getresponse()

    def json(self, method, path, body=None):
        """Send a request and return (status, parsed JSON or None, raw bytes)."""
        conn, resp = self._send(method, path, body)
        try:
            raw = resp.read()
        finally:
            conn.close()
        try:
            parsed = json.loads(raw.decode("utf-8")) if raw else None
        except ValueError:
            parsed = None
        return resp.status, parsed, raw

    def turn(self, body, on_record=None):
        """POST /v1/turns and read the NDJSON stream line by line.

        Returns (status, content_type, records). on_record is called with each
        record as it arrives.
        """
        conn, resp = self._send("POST", "/v1/turns", body)
        records = []
        try:
            content_type = resp.getheader("content-type", "") or ""
            if resp.status != 200:
                resp.read()
                return resp.status, content_type, records
            while True:
                line = resp.readline()
                if not line:
                    break
                line = line.strip()
                if not line:
                    continue
                try:
                    record = json.loads(line.decode("utf-8"))
                except ValueError:
                    raise CheckFailed("stream line is not JSON: %r" % line[:200])
                records.append(record)
                if on_record is not None:
                    on_record(record)
        finally:
            conn.close()
        return resp.status, content_type, records


def validate_stream(records):
    """Check the stream shape and return its turn_result record."""
    if not records:
        raise CheckFailed("stream had no records")
    for index, record in enumerate(records[:-1]):
        if not isinstance(record, dict):
            raise CheckFailed("record %d is not an object" % index)
        kind = record.get("type")
        if kind == "say":
            if not isinstance(record.get("text"), str):
                raise CheckFailed("say record %d has no string text" % index)
        elif kind == "step":
            if record.get("kind") not in STEP_KINDS:
                raise CheckFailed("step record %d has kind %r" % (index, record.get("kind")))
            if not isinstance(record.get("label"), str):
                raise CheckFailed("step record %d has no string label" % index)
        else:
            raise CheckFailed("record %d before the last has type %r" % (index, kind))
    result = records[-1]
    if not isinstance(result, dict) or result.get("type") != "turn_result":
        raise CheckFailed("last record is not turn_result: %s" % json.dumps(result)[:200])
    status = result.get("status")
    if status not in TURN_STATUSES:
        raise CheckFailed("turn_result has status %r" % status)
    if not isinstance(result.get("reply"), str):
        raise CheckFailed("turn_result has no string reply")
    if status != "ok" and result["reply"] != "":
        raise CheckFailed("turn_result with status %s has a non-empty reply" % status)
    if status == "error" and not isinstance(result.get("error"), str):
        raise CheckFailed("turn_result with status error has no string error")
    return result


def describe(result):
    text = "status %r" % result.get("status")
    if result.get("error"):
        text += " (error: %s)" % str(result["error"])[:200]
    return text


def expect_ok(records):
    result = validate_stream(records)
    if result.get("status") != "ok":
        raise CheckFailed("turn ended with %s, expected ok" % describe(result))
    if not result.get("reply"):
        raise CheckFailed("turn ended ok with an empty reply")
    return result


def files_naming(directory, conversation):
    """Paths under directory whose file name contains the conversation ID."""
    found = []
    if not os.path.isdir(directory):
        return found
    for root, _dirs, names in os.walk(directory):
        for name in names:
            if conversation in name:
                found.append(os.path.join(root, name))
    return found


# --------------------------------------------------------------------------
# Checks
# --------------------------------------------------------------------------


class Runner:
    def __init__(self, args):
        self.client = Client(args.socket, args.timeout)
        self.timeout = args.timeout
        self.session_dir = args.session_dir
        self.store_dir = args.store_dir
        self.prefix = "wcact-" + secrets.token_hex(6)
        self.failures = 0
        self.basic_conversation = None

    def conversation(self, name):
        return "%s-%s" % (self.prefix, name)

    def run(self, name, func):
        try:
            func()
        except CheckFailed as error:
            self.failures += 1
            print("not ok - %s: %s" % (name, error))
        except Exception as error:  # transport errors, timeouts, bad JSON
            self.failures += 1
            print("not ok - %s: %s: %s" % (name, type(error).__name__, error))
        else:
            print("ok - %s" % name)
        sys.stdout.flush()

    # a
    def check_status(self):
        status, body, raw = self.client.json("GET", "/v1/status")
        if status != 200:
            raise CheckFailed("HTTP %d: %r" % (status, raw[:200]))
        if not isinstance(body, dict):
            raise CheckFailed("body is not a JSON object")
        if body.get("contract") != CONTRACT:
            raise CheckFailed("contract is %r, expected %r" % (body.get("contract"), CONTRACT))
        for key in ("implementation", "harness"):
            part = body.get(key)
            if not isinstance(part, dict):
                raise CheckFailed("%s is not an object" % key)
            for field in ("name", "version"):
                if not isinstance(part.get(field), str):
                    raise CheckFailed("%s.%s is not a string" % (key, field))
        if not isinstance(body.get("conversations"), list):
            raise CheckFailed("conversations is not a list")

    # b
    def check_basic_turn(self):
        conversation = self.conversation("basic")
        status, content_type, records = self.client.turn(
            {"conversation": conversation, "message": "Hello. Please reply with a short greeting."}
        )
        if status != 200:
            raise CheckFailed("HTTP %d" % status)
        if not content_type.startswith("application/x-ndjson"):
            raise CheckFailed("content-type is %r, expected application/x-ndjson" % content_type)
        expect_ok(records)
        self.basic_conversation = conversation

    # c
    def check_bad_request(self, body):
        def check():
            status, _body, raw = self.client.json("POST", "/v1/turns", body)
            if status != 400:
                raise CheckFailed("HTTP %d, expected 400: %r" % (status, raw[:200]))

        return check

    def start_slow_turn(self, conversation, message):
        """Run a turn in a thread; return (thread, first_record_event, outcome)."""
        first = threading.Event()
        outcome = {}

        def on_record(_record):
            first.set()

        def worker():
            try:
                outcome["response"] = self.client.turn(
                    {"conversation": conversation, "message": message}, on_record
                )
            except Exception as error:  # reported by the caller
                outcome["error"] = error
            finally:
                first.set()

        thread = threading.Thread(target=worker, daemon=True)
        thread.start()
        return thread, first, outcome

    def finish_slow_turn(self, thread, outcome):
        thread.join(self.timeout)
        if thread.is_alive():
            raise CheckFailed("the [slow] turn did not end within %ss" % self.timeout)
        if "error" in outcome:
            error = outcome["error"]
            if isinstance(error, CheckFailed):
                raise CheckFailed("[slow] turn: %s" % error)
            raise CheckFailed("[slow] turn: %s: %s" % (type(error).__name__, error))
        status, _content_type, records = outcome["response"]
        if status != 200:
            raise CheckFailed("[slow] turn: HTTP %d" % status)
        return records

    # d
    def check_steer(self, name="steer", steer_only=False):
        conversation = self.conversation(name)
        thread, first, outcome = self.start_slow_turn(
            conversation, "[slow] Count slowly from one to five."
        )
        first.wait(1.0)
        if "error" in outcome or "response" in outcome:
            self.finish_slow_turn(thread, outcome)
            raise CheckFailed("the [slow] turn ended before it could be steered")
        body = {"conversation": conversation, "message": "Then say done."}
        if steer_only:
            body["steer"] = True
        status, _content_type, records = self.client.turn(body)
        if status != 200:
            raise CheckFailed("steering turn: HTTP %d" % status)
        if len(records) != 1:
            raise CheckFailed("steering turn returned %d records, expected 1" % len(records))
        result = records[0]
        if not isinstance(result, dict) or result.get("type") != "turn_result":
            raise CheckFailed("steering turn record is not turn_result")
        if result.get("status") != "steered":
            raise CheckFailed("steering turn ended with %s, expected steered" % describe(result))
        if result.get("reply") != "":
            raise CheckFailed("steered turn_result has a non-empty reply")
        try:
            expect_ok(self.finish_slow_turn(thread, outcome))
        except CheckFailed as error:
            raise CheckFailed("steered turn: %s" % error)

    # d2
    def check_steer_only_idle(self):
        conversation = self.conversation("steer-idle")
        status, body, raw = self.client.json(
            "POST",
            "/v1/turns",
            {"conversation": conversation, "message": "Hello.", "steer": True},
        )
        if status != 409:
            raise CheckFailed("HTTP %d, expected 409: %r" % (status, raw[:200]))
        if not isinstance(body, dict) or body.get("error") != "no_running_turn":
            raise CheckFailed("409 body is %r, expected error no_running_turn" % body)
        # Let any (non-conforming) pending save land before looking.
        self.client.json("POST", "/v1/flush")
        leftovers = files_naming(self.session_dir, conversation) + files_naming(
            self.store_dir, conversation
        )
        if leftovers:
            raise CheckFailed("steer-only turn left files: %s" % ", ".join(sorted(leftovers)))

    def check_steer_only_running(self):
        self.check_steer("steer-only", steer_only=True)

    # e
    def check_abort(self):
        conversation = self.conversation("abort")
        thread, first, outcome = self.start_slow_turn(
            conversation, "[slow] Count slowly from one to fifty."
        )
        first.wait(1.0)
        if "error" in outcome or "response" in outcome:
            self.finish_slow_turn(thread, outcome)
            raise CheckFailed("the [slow] turn ended before it could be aborted")
        status, body, raw = self.client.json(
            "POST", "/v1/conversations/%s/abort" % conversation
        )
        if status != 200:
            raise CheckFailed("abort: HTTP %d: %r" % (status, raw[:200]))
        if not isinstance(body, dict) or body.get("aborted") is not True:
            raise CheckFailed("abort of a running turn returned %r, expected aborted true" % body)
        result = validate_stream(self.finish_slow_turn(thread, outcome))
        if result.get("status") != "aborted":
            raise CheckFailed("aborted turn ended with %s, expected aborted" % describe(result))

        idle = self.conversation("abort-idle")
        status, body, raw = self.client.json("POST", "/v1/conversations/%s/abort" % idle)
        if status != 200:
            raise CheckFailed("idle abort: HTTP %d: %r" % (status, raw[:200]))
        if not isinstance(body, dict) or body.get("aborted") is not False:
            raise CheckFailed("abort of an idle conversation returned %r, expected aborted false" % body)

    # f
    def check_ephemeral(self):
        conversation = self.conversation("ephemeral")
        status, _content_type, records = self.client.turn(
            {"conversation": conversation, "message": "Hello. Please reply briefly.", "persist": False}
        )
        if status != 200:
            raise CheckFailed("HTTP %d" % status)
        expect_ok(records)
        # Let any (non-conforming) pending save land before looking.
        self.client.json("POST", "/v1/flush")
        leftovers = files_naming(self.session_dir, conversation) + files_naming(
            self.store_dir, conversation
        )
        if leftovers:
            raise CheckFailed("ephemeral turn left files: %s" % ", ".join(sorted(leftovers)))

    # h
    def check_flush(self):
        if self.basic_conversation is None:
            raise CheckFailed("needs the simple turn check to pass first")
        status, body, raw = self.client.json("POST", "/v1/flush")
        if status != 200:
            raise CheckFailed("HTTP %d: %r" % (status, raw[:200]))
        if not isinstance(body, dict) or body.get("flushed") is not True:
            raise CheckFailed("flush returned %r, expected flushed true" % body)
        path = os.path.join(self.store_dir, self.basic_conversation + ".session")
        if not os.path.isfile(path):
            raise CheckFailed("no stored session at %s after flush" % path)
        if os.path.getsize(path) == 0:
            raise CheckFailed("stored session %s is empty" % path)

    # g
    def check_restore(self):
        if self.basic_conversation is None:
            raise CheckFailed("needs the simple turn check to pass first")
        source = os.path.join(self.store_dir, self.basic_conversation + ".session")
        if not os.path.isfile(source):
            self.client.json("POST", "/v1/flush")
        if not os.path.isfile(source):
            raise CheckFailed("no stored session at %s to restore from" % source)
        conversation = self.conversation("restored")
        target = os.path.join(self.store_dir, conversation + ".session")
        shutil.copyfile(source, target)
        status, _content_type, records = self.client.turn(
            {"conversation": conversation, "message": "What was my previous message?"}
        )
        if status != 200:
            raise CheckFailed("HTTP %d" % status)
        expect_ok(records)
        if not files_naming(self.session_dir, conversation):
            raise CheckFailed(
                "no local session file for %s in %s, so the session was not restored"
                % (conversation, self.session_dir)
            )

    def run_all(self):
        print("# conversation prefix %s" % self.prefix)
        self.run("status", self.check_status)
        self.run("simple turn ends ok with a reply", self.check_basic_turn)
        valid = self.conversation("invalid")
        self.run(
            "400 for a missing conversation",
            self.check_bad_request({"message": "hello"}),
        )
        self.run(
            "400 for an empty message",
            self.check_bad_request({"conversation": valid, "message": ""}),
        )
        self.run(
            "400 for a bad conversation ID",
            self.check_bad_request({"conversation": "a/b", "message": "hello"}),
        )
        self.run(
            "400 for an unknown field",
            self.check_bad_request({"conversation": valid, "message": "hello", "unknown_field": True}),
        )
        self.run("steer a running turn", self.check_steer)
        self.run("steer: true on an idle conversation is 409 no_running_turn", self.check_steer_only_idle)
        self.run("steer: true steers a running turn", self.check_steer_only_running)
        self.run("abort a running turn", self.check_abort)
        self.run("ephemeral turn leaves no file", self.check_ephemeral)
        self.run("save after a turn and flush", self.check_flush)
        self.run("restore from the store before a first turn", self.check_restore)
        return 1 if self.failures else 0


def main(argv):
    if argv and argv[0] == "store":
        return store_main(argv[1:])
    parser = argparse.ArgumentParser(
        prog="conformance.py",
        description="Check a running wca-turn/1 implementation against docs/turn-contract.md. "
        "Use 'conformance.py store <dir> restore|save|list [conversation]' as the "
        "implementation's session store.",
    )
    parser.add_argument("--socket", required=True, help="Unix socket the implementation serves")
    parser.add_argument("--session-dir", required=True, help="directory of the implementation's local session files")
    parser.add_argument("--store-dir", required=True, help="directory the fake session store writes to")
    parser.add_argument("--timeout", type=float, default=60, help="seconds to wait for any request (default 60)")
    args = parser.parse_args(argv)
    return Runner(args).run_all()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
