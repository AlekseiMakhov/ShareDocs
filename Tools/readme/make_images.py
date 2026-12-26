#!/usr/bin/env python3
"""The pictures of README.md: the real panel with invented people and files.

The debug app draws its panel into files (SD_DEMO, SD_SHOT in DebugTools.swift); this script puts them on a background.
The Finder menu comes from the mockup in Figma, saved as docs/images/finder-menu.png.

Usage: make build && python3 Tools/readme/make_images.py  (needs Pillow)
"""

import os
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
APP = ROOT / "build/DerivedData/Build/Products/Debug/ShareDocs Debug.app/Contents/MacOS/ShareDocs Debug"
IMAGES = ROOT / "docs/images"

TOP, BOTTOM = (168, 204, 237), (217, 227, 242)  # the background of the mockups
MARGIN, RADIUS, ARROW = 72, 36, 22


def background(size):
    column = Image.new("RGB", (1, size[1]))
    for y in range(size[1]):
        part = y / max(size[1] - 1, 1)
        column.putpixel((0, y), tuple(round(a + (b - a) * part) for a, b in zip(TOP, BOTTOM)))
    return column.resize(size).convert("RGBA")


def popover(state, folder):
    """The panel with the popover's body around it, on a transparent canvas."""
    file = Path(folder) / f"{state}.png"
    subprocess.run([APP], env={**os.environ, "SD_DEMO": state, "SD_SHOT": str(file)}, check=True, timeout=20,
                   stderr=subprocess.DEVNULL)
    panel = Image.open(file).convert("RGBA")
    width, height = panel.width + 2 * MARGIN, panel.height + 2 * MARGIN
    shape = Image.new("L", (width, height), 0)
    draw = ImageDraw.Draw(shape)
    draw.rounded_rectangle((MARGIN, MARGIN, width - MARGIN, height - MARGIN), RADIUS, fill=255)
    middle = width // 2
    draw.polygon([(middle - ARROW, MARGIN), (middle, MARGIN - ARROW), (middle + ARROW, MARGIN)], fill=255)
    shadow = Image.new("RGBA", shape.size, (20, 40, 80, 0))
    shadow.putalpha(shape.filter(ImageFilter.GaussianBlur(26)).point(lambda a: a * 0.35))
    body = Image.new("RGBA", shape.size, (246, 249, 254, 0))
    body.putalpha(shape)
    result = Image.alpha_composite(shadow, body)
    result.alpha_composite(panel, (MARGIN, MARGIN))
    return result


def scene(pictures, name):
    """Pictures side by side, their tops on one line."""
    size = (sum(p.width for p in pictures) - MARGIN * (len(pictures) - 1), max(p.height for p in pictures))
    canvas = background(size)
    x = 0
    for picture in pictures:
        canvas.alpha_composite(picture, (x, 0))
        x += picture.width - MARGIN
    corners = Image.new("L", size, 0)
    ImageDraw.Draw(corners).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), 28, fill=255)
    canvas.putalpha(corners)
    canvas.save(IMAGES / name, optimize=True)


with tempfile.TemporaryDirectory() as folder:
    scene([popover("asking", folder), popover("moving", folder)], "transfer.png")
    scene([popover("welcome", folder), popover("code", folder)], "first-start.png")
Image.open(ROOT / "build/icon/AppIcon-Default.png").resize((256, 256), Image.LANCZOS).save(
    IMAGES / "icon.png", optimize=True)
