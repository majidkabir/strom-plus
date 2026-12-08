"""Frames raw 6.9" screenshots (1320x2868) with a caption for the App Store."""
import sys, os
from PIL import Image, ImageDraw, ImageFont, ImageFilter

W, H = 1320, 2868
FONT = "/usr/share/fonts/opentype/inter/InterDisplay-Bold.otf"
SUB = "/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf"
GREEN = (30, 158, 87)

def frame(src, out, title, sub, top=(232, 247, 238), bottom=(250, 252, 250)):
    bg = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(bg)
    for y in range(H):
        t = y / H
        d.line([(0, y), (W, y)], fill=tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)))
    # caption
    f = ImageFont.truetype(FONT, 92)
    fs = ImageFont.truetype(SUB, 50)
    def lines(text, font, width):
        words, out, cur = text.split(), [], ""
        for w in words:
            test = (cur + " " + w).strip()
            if d.textlength(test, font=font) <= width: cur = test
            else: out.append(cur); cur = w
        out.append(cur); return out
    y = 150
    for ln in lines(title, f, W - 160):
        d.text(((W - d.textlength(ln, font=f)) / 2, y), ln, font=f, fill=(20, 24, 22)); y += 110
    y += 10
    for ln in lines(sub, fs, W - 200):
        d.text(((W - d.textlength(ln, font=fs)) / 2, y), ln, font=fs, fill=GREEN); y += 64
    # phone shot, scaled, rounded, with shadow
    shot = Image.open(src).convert("RGB")
    top_y = y + 60
    scale = min((H - top_y - 40) / shot.height, (W - 200) / shot.width)
    sw, sh = int(shot.width * scale), int(shot.height * scale)
    shot = shot.resize((sw, sh), Image.LANCZOS)
    r = int(110 * scale)
    mask = Image.new("L", (sw, sh), 0); ImageDraw.Draw(mask).rounded_rectangle([0, 0, sw - 1, sh - 1], r, fill=255)
    x = (W - sw) // 2
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([x - 6, top_y + 14, x + sw + 6, top_y + sh + 24], r, fill=(0, 0, 0, 70))
    shadow = shadow.filter(ImageFilter.GaussianBlur(28))
    bg = Image.alpha_composite(bg.convert("RGBA"), shadow).convert("RGB")
    border = Image.new("RGB", (sw + 16, sh + 16), (24, 26, 28))
    bmask = Image.new("L", (sw + 16, sh + 16), 0); ImageDraw.Draw(bmask).rounded_rectangle([0, 0, sw + 15, sh + 15], r + 8, fill=255)
    bg.paste(border, (x - 8, top_y - 8), bmask)
    bg.paste(shot, (x, top_y), mask)
    bg.save(out, optimize=True)

if __name__ == "__main__":
    frame(*sys.argv[1:5])
