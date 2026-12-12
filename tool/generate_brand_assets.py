from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[1]
RES = ROOT / "android" / "app" / "src" / "main" / "res"
SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}

def make_icon(size=1024):
    scale = 2
    n = size * scale
    im = Image.new("RGB", (n, n))
    px = im.load()
    for y in range(n):
        for x in range(n):
            t = (x / n * .58 + y / n * .42)
            px[x, y] = (
                int(5 + 108 * t),
                int(112 - 105 * t),
                int(255 - 20 * t),
            )
    d = ImageDraw.Draw(im)
    # Back cyan conversation bubble.
    d.ellipse((n*.31,n*.13,n*.91,n*.72), fill=(0,202,239))
    d.polygon([(n*.69,n*.61),(n*.91,n*.72),(n*.76,n*.48)], fill=(0,202,239))
    # Main white bubble with tail.
    d.ellipse((n*.09,n*.22,n*.77,n*.80), fill=(255,255,255))
    d.polygon([(n*.19,n*.68),(n*.12,n*.91),(n*.39,n*.77)], fill=(255,255,255))
    # Three typing dots.
    for x in (.30,.43,.56):
        r=n*.032
        d.ellipse((n*x-r,n*.50-r,n*x+r,n*.50+r), fill=(23,53,238))
    # Lock shackle and body, deliberately within adaptive-icon safe area.
    d.arc((n*.58,n*.49,n*.88,n*.82), 180, 360, fill=(255,255,255), width=int(n*.055))
    d.rounded_rectangle((n*.56,n*.66,n*.91,n*.91), radius=int(n*.055), fill=(255,255,255))
    d.ellipse((n*.705,n*.735,n*.765,n*.795), fill=(23,53,238))
    d.polygon([(n*.718,n*.78),(n*.752,n*.78),(n*.77,n*.85),(n*.70,n*.85)], fill=(23,53,238))
    return im.resize((size,size), Image.Resampling.LANCZOS)

icon = make_icon()
for density, size in SIZES.items():
    folder = RES / f"mipmap-{density}"
    folder.mkdir(parents=True, exist_ok=True)
    icon.resize((size,size), Image.Resampling.LANCZOS).save(folder / "ic_launcher.png", optimize=True)
icon.resize((512,512), Image.Resampling.LANCZOS).save(ROOT / "assets" / "chatter-icon.png", optimize=True)
print("Generated Chatter launcher icons for all Android densities and website PNG.")
