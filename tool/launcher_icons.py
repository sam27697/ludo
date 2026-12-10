"""Android launcher icon generator, built on top of tool/store_graphics.py.

Both scripts scale the same masters in assets/brand/, so the launcher icon
and the store icon are the same mark.

It writes two kinds of resource:

- An adaptive icon (mipmap-anydpi-v26/ic_launcher.xml plus a background and
  foreground PNG per density) for API 26 and up. Android composes the two
  layers at 108dp square and only guarantees the centre 66dp is visible, so
  the foreground die is kept inside that 66dp safe zone rather than filling
  the layer. The background's gradient spans the centre 72dp, the part a
  launcher shows, so it keeps the store icon's colours.
- Legacy full-bleed raster icons at the five existing mipmap-<density>
  densities, for API 24 and 25, which do not support adaptive icons and are
  not masked.

Run with no arguments from anywhere; it locates the repository root from its
own file path, not from the current working directory:

    /usr/bin/python3 tool/launcher_icons.py

Running it twice writes the same bytes both times.
"""
import math
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(HERE)

sys.path.insert(0, HERE)
from store_graphics import make_icon, master  # noqa: E402

from PIL import Image

RES_DIR = os.path.join(
    REPO_ROOT, "packages", "ludo_client", "android", "app", "src", "main", "res"
)

# API 24/25 fallback: the store icon at each mipmap density.
LEGACY_SIZES = {
    "mdpi": 48,
    "hdpi": 72,
    "xhdpi": 96,
    "xxhdpi": 144,
    "xxxhdpi": 192,
}

# API 26+ adaptive icon layers, 108dp square at each density's scale factor
# (mdpi 1x, hdpi 1.5x, xhdpi 2x, xxhdpi 3x, xxxhdpi 4x).
ADAPTIVE_SIZES = {
    "mdpi": 108,
    "hdpi": 162,
    "xhdpi": 216,
    "xxhdpi": 324,
    "xxxhdpi": 432,
}

# How far the die reaches from the centre of the 108dp layer, as a fraction of
# the layer's width. Only the centre 66dp is guaranteed visible, a radius of
# 33/108 = 0.306, so every corner of the die stays inside any launcher mask.
FOREGROUND_RADIUS = 0.30


def _mipmap_dir(density):
    d = os.path.join(RES_DIR, f"mipmap-{density}")
    os.makedirs(d, exist_ok=True)
    return d


def make_legacy_icon(density, out):
    path = os.path.join(_mipmap_dir(density), "ic_launcher.png")
    return make_icon(path, out)


def make_background(density, out):
    path = os.path.join(_mipmap_dir(density), "ic_launcher_background.png")
    master("background").resize((out, out), Image.LANCZOS).save(path)
    return path


def make_foreground(density, out):
    """The die, centred on the layer and scaled so that its farthest opaque
    pixel sits FOREGROUND_RADIUS of the layer's width from the centre."""
    die = master("die", "RGBA")
    box = die.getchannel("A").getbbox()
    cx, cy = (box[0] + box[2]) / 2, (box[1] + box[3]) / 2
    alpha = die.getchannel("A").resize((256, 256), Image.BOX)
    k = die.width / 256
    px = alpha.load()
    reach = max(
        math.hypot((x + 0.5) * k - cx, (y + 0.5) * k - cy)
        for y in range(256) for x in range(256) if px[x, y] > 8
    )
    half = reach / FOREGROUND_RADIUS / 2
    layer = die.transform(
        (out * 4, out * 4), Image.EXTENT,
        (cx - half, cy - half, cx + half, cy + half), Image.BICUBIC,
    )
    path = os.path.join(_mipmap_dir(density), "ic_launcher_foreground.png")
    layer.resize((out, out), Image.LANCZOS).save(path)
    return path


ADAPTIVE_ICON_XML = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
</adaptive-icon>
"""


def make_adaptive_icon_xml():
    d = os.path.join(RES_DIR, "mipmap-anydpi-v26")
    os.makedirs(d, exist_ok=True)
    path = os.path.join(d, "ic_launcher.xml")
    with open(path, "w") as f:
        f.write(ADAPTIVE_ICON_XML)
    return path


def main():
    written = []
    for density, out in LEGACY_SIZES.items():
        written.append(make_legacy_icon(density, out))
    for density, out in ADAPTIVE_SIZES.items():
        written.append(make_background(density, out))
        written.append(make_foreground(density, out))
    written.append(make_adaptive_icon_xml())
    for path in written:
        print(path)


if __name__ == "__main__":
    main()
