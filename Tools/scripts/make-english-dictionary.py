#!/usr/bin/env python3
"""Build the Android app's English dictionary from Open English WordNet.

Android has no system dictionary an app can show, so Look Up there reads its
own: every word, phrase and definition in Open English WordNet 2026, with the
examples and the links between words left out. Apple's platforms bring their
own dictionary and ship none of this.

    curl -LO https://github.com/globalwordnet/english-wordnet/releases/download/2026-edition/english-wordnet-2026.zip
    python3 -I Tools/scripts/make-english-dictionary.py english-wordnet-2026.zip

The download is 9,620,739 bytes, published 11 December 2026, and its SHA-256
is `SOURCE_SHA256` below: the script reads nothing from any other file. It
opens the zip as data and extracts nothing.

Two files are written, both committed:

- `Android/app/src/main/assets/Dictionary/english-wordnet-2026.dict`, the
  dictionary, read by `app/lookup/EnglishDictionary.kt`;
- `Android/app/src/main/assets/Licences/EnglishWordNet-NOTICE.txt`, where it
  came from, what was changed, and the source's own licence word for word,
  shown on the licences screen.

The same zip gives the same bytes, for the same zlib: deflate promises what a
stream unpacks to and not which stream is written. `--check` unpacks the
committed file and compares what is in it instead, with any zlib.

The file, every number big-endian, every "varint" seven bits to a byte with
the lowest first:

    header   magic "IWND", u16 version, u16 edition, u32 words, u32 glosses,
             u16 glosses to a block, u16 word blocks, u16 gloss blocks,
             u16 zero, u32 length of the index, u32 CRC-32 of the header up to
             here and the index together
    index    for each word block: u32 offset in the file, u32 packed length,
             u32 unpacked length, u8 length and bytes of its first word;
             for each gloss block: the same three numbers
    blocks   each a zlib stream, so each carries its own checksum

A word block is words in byte order, each written as what it adds to the one
before it:

    u8 bytes shared with the word before, u8 length and bytes of the rest,
    u8 flags: 1 noun, 2 verb, 4 adjective, 8 adverb, 16 irregular form,
              32 has capitals, 64 is also written another way,
    varint of the capitals, bit n for character n (flag 32),
    for each part of speech: u8 senses, and a varint gloss number for each,
    u8 count, then for each base form: u8 part of speech (1, 2, 4 or 8), u8
              length and bytes (flag 16),
    the same again, from the flags on, for the next way it is written (flag 64)

A word with and without capitals is two words to a reader: "cat" is an animal
and "CAT" a way of taking X-rays. WordNet's index has them as one, in lower
case, with either's meanings first. So the ways a word is written each keep
their own senses here, in the order WordNet first has them, and the app shows
the one the page has.

A gloss block is definitions in WordNet's own order, each a varint length and
UTF-8: definition n is number n % (glosses to a block) in block n / (the same).
"""

import argparse
import hashlib
import re
import struct
import sys
import unicodedata
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "Android" / "app" / "src" / "main" / "assets"
DICTIONARY = ASSETS / "Dictionary" / "english-wordnet-2026.dict"
NOTICE = ASSETS / "Licences" / "EnglishWordNet-NOTICE.txt"

SOURCE_URL = "https://github.com/globalwordnet/english-wordnet/releases/download/2026-edition/english-wordnet-2026.zip"
SOURCE_SHA256 = "8a53511788bc8c93192bb4abb27a9a0bc257cebe09bfece2a1f6b364d350fb20"

MAGIC = b"IWND"
VERSION = 2
EDITION = 2026
#: What a block unpacks to, at most, before one more entry is added to it.
WORD_BLOCK = 16 * 1024
GLOSSES_PER_BLOCK = 192

#: The parts of speech in the order the file has them, with the bit each has
#: in an entry's flags.
PARTS = (("noun", 1), ("verb", 2), ("adj", 4), ("adv", 8))
IRREGULAR = 16
CAPITALS = 32
ANOTHER_SPELLING = 64


def varint(value: int) -> bytes:
    out = bytearray()
    while True:
        low = value & 0x7F
        value >>= 7
        out.append(low | (0x80 if value else 0))
        if not value:
            return bytes(out)


def plain(lemma: str) -> str:
    """A WordNet lemma as the reader's file spells it: spaces, and no accents.

    Seven of them have one ("señor"), and all but two are listed without it as
    well. A book may write either, so the app takes the accents off what it
    looks up and the two spellings are one word here.
    """
    letters = unicodedata.normalize("NFKD", lemma.replace("_", " "))
    return "".join(letter for letter in letters if not unicodedata.combining(letter))


#: The words the 2026 edition classifies a pronoun with, after its meaning:
#: "there" is "a location other than here; that place; location, medial
#: pronoun; demonstrative pronoun, location; quantifier: ...".
PRONOUN_CLASSES = frozenset(
    "another demonstrative determiner distal dual elective entity existential kind location medial negative object "
    "other plural pronoun proximal quantifier singular thing universal".split()
)


def definition(gloss: str) -> str:
    """A gloss without its examples.

    WordNet writes `the meaning; "an example"; "another"`, so the meaning ends
    at the first quotation that starts a part of its own. A quotation inside
    the meaning, which one definition has, does not. Nor do the notes that
    classify a pronoun belong to its meaning, or the punctuation left before
    an example that is gone.
    """
    example = re.search(r'(?:^|;\s*)"', gloss)
    first, *rest = (gloss[: example.start()] if example else gloss).split(";")
    rest = [part for part in rest if not PRONOUN_CLASSES.issuperset(re.findall(r"[^\W\d_]+", part))]
    return ";".join([first, *rest]).strip().rstrip(";:,")


class Source:
    """The files of the release, read out of the zip."""

    def __init__(self, path: Path):
        data = path.read_bytes()
        digest = hashlib.sha256(data).hexdigest()
        if digest != SOURCE_SHA256:
            sys.exit(f"{path} is not the 2026 edition this was written for (SHA-256 {digest})")
        self.zip = zipfile.ZipFile(path)

    def read(self, name: str) -> bytes:
        return self.zip.read(f"oewn2026/{name}")

    def licence(self) -> str:
        """The licence every data file opens with, less the line numbers that keep WordNet's own tools off it."""
        texts = set()
        for part, _ in PARTS:
            header = [line for line in self.read(f"data.{part}").decode("utf-8").splitlines() if line.startswith("  ")]
            texts.add("\n".join(re.sub(r"^\s*\d+ ?", "", line).rstrip() for line in header))
        # The four differ only in how the lines are numbered, if at all.
        if len(texts) != 1:
            sys.exit("the data files do not agree about their licence")
        return texts.pop().strip("\n") + "\n"


def parse(source: Source):
    """The words with their senses, and the definitions the senses number."""
    glosses: list[str] = []
    words: dict[str, dict] = {}
    for part, bit in PARTS:
        numbers: dict[int, int] = {}
        members: dict[int, list[str]] = {}
        data = source.read(f"data.{part}")
        at = 0
        while at < len(data):
            end = data.index(b"\n", at)
            line = data[at:end]
            if line.strip() and not line.startswith(b"  "):
                fields, gloss = line.decode("utf-8").split("|", 1)
                fields = fields.split()
                meaning = definition(gloss)
                if not meaning:
                    sys.exit(f"no definition at {part} {at}")
                numbers[at] = len(glosses)
                glosses.append(meaning)
                # Lemmas in the data file keep their capitals; the index has
                # them in lower case. An adjective may be marked with where it
                # stands: "ablaze(p)".
                count = int(fields[3], 16)
                members[at] = [re.sub(r"\((?:a|p|ip)\)$", "", fields[4 + 2 * i]) for i in range(count)]
            at = end + 1
        for line in source.read(f"index.{part}").decode("utf-8").splitlines():
            if not line.strip() or line.startswith("  "):
                continue
            fields = line.split()
            lemma, senses = fields[0], int(fields[2])
            offsets = [int(offset) for offset in fields[-senses:]]
            key = plain(lemma)
            word = words.setdefault(key, {"spellings": {}, "bases": []})
            for offset in offsets:
                written = [plain(member) for member in members[offset] if member.lower() == lemma]
                # A meaning listed with and without capitals is the plain word's.
                spelling = key if key in written or not written else written[0]
                known = word["spellings"].setdefault(spelling, {}).setdefault(bit, [])
                if numbers[offset] not in known:
                    known.append(numbers[offset])
    for part, bit in PARTS:
        for line in source.read(f"{part}.exc").decode("ascii").splitlines():
            inflected, *bases = line.split()
            for base in bases:
                known = words.get(plain(base))
                # "saw saw" says a word is its own base form, which is no news,
                # and a base WordNet does not define has nothing to show.
                if base == inflected or not known or not any(bit in senses for senses in known["spellings"].values()):
                    continue
                entry = words.setdefault(plain(inflected), {"spellings": {}, "bases": []})
                if (bit, plain(base)) not in entry["bases"]:
                    entry["bases"].append((bit, plain(base)))
    return words, glosses


def capitals(key: str, display: str) -> int:
    if display == key:
        return 0
    if len(display) != len(key):
        sys.exit(f"{display!r} is not {key!r} with capitals")
    # The reader keeps them in 64 bits. A name longer than that keeps the
    # capitals of its first 63 characters.
    return sum(1 << i for i, letter in enumerate(display[:63]) if letter != key[i])


def word_entry(previous: bytes, key: str, word: dict) -> bytes:
    raw = key.encode("ascii")
    shared = 0
    while shared < min(len(previous), len(raw), 255) and previous[shared] == raw[shared]:
        shared += 1
    rest = raw[shared:]
    out = bytearray((shared, len(rest))) + rest
    # A word that is only a form of another has no senses, and is written once.
    spellings = list(word["spellings"].items()) or [(key, {})]
    for number, (written, parts) in enumerate(spellings):
        bases = word["bases"] if number == 0 else []
        upper = capitals(key, written)
        out.append(
            sum(parts)
            | (IRREGULAR if bases else 0)
            | (CAPITALS if upper else 0)
            | (ANOTHER_SPELLING if number + 1 < len(spellings) else 0)
        )
        if upper:
            out += varint(upper)
        for _, bit in PARTS:
            senses = parts.get(bit)
            if senses:
                out.append(len(senses))
                for sense in senses:
                    out += varint(sense)
        if bases:
            out.append(len(bases))
            for bit, base in bases:
                out += bytes((bit, len(base))) + base.encode("ascii")
    return bytes(out)


def blocks(words: dict, glosses: list[str]):
    """Each word block with its first word, and each gloss block, unpacked."""
    word_blocks: list[tuple[str, bytes]] = []
    first, body, previous = "", bytearray(), b""
    for key in sorted(words, key=lambda k: k.encode("ascii")):
        if len(body) >= WORD_BLOCK:
            word_blocks.append((first, bytes(body)))
            body, previous = bytearray(), b""
        if not body:
            first = key
        body += word_entry(previous, key, words[key])
        previous = key.encode("ascii")
    word_blocks.append((first, bytes(body)))
    gloss_blocks = []
    for at in range(0, len(glosses), GLOSSES_PER_BLOCK):
        body = bytearray()
        for gloss in glosses[at : at + GLOSSES_PER_BLOCK]:
            raw = gloss.encode("utf-8")
            body += varint(len(raw)) + raw
        gloss_blocks.append(bytes(body))
    return word_blocks, gloss_blocks


HEADER = struct.Struct(">4sHHIIHHHHI")


def build(words: dict, glosses: list[str]) -> bytes:
    word_blocks, gloss_blocks = blocks(words, glosses)
    packed_words = [zlib.compress(raw, 9) for _, raw in word_blocks]
    packed_glosses = [zlib.compress(raw, 9) for raw in gloss_blocks]
    index_length = sum(13 + len(first) for first, _ in word_blocks) + 12 * len(gloss_blocks)
    at = HEADER.size + 4 + index_length
    index = bytearray()
    for (first, raw), packed in zip(word_blocks, packed_words):
        index += struct.pack(">IIIB", at, len(packed), len(raw), len(first)) + first.encode("ascii")
        at += len(packed)
    for raw, packed in zip(gloss_blocks, packed_glosses):
        index += struct.pack(">III", at, len(packed), len(raw))
        at += len(packed)
    header = HEADER.pack(
        MAGIC, VERSION, EDITION, len(words), len(glosses), GLOSSES_PER_BLOCK,
        len(word_blocks), len(gloss_blocks), 0, len(index),
    )
    checksum = struct.pack(">I", zlib.crc32(header + index))
    return header + checksum + bytes(index) + b"".join(packed_words) + b"".join(packed_glosses)


def unpacked(file: bytes) -> list[tuple[str, bytes]]:
    """What is in a dictionary file, whichever zlib packed it."""
    *_, word_blocks, gloss_blocks, _, index_length = HEADER.unpack_from(file)
    at, out = HEADER.size + 4, []
    for number in range(word_blocks + gloss_blocks):
        offset, packed, _ = struct.unpack_from(">III", file, at)
        at += 12
        first = ""
        if number < word_blocks:
            first = file[at + 1 : at + 1 + file[at]].decode("ascii")
            at += 1 + file[at]
        out.append((first, zlib.decompress(file[offset : offset + packed])))
    return out


def notice(source: Source, words: int, glosses: int) -> str:
    return f"""Open English WordNet 2026
Copyright 2026 by the Open English Wordnet team

WordNet 3.1 Copyright 2011 by Princeton University. All rights reserved.

The definitions Look Up shows come from Open English WordNet 2026
(https://en-word.net), made by the Open English WordNet team from Princeton
University's WordNet (https://wordnet.princeton.edu). It is used under the
Creative Commons Attribution 4.0 International License:
https://creativecommons.org/licenses/by/4.0/

Taken from
{SOURCE_URL}
whose SHA-256 is
{SOURCE_SHA256}

Changed for this app: only the words, their definitions, their order and the
lists of irregular forms are kept, {words:,} words and phrases and {glosses:,}
definitions. The examples, the notes that classify a pronoun and the links
between words are left out, the meanings a word has with capitals are listed
apart from those it has without, and what is kept is packed into one file.

The source's own licence, word for word:

{source.licence()}"""


def main() -> None:
    parser = argparse.ArgumentParser(description="Build the Android app's English dictionary.")
    parser.add_argument("zip", type=Path, help="english-wordnet-2026.zip, as downloaded")
    parser.add_argument("--check", action="store_true", help="compare the committed files instead of writing them")
    arguments = parser.parse_args()
    source = Source(arguments.zip)
    words, glosses = parse(source)
    file = build(words, glosses)
    text = notice(source, sum(1 for word in words.values() if word["spellings"]), len(glosses))
    if arguments.check:
        if unpacked(DICTIONARY.read_bytes()) != unpacked(file):
            sys.exit(f"{DICTIONARY.name} does not hold what this script writes")
        if NOTICE.read_text(encoding="utf-8") != text:
            sys.exit(f"{NOTICE.name} is not what this script writes")
        print("the committed dictionary and notice are what this script writes")
        return
    DICTIONARY.parent.mkdir(parents=True, exist_ok=True)
    DICTIONARY.write_bytes(file)
    NOTICE.write_text(text, encoding="utf-8")
    print(f"{len(words):,} words and forms, {len(glosses):,} definitions, {len(file):,} bytes")
    print(f"SHA-256 {hashlib.sha256(file).hexdigest()} with zlib {zlib.ZLIB_RUNTIME_VERSION}")


if __name__ == "__main__":
    main()
