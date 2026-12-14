"""python3 lab/draw.py /tmp/lab name -> name-lab.png: photo | sides found | panels"""
import json, sys
from PIL import Image, ImageDraw, ImageFont
d, name = sys.argv[1], sys.argv[2]
o = json.load(open(f"{d}/{name}-out.json"))
photo = Image.open(f"{d}/{name}.jpg").convert("RGB")
P = o["photo"]; W, H = photo.size; S = 3
def px(x, y): return ((x - P[0]) / (P[2] - P[0]) * W * S, (P[3] - y) / (P[3] - P[1]) * H * S)
base = photo.resize((W * S, H * S), Image.LANCZOS)
cols = [(250,184,26),(239,115,38),(214,77,143),(51,179,158),(58,123,213),(150,90,200),(120,200,60),(200,60,60),(90,90,90)]
# sides map
a = base.copy(); dr = ImageDraw.Draw(a, "RGBA"); D = o["dsm"]; RES = 0.4
for i in range(o["h"]):
    for j in range(o["w"]):
        k = o["owner"][i * o["w"] + j]
        if not k: continue
        x0, y0 = px(D[0] + j * RES, D[3] - i * RES); x1, y1 = px(D[0] + (j + 1) * RES, D[3] - (i + 1) * RES)
        if o.get("skylight") and o["skylight"][i * o["w"] + j]:
            x0, y0 = px(D[0] + j * RES, D[3] - i * RES); x1, y1 = px(D[0] + (j + 1) * RES, D[3] - (i + 1) * RES)
            dr.rectangle([x0, y0, x1, y1], fill=(255, 0, 0, 220)); continue
        if k not in o["sidePlanes"]: continue
        c = cols[o["sidePlanes"].index(k) % len(cols)]; dr.rectangle([x0, y0, x1, y1], fill=c + (140,))
b = base.copy(); dr2 = ImageDraw.Draw(b, "RGBA")
def north(s):
    a = s["azimuth"]
    return a is not None and (a >= 292.5 or a <= 67.5)
for k, s in enumerate(o["sides"]):
    for q in s["quads"]:
        dr2.polygon([px(*c) for c in q], fill=((150, 150, 150) if north(s) else cols[k % len(cols)]) + (190,), outline=(0, 0, 0, 160))
for im in (a, b):
    dd = ImageDraw.Draw(im)
    for part in o["parts"]:
        dd.polygon([px(*c) for c in part], outline=(255, 255, 255))
gap = 10; out = Image.new("RGB", (W * S * 3 + gap * 2, H * S + 120), "white")
for n, im in enumerate((base, a, b)): out.paste(im, (n * (W * S + gap), 0))
dt = ImageDraw.Draw(out)
try: f = ImageFont.truetype("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", 15)
except Exception: f = None
y = H * S + 6
for k, s in enumerate(o["sides"]):
    if k >= 6: break
    dt.rectangle([8 + (k % 3) * 300, y + (k // 3) * 24, 22 + (k % 3) * 300, y + 14 + (k // 3) * 24], fill=cols[k % len(cols)])
    dt.text((28 + (k % 3) * 300, y + (k // 3) * 24), f"{s['facing']} {s['tilt']:.0f}°, {s['area_m2']:.0f} m², {s['panels']} panels" + (" (north: not worth it)" if north(s) and s['panels'] else ""), fill="black", font=f)
dt.text((8, y + 60), f"{sum(s['panels'] for s in o['sides'] if not north(s))} panels worth it (red = skylight) of {o['panel'][0]} x {o['panel'][1]} m, {round(o['gap']*100)} cm free at the edges", fill="black", font=f)
out.save(f"{d}/{name}-lab.png")
