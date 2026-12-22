#!/usr/bin/env python3
"""Builds notes.epub, the book links and footnotes are tested against.

    python3 -I make-notes-epub.py [OUT_DIR]

OUT_DIR defaults to the directory this file is in. Every word of the book is
invented here, so none of it is anyone's prose but this repository's. The same
file is read by the Swift and the Kotlin suites.

  ch1.xhtml       "The Lamp Room". Notes the publisher marked, as an EPUB 3
                  book marks them: one paragraph, several paragraphs with a
                  picture, and one in the next file. Web, mail and refused
                  links, and a link to an id with an accent in it.
  ch2.xhtml       "The Ferry". Notes nobody marked, as an EPUB 2 book has them:
                  a raised number that leads to a note that leads back, in this
                  file and in the next. Two passages that refer to each other in
                  words, and a chapter number that leads to a heading that leads
                  back: neither is a note.
  notes.xhtml     The marked endnotes, as a list, and the unmarked ones, as
                  plain paragraphs.
  loose.xhtml     A note in a file that is not in the reading order.

Members are stored, not deflated, and dated alike, so the bytes are legible and
building it twice gives the same file.
"""
import pathlib
import struct
import sys
import zipfile
import zlib

CONTAINER = """<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
"""

OPF = """<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">urn:uuid:5f0f3c0e-0000-4000-8000-00000000d001</dc:identifier>
    <dc:title>The Lamp Room</dc:title>
    <dc:creator>Wren Halloway</dc:creator>
    <dc:language>en</dc:language>
    <meta property="dcterms:modified">2026-12-21T00:00:00Z</meta>
  </metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="css" href="book.css" media-type="text/css"/>
    <item id="plan" href="images/plan.png" media-type="image/png"/>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="notes" href="notes.xhtml" media-type="application/xhtml+xml"/>
    <item id="loose" href="loose.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
    <itemref idref="ch2"/>
    <itemref idref="notes"/>
  </spine>
</package>
"""

CSS = """
.fnanchor { vertical-align: super; font-size: 90%; text-decoration: none }
.footnote { font-size: 90% }
.ship { font-style: italic }
"""


def page(title, body):
    return f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>{title}</title><link rel="stylesheet" type="text/css" href="book.css"/></head>
<body>
{body.strip()}
</body>
</html>
"""


NAV = page("Contents", """
<nav epub:type="toc"><ol>
<li><a href="ch1.xhtml">The Lamp Room</a></li>
<li><a href="ch2.xhtml">The Ferry</a></li>
<li><a href="notes.xhtml">Notes</a></li>
</ol></nav>
""")

CH1 = page("The Lamp Room", """
<h1>The Lamp Room</h1>
<p>The keeper kept forty lamps<sup><a epub:type="noteref" id="r1" href="#n1">1</a></sup> in the room
under the stairs, and trimmed each of them on the evening it was wanted.</p>
<p>Nobody had asked her to. The harbour board<a epub:type="noteref" class="fnanchor" id="r2" href="#n2">2</a>
paid for oil and for wicks, and for a new bucket every second spring, and it had never once paid for
the evenings.</p>
<p>She wrote down what each lamp was for, in a hand so small that the inspector took it for a
pattern in the paper.<a role="doc-noteref" id="r3" href="notes.xhtml#en1">3</a></p>
<aside epub:type="footnote" id="n1">
<p><a href="#r1">1</a>. Forty by her own count. The <i>board</i> counted thirty-eight.</p>
</aside>
<p>The list went on for eleven pages. A copy of it is <a href="https://www.example.org/lamps?page=2#top">on
the museum's page</a>, and the museum will answer a letter sent to
<a href="mailto:keeper@example.org?subject=Lamps&amp;body=Hello">the keeper's desk</a> if it is a short one.</p>
<aside epub:type="footnote" id="n2">
<p><a href="#r2">2</a> The board met on the first Tuesday, in the room above the chandler's.</p>
<p>This is the plan of that room, as the clerk drew it:</p>
<p><img src="images/plan.png" alt="A plan of the board's room"/></p>
<p>The chair by the window was the keeper's. Nobody else would sit in it.</p>
</aside>
<p>There was one lamp she never lit. It stood by <a href="#caf%C3%A9">the door to the café</a>, and a
<a href="javascript:void(0)">thread</a> was tied round its neck, and a <a href="issareader://open">tag</a>
hung from the thread with <a href="http://localhost:8001/">nothing on it</a>, and she would not be asked
about it by <a href="gone.xhtml#who">anyone</a>.</p>
<p id="café">The café had closed the year the ferry stopped, and the smell of it stayed on in the
stair. What the ferry had been is told in <a href="ch2.xhtml">another place</a></p>
""")

CH2 = page("The Ferry", """
<h1 id="ch2"><a href="ch1.xhtml#r3">The Ferry</a></h1>
<p>The ferry was called the <span class="ship">Patient Margaret</span>, and she was forty-one feet
long.<a id="FNanchor_1"/><a class="fnanchor" href="ch2.xhtml#Footnote_1">[1]</a> She crossed on the
hour, unless the hour was foul,<a id="FNanchor_2"/><a class="fnanchor" href="notes.xhtml#Footnote_2">[2]</a>
and she carried whatever was put in her.</p>
<p>The ferryman would take no money for the dead or for the newly married, and he explained why in
<a id="rule-from" href="#rule">the rule he had painted on the shed</a>, though the rain had taken half
of it.</p>
<div class="footnote">
<p><a id="Footnote_1"/><a href="ch2.xhtml#FNanchor_1"><span class="label">[1]</span></a> Forty-one feet and
<i>a hand</i>, by the builder's own stick.</p>
</div>
<p>Water, he used to say, is H<sub>2</sub>O and patience, and on the 3<sup>rd</sup> of every month he
bailed out a bucket of each.</p>
<p>The last crossing was made at dusk<a id="FNanchor_3"/><a class="fnanchor" href="notes.xhtml#Footnote_3">*</a></p>
<p id="rule">The rule on the shed said that a crossing is owed to whoever cannot come back, and it was
read aloud on the last night, when <a href="#rule-from">the ferryman</a> was the one who was carried.</p>
<p>What became of the shed is told in chapter <a id="to-3" href="notes.xhtml#h3">3</a> of a book he never
wrote, and in <a epub:type="noteref" href="loose.xhtml#x1">4</a> notes that were never bound with it.</p>
""")

NOTES = page("Notes", """
<h2 id="h3"><a href="ch2.xhtml#to-3">Notes</a></h2>
<section epub:type="endnotes" role="doc-endnotes">
<ol>
<li id="en1" role="doc-endnote"><p>The inspector's report calls it "a decorative border". <a role="doc-backlink" href="ch1.xhtml#r3">↩︎</a></p></li>
<li id="en2" role="doc-endnote"><p>Nobody has found what this one was a note to.</p></li>
</ol>
</section>
<p class="fn"><a id="Footnote_2"/><a href="ch2.xhtml#FNanchor_2">[2]</a> Foul was anything the ferryman's knee
said it was.</p>
<p class="fn"><a id="Footnote_3"/><a href="ch2.xhtml#FNanchor_3">*</a> At eleven minutes past four, in
December.</p>
""")

LOOSE = page("Loose", """
<p id="x1">4. They were found in the bucket.</p>
""")


def chunk(kind, body):
    return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))


def png(width, height):
    """A plain grey rectangle with a darker frame: a room, drawn from above."""
    rows = b"".join(
        b"\x00" + bytes(
            90 if y < 4 or y >= height - 4 or x < 4 or x >= width - 4 else 220 for x in range(width))
        for y in range(height))
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(rows, 9))
        + chunk(b"IEND", b""))


def main():
    out = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent
    members = [
        ("mimetype", b"application/epub+zip"),
        ("META-INF/container.xml", CONTAINER.encode()),
        ("OEBPS/content.opf", OPF.encode()),
        ("OEBPS/nav.xhtml", NAV.encode()),
        ("OEBPS/book.css", CSS.encode()),
        ("OEBPS/images/plan.png", png(160, 100)),
        ("OEBPS/ch1.xhtml", CH1.encode()),
        ("OEBPS/ch2.xhtml", CH2.encode()),
        ("OEBPS/notes.xhtml", NOTES.encode()),
        ("OEBPS/loose.xhtml", LOOSE.encode()),
    ]
    path = out / "notes.epub"
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as archive:
        for name, body in members:
            info = zipfile.ZipInfo(name, date_time=(2026, 12, 21, 0, 0, 0))
            info.external_attr = 0o644 << 16
            archive.writestr(info, body)
    print(f"{path.name}: {path.stat().st_size} bytes")


if __name__ == "__main__":
    main()
