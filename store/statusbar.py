"""Sets the status bar clock of a raw 6.9" screenshot (1320x2868) to a 24-hour time.

The simulator draws the status bar time in 12-hour form whatever it is told, so an evening
shot says 6:15 while the app says 18:15. Danish phones show 18:15.
  python3 statusbar.py <png> <HH:MM>   (changes the file in place)"""
import sys
from PIL import Image, ImageDraw, ImageFont

FONT = "/usr/share/fonts/opentype/inter/Inter-Bold.otf"

def fix(path, time):
    im = Image.open(path).convert("RGB")
    bg = im.getpixel((60, 100))
    d = ImageDraw.Draw(im)
    # the clock sits centred at x=271 between y≈75 and y≈120 on a 1320x2868 shot
    d.rectangle([150, 62, 400, 132], fill=bg)
    ink = (0, 0, 0) if sum(bg) > 380 else (255, 255, 255)
    f = ImageFont.truetype(FONT, 60)
    w = d.textlength(time, font=f)
    d.text((271 - w / 2, 97), time, font=f, fill=ink, anchor="lm")
    im.save(path)

if __name__ == "__main__":
    fix(sys.argv[1], sys.argv[2])
