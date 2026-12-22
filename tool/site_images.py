#!/usr/bin/env python3
"""Writes packages/ludo_server/lib/src/site_images.dart.

The server ships as one compiled binary, so the icon and share image of
provefair.app live in its source as base64. Run from the repository root
after a change to assets/brand/ or assets/store/:

    python3 tool/site_images.py
"""

import base64
import io
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / 'packages/ludo_server/lib/src/site_images.dart'


def png(image):
    data = io.BytesIO()
    image.save(data, 'PNG', optimize=True)
    return data.getvalue()


def constant(name, doc, data):
    text = base64.b64encode(data).decode()
    lines = [text[i:i + 72] for i in range(0, len(text), 72)]
    body = '\n'.join(f"  '{line}'" for line in lines)
    return f'/// {doc}\nfinal Uint8List {name} = base64Decode(\n{body},\n);\n'


def main():
    master = Image.open(ROOT / 'assets/brand/icon.png').convert('RGB')
    # A small icon needs the die larger than the store icon draws it.
    side = master.width
    cut = round(side * 0.06)
    tight = master.crop((cut, cut, side - cut, side - cut))

    ico = io.BytesIO()
    tight.resize((48, 48), Image.LANCZOS).save(
        ico, 'ICO', sizes=[(16, 16), (32, 32), (48, 48)])

    # Link previews use 1200x630. The feature graphic is 1024x500: scale it to
    # the height and trim the sides, which carry only background.
    feature = Image.open(
        ROOT / 'assets/store/feature-1024x500.png').convert('RGB')
    width = round(feature.width * 630 / feature.height)
    left = (width - 1200) // 2
    share = feature.resize((width, 630), Image.LANCZOS).crop(
        (left, 0, left + 1200, 630))
    share_data = io.BytesIO()
    share.save(share_data, 'JPEG', quality=86, optimize=True)

    parts = [
        '// Written by tool/site_images.py from assets/; change it there.\n\n'
        "import 'dart:convert';\nimport 'dart:typed_data';\n",
        constant('siteFaviconIco', '`/favicon.ico`: 16, 32 and 48 px.',
                 ico.getvalue()),
        constant('siteIconPng', '`/icon-192.png`.',
                 png(tight.resize((192, 192), Image.LANCZOS))),
        constant('siteShareJpg', '`/share.jpg`: 1200x630, for link previews.',
                 share_data.getvalue()),
    ]
    OUT.write_text('\n'.join(parts))
    for name, data in (('ico', ico.getvalue()), ('share', share_data.getvalue())):
        print(name, len(data))


if __name__ == '__main__':
    main()
