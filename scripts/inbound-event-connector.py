#!/usr/bin/env python3
"""External runtime worker for durable inbound-event delivery."""
import hashlib
import hmac
import ipaddress
import json
import os
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

STOP = False
REQUIRED = {"source", "external_id", "type", "conversation_id", "runtime_id", "message", "attributes"}
ATTRIBUTE_KEYS = {"team_id", "channel_id", "actor_id", "message_ts", "thread_ts"}
TIMESTAMP = re.compile(r"^\d{1,20}\.\d{1,6}$")
RUNTIME_ID = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,190}$")
CONTROL_TIMEOUT = 15
# A busy runtime can take many seconds to accept a turn. Giving up early marks it
# offline and delivers the turn twice. Stays well under the 300-second lease.
DELIVERY_TIMEOUT = 60
POLL_WAIT = 25

def stop(signum, frame):
    global STOP
    STOP = True

def control(argv, timeout=CONTROL_TIMEOUT):
    try:
        return subprocess.run([os.path.join(os.path.dirname(__file__), "wp-control"), "coding-agents", "inbound", *argv], text=True, capture_output=True, timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        return None

def has_lease(value):
    return isinstance(value, dict) and type(value.get("id")) is int and value["id"] > 0 and isinstance(value.get("lease_token"), str) and bool(value["lease_token"])

def claim_error(value, runtime_id):
    # attempts is informational; older queue versions omit it.
    if not has_lease(value) or set(value) - {"attempts"} != {"id", "lease_token", "event"}:
        return "invalid claim envelope"
    event = value["event"]
    if not isinstance(event, dict) or set(event) - {"attachments", "context", "conversation_history", "conversation_history_omitted", "judge"} != REQUIRED or not all(isinstance(event[key], str) and len(event[key]) <= 65535 for key in REQUIRED - {"attributes"}):
        return "invalid event fields"
    attachments = event.get("attachments", [])
    if not isinstance(attachments, list) or len(attachments) > 8 or not all(isinstance(entry, dict) and entry for entry in attachments):
        return "invalid event attachments"
    chat_turn = event["source"] == "agents-chat" and event["type"] == "chat_message"
    if not all(event[key] for key in REQUIRED - {"attributes", "message"}) or (not event["message"].strip() and not (chat_turn and attachments)):
        return "invalid event fields"
    if "context" in event and (not chat_turn or not isinstance(event["context"], str)):
        return "invalid context field"
    if "conversation_history" in event:
        history = event["conversation_history"]
        authors = {"agent_slug", "author_id", "author_display_name"}
        if (not chat_turn or not isinstance(history, list)
                or not all(isinstance(entry, dict) and {"role", "content"} <= set(entry) <= authors | {"role", "content", "attachment_names"}
                           and entry["role"] in ("user", "assistant") and isinstance(entry["content"], str)
                           and all(isinstance(entry[key], str) for key in authors & set(entry))
                           and isinstance(entry.get("attachment_names", []), list)
                           and all(isinstance(name, str) for name in entry.get("attachment_names", [])) for entry in history)):
            return "invalid conversation history"
    if "conversation_history_omitted" in event:
        omitted = event["conversation_history_omitted"]
        if not chat_turn or type(omitted) is not int or omitted <= 0:
            return "invalid conversation history omission count"
    if "judge" in event:
        judge = event["judge"]
        if event["source"] != "agents-chat" or event["type"] != "chat_message" or not isinstance(judge, dict) or set(judge) != {"criteria"} or not isinstance(judge["criteria"], str):
            return "invalid judge field"
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,63}", event["source"]) or len(event["external_id"]) > 191:
        return "invalid event identifiers"
    if event["runtime_id"] != runtime_id:
        return "event runtime does not match connector runtime"
    attributes = event["attributes"]
    # The same limit as WpCodingAgents_Inbound_Events::MAX_ATTRIBUTES on the site.
    if not isinstance(attributes, dict) or len(attributes) > 16 or not all(isinstance(k, str) and re.fullmatch(r"[a-z][a-z0-9_]{0,63}", k) and isinstance(v, str) and v and len(v) <= 191 for k, v in attributes.items()):
        return "invalid event attributes"
    # A chat turn holds a person's whole message, so the site allows it more (MAX_CHAT_ENVELOPE_BYTES).
    limit = 524288 if event["source"] == "agents-chat" and event["type"] == "chat_message" else 8192
    if len(json.dumps(event, separators=(",", ":")).encode()) > limit:
        return "event exceeds size limit"
    return None

class DeliveryError(Exception):
    """A delivery failure with a log-safe reason."""

def local_delivery_config(surface, enabled_var, endpoint_var, default_endpoint, secret_name_var):
    if os.environ.get(enabled_var) != "1":
        raise DeliveryError(surface + " local delivery is not explicitly enabled")
    endpoint = os.environ.get(endpoint_var, default_endpoint)
    parsed = urllib.parse.urlparse(endpoint)
    try:
        loopback = parsed.hostname is not None and ipaddress.ip_address(parsed.hostname).is_loopback and parsed.port is not None
    except ValueError:
        loopback = False
    if parsed.scheme not in {"http", "https"} or not loopback or parsed.username or parsed.password or parsed.fragment:
        raise DeliveryError(surface + " endpoint must be an http(s) loopback URL")
    secret_name = os.environ.get(secret_name_var, "")
    if not re.fullmatch(r"[A-Z_][A-Z0-9_]*", secret_name or "") or not os.environ.get(secret_name):
        raise DeliveryError(surface + " signing secret environment variable is not configured")
    return endpoint, os.environ[secret_name]

def slack_config():
    return local_delivery_config("Slack", "WP_CODING_AGENTS_INBOUND_SLACK_ENABLED", "WP_CODING_AGENTS_INBOUND_SLACK_ENDPOINT", "http://127.0.0.1:3710/slack/events", "WP_CODING_AGENTS_INBOUND_SLACK_SIGNING_SECRET_ENV")

def post_signed(endpoint, secret, body, timestamp_header, signature_header):
    timestamp = str(int(time.time()))
    signature = "v0=" + hmac.new(secret.encode(), b"v0:" + timestamp.encode() + b":" + body, hashlib.sha256).hexdigest()
    request = urllib.request.Request(endpoint, body, {"Content-Type": "application/json", timestamp_header: timestamp, signature_header: signature}, method="POST")
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, request, fp, code, msg, headers, url):
            return None
    with urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect()).open(request, timeout=DELIVERY_TIMEOUT) as response:
        if not 200 <= response.status < 300:
            raise DeliveryError(f"local delivery returned HTTP {response.status}")

def deliver_slack(claim):
    event = claim["event"]
    attributes = event["attributes"]
    if event["source"] != "slack" or event.get("attachments") or set(attributes) != ATTRIBUTE_KEYS or not all(attributes.get(key) for key in ATTRIBUTE_KEYS) or not TIMESTAMP.fullmatch(attributes["message_ts"]) or not TIMESTAMP.fullmatch(attributes["thread_ts"]):
        raise DeliveryError("unsupported or malformed Slack event")
    endpoint, secret = slack_config()
    if event["type"] not in {"message", "app_mention"}:
        raise DeliveryError("unsupported Slack event type")
    body = json.dumps({"type": "event_callback", "team_id": attributes["team_id"], "event_id": event["external_id"], "event": {"type": event["type"], "user": attributes["actor_id"], "channel": attributes["channel_id"], "ts": attributes["message_ts"], "thread_ts": attributes["thread_ts"], "text": event["message"]}}, separators=(",", ":")).encode()
    post_signed(endpoint, secret, body, "X-Slack-Request-Timestamp", "X-Slack-Signature")

WORDPRESS_EVENT_TYPES = {"chat_message", "chat_input", "chat_cancel", "chat_wait"}

def deliver_wordpress(claim):
    # Runtime-backed agents/chat events (#770/#771): the whole normalized event
    # (attachments included) goes to the Roadie wordpress-platform plugin's
    # loopback ingress with the same HMAC scheme Slack delivery uses.
    event = claim["event"]
    attributes = event["attributes"]
    if event["source"] != "agents-chat" or event["type"] not in WORDPRESS_EVENT_TYPES or not attributes.get("run_id") or (event["type"] != "chat_wait" and not attributes.get("actor_user_id")):
        raise DeliveryError("unsupported or malformed WordPress chat event")
    endpoint, secret = local_delivery_config("WordPress", "WP_CODING_AGENTS_INBOUND_WORDPRESS_ENABLED", "WP_CODING_AGENTS_INBOUND_WORDPRESS_ENDPOINT", "http://127.0.0.1:3712/wordpress/events", "WP_CODING_AGENTS_INBOUND_WORDPRESS_SIGNING_SECRET_ENV")
    post_signed(endpoint, secret, json.dumps({"event": event}, separators=(",", ":")).encode(), "X-WpCodingAgents-Request-Timestamp", "X-WpCodingAgents-Signature")

def deliver(claim):
    deliveries = {"slack": deliver_slack, "agents-chat": deliver_wordpress}
    handler = deliveries.get(claim["event"]["source"])
    if handler is None:
        raise DeliveryError("no local delivery for event source")
    handler(claim)

def retry(claim, delay, reason):
    print(f"Retrying inbound claim {claim['id']} in {delay}s: {reason}", file=sys.stderr)
    result = control(["retry", str(claim["id"]), "--lease-token=" + claim["lease_token"], "--delay=" + str(delay)])
    if result is None or result.returncode:
        print(f"Could not requeue inbound claim {claim['id']}; waiting for lease expiry", file=sys.stderr)

def main():
    once = "--once" in sys.argv[1:]
    runtime_id = os.environ.get("WP_CODING_AGENTS_RUNTIME_ID", "")
    if not RUNTIME_ID.fullmatch(runtime_id):
        return 1
    delay = 1
    while not STOP:
        wait = 0 if once else POLL_WAIT
        result = control(["poll", "--format=json", "--runtime-id=" + runtime_id, "--wait=" + str(wait)], CONTROL_TIMEOUT + wait)
        try:
            poll = json.loads(result.stdout) if result is not None else None
        except json.JSONDecodeError:
            poll = None
        if result is None or result.returncode or not isinstance(poll, dict) or set(poll) - {"status", "claim"} or poll.get("status") not in {"empty", "claimed"}:
            print("Inbound poll rejected: wp-control failed or returned an invalid poll response", file=sys.stderr)
            if once: return 1
            time.sleep(delay)
            delay = min(delay * 2, 30)
            continue
        if poll["status"] == "empty":
            if once: return 0
            time.sleep(1)
            delay = 1
            continue
        claim = poll.get("claim")
        reason = claim_error(claim, runtime_id)
        if reason is not None:
            if has_lease(claim):
                retry(claim, delay, "claim rejected: " + reason)
            else:
                print(f"Inbound claim rejected: {reason}; no usable lease", file=sys.stderr)
        else:
            try:
                deliver(claim)
                acknowledged = control(["ack", str(claim["id"]), "--lease-token=" + claim["lease_token"]])
                if acknowledged is None or acknowledged.returncode:
                    raise DeliveryError("acknowledgement failed")
            except DeliveryError as error:
                reason = str(error)
            except urllib.error.HTTPError as error:
                reason = f"local delivery returned HTTP {error.code}"
            except (OSError, ValueError, RuntimeError) as error:
                # Do not log exception messages that can contain URLs or payloads.
                reason = f"local delivery failed ({type(error).__name__})"
            else:
                if once: return 0
                delay = 1
                continue
            retry(claim, delay, reason)
        if once: return 1
        time.sleep(delay)
        delay = min(delay * 2, 30)
    return 0

if __name__ == "__main__":
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    raise SystemExit(main())
