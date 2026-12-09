"""Builds the App Store product page header (3840x1646) around the price clock.

  python3 header.py <now.png> <solar-day.png> <out.html> [Now|Nu]
then render out.html at 1920x823, scale 2. Key elements sit in the middle third, which every
orientation keeps."""
import math, sys

def shape(h):
    b = lambda c, w: math.exp(-((h - c) / w) ** 2)
    return (1 + 0.35 * b(8, 1.3) + 0.8 * b(18.5, 1.6) + 0.8 * b(-5.5, 1.6)
            - 0.38 * b(3.5, 2.0) - 0.38 * b(27.5, 2.0) - 0.33 * b(13, 1.8))

G, A, R = "#22b86f", "#f5a623", "#ef4d3c"
CX, CY, INNER, OUTER, W = 960, 404, 176, 330, 7.2

def pt(r, h):
    a = (h - 12) / 24 * 2 * math.pi
    return CX + r * math.sin(a), CY - r * math.cos(a)

def clock(now_h=18.25, cheap_h=1.25):
    vals = [shape(q / 4 + 0.125) for q in range(96)]
    srt = sorted(vals); lo, hi, top, low = srt[32], srt[64], max(vals), min(vals)
    out = []
    length = lambda v: INNER + (OUTER - INNER) * (0.16 + 0.84 * ((v - low) / (top - low)) ** 1.15)
    # cheapest hour wedge, just past its own rays
    reach = max(length(shape(cheap_h + k / 4 + 0.125)) for k in range(4)) + 26
    poly = [pt(reach, cheap_h + i / 8) for i in range(9)] + [pt(INNER - 6, cheap_h + 1 - i / 8) for i in range(9)]
    out.append('<polygon points="%s" fill="#22b86f" opacity="0.30"/>' % " ".join("%.1f,%.1f" % p for p in poly))
    # daylight ring
    for h1, h2, col in ((16.0, 32.5, "#6d7ff0"), (8.5, 16.0, "#ffc93c")):
        pts = [pt(INNER - 18, h1 + (h2 - h1) * i / 80) for i in range(81)]
        out.append('<polyline points="%s" fill="none" stroke="%s" stroke-width="6" stroke-linecap="round"/>'
                   % (" ".join("%.1f,%.1f" % p for p in pts), col))
    sx, sy = pt(INNER - 46, 12); mx, my = pt(INNER - 46, 0)
    out.append('<circle cx="%.1f" cy="%.1f" r="9" fill="#ffc93c"/>' % (sx, sy))
    for k in range(8):
        a = k / 8 * 2 * math.pi
        out.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="#ffc93c" stroke-width="3" stroke-linecap="round"/>'
                   % (sx + 13 * math.cos(a), sy + 13 * math.sin(a), sx + 18 * math.cos(a), sy + 18 * math.sin(a)))
    out.append('<circle cx="%.1f" cy="%.1f" r="9" fill="#aab6ff"/><circle cx="%.1f" cy="%.1f" r="8" fill="#17336f"/>' % (mx, my, mx + 5, my - 3))
    for q, v in enumerate(vals):
        col = G if v < lo else (R if v > hi else A)
        h = q / 4 + 0.125
        L = length(v)
        x1, y1 = pt(INNER + W / 2, h); x2, y2 = pt(L - W / 2, h)
        out.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="%s" stroke-width="%s" stroke-linecap="round"/>' % (x1, y1, x2, y2, col, W))
    ax, ay = pt(INNER - 18, now_h); bx, by = pt(OUTER + 14, now_h)
    out.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="#fff" stroke-width="4" stroke-linecap="round"/>' % (ax, ay, bx, by))
    out.append('<circle cx="%.1f" cy="%.1f" r="11" fill="#fff"/><circle cx="%.1f" cy="%.1f" r="5" fill="#17336f"/>' % (ax, ay, ax, ay))
    px, py = pt(reach + 30, cheap_h + 0.5)
    out.append('<rect x="%.1f" y="%.1f" width="104" height="46" rx="23" fill="#22b86f"/>' % (px - 52, py - 23))
    out.append('<text x="%.1f" y="%.1f" text-anchor="middle" font-size="27" font-weight="800" fill="#fff">01:15</text>' % (px, py + 10))
    out.append('<text x="%d" y="%d" text-anchor="middle" font-size="28" font-weight="600" fill="#c9d6f2">%s</text>' % (CX, CY - 50, NOW_WORD))
    out.append('<text x="%d" y="%d" text-anchor="middle" font-size="104" font-weight="800" fill="#ff6a57" letter-spacing="-2">3,51</text>' % (CX, CY + 34))
    out.append('<text x="%d" y="%d" text-anchor="middle" font-size="28" font-weight="600" fill="#c9d6f2">kr/kWh</text>' % (CX, CY + 78))
    return "".join(out)

def page(now_png, solar_png, now_word="Now"):
    global NOW_WORD
    NOW_WORD = now_word
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="1920" height="823" viewBox="0 0 1920 823" '
           'font-family="Inter Display, Inter, -apple-system, Helvetica">'
           '<defs><radialGradient id="g"><stop offset="0" stop-color="#ef4d3c" stop-opacity=".32"/>'
           '<stop offset="1" stop-color="#ef4d3c" stop-opacity="0"/></radialGradient></defs>'
           '<circle cx="%d" cy="%d" r="260" fill="url(#g)"/>%s</svg>') % (CX, CY, clock())
    phone = ('position:absolute;top:%dpx;%s:%dpx;width:%dpx;border-radius:46px;border:9px solid #0b1430;'
             'transform:rotate(%ddeg);box-shadow:0 40px 80px rgba(3,10,35,.55)')
    return ('<html><body style="margin:0;width:1920px;height:823px;overflow:hidden;'
            'background:radial-gradient(1200px 700px at 50%% 45%%,#1f5aa8 0%%,#163f86 45%%,#0f2357 100%%)">'
            '<div style="position:absolute;inset:0">%s</div>'
            '<img src="%s" style="%s"><img src="%s" style="%s"></body></html>') % (
        svg, now_png, phone % (110, "left", 210, 290, -7), solar_png, phone % (110, "right", 210, 290, 7))

NOW_WORD = "Now"

if __name__ == "__main__":
    # header.py <now.png> <solar-day.png> <out.html> [word for "Now"]
    open(sys.argv[3], "w").write(page(sys.argv[1], sys.argv[2], *(sys.argv[4:5] or ["Now"])))
