"""In-app event art: the price clock's cheapest hour linked to a house whose dishwasher and car
start by themselves. No words, so one picture serves every language.

  python3 event.py <out folder>   → card.png (1920x1080) and details.png (1080x1920)"""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "header"))
import header  # noqa: E402

BG = ('background:radial-gradient(%dpx %dpx at %d%% %d%%,#1f5aa8 0%%,#163f86 45%%,#0f2357 100%%)')
G = "#22b86f"


def clock_group(x, y, s, word):
    header.NOW_WORD = word
    glow = ('<circle cx="%d" cy="%d" r="300" fill="url(#g)"/>' % (header.CX, header.CY))
    return '<g transform="translate(%.1f %.1f) scale(%.3f) translate(%d %d)">%s%s</g>' % (
        x, y, s, -header.CX, -header.CY, glow, header.clock())


def house(x, y, s):
    """A house with a running dishwasher, a charger and a car plugged in; origin at the ground, left."""
    o = []
    line = 'stroke="#c9d6f2" stroke-width="7" stroke-linecap="round" stroke-linejoin="round" fill="none"'
    # ground
    o.append('<line x1="-60" y1="0" x2="760" y2="0" stroke="#6f86c4" stroke-width="5" stroke-linecap="round" opacity=".55"/>')
    # house body and roof
    o.append('<path d="M20 0 V-230 L190 -360 L360 -230 V0" fill="#12306d" %s/>' % line)
    # window with warm light and the dishwasher inside
    o.append('<rect x="80" y="-200" width="220" height="170" rx="16" fill="#ffd36b" opacity=".16"/>')
    o.append('<rect x="80" y="-200" width="220" height="170" rx="16" %s/>' % line)
    o.append('<rect x="135" y="-170" width="110" height="120" rx="12" fill="#e9eef9"/>')
    o.append('<rect x="135" y="-170" width="110" height="26" rx="10" fill="#b9c6e6"/>')
    o.append('<circle cx="222" cy="-157" r="6" fill="%s"/>' % G)
    for k in range(3):  # water drops: it is running
        o.append('<path d="M%d -110 q8 14 0 22 q-8 -8 0 -22z" fill="#5aa8ff"/>' % (160 + k * 30))
    # charger post
    o.append('<rect x="420" y="-170" width="54" height="170" rx="14" fill="#e9eef9"/>')
    o.append('<rect x="432" y="-150" width="30" height="40" rx="6" fill="%s"/>' % G)
    o.append('<path d="M450 -146 l-10 18 h10 l-6 16 l16 -22 h-10 l6 -12z" fill="#fff"/>')
    # cable to the car
    o.append('<path d="M474 -90 C 520 -90, 520 -40, 560 -62" stroke="#0b1430" stroke-width="9" fill="none" stroke-linecap="round"/>')
    # car (side view)
    o.append('<path d="M540 -28 V-70 Q544 -88 566 -92 L610 -96 Q640 -140 690 -142 L742 -142 Q780 -140 800 -100 '
             'L836 -94 Q860 -88 862 -64 V-28 Z" fill="#e9eef9"/>')
    o.append('<path d="M626 -98 Q650 -128 690 -130 L712 -130 L712 -98 Z M724 -98 L724 -130 L740 -130 Q768 -128 784 -98 Z" fill="#163f86"/>')
    for cx in (600, 800):
        o.append('<circle cx="%d" cy="-26" r="30" fill="#0b1430"/><circle cx="%d" cy="-26" r="12" fill="#8fa3d6"/>' % (cx, cx))
    # battery filling on the car
    o.append('<rect x="660" y="-78" width="80" height="30" rx="8" fill="none" stroke="#163f86" stroke-width="5"/>')
    o.append('<rect x="667" y="-71" width="48" height="16" rx="4" fill="%s"/>' % G)
    return '<g transform="translate(%.1f %.1f) scale(%.3f)">%s</g>' % (x, y, s, "".join(o))


def link(points):
    """A dotted green curve from the cheapest hour to the house: start, two control points, end."""
    d = "M%s C%s %s %s" % tuple(points)
    return ('<path d="%s" fill="none" stroke="%s" stroke-width="8" stroke-dasharray="2 22" stroke-linecap="round"/>' % (d, G))


DEFS = ('<defs><radialGradient id="g"><stop offset="0" stop-color="#22b86f" stop-opacity=".30"/>'
        '<stop offset="1" stop-color="#22b86f" stop-opacity="0"/></radialGradient></defs>')


def stars(w, h, n, seed=7):
    import random
    r = random.Random(seed)
    return "".join('<circle cx="%d" cy="%d" r="%.1f" fill="#fff" opacity="%.2f"/>' % (
        r.uniform(0, w), r.uniform(0, h * 0.55), r.uniform(1.2, 2.6), r.uniform(.25, .7)) for _ in range(n))


def card():
    W, H = 1920, 1080
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" font-family="Inter Display, Inter">%s%s%s%s%s</svg>' % (
        W, H, DEFS, stars(W, H, 60),
        clock_group(560, 430, 1.05, ""),
        link(["500,700", "760,930", "1000,900", "1120,790"]),
        house(1120, 880, 0.88)))
    return W, H, ('<html><body style="margin:0;width:%dpx;height:%dpx;overflow:hidden;%s">%s</body></html>'
                  % (W, H, BG % (1400, 900, 40, 40), svg))


def details():
    W, H = 1080, 1920
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" font-family="Inter Display, Inter">%s%s%s%s%s</svg>' % (
        W, H, DEFS, stars(W, H, 50, 3),
        clock_group(540, 560, 1.1, ""),
        link(["404,875", "470,1010", "260,1080", "325,1190"]),
        house(150, 1560, 0.95)))
    return W, H, ('<html><body style="margin:0;width:%dpx;height:%dpx;overflow:hidden;%s">%s</body></html>'
                  % (W, H, BG % (900, 1300, 50, 30), svg))


if __name__ == "__main__":
    from playwright.sync_api import sync_playwright
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    with sync_playwright() as p:
        b = p.chromium.launch()
        for name, (w, h, html) in (("card", card()), ("details", details())):
            pg = b.new_page(viewport={"width": w, "height": h})
            pg.set_content(html)
            pg.screenshot(path=os.path.join(out, name + ".png"))
        b.close()
