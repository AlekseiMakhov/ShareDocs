#!/usr/bin/env python3
"""The ShareDocs app icon: a sheet of paper goes into a folder that stands for another Mac.

Writes two Icon Composer documents into Apps/ShareDocs/Resources: AppIcon.icon for Release and AppIconDebug.icon, the
same icon on orange, so the two copies are easy to tell apart. Layers are flat SVG on the 1024-point canvas; macOS adds
the glass, the shadows, the rounded mask and the dark, tinted and clear looks.

Usage: python3 Tools/icon/make_icon.py  (stdlib only; with Xcode 26 it also renders previews into build/icon)
"""

import json
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "Apps/ShareDocs/Resources"
PREVIEWS = ROOT / "build/icon"

BLUE = "srgb:0.07843,0.47059,0.96471,1.00000"
ORANGE = "srgb:0.94118,0.45098,0.07843,1.00000"
WHITE, SKY, INK = "#FFFFFF", "#9FCEFF", "#1470E6"
DARK_ARROW = "srgb:1.00000,1.00000,1.00000,1.00000"


def rounded(x, y, width, height, r):
    """A rectangle with round corners as a path."""
    return (
        f"M{x + r},{y} H{x + width - r} a{r},{r} 0 0 1 {r},{r} V{y + height - r} a{r},{r} 0 0 1 {-r},{r} "
        f"H{x + r} a{r},{r} 0 0 1 {-r},{-r} V{y + r} a{r},{r} 0 0 1 {r},{-r} Z"
    )


def svg(*paths):
    body = "\n".join(f'  <path d="{d}" fill="{fill}"/>' for d, fill in paths)
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n{body}\n</svg>\n'


# The back of the folder with its tab, the sheet between, the front of the folder and an arrow that points into it.
BACK = (
    "M236,300 H410 a48,48 0 0 1 36,16 L478,352 a48,48 0 0 0 36,16 H788 a56,56 0 0 1 56,56 V744 a56,56 0 0 1 -56,56 "
    "H236 a56,56 0 0 1 -56,-56 V356 a56,56 0 0 1 56,-56 Z"
)
SHEET = rounded(312, 196, 400, 480, 44)
LINES = [rounded(372, 262, 280, 36, 18), rounded(372, 334, 280, 36, 18), rounded(372, 406, 180, 36, 18)]
FRONT = rounded(148, 470, 728, 354, 64)
ARROW = (
    "M512,744 a34,34 0 0 1 -24,-10 L388,634 a34,34 0 0 1 48,-48 L478,628 V540 a34,34 0 0 1 68,0 V628 L588,586 "
    "a34,34 0 0 1 48,48 L536,734 a34,34 0 0 1 -24,10 Z"
)

# Front to back, as Icon Composer lists them. A layer with `shadow` begins a group, one without joins the group before it:
# an icon may have four groups at most.
LAYERS = [
    ("arrow", svg((ARROW, INK)), {"dark": DARK_ARROW, "glass": False, "shadow": ("none", 0), "translucency": None}),
    ("front", svg((FRONT, WHITE)), {"glass": True, "shadow": ("neutral", 0.5), "translucency": 0.2}),
    ("lines", svg(*((line, SKY) for line in LINES)), {"glass": False, "shadow": ("neutral", 0.4), "translucency": None}),
    ("sheet", svg((SHEET, WHITE)), {"glass": True}),
    ("back", svg((BACK, SKY)), {"glass": True, "shadow": ("neutral", 0.3), "translucency": 0.4}),
]


def document(background):
    groups = []
    for name, _, look in LAYERS:
        layer = {"glass": look["glass"], "image-name": f"{name}.svg", "name": name}
        if "dark" in look:
            layer["fill-specializations"] = [{"appearance": "dark", "value": {"solid": look["dark"]}}]
        if "shadow" not in look:
            groups[-1]["layers"].append(layer)
            continue
        kind, opacity = look["shadow"]
        groups.append(
            {
                "layers": [layer],
                "shadow": {"kind": kind, "opacity": opacity},
                "translucency": {"enabled": look["translucency"] is not None, "value": look["translucency"] or 0.5},
            }
        )
    return {
        "fill": {"automatic-gradient": background},
        "groups": groups,
        "supported-platforms": {"squares": ["macOS"]},
    }


def write(name, background):
    bundle = RESOURCES / f"{name}.icon"
    shutil.rmtree(bundle, ignore_errors=True)
    (bundle / "Assets").mkdir(parents=True)
    for layer, image, _ in LAYERS:
        (bundle / "Assets" / f"{layer}.svg").write_text(image)
    (bundle / "icon.json").write_text(json.dumps(document(background), indent=2) + "\n")
    return bundle


def preview(bundle):
    developer = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()
    tool = Path(developer).parent / "Applications/Icon Composer.app/Contents/Executables/ictool"
    if not tool.exists():
        return
    PREVIEWS.mkdir(parents=True, exist_ok=True)
    for rendition in ("Default", "Dark"):
        subprocess.run(
            [tool, bundle, "--export-image", "--output-file", PREVIEWS / f"{bundle.stem}-{rendition}.png",
             "--platform", "macOS", "--rendition", rendition, "--width", "512", "--height", "512", "--scale", "1"],
            check=True, capture_output=True)


for name, background in (("AppIcon", BLUE), ("AppIconDebug", ORANGE)):
    preview(write(name, background))
