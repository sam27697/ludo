"""ProveFair Ludo store graphics, v3.

The mark is the smiling die (logo C1). Its vector sources and the PNG masters
rendered from them live in assets/brand/; this script only scales and composes
those masters, so the store icon, the feature graphic and the launcher icon
(tool/launcher_icons.py) cannot drift apart. See assets/store/README.md.
"""
import os

from PIL import Image, ImageDraw, ImageFont

_REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_FONT_DIR = os.path.join(_REPO_ROOT, "packages", "ludo_client", "fonts")
_BRAND_DIR = os.path.join(_REPO_ROOT, "assets", "brand")
FONT_WORD = os.path.join(_FONT_DIR, "LilitaOne-Regular.ttf")
FONT_SUB = os.path.join(_FONT_DIR, "Poppins-Medium.ttf")

WORD = (0xFF, 0xFF, 0xFF)
SUB = (0xF3, 0xEC, 0xFF)
SHADOW = (0x1B, 0x05, 0x59)


def master(name, mode="RGB"):
    """One of icon, background or die, from assets/brand/."""
    return Image.open(os.path.join(_BRAND_DIR, name + ".png")).convert(mode)


def make_icon(path, out=512):
    master("icon").resize((out, out), Image.LANCZOS).save(path)
    return path


def make_feature(path, w=1024, h=500):
    s = 2
    W, H = w * s, h * s
    img = master("background").resize((W, W), Image.LANCZOS)
    img = img.crop((0, (W - H) // 2, W, (W + H) // 2))
    die = master("die", "RGBA").resize((int(H * 0.96),) * 2, Image.LANCZOS)
    img.paste(die, (int(W * 0.015), int(H * 0.02)), die)

    d = ImageDraw.Draw(img)
    title = ImageFont.truetype(FONT_WORD, int(H * 0.23))
    sub = ImageFont.truetype(FONT_SUB, int(H * 0.058))
    tx = int(W * 0.44)
    right_limit = W - int(W * 0.045)
    lines = ["Private rooms, played with friends.",
             "Every dice roll can be checked."]
    words = [("ProveFair", int(H * 0.22)), ("Ludo", int(H * 0.45))]
    for text, ty in words:
        d.text((tx, ty + int(H * 0.016)), text, font=title, fill=SHADOW, anchor="lm")
        d.text((tx, ty), text, font=title, fill=WORD, anchor="lm")
    d.text((tx, int(H * 0.69)), lines[0], font=sub, fill=SUB, anchor="lm")
    d.text((tx, int(H * 0.79)), lines[1], font=sub, fill=SUB, anchor="lm")

    # A store banner whose text runs off the right edge is the failure this
    # check exists to make impossible: assert every line fits before saving.
    for text, font in [(t, title) for t, _ in words] + [(l, sub) for l in lines]:
        end = tx + d.textlength(text, font=font)
        if end > right_limit:
            raise SystemExit(
                f"line {text!r} ends at {end}, past the {right_limit} margin")
    img.resize((w, h), Image.LANCZOS).save(path)
    return path


if __name__ == "__main__":
    out = os.path.join(_REPO_ROOT, "assets", "store")
    print(make_icon(os.path.join(out, "icon-512.png")))
    print(make_feature(os.path.join(out, "feature-1024x500.png")))
    # the size that decides whether anyone taps it
    Image.open(os.path.join(out, "icon-512.png")).resize((48, 48), Image.LANCZOS).save(
        os.path.join(out, "icon-48-check.png"))
