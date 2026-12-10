# Store graphics

Both images here are generated. The generator is `tool/store_graphics.py`,
which composes the logo masters in `assets/brand/`. To regenerate:

    python3 tool/store_graphics.py

The script fills these Play Console main-store-listing fields:

- `icon-512.png`: **App icon**. 512x512 PNG, full bleed, no rounding or
  masking applied here (Play does that itself on upload).
- `feature-1024x500.png`: **Feature graphic**. 1024x500 PNG.

`icon-48-check.png` is not uploaded anywhere. It is the icon downscaled to
48x48, the size that decides whether anyone taps it.

## The mark

Version 3 is the smiling die: a white die turned to show three faces, its
smile a green check mark for the rolls a player can verify. Versions 1 and 2
drew the board and then a four-pip die in the seat colours; the board read as
another company's mark at icon size, and neither had a character of its own.
The same die is the mascot on the home screen
(`packages/ludo_client/assets/brand/`).

## Sources

`assets/brand/` holds each master twice: the SVG is the source, the PNG is the
SVG rendered in a browser and is what the scripts read.

- `icon`: the full icon, 640-unit square.
- `die`: the die and its shadow on transparency.
- `background`: the gradient, with a margin around the same 640 units so that
  an adaptive icon's visible centre shows the icon's own colours.

Ground `#FF5A9A` to `#8A2BFF` to `#3410D8`; die edge `#D8C4FF`; side `#A06BFF`
to `#7A35F5`; eyes `#1A0648`; smile `#00B84A` to `#16E06B`.

The wordmark is set in Lilita One and the two lines under it in Poppins. The
script fails if a line of text would cross the banner's right margin.

## Launcher icon

`tool/launcher_icons.py` reads the same masters and writes the adaptive icon
(`mipmap-anydpi-v26/ic_launcher.xml` plus a background and foreground per
density) and the legacy `ic_launcher.png` at each density:

    python3 tool/launcher_icons.py
