#!/usr/bin/env python3
"""Generate the CD1000 boot logos (logo.bmp / logo_kernel.bmp).

Rockchip RK3528 U-Boot reads these BMPs by filename via
rockchip_read_resource_file(), decodes them to RGBA8888 and displays them
 centred (logo,mode = "center" in rk3528-cd1000-linux.dts).  Constraints:

  * resolution must match the panel  -> 1920 x 1080 (CD1000 HDMI output)
  * U-Boot MAX_IMAGE_BYTES is 8 MiB  -> use 8-bit indexed colour (~2 MiB),
    matching the factory logo.bmp exactly (Windows 3.x, BI_RGB, bottom-up)
  * logo.bmp and logo_kernel.bmp may be the same image

The design is deliberately simple (flat shapes + system fonts) so the script
is reproducible on any macOS host with the homebrew Pillow installed.

Usage:
    /opt/homebrew/bin/python3 board/logo/generate_logo.py
"""

import os
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:
    sys.exit("Pillow required: /opt/homebrew/bin/python3 -m pip install pillow")

W, H = 1920, 1080
OUT_DIR = os.path.dirname(os.path.abspath(__file__))

# Palette inspired by Alpine Linux: deep blue sky -> lighter blue horizon.
TOP = (10, 30, 52)
BOTTOM = (22, 68, 108)
MOUNTAIN_DARK = (17, 52, 84)
MOUNTAIN_LIGHT = (72, 140, 190)
SNOW = (233, 242, 250)
ACCENT = (120, 190, 235)
TEXT = (238, 246, 252)


def font(size, bold=False):
    candidates = [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf" if bold
        else "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf",
    ]
    for path in candidates:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            continue
    return ImageFont.load_default()


def centered_text(draw, y, text, fnt, fill=TEXT):
    box = draw.textbbox((0, 0), text, font=fnt)
    x = (W - (box[2] - box[0])) // 2 - box[0]
    draw.text((x, y), text, font=fnt, fill=fill)


def main():
    # Vertical gradient background.
    img = Image.new("RGB", (W, H))
    px = img.load()
    for y in range(H):
        t = y / (H - 1)
        r = int(TOP[0] + (BOTTOM[0] - TOP[0]) * t)
        g = int(TOP[1] + (BOTTOM[1] - TOP[1]) * t)
        b = int(TOP[2] + (BOTTOM[2] - TOP[2]) * t)
        for x in range(W):
            px[x, y] = (r, g, b)

    d = ImageDraw.Draw(img)

    # Thin frame, same idea as the factory placeholder.
    d.rectangle([28, 28, W - 29, H - 29], outline=ACCENT, width=2)

    # Wordmark + subtitle at the top.
    centered_text(d, 130, "Alpine Linux", font(150, bold=True))
    centered_text(d, 320, "CD1000  ·  RK3528", font(58))

    # Alpine-style mountain range below the wordmark.
    # Back ridge (lighter, further away), then front ridge (darker).
    cx = W // 2
    base_y = 760
    back = [
        (cx - 560, base_y), (cx - 300, 500), (cx - 150, 630),
        (cx + 60, 430), (cx + 300, 660), (cx + 560, base_y),
    ]
    front = [
        (cx - 470, base_y), (cx - 210, 570), (cx - 70, 680),
        (cx + 130, 520), (cx + 390, base_y),
    ]
    d.polygon(back, fill=MOUNTAIN_LIGHT)
    d.polygon(front, fill=MOUNTAIN_DARK)

    # Snow caps on the two tallest peaks.
    d.polygon(
        [(cx - 300, 500), (cx - 372, 586), (cx - 330, 570),
         (cx - 292, 598), (cx - 252, 572), (cx - 228, 586)],
        fill=SNOW,
    )
    d.polygon(
        [(cx + 60, 430), (cx - 35, 554), (cx + 20, 532),
         (cx + 62, 566), (cx + 112, 530), (cx + 155, 554)],
        fill=SNOW,
    )

    # Small print below the mountains.
    centered_text(d, 855, "alpine linux  /  rk3528-cd1000", font(34))
    centered_text(d, 915, "1920 x 1080", font(30))

    # Quantise to 8-bit indexed colour (256 colours, BI_RGB) like the factory.
    indexed = img.convert("P", palette=Image.Palette.ADAPTIVE, colors=256)

    for name in ("logo.bmp", "logo_kernel.bmp"):
        path = os.path.join(OUT_DIR, name)
        indexed.save(path, format="BMP")
        print(f"wrote {path} ({os.path.getsize(path)} bytes)")

    # Rockchip "logo" GPT partition image.  U-Boot's
    # resource_setup_logo_bmp() (CONFIG_ANDROID_BOOT_IMAGE) scans a partition
    # named "logo" laid out exactly like this:
    #   | raw logo.bmp | pad to 512 | raw logo_kernel.bmp |
    # See the comment above resource_setup_logo_bmp() in
    # arch/arm/mach-rockchip/resource_img.c.  This is the on-device update
    # path; the other path is embedding both BMPs in the resource.img inside
    # an Android bootimg (what the factory firmware does).
    ubmp = os.path.join(OUT_DIR, "logo.bmp")
    kmp = os.path.join(OUT_DIR, "logo_kernel.bmp")
    logo_img = os.path.join(OUT_DIR, "logo.img")
    with open(ubmp, "rb") as f:
        u = f.read()
    with open(kmp, "rb") as f:
        k = f.read()
    padded = u + b"\x00" * ((-len(u)) % 512)
    with open(logo_img, "wb") as f:
        f.write(padded)
        f.write(k)
    print(f"wrote {logo_img} ({os.path.getsize(logo_img)} bytes)")


if __name__ == "__main__":
    main()
