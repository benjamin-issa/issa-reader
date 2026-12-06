#!/usr/bin/env python3
"""A small OPDS catalog to point Issa Reader at, for manual and live checks.

It serves the hand-written fixture catalog in
`Packages/IssaEPUB/Tests/Fixtures/opds` (the same files the parser suites read)
three ways, each on a port of its own, so each is an origin of its own:

    open     http://HOST:8780/opds     no sign-in
    Basic    http://HOST:8781/opds     HTTP Basic,  reader / maple-street
    Digest   http://HOST:8782/opds     HTTP Digest, reader / maple-street

Run it from the repository root, with nothing but Python 3:

    python3 Tools/opds-fixture-server.py                  # this machine only
    python3 Tools/opds-fixture-server.py --host 0.0.0.0   # a phone on the LAN
    python3 Tools/opds-fixture-server.py --port 9000 --throttle 64

Then, in the app: Use Issa Reader without Storyteller > Add an OPDS catalog,
and type `HOST:8780/opds` (the scheme may be left off: the app tries https
first, finds nothing, and falls back to http with its "Not encrypted" line).
A simulator reaches the Mac at `127.0.0.1`; a phone needs the Mac's LAN
address and `--host 0.0.0.0`.

What each catalog has:

    /opds                    the first page (three folders, and search),
                             by a redirect to /opds/
    /opds/acquisition.xml    six books: two EPUBs that download, and one each
                             of PDF-only, lend-only, kepub/MOBI and buy-only,
                             which the app shows as "Not supported"
    /opds/paged-1.xml        two pages joined by a `next` link
    /opds/shelves.xml        a second level of folders
    /opds/search?q=WORDS     search over titles and authors, two to a page
    /opds/books/alice.epub, /opds/books/time-machine.epub
                             real public-domain EPUBs, from the EPUB fixtures
    /opds/covers/NAME.png    a generated cover, one flat colour per name
    /opds2/home.json         the same library as an OPDS 2.0 (JSON) page
    /opds/away/cover.png     redirects to the open catalog's port: on the
                             Basic and Digest catalogs that is another origin,
                             and no sign-in may follow it there
    /opds/oauth              a 401 with an OPDS Authentication Document that
                             offers only OAuth: an unsupported sign-in

Every request is printed with whether it carried an `Authorization` header
(never its value), so a check can see where a sign-in went and did not go.
`--throttle KB` slows book downloads to that many KB a second, to watch a
progress ring or cancel one.

Nothing here is for production: the password is in this file.
"""

import argparse
import base64
import hashlib
import json
import os
import secrets
import struct
import sys
import threading
import time
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ElementTree
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FEEDS = os.path.join(ROOT, "Packages", "IssaEPUB", "Tests", "Fixtures", "opds")
BOOKS = os.path.join(ROOT, "Packages", "IssaEPUB", "Tests", "Fixtures")

USERNAME = "reader"
PASSWORD = "maple-street"
REALM = "Maple Street Library"

ATOM = "http://www.w3.org/2005/Atom"
NAVIGATION = "application/atom+xml;profile=opds-catalog;kind=navigation"
ACQUISITION = "application/atom+xml;profile=opds-catalog;kind=acquisition"

# The feeds served as files, and what each is.
FEED_TYPES = {
    "root.xml": NAVIGATION,
    "shelves.xml": NAVIGATION,
    "acquisition.xml": ACQUISITION,
    "paged-1.xml": ACQUISITION,
    "paged-2.xml": ACQUISITION,
    "sloppy.xml": "text/xml",
    "opensearch.xml": "application/opensearchdescription+xml",
}
# The two books that really download, by the name the feeds link them under.
EPUBS = {"alice.epub": "alice.epub", "time-machine.epub": "time-machine.epub"}

OAUTH_DOCUMENT = {
    "id": "/opds/oauth",
    "title": REALM,
    "authentication": [{"type": "http://opds-spec.org/auth/oauth/implicit", "links": []}],
}

print_lock = threading.Lock()


def md5(text):
    return hashlib.md5(text.encode("utf-8")).hexdigest()


def png(name, width=240, height=360):
    """A flat-colour PNG, the colour taken from the name."""
    digest = hashlib.sha256(name.encode("utf-8")).digest()
    pixel = bytes(96 + value % 128 for value in digest[:3])
    row = b"\x00" + pixel * width

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
            + chunk(b"IDAT", zlib.compress(row * height, 9)) + chunk(b"IEND", b""))


def search_feed(query, page):
    """The books of acquisition.xml whose title or author has the words."""
    ElementTree.register_namespace("", ATOM)
    ElementTree.register_namespace("dc", "http://purl.org/dc/terms/")
    ElementTree.register_namespace("opds", "http://opds-spec.org/2010/catalog")
    tree = ElementTree.parse(os.path.join(FEEDS, "acquisition.xml"))
    feed = tree.getroot()
    words = query.lower().split()
    matches = []
    for entry in feed.findall(f"{{{ATOM}}}entry"):
        title = entry.findtext(f"{{{ATOM}}}title", "")
        authors = " ".join(name.text or "" for name in entry.iter(f"{{{ATOM}}}name"))
        haystack = f"{title} {authors}".lower()
        if all(word in haystack for word in words):
            matches.append(entry)
        feed.remove(entry)
    for link in feed.findall(f"{{{ATOM}}}link"):
        if link.get("rel") in ("self", "next"):
            feed.remove(link)
    feed.find(f"{{{ATOM}}}title").text = f"Results for “{query}”"
    per_page = 2
    start = (page - 1) * per_page
    quoted = urllib.parse.quote(query)
    if start + per_page < len(matches):
        ElementTree.SubElement(feed, f"{{{ATOM}}}link", {
            "rel": "next", "type": ACQUISITION, "href": f"/opds/search?q={quoted}&page={page + 1}"})
    for entry in matches[start:start + per_page]:
        feed.append(entry)
    return b'<?xml version="1.0" encoding="UTF-8"?>\n' + ElementTree.tostring(feed, encoding="utf-8")


class Catalog(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "IssaOPDSFixture/1"

    # MARK: sign-in

    def signed_in(self):
        mode = self.server.mode
        header = self.headers.get("Authorization", "")
        if mode == "open":
            return True
        if mode == "basic":
            expected = base64.b64encode(f"{USERNAME}:{PASSWORD}".encode()).decode()
            return header == f"Basic {expected}"
        if not header.lower().startswith("digest "):
            return False
        fields = {}
        for part in urllib.request.parse_http_list(header[7:]):
            key, _, value = part.partition("=")
            fields[key.strip()] = value.strip().strip('"')
        if fields.get("username") != USERNAME or fields.get("nonce") not in self.server.nonces:
            return False
        ha1 = md5(f"{USERNAME}:{REALM}:{PASSWORD}")
        ha2 = md5(f"{self.command}:{fields.get('uri', '')}")
        if fields.get("qop"):
            expected = md5(f"{ha1}:{fields['nonce']}:{fields.get('nc', '')}:{fields.get('cnonce', '')}:{fields['qop']}:{ha2}")
        else:
            expected = md5(f"{ha1}:{fields['nonce']}:{ha2}")
        return secrets.compare_digest(expected, fields.get("response", ""))

    def challenge(self):
        if self.server.mode == "basic":
            value = f'Basic realm="{REALM}", charset="UTF-8"'
        else:
            nonce = secrets.token_hex(16)
            self.server.nonces.add(nonce)
            value = f'Digest realm="{REALM}", qop="auth", algorithm=MD5, nonce="{nonce}", opaque="{secrets.token_hex(8)}"'
        self.reply(401, "text/plain; charset=utf-8", b"Sign in to read this catalog.\n", {"WWW-Authenticate": value})

    # MARK: answers

    def reply(self, status, content_type, body, headers=None, throttle=0):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if self.command == "HEAD":
            return
        if throttle <= 0:
            self.wfile.write(body)
            return
        step = max(throttle * 1024 // 10, 1)
        for offset in range(0, len(body), step):
            self.wfile.write(body[offset:offset + step])
            self.wfile.flush()
            time.sleep(0.1)

    def not_found(self):
        self.reply(404, "text/plain; charset=utf-8", b"Not in this catalog.\n")

    def file(self, path, content_type, throttle=0):
        with open(path, "rb") as handle:
            self.reply(200, content_type, handle.read(), throttle=throttle)

    def route(self):
        url = urllib.parse.urlsplit(self.path)
        path = url.path
        query = urllib.parse.parse_qs(url.query)

        if path == "/opds/oauth":
            return self.reply(401, "application/opds-authentication+json", json.dumps(OAUTH_DOCUMENT).encode())
        if not self.signed_in():
            return self.challenge()

        # The catalog's address is a folder: without the slash, the first
        # page's relative links would be read against the server's root. A
        # redirect puts that right, as a real server's would, and gives a
        # client's redirect handling something to follow.
        if path in ("/", "/opds"):
            return self.reply(302, "text/plain", b"", {"Location": "/opds/"})
        if path == "/opds/":
            return self.file(os.path.join(FEEDS, "root.xml"), NAVIGATION)
        if path == "/opds/search":
            words = (query.get("q") or [""])[0]
            asked = (query.get("page") or ["1"])[0]
            page = max(int(asked), 1) if asked.isdigit() else 1
            return self.reply(200, ACQUISITION, search_feed(words, page))
        if path == "/opds/away/cover.png":
            host = self.headers.get("Host", "127.0.0.1").rsplit(":", 1)[0]
            return self.reply(302, "text/plain", b"", {
                "Location": f"http://{host}:{self.server.open_port}/opds/covers/away.png"})
        if path == "/opds2/home.json":
            return self.file(os.path.join(FEEDS, "opds2.json"), "application/opds+json")

        prefix, _, name = path.rpartition("/")
        if prefix == "/opds" and name in FEED_TYPES:
            return self.file(os.path.join(FEEDS, name), FEED_TYPES[name])
        if prefix in ("/opds/books", "/opds2/books") and name in EPUBS:
            return self.file(os.path.join(BOOKS, EPUBS[name]), "application/epub+zip", self.server.throttle)
        if prefix in ("/opds/covers", "/opds2/covers") and name.endswith(".png"):
            small = name.endswith("-thumb.png")
            return self.reply(200, "image/png", png(name, 80 if small else 240, 120 if small else 360))
        return self.not_found()

    def do_GET(self):
        try:
            self.route()
        except (BrokenPipeError, ConnectionResetError):
            pass

    do_HEAD = do_GET

    def log_message(self, format, *args):
        sent = "with Authorization" if self.headers and self.headers.get("Authorization") else "no Authorization"
        with print_lock:
            print(f"[{self.server.mode:>6}] {format % args}  ({sent})", flush=True)


def serve(mode, host, port, open_port, throttle):
    server = ThreadingHTTPServer((host, port), Catalog)
    server.mode = mode
    server.nonces = set()
    server.open_port = open_port
    server.throttle = throttle
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main():
    parser = argparse.ArgumentParser(description="Serve the OPDS fixture catalog: open, Basic and Digest.")
    parser.add_argument("--host", default="127.0.0.1", help="address to listen on (0.0.0.0 for the LAN)")
    parser.add_argument("--port", type=int, default=8780, help="the open catalog's port; Basic and Digest take the next two")
    parser.add_argument("--throttle", type=int, default=0, metavar="KB", help="slow book downloads to this many KB a second")
    options = parser.parse_args()

    if not os.path.isfile(os.path.join(FEEDS, "root.xml")):
        sys.exit(f"The fixture catalog is not at {FEEDS}. Run this from a checkout of the repository.")

    shown = "127.0.0.1" if options.host in ("0.0.0.0", "") else options.host
    servers = []
    for offset, mode in enumerate(("open", "basic", "digest")):
        servers.append(serve(mode, options.host, options.port + offset, options.port, options.throttle))
        note = "" if mode == "open" else f"   {USERNAME} / {PASSWORD}"
        print(f"{mode:>6}  http://{shown}:{options.port + offset}/opds{note}", flush=True)
    print("Ctrl-C to stop.", flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    for server in servers:
        server.shutdown()


if __name__ == "__main__":
    main()
