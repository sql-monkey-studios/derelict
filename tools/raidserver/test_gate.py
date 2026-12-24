"""Tests for gate.py against a fake Machines API. Run by tests/test_raid_gate.sh."""

import http.client
import json
import threading
import time
import unittest
import urllib.error
from http.server import ThreadingHTTPServer

import gate


class FakeApi:
    def __init__(self, state="stopped"):
        self.state = state
        self.starts = 0
        self.broken = False
        self.lose_race = False

    def raid_machine(self):
        if self.broken:
            raise urllib.error.URLError("down")
        return None if self.state is None else ("m1", self.state)

    def start(self, machine_id):
        self.starts += 1
        if self.lose_race:
            self.state = "starting"
            raise urllib.error.URLError("already starting")
        if self.state == "broken":
            raise urllib.error.URLError("no")
        self.state = "starting"


class GateTest(unittest.TestCase):
    def setUp(self):
        self.api = FakeApi()
        self.now = 0.0
        self.wrong = gate.WrongCodes(clock=lambda: self.now)
        handler = gate.make_handler("secret-code", self.api, "0.1.4", self.wrong)
        handler.log_message = lambda *a: None
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def ask(self, body, path="/join", method="POST", address="1.2.3.4"):
        conn = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
        conn.request(method, path, body, {"Fly-Client-IP": address})
        response = conn.getresponse()
        result = (response.status, json.loads(response.read()))
        conn.close()
        return result

    def join(self, code="secret-code", **kw):
        return self.ask(json.dumps({"code": code}), **kw)

    def test_right_code_starts_the_stopped_machine(self):
        self.assertEqual(self.join(), (200, {"state": "starting", "version": "0.1.4"}))
        self.assertEqual(self.api.starts, 1)

    def test_a_started_machine_is_not_started_again(self):
        self.api.state = "started"
        self.assertEqual(self.join()[1]["state"], "started")
        self.assertEqual(self.api.starts, 0)

    def test_two_joins_start_one_machine_once(self):
        self.join()
        self.assertEqual(self.join(address="5.6.7.8")[1]["state"], "starting")
        self.assertEqual(self.api.starts, 1)

    def test_losing_the_start_race_is_not_an_error(self):
        self.api.lose_race = True
        self.assertEqual(self.join()[1]["state"], "starting")

    def test_wrong_code_never_starts(self):
        self.assertEqual(self.join("nope"), (403, {"error": "code"}))
        self.assertEqual(self.join(""), (403, {"error": "code"}))
        self.assertEqual(self.join("héllo"), (403, {"error": "code"}))
        self.assertEqual(self.api.starts, 0)

    def test_other_requests_never_start(self):
        for body in ("", "junk", "[]", "{}", json.dumps({"code": 5}), "x" * 2000):
            self.assertEqual(self.ask(body)[0], 400, body[:20])
        self.assertEqual(self.ask(None, method="GET")[0], 404)
        self.assertEqual(self.join(path="/")[0], 404)
        self.assertEqual(self.api.starts, 0)

    def test_too_many_wrong_codes_lock_that_address_for_a_minute(self):
        for _ in range(gate.WRONG_LIMIT):
            self.assertEqual(self.join("nope")[0], 403)
        self.assertEqual(self.join(), (429, {"error": "rate"}))
        self.assertEqual(self.api.starts, 0)
        self.assertEqual(self.join(address="5.6.7.8")[0], 200)
        self.now += gate.WRONG_WINDOW_SEC + 1
        self.assertEqual(self.join()[0], 200)

    def test_guesses_sent_side_by_side_are_still_limited(self):
        # Every request passes the early check before any body is read: the limit must hold when the bodies arrive.
        held = []
        for i in range(gate.WRONG_LIMIT + 5):
            body = json.dumps({"code": "nope" if i < gate.WRONG_LIMIT + 4 else "secret-code"}).encode()
            conn = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)
            conn.putrequest("POST", "/join")
            conn.putheader("Fly-Client-IP", "9.9.9.9")
            conn.putheader("Content-Length", str(len(body)))
            conn.endheaders()
            held.append((conn, body))
        time.sleep(0.3)
        statuses = []
        for conn, body in held:
            conn.send(body)
            response = conn.getresponse()
            response.read()
            statuses.append(response.status)
            conn.close()
        self.assertEqual(statuses.count(403), gate.WRONG_LIMIT)
        self.assertEqual(statuses[-1], 429)  # the right code, past the limit, is not looked at
        self.assertEqual(self.api.starts, 0)

    def test_an_api_failure_says_the_server_will_not_start(self):
        self.api.broken = True
        self.assertEqual(self.join(), (503, {"error": "start"}))
        self.api.broken = False
        self.api.state = None
        self.assertEqual(self.join()[0], 503)


class FlyApiTest(unittest.TestCase):
    def test_token_forms_and_raid_group_only(self):
        self.assertEqual(gate.FlyApi("h", "a", "FlyV1 abc").auth, "FlyV1 abc")
        self.assertEqual(gate.FlyApi("h", "a", "abc").auth, "Bearer abc")
        api = gate.FlyApi("h", "a", "abc")
        api._call = lambda url, method="GET": [
            {"id": "g", "state": "started", "config": {"metadata": {"fly_process_group": "gate"}}},
            {"id": "r", "state": "stopped", "config": {"metadata": {"fly_process_group": "raid"}}},
        ]
        self.assertEqual(api.raid_machine(), ("r", "stopped"))


if __name__ == "__main__":
    unittest.main()
