#!/usr/bin/env python3
"""Tests for scripts/android-play.py, against a stub on the loopback interface.

    python3 scripts/tests/test_android_play.py

Nothing here talks to Google Play, and no key is read: the module's hosts and
token are replaced before any request is made.

What they hold the client to:
  - an upload makes a *draft* release of the version code Play assigned, on the
    track asked for, and commits the edit;
  - a command that fails part-way deletes its edit rather than committing half
    of it;
  - every commit asks Play to refuse it while a release is in review, never to
    cancel the review, and a refused commit leaves nothing behind;
  - a bundle is sent as a stream of its stated length, never read whole;
  - listing text over Play's limits is refused before anything is sent;
  - with ISSA_PLAY_CREDENTIALS=proxy no request carries a token and no key is
    looked for; otherwise every request carries one.
"""

import hashlib
import importlib.util
import json
import os
import socketserver
import tempfile
import threading
import unittest
import unittest.mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = importlib.util.spec_from_file_location("android_play", os.path.join(HERE, "..", "android-play.py"))
play = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(play)


class LoopbackServer(ThreadingHTTPServer):
    """A server that skips HTTPServer's reverse-DNS lookup of its own address,
    which a Mac can take half a minute to answer for 127.0.0.1."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


class Stub(BaseHTTPRequestHandler):
    """Play's edits, as far as the client uses them."""
    seen = []
    queries = []
    # Each request's Authorization header, or None.
    tokens = []
    fail_track = False
    # Play's answer to a commit made while changes are in review.
    fail_commit = False
    # What arrived at the upload host: each body's length, its SHA-256, and how it was framed.
    uploads = []

    def log_message(self, *args):
        pass

    def body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def reply(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def record(self):
        raw = self.body()
        if "/upload/" in self.path:
            Stub.uploads.append({
                "length": len(raw), "sha256": hashlib.sha256(raw).hexdigest(),
                "content_length": self.headers.get("Content-Length"),
                "transfer_encoding": self.headers.get("Transfer-Encoding"),
            })
        try:
            parsed = json.loads(raw) if raw else None
        except ValueError:
            parsed = f"<{len(raw)} bytes>"
        path, _, query = self.path.partition("?")
        Stub.seen.append((self.command, path, parsed))
        Stub.queries.append((self.command, path, query))
        Stub.tokens.append(self.headers.get("Authorization"))

    def do_POST(self):
        self.record()
        if self.path.endswith("/edits"):
            return self.reply({"id": "edit-1"})
        if "/bundles" in self.path:
            return self.reply({"versionCode": 7})
        if Stub.fail_commit and ":commit" in self.path:
            return self.reply({"error": {"message": "Changes cannot be committed while a release is in review."}}, 409)
        return self.reply({})

    def do_PUT(self):
        self.record()
        if Stub.fail_track and "/tracks/" in self.path:
            return self.reply({"error": {"message": "Only releases with status draft may be created on draft app."}}, 400)
        return self.reply({})

    def do_DELETE(self):
        self.record()
        self.reply({})

    def do_GET(self):
        self.record()
        self.reply({"tracks": []})


class AndroidPlayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = LoopbackServer(("127.0.0.1", 0), Stub)
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{cls.server.server_port}"
        play.HOST = base
        play.UPLOAD_HOST = f"{base}/upload"
        play._token_cache["token"] = "test-token"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()

    def setUp(self):
        Stub.seen = []
        Stub.queries = []
        Stub.tokens = []
        Stub.fail_track = False
        Stub.fail_commit = False
        Stub.uploads = []
        # Whatever this machine is set to, the tests start without it.
        environment = unittest.mock.patch.dict(os.environ)
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("ISSA_PLAY_CREDENTIALS", None)
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def bundle(self):
        path = self.dir / "app.aab"
        path.write_bytes(b"PK\x03\x04 not really a bundle")
        return path

    def test_an_upload_is_a_draft_release_of_the_assigned_code(self):
        notes = self.dir / "notes.txt"
        notes.write_text("First release.\n")
        play.upload(self.bundle(), ["alpha"], notes)
        puts = [entry for entry in Stub.seen if entry[0] == "PUT"]
        self.assertEqual(len(puts), 1)
        method, path, body = puts[0]
        self.assertTrue(path.endswith("/edits/edit-1/tracks/alpha"))
        release = body["releases"][0]
        self.assertEqual(release["status"], "draft")
        self.assertEqual(release["versionCodes"], ["7"])
        self.assertEqual(release["releaseNotes"], [{"language": "en-US", "text": "First release."}])
        self.assertEqual(Stub.seen[-1][:2], ("POST", f"/androidpublisher/v3/applications/{play.PACKAGE}/edits/edit-1:commit"))
        # The bundle goes to the upload host, as a media upload.
        uploads = [(path, query) for method, path, query in Stub.queries if path.endswith("/bundles")]
        self.assertEqual(uploads, [(f"/upload/androidpublisher/v3/applications/{play.PACKAGE}/edits/edit-1/bundles", "uploadType=media")])

    def test_one_upload_drafts_the_same_code_on_every_track_named(self):
        play.upload(self.bundle(), ["internal", "alpha"], None)
        uploads = [path for method, path, _ in Stub.seen if path.endswith("/bundles")]
        self.assertEqual(len(uploads), 1, "the bundle was uploaded more than once")
        puts = {path.rsplit("/", 1)[1]: body["releases"][0] for method, path, body in Stub.seen if method == "PUT"}
        self.assertEqual(set(puts), {"internal", "alpha"})
        for release in puts.values():
            self.assertEqual(release, {"versionCodes": ["7"], "status": "draft"})

    def test_publish_rolls_the_release_out_instead_of_leaving_a_draft(self):
        play.upload(self.bundle(), ["internal"], None, publish=True)
        puts = [body for method, path, body in Stub.seen if method == "PUT"]
        self.assertEqual(puts[0]["releases"][0]["status"], "completed")

    def test_promote_rolls_out_a_code_play_already_has_without_uploading(self):
        notes = self.dir / "notes.txt"
        notes.write_text("Promoted.\n")
        play.promote(5, ["alpha"], notes)
        self.assertFalse([path for _, path, _ in Stub.seen if path.endswith("/bundles")], "nothing should be uploaded")
        puts = [entry for entry in Stub.seen if entry[0] == "PUT"]
        self.assertEqual(len(puts), 1)
        self.assertTrue(puts[0][1].endswith("/edits/edit-1/tracks/alpha"))
        release = puts[0][2]["releases"][0]
        self.assertEqual(release["versionCodes"], ["5"])
        self.assertEqual(release["status"], "completed")
        self.assertEqual(release["releaseNotes"], [{"language": "en-US", "text": "Promoted."}])
        self.assertEqual(Stub.seen[-1][:2], ("POST", f"/androidpublisher/v3/applications/{play.PACKAGE}/edits/edit-1:commit"))

    def test_a_failed_command_deletes_its_edit_instead_of_committing(self):
        Stub.fail_track = True
        with self.assertRaises(play.PlayError):
            play.upload(self.bundle(), ["alpha"], None)
        self.assertFalse(any(path.endswith(":commit") for _, path, _ in Stub.seen))
        self.assertEqual(Stub.seen[-1][0], "DELETE")

    def commits(self):
        return [(path, query) for method, path, query in Stub.queries if method == "POST" and path.endswith(":commit")]

    def listing_directory(self):
        locale = self.dir / "en-US"
        locale.mkdir()
        (locale / "title.txt").write_text("Issa Reader")
        (locale / "short_description.txt").write_text("short")
        (locale / "full_description.txt").write_text("full")
        return self.dir

    def test_every_commit_fails_rather_than_cancel_a_review_in_progress(self):
        # Play's default for a commit made while changes are in review is to
        # cancel the review and submit the new changes. Every command that
        # commits says otherwise, in the commit's own query.
        commands = {
            "upload": lambda: play.upload(self.bundle(), ["internal", "alpha"], None),
            "upload --publish": lambda: play.upload(self.bundle(), ["internal"], None, publish=True),
            "promote": lambda: play.promote(12, ["alpha"], None),
            "listing": lambda: play.listing(self.listing_directory()),
        }
        for name, command in commands.items():
            Stub.queries = []
            command()
            commits = self.commits()
            self.assertEqual(len(commits), 1, name)
            path, query = commits[0]
            self.assertEqual(query, "changesInReviewBehavior=ERROR_IF_IN_REVIEW", name)
        # And nothing commits without it: the one place a commit is made.
        source = Path(HERE, "..", "android-play.py").read_text()
        self.assertEqual(source.count(":commit"), 1)
        self.assertIn('call("POST", self.path(f":commit?{IN_REVIEW}"))', source)
        self.assertEqual(play.IN_REVIEW, "changesInReviewBehavior=ERROR_IF_IN_REVIEW")

    def test_status_reads_through_an_edit_and_commits_nothing(self):
        play.status()
        self.assertEqual(self.commits(), [])
        self.assertEqual(Stub.seen[-1][0], "DELETE")

    def test_a_commit_play_refuses_leaves_no_edit_and_says_why(self):
        Stub.fail_commit = True
        with self.assertRaises(play.PlayError) as raised:
            play.promote(12, ["production"], None)
        self.assertEqual(raised.exception.status, 409)
        self.assertIn("in review", str(raised.exception))
        self.assertIn("Nothing was committed", str(raised.exception))
        # Asked once, refused, and the edit thrown away: no second commit, with or without the flag.
        self.assertEqual(len(self.commits()), 1)
        self.assertEqual(Stub.seen[-1][:2], ("DELETE", f"/androidpublisher/v3/applications/{play.PACKAGE}/edits/edit-1"))

    def test_a_bundle_is_sent_as_a_stream_of_its_stated_length(self):
        # Larger than any one block the client sends, and never read whole:
        # sent as one block of bytes, the timeout would bound the whole
        # transfer, which a bundle carrying the search model's pack outgrows.
        content = os.urandom(3 * 1024 * 1024 + 17)
        path = self.dir / "large.aab"
        path.write_bytes(content)
        whole = Path.read_bytes
        Path.read_bytes = lambda self: (_ for _ in ()).throw(AssertionError("the bundle was read whole"))
        try:
            play.upload(path, ["internal"], None)
        finally:
            Path.read_bytes = whole
        self.assertEqual(len(Stub.uploads), 1)
        sent = Stub.uploads[0]
        self.assertEqual(sent["length"], len(content))
        self.assertEqual(sent["sha256"], hashlib.sha256(content).hexdigest())
        self.assertEqual(sent["content_length"], str(len(content)))
        self.assertIsNone(sent["transfer_encoding"], "sent in chunks, which Play's upload host is not promised to take")
        self.assertEqual(len(self.commits()), 1)

    def test_with_the_proxy_no_request_carries_a_token_and_no_key_is_looked_for(self):
        os.environ["ISSA_PLAY_CREDENTIALS"] = "proxy"
        with unittest.mock.patch.object(play, "_token", side_effect=AssertionError("a token was asked for")):
            play.status()
            play.upload(self.bundle(), ["internal"], None)
        self.assertGreater(len(Stub.tokens), 6)
        self.assertEqual(set(Stub.tokens), {None})

    def test_without_the_proxy_every_request_carries_the_token(self):
        play.status()
        play.upload(self.bundle(), ["internal"], None)
        self.assertGreater(len(Stub.tokens), 6)
        self.assertEqual(set(Stub.tokens), {"Bearer test-token"})

    def test_an_upload_waits_longer_than_ten_minutes_for_play(self):
        # How long the line may stand still, and Play may take over a bundle
        # of some 200 MB once it has it. Not a cap on the transfer: see above.
        self.assertGreaterEqual(play.UPLOAD_TIMEOUT, 1800)
        self.assertEqual(play.TIMEOUT, 60)

    def test_listing_text_over_the_limits_is_refused_before_anything_is_sent(self):
        locale = self.dir / "en-US"
        locale.mkdir()
        (locale / "title.txt").write_text("A title much longer than thirty characters")
        (locale / "short_description.txt").write_text("short")
        (locale / "full_description.txt").write_text("full")
        with self.assertRaises(SystemExit):
            play.listing(self.dir)
        self.assertEqual(Stub.seen, [])


if __name__ == "__main__":
    unittest.main()
