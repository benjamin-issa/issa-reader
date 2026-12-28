#!/usr/bin/env python3
"""Tests for scripts/asc-api.py, against a stub on the loopback interface.

    python3 scripts/tests/test_asc_api.py

Nothing here talks to App Store Connect, and no key is read: the module's
HOST, token and app lookup are replaced before any request is made.

What they hold the client to:
  - `builds` asks for the newest first and follows `links.next` to the end,
    so a number past the first page of 200 is still seen by release.sh's
    duplicate-build guard;
  - `platforms` follows `links.next` too;
  - a server that accepts the connection and never answers ends the call
    with a message instead of blocking release.sh for ever;
  - a `links.next` that leaves App Store Connect's host is refused rather
    than sent the token;
  - with ISSA_ASC_KMS_KEY set, the token is signed by AWS KMS and no key file
    is read; without it, by the key file, and KMS is never asked.
"""

import base64
import importlib.util
import json
import os
import socket
import tempfile
import threading
import unittest
import unittest.mock
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("asc_api", os.path.join(HERE, "..", "asc-api.py"))
asc = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(asc)


class Stub(BaseHTTPRequestHandler):
    """Builds 1...TOTAL in pages of PAGE, oldest first unless sort=-version."""
    TOTAL = 248
    PAGE = 200
    seen = []

    def log_message(self, *args):
        pass

    def do_GET(self):
        Stub.seen.append(self.path)
        url = urllib.parse.urlparse(self.path)
        query = dict(urllib.parse.parse_qsl(url.query))
        host = "http://%s:%d" % self.server.server_address
        if url.path == "/v1/builds":
            numbers = list(range(1, Stub.TOTAL + 1))
            if query.get("sort") == "-version":
                numbers.reverse()
            start = int(query.get("cursor", "0"))
            page = numbers[start:start + Stub.PAGE]
            body = {"data": [{"attributes": {"version": str(n)}} for n in page], "links": {}}
            if start + Stub.PAGE < len(numbers):
                rest = dict(query, cursor=str(start + Stub.PAGE))
                body["links"]["next"] = host + url.path + "?" + urllib.parse.urlencode(rest)
            return self.reply(body)
        if url.path == "/v1/apps/APP/appStoreVersions":
            if query.get("cursor") == "1":
                return self.reply({"data": [{"attributes": {"platform": "MAC_OS"}}], "links": {}})
            return self.reply({"data": [{"attributes": {"platform": "IOS"}}],
                               "links": {"next": host + url.path + "?cursor=1"}})
        if url.path == "/v1/elsewhere":
            return self.reply({"data": [], "links": {"next": "https://example.com/v1/builds?cursor=1"}})
        self.reply({"errors": []}, 404)

    def reply(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class AscApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        cls.host = "http://%s:%d" % cls.server.server_address

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        Stub.seen = []
        self.saved = (asc.HOST, asc._token, asc.app_id)
        asc.HOST = self.host
        asc._token = lambda: "stub-token"
        asc.app_id = lambda: "APP"

    def tearDown(self):
        asc.HOST, asc._token, asc.app_id = self.saved

    def test_builds_sees_every_page(self):
        versions = asc.builds("IOS")
        self.assertEqual(len(versions), Stub.TOTAL)
        self.assertIn("248", versions)
        self.assertIn("1", versions)

    def test_builds_asks_for_the_newest_first(self):
        asc.builds("IOS")
        self.assertIn("sort=-version", urllib.parse.unquote(Stub.seen[0]))

    def test_platforms_follow_the_next_link(self):
        self.assertEqual(asc.platforms(), ["IOS", "MAC_OS"])

    def test_a_next_link_off_the_host_is_refused(self):
        with self.assertRaises(SystemExit):
            asc.paged("/v1/elsewhere")

    def test_a_server_that_never_answers_ends_the_call(self):
        silent = socket.socket()
        silent.bind(("127.0.0.1", 0))
        silent.listen(1)
        asc.HOST = "http://127.0.0.1:%d" % silent.getsockname()[1]
        saved = asc.TIMEOUT
        asc.TIMEOUT = 1
        try:
            with self.assertRaises(SystemExit) as raised:
                asc.call("GET", "/v1/apps")
            self.assertIn("did not answer", str(raised.exception.code))
        finally:
            asc.TIMEOUT = saved
            silent.close()


def der(r, s):
    """The DER signature AWS KMS answers with, for the pair (r, s)."""
    def integer(value):
        body = value.to_bytes(value.bit_length() // 8 + 1, "big")
        return b"\x02" + bytes([len(body)]) + body
    body = integer(r) + integer(s)
    return b"\x30" + bytes([len(body)]) + body


class KmsStub(BaseHTTPRequestHandler):
    """AWS KMS's Sign, answering with `signature`, or refusing."""
    signature = b""
    refuse = False
    seen = []

    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        KmsStub.seen.append((self.path, dict(self.headers), body))
        status, answer = 200, {"Signature": base64.b64encode(KmsStub.signature).decode()}
        if KmsStub.refuse:
            status, answer = 400, {"__type": "AccessDeniedException"}
        data = json.dumps(answer).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class TokenTests(unittest.TestCase):
    CLOUD = {"ISSA_ASC_KMS_KEY": "alias/test", "ISSA_ASC_KEY_ID": "KEYID", "ISSA_ASC_ISSUER_ID": "issuer"}

    @classmethod
    def setUpClass(cls):
        cls.server = HTTPServer(("127.0.0.1", 0), KmsStub)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        KmsStub.seen = []
        KmsStub.refuse = False
        KmsStub.signature = der(1, 2)
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = home.name
        # No variable of this machine's, and a home with no key in it.
        clean = {name: value for name, value in os.environ.items() if not name.startswith("ISSA_ASC_")}
        self.environment(dict(clean, HOME=self.home), clear=True)
        host = unittest.mock.patch.object(asc, "KMS_HOST", "http://127.0.0.1:%d" % self.server.server_port)
        host.start()
        self.addCleanup(host.stop)

    def environment(self, values, clear=False):
        patch = unittest.mock.patch.dict(os.environ, values, clear=clear)
        patch.start()
        self.addCleanup(patch.stop)

    @staticmethod
    def segment(text):
        return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))

    def test_kms_signs_the_token_and_no_key_file_is_read(self):
        self.environment(self.CLOUD)
        header, claims, signature = asc._token().split(".")
        self.assertEqual(json.loads(self.segment(header)), {"alg": "ES256", "kid": "KEYID", "typ": "JWT"})
        claims_read = json.loads(self.segment(claims))
        self.assertEqual((claims_read["iss"], claims_read["aud"]), ("issuer", "appstoreconnect-v1"))
        self.assertEqual(self.segment(signature), (1).to_bytes(32, "big") + (2).to_bytes(32, "big"))
        self.assertEqual(len(KmsStub.seen), 1)
        path, headers, body = KmsStub.seen[0]
        self.assertEqual((path, headers["X-Amz-Target"]), ("/", "TrentService.Sign"))
        self.assertEqual(headers["Content-Type"], "application/x-amz-json-1.1")
        self.assertEqual(base64.b64decode(body.pop("Message")).decode(), f"{header}.{claims}")
        self.assertEqual(body, {"KeyId": "alias/test", "MessageType": "RAW", "SigningAlgorithm": "ECDSA_SHA_256"})

    def test_a_signature_of_any_shape_becomes_sixty_four_bytes(self):
        # DER drops leading zeros and adds one where the top bit is set.
        top = (1 << 256) - 1
        for r, s in ((1, 1), (top, top), (top, 1), (1, top), (1 << 247, 1 << 255), (0x7F << 240, 0x80 << 240)):
            self.assertEqual(asc._raw_signature(der(r, s)), r.to_bytes(32, "big") + s.to_bytes(32, "big"))
        for wrong in (b"\x31" + der(1, 2)[1:], der(1, 2) + b"\x00", der(1, 2)[:-1]):
            with self.assertRaises(ValueError):
                asc._raw_signature(wrong)

    def test_a_refusal_from_kms_ends_the_call_and_says_so(self):
        self.environment(self.CLOUD)
        KmsStub.refuse = True
        with self.assertRaises(SystemExit) as raised:
            asc._token()
        self.assertIn("HTTP 400", str(raised.exception.code))
        self.assertIn("AccessDenied", str(raised.exception.code))

    def test_a_kms_key_without_the_identifiers_names_what_is_missing(self):
        self.environment({"ISSA_ASC_KMS_KEY": "alias/test", "ISSA_ASC_KEY_ID": "KEYID"})
        with self.assertRaises(SystemExit) as raised:
            asc._token()
        self.assertIn("ISSA_ASC_ISSUER_ID", str(raised.exception.code))
        self.assertNotIn("ISSA_ASC_KEY_ID", str(raised.exception.code))
        self.assertEqual(KmsStub.seen, [])

    @unittest.skipUnless(importlib.util.find_spec("cryptography"), "the key-file route needs `cryptography`")
    def test_a_key_file_signs_without_kms(self):
        from cryptography.hazmat.primitives import hashes, serialization
        from cryptography.hazmat.primitives.asymmetric import ec, utils
        key = ec.generate_private_key(ec.SECP256R1())
        with open(os.path.join(self.home, ".app-store-connect-key.p8"), "wb") as file:
            file.write(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                         serialization.NoEncryption()))
        with open(os.path.join(self.home, ".app-store-connect-key.json"), "w") as file:
            json.dump({"keyID": "FILEKEY", "issuerID": "issuer"}, file)
        signed, _, signature = asc._token().rpartition(".")
        self.assertEqual(json.loads(self.segment(signed.split(".")[0]))["kid"], "FILEKEY")
        raw = self.segment(signature)
        self.assertEqual(len(raw), 64)
        pair = utils.encode_dss_signature(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
        key.public_key().verify(pair, signed.encode(), ec.ECDSA(hashes.SHA256()))
        self.assertEqual(KmsStub.seen, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
