# Draws the icons for CarPrivacy, CallHider and AMScreen.
# Usage: python make_icons.py   (needs Pillow)
# Output per tweak: <name>.png (180px, package managers) and
# <name>/icon.png, icon@2x.png, icon@3x.png (29pt, Settings).

import os
from PIL import Image, ImageDraw

S = 1024  # master size; everything is drawn here and scaled down
HERE = os.path.dirname(os.path.abspath(__file__))
WHITE = (255, 255, 255, 255)


def background(top, bottom):
    img = Image.new("RGBA", (S, S))
    px = img.load()
    for y in range(S):
        t = y / (S - 1)
        row = tuple(round(top[i] + (bottom[i] - top[i]) * t) for i in range(3)) + (255,)
        for x in range(S):
            px[x, y] = row
    mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, S - 1, S - 1), radius=int(S * 0.225), fill=255)
    img.putalpha(mask)
    return img


def mid(top, bottom):
    return tuple((top[i] + bottom[i]) // 2 for i in range(3)) + (255,)


def car(d, bg):
    # front view: cabin, body, headlights, wheels
    d.polygon([(330, 330), (694, 330), (770, 520), (254, 520)], fill=WHITE)
    d.rounded_rectangle((330, 300, 694, 400), radius=50, fill=WHITE)
    d.polygon([(372, 385), (652, 385), (700, 500), (324, 500)], fill=bg)          # windshield
    d.rounded_rectangle((190, 490, 834, 700), radius=70, fill=WHITE)              # body
    d.rounded_rectangle((230, 660, 370, 790), radius=40, fill=WHITE)              # wheels
    d.rounded_rectangle((654, 660, 794, 790), radius=40, fill=WHITE)
    d.ellipse((250, 545, 350, 645), fill=bg)                                      # headlights
    d.ellipse((674, 545, 774, 645), fill=bg)
    d.rounded_rectangle((430, 575, 594, 615), radius=20, fill=bg)                 # grille


def hidden_call(d, bg):
    # handset (arc with two ear pieces) crossed out
    cx, cy, r, w = 512, 700, 330, 120
    d.arc((cx - r, cy - r, cx + r, cy + r), start=205, end=335, fill=WHITE, width=w)
    d.rounded_rectangle((170, 470, 370, 640), radius=60, fill=WHITE)
    d.rounded_rectangle((654, 470, 854, 640), radius=60, fill=WHITE)
    d.line((250, 230, 774, 800), fill=bg, width=150)
    d.line((250, 230, 774, 800), fill=WHITE, width=70)
    for x, y in ((250, 230), (774, 800)):
        d.ellipse((x - 35, y - 35, x + 35, y + 35), fill=WHITE)


def voicemail(d, bg):
    r, w = 165, 78
    for cx in (322, 702):
        d.ellipse((cx - r, 512 - r, cx + r, 512 + r), outline=WHITE, width=w)
    d.rectangle((322, 512 + r - w, 702, 512 + r), fill=WHITE)


ICONS = {
    "CarPrivacy": ((74, 144, 255), (24, 78, 216), car),
    "CallHider":  ((255, 110, 110), (214, 38, 38), hidden_call),
    "AMScreen":   ((60, 214, 150), (5, 140, 100), voicemail),
}

for name, (top, bottom, glyph) in ICONS.items():
    img = background(top, bottom)
    layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    glyph(ImageDraw.Draw(layer), mid(top, bottom))
    art = Image.alpha_composite(img, layer)
    art.putalpha(img.getchannel("A"))

    art.resize((180, 180), Image.LANCZOS).save(os.path.join(HERE, f"{name}.png"))
    os.makedirs(os.path.join(HERE, name), exist_ok=True)
    for suffix, size in (("", 29), ("@2x", 58), ("@3x", 87)):
        art.resize((size, size), Image.LANCZOS).save(os.path.join(HERE, name, f"icon{suffix}.png"))
    print("wrote", name)
