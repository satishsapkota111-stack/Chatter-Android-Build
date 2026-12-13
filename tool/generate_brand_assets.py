from pathlib import Path
from PIL import Image, ImageDraw, ImageFont, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "android" / "app" / "src" / "main" / "res"
SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}

NAVY = (16, 27, 61)
DEEP = (8, 19, 45)
TEAL = (18, 207, 196)
BLUE = (22, 139, 255)
CORAL = (255, 152, 107)
WHITE = (255, 255, 255)

def gradient(size, top=NAVY, bottom=DEEP):
    image = Image.new("RGB", (size, size))
    pixels = image.load()
    for y in range(size):
        for x in range(size):
            t = min(1.0, (x / size) * .38 + (y / size) * .62)
            pixels[x, y] = tuple(int(top[i] * (1-t) + bottom[i] * t) for i in range(3))
    return image

def make_icon(size=1024):
    s = size
    im = gradient(s)
    d = ImageDraw.Draw(im)
    # Soft blue halo behind the mark.
    halo = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    hd = ImageDraw.Draw(halo)
    hd.ellipse((s*.14, s*.12, s*.88, s*.86), fill=(18, 116, 230, 72))
    halo = halo.filter(ImageFilter.GaussianBlur(s*.09))
    im = Image.alpha_composite(im.convert("RGBA"), halo)
    d = ImageDraw.Draw(im)
    # Two overlapping message bubbles.
    d.rounded_rectangle((s*.10, s*.25, s*.54, s*.68), radius=int(s*.15), fill=TEAL)
    d.polygon([(s*.18,s*.61),(s*.12,s*.78),(s*.34,s*.67)], fill=TEAL)
    d.rounded_rectangle((s*.46, s*.25, s*.90, s*.68), radius=int(s*.15), fill=BLUE)
    d.polygon([(s*.82,s*.61),(s*.89,s*.78),(s*.66,s*.67)], fill=BLUE)
    # White folded ribbon forms a bold M across both bubbles.
    d.polygon([(s*.13,s*.23),(s*.28,s*.23),(s*.50,s*.47),(s*.72,s*.23),(s*.87,s*.23),
               (s*.87,s*.34),(s*.73,s*.34),(s*.50,s*.59),(s*.27,s*.34),(s*.13,s*.34)], fill=WHITE)
    # Conversation dots.
    for cx in (.25, .37, .63, .75):
        r = s*.018
        d.ellipse((s*cx-r,s*.52-r,s*cx+r,s*.52+r), fill=WHITE)
    # Warm three-ray accent.
    d.line((s*.69,s*.12,s*.68,s*.18), fill=CORAL, width=int(s*.025))
    d.line((s*.77,s*.09,s*.75,s*.16), fill=CORAL, width=int(s*.025))
    d.line((s*.84,s*.13,s*.80,s*.19), fill=CORAL, width=int(s*.025))
    # Teal-to-blue lower orbit.
    d.arc((s*.04,s*.48,s*.97,s*.96), 8, 165, fill=TEAL, width=int(s*.035))
    return im.convert("RGB").resize((size, size), Image.Resampling.LANCZOS)

def font(size, bold=False):
    candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf",
    ]
    for candidate in candidates:
        if Path(candidate).exists():
            return ImageFont.truetype(candidate, size)
    return ImageFont.load_default()

def make_feature_graphic():
    width, height = 1024, 500
    image = Image.new("RGB", (width, height))
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            t = min(1.0, .55 * x / width + .45 * y / height)
            pixels[x, y] = tuple(int(NAVY[i] * (1-t) + (17, 83, 139)[i] * t) for i in range(3))
    draw = ImageDraw.Draw(image)
    draw.ellipse((720, -130, 1160, 310), fill=(16, 80, 145))
    draw.ellipse((790, 260, 1110, 570), fill=(13, 105, 130))
    icon = make_icon(390)
    image.paste(icon, (590, 55))
    draw = ImageDraw.Draw(image)
    draw.text((62, 52), "MICKEY CHATBOX", font=font(23, True), fill=(18, 207, 196))
    draw.text((62, 137), "Conversations,", font=font(54, True), fill=WHITE)
    draw.text((62, 205), "made personal.", font=font(54, True), fill=WHITE)
    draw.rounded_rectangle((66, 316, 265, 323), radius=4, fill=CORAL)
    draw.text((64, 354), "Your chats. Your space.", font=font(25, True), fill=(208, 229, 250))
    return image

icon = make_icon()
for density, size in SIZES.items():
    folder = RES / f"mipmap-{density}"
    folder.mkdir(parents=True, exist_ok=True)
    icon.resize((size, size), Image.Resampling.LANCZOS).save(folder / "ic_launcher.png", optimize=True)
assets = ROOT / "assets"
assets.mkdir(parents=True, exist_ok=True)
icon.resize((512, 512), Image.Resampling.LANCZOS).save(assets / "chatter-icon.png", optimize=True)
store = ROOT / "store"
store.mkdir(parents=True, exist_ok=True)
icon.resize((512, 512), Image.Resampling.LANCZOS).convert("RGBA").save(store / "google-play-icon-512.png", optimize=True)
make_feature_graphic().save(store / "google-play-feature-graphic.png", optimize=True)
print("Generated Mickey Chatbox navy/teal launcher icons, Play Store icon, and feature graphic.")
