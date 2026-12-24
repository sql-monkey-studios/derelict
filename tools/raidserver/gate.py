#!/usr/bin/env python3
"""The playtest server's gate (#821, design.md "Join online").

A UDP packet does not start a stopped Fly machine, so this small HTTPS service does: POST /join {"code": "..."} with the
right join code starts the raid machine. Everything else leaves it alone. Standard library only.

Environment: RAID_TOKEN (the join code), GATE_FLY_TOKEN (a deploy token scoped to this app), FLY_APP_NAME (set by Fly),
RAID_VERSION (the release built into the image), PORT, FLY_API_HOST.
"""

import hmac
import json
import os
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MAX_BODY = 1024
WRONG_LIMIT = 10  # wrong codes from one address within the window
WRONG_WINDOW_SEC = 60.0
MAX_TRACKED = 1000  # addresses remembered, so a flood of them cannot grow the memory
API_TIMEOUT_SEC = 10.0
RAID_GROUP = "raid"
# Machine states from which a start is asked for; every other one is already on its way (or going down: ask again).
STARTABLE = ("stopped", "suspended", "created")


class FlyApi:
    """The two calls the gate makes on the Fly Machines API."""

    def __init__(self, host, app, token):
        self.base = "%s/v1/apps/%s/machines" % (host.rstrip("/"), app)
        self.auth = token if token.startswith("FlyV1 ") else "Bearer " + token

    def _call(self, url, method="GET"):
        request = urllib.request.Request(url, method=method, headers={"Authorization": self.auth})
        with urllib.request.urlopen(request, timeout=API_TIMEOUT_SEC) as response:
            return json.load(response)

    def raid_machine(self):
        """(id, state) of the one raid machine, or None."""
        found = sorted(
            (m["id"], m.get("state", ""))
            for m in self._call(self.base)
            if ((m.get("config") or {}).get("metadata") or {}).get("fly_process_group") == RAID_GROUP
        )
        return found[0] if found else None

    def start(self, machine_id):
        self._call("%s/%s/start" % (self.base, machine_id), "POST")


def start_raid(api):
    """'started' or 'starting'; None when the server cannot be started."""
    try:
        machine = api.raid_machine()
        if machine is None:
            return None
        machine_id, state = machine
        if state == "started":
            return "started"
        if state in STARTABLE:
            try:
                api.start(machine_id)
            except (urllib.error.URLError, OSError, ValueError):
                # Two joins at once: the other one's start may have beaten this one.
                again = api.raid_machine()
                if again is None or again[1] in STARTABLE:
                    return None
        return "starting"
    except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError):
        return None


class WrongCodes:
    """Wrong codes per address in the last minute."""

    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.lock = threading.Lock()
        self.times = {}

    def _recent(self, address):
        cutoff = self.clock() - WRONG_WINDOW_SEC
        return [t for t in self.times.get(address, []) if t > cutoff]

    def limited(self, address):
        with self.lock:
            return len(self._recent(address)) >= WRONG_LIMIT

    def judge(self, address, right):
        """'limited', 'wrong' or 'ok', deciding and recording under one lock: requests sent side by side cannot all
        pass the limit before any of them is counted."""
        with self.lock:
            recent = self._recent(address)
            if len(recent) >= WRONG_LIMIT:
                return "limited"
            if right:
                return "ok"
            if address not in self.times and len(self.times) >= MAX_TRACKED:
                self.times.pop(next(iter(self.times)))
            self.times[address] = recent + [self.clock()]
            return "wrong"


def make_handler(code, api, version, wrong):
    class Handler(BaseHTTPRequestHandler):
        timeout = 15  # a client that stalls does not hold its thread for ever

        def _answer(self, status, body):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self._answer(404, {"error": "not_found"})

        def do_POST(self):
            if self.path != "/join":
                return self._answer(404, {"error": "not_found"})
            # Fly's proxy names the real client; the socket's address is the proxy's.
            address = self.headers.get("Fly-Client-IP") or self.client_address[0]
            if wrong.limited(address):
                return self._answer(429, {"error": "rate"})
            try:
                length = int(self.headers.get("Content-Length", ""))
                if not 0 < length <= MAX_BODY:
                    raise ValueError("size")
                given = json.loads(self.rfile.read(length))["code"]
                given = given.encode()
            except (ValueError, KeyError, TypeError, AttributeError):
                return self._answer(400, {"error": "bad_request"})
            verdict = wrong.judge(address, hmac.compare_digest(given, code.encode()))
            if verdict == "limited":
                return self._answer(429, {"error": "rate"})
            if verdict == "wrong":
                return self._answer(403, {"error": "code"})
            state = start_raid(api)
            if state is None:
                return self._answer(503, {"error": "start"})
            self._answer(200, {"state": state, "version": version})

        def log_message(self, fmt, *args):
            print("gate: " + fmt % args, flush=True)  # the request line and status: never a body

    return Handler


def main():
    code = os.environ.get("RAID_TOKEN", "")
    token = os.environ.get("GATE_FLY_TOKEN", "")
    if not code or not token:
        raise SystemExit("gate: RAID_TOKEN and GATE_FLY_TOKEN must both be set")
    api = FlyApi(os.environ.get("FLY_API_HOST", "https://api.machines.dev"), os.environ["FLY_APP_NAME"], token)
    handler = make_handler(code, api, os.environ.get("RAID_VERSION", ""), WrongCodes())
    ThreadingHTTPServer(("0.0.0.0", int(os.environ.get("PORT", "8080"))), handler).serve_forever()


if __name__ == "__main__":
    main()
