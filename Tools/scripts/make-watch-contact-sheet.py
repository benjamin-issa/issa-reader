#!/usr/bin/env python3
"""One contact sheet of every Watch screenshot taken at one size of Watch.

Every picture `scripts/watch-ui-check.sh` collected for a size, in the order
of their names, each under its name, at one scale. The screens of a Watch app
are small and there are many of them, so they are read side by side: a word
cut short, a cover that did not give way, a button under the edge of the
glass, show here and in nothing an accessibility query returns.

Colour is kept exact (no palette, no JPEG): the design's orange and its two
greys are part of what is being looked at.

usage: make-watch-contact-sheet.py <folder of pngs> <out.png> <title>
"""
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

PAPER = (28, 26, 24)
INK = (239, 232, 220)
FAINT = (150, 144, 134)
PANEL_WIDTH = 208
PER_ROW = 9
GAP = 14
CAPTION = 30
HEADER = 54


def font(size: int):
    for candidate in ("/System/Library/Fonts/SFNSMono.ttf",
                      "/System/Library/Fonts/Supplemental/Arial.ttf"):
        try:
            return ImageFont.truetype(candidate, size)
        except OSError:
            continue
    return ImageFont.load_default()


def caption_lines(name: str, limit: int) -> list[str]:
    """A screenshot's name on at most two lines, broken where it has a joint."""
    if len(name) <= limit:
        return [name]
    cut = max(name.rfind(mark, 0, limit) for mark in ".-")
    cut = cut + 1 if cut > limit // 3 else limit
    return [name[:cut], name[cut:cut + limit]]


def main(source: Path, out: Path, title: str) -> int:
    shots = sorted(source.glob("*.png"), key=lambda path: path.stem.lower())
    if not shots:
        print(f"no screenshots in {source}", file=sys.stderr)
        return 1

    panels = []
    for shot in shots:
        image = Image.open(shot).convert("RGB")
        height = round(image.height * PANEL_WIDTH / image.width)
        panels.append((shot.stem, image.resize((PANEL_WIDTH, height), Image.LANCZOS)))
    panel_height = max(panel.height for _, panel in panels)

    rows = (len(panels) + PER_ROW - 1) // PER_ROW
    width = GAP + PER_ROW * (PANEL_WIDTH + GAP)
    height = HEADER + rows * (CAPTION + panel_height + GAP) + GAP
    sheet = Image.new("RGB", (width, height), PAPER)
    draw = ImageDraw.Draw(sheet)
    draw.text((GAP, 16), title, fill=INK, font=font(22))
    count = f"{len(panels)} screens"
    draw.text((width - GAP - draw.textlength(count, font=font(14)), 22), count, fill=FAINT, font=font(14))

    small = font(11)
    for index, (name, panel) in enumerate(panels):
        x = GAP + (index % PER_ROW) * (PANEL_WIDTH + GAP)
        y = HEADER + (index // PER_ROW) * (CAPTION + panel_height + GAP)
        for line, text in enumerate(caption_lines(name, 30)):
            draw.text((x, y + line * 13), text, fill=INK, font=small)
        sheet.paste(panel, (x, y + CAPTION))

    out.parent.mkdir(parents=True, exist_ok=True)
    sheet.save(out, optimize=True)
    print(f"  {len(panels)} screens -> {out}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 4:
        print("usage: make-watch-contact-sheet.py <folder of pngs> <out.png> <title>", file=sys.stderr)
        raise SystemExit(2)
    raise SystemExit(main(Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]))
