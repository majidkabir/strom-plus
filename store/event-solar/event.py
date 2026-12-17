"""In-app event art for the solar page: the app's own roof seen from above, panels on its best
sides, with the sun's light falling on them and the year's power split below (used, stored, sold).
No words, so one picture serves every language. The day version of the smart-home event's night.

  python3 event.py <out folder>   → card.png (1920x1080) and details.png (1080x1920)"""
import os
import random
import sys

SUN = "#ffc83d"
SOUTH = "#f2b51d"   # the plan's south colour
WEST = "#ef7a2a"    # the plan's west colour
USED, STORED, SOLD = "#22b86f", "#27c3d6", "#f2b51d"


def sky(w, h, sx, sy):
    """Deep brand blue, warmed where the sun is."""
    return ('background:radial-gradient(%dpx %dpx at %dpx %dpx,#ffe9a3 0%%,#f6b84a 9%%,#2f6bc4 34%%,#1a4a9a 62%%,#10295f 100%%)'
            % (w * 1.1, h * 1.1, sx, sy))


def sun(x, y, r):
    o = ['<circle cx="%d" cy="%d" r="%d" fill="url(#halo)"/>' % (x, y, r * 3.2),
         '<circle cx="%d" cy="%d" r="%d" fill="%s"/>' % (x, y, r, SUN),
         '<circle cx="%d" cy="%d" r="%d" fill="#fff4c9" opacity=".55"/>' % (x - r * .25, y - r * .25, r * .45)]
    return "".join(o)


def beams(sx, sy, targets):
    """Soft light from the sun onto the panels."""
    o = []
    for (x1, y1), (x2, y2) in targets:
        o.append('<path d="M%d %d L%d %d L%d %d Z" fill="url(#beam)" opacity=".38"/>' % (sx, sy, x1, y1, x2, y2))
    return "".join(o)


def panels(x, y, cols, rows, pw, ph, gap, colour):
    o = []
    for r in range(rows):
        for c in range(cols):
            px, py = x + c * (pw + gap), y + r * (ph + gap)
            o.append('<rect x="%.1f" y="%.1f" width="%.1f" height="%.1f" rx="3" fill="%s"/>' % (px, py, pw, ph, colour))
            o.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="#fff" stroke-opacity=".35" stroke-width="2"/>'
                     % (px + pw / 2, py + 3, px + pw / 2, py + ph - 3))
    return "".join(o)


def roof(x, y, s):
    """An L-shaped house from above, like the app's roof picture: a long south-facing wing and a west wing.
    Origin at the top-left of the house; unit = 1 px at s = 1. Returns the svg and the panel areas (for beams)."""
    o = []
    # lawn around it
    o.append('<rect x="-70" y="-70" width="980" height="620" rx="34" fill="#4f8a3c"/>')
    o.append('<rect x="-70" y="-70" width="980" height="620" rx="34" fill="url(#lawn)"/>')
    # the house: main wing (east-west) and a west wing going south
    body = "M0 120 H260 V0 H840 V330 H260 V470 H0 Z"
    o.append('<path d="%s" fill="#000" opacity=".22" transform="translate(16 18)"/>' % body)
    o.append('<path d="%s" fill="#7d8796"/>' % body)
    # ridge lines: main wing ridge east-west, west wing ridge north-south
    o.append('<path d="M260 165 H840" stroke="#5e6776" stroke-width="6"/>')
    o.append('<path d="M130 120 V470" stroke="#5e6776" stroke-width="6"/>')
    o.append('<path d="%s" fill="none" stroke="#e9eef9" stroke-width="7" stroke-linejoin="round"/>' % body)
    # a skylight on the north slope, left free
    o.append('<rect x="520" y="52" width="70" height="56" rx="6" fill="#9fc3ea" stroke="#e9eef9" stroke-width="4"/>')
    # south slope of the main wing: panels in one block, 40 cm free at the edges
    sp = panels(306, 190, 8, 2, 54, 54 * 1.6 / 1.1 * 0.62, 7, SOUTH)
    o.append(sp)
    # west slope of the west wing: a short column
    o.append(panels(34, 214, 2, 4, 40, 52, 7, WEST))
    svg = '<g transform="translate(%.1f %.1f) scale(%.3f)">%s</g>' % (x, y, s, "".join(o))
    # beam targets in page coordinates: top edge of the south block, and of the west column
    south = ((x + 306 * s, y + 190 * s), (x + (306 + 8 * 61) * s, y + 190 * s))
    west = ((x + 34 * s, y + 214 * s), (x + (34 + 2 * 47) * s, y + 214 * s))
    return svg, [south, west]


def flow(x, y, w, h):
    """The year's power: used at once, stored, sold (the answer card's bar)."""
    parts = [(USED, .19), (STORED, .23), (SOLD, .58)]
    o, cx = [], x
    for colour, share in parts:
        pw = w * share - 8
        o.append('<rect x="%.1f" y="%.1f" width="%.1f" height="%d" rx="%d" fill="%s"/>' % (cx, y, pw, h, h / 2, colour))
        cx += w * share
    return "".join(o)


def specks(w, h, n, seed):
    r = random.Random(seed)
    return "".join('<circle cx="%d" cy="%d" r="%.1f" fill="#fff" opacity="%.2f"/>' % (
        r.uniform(0, w), r.uniform(0, h), r.uniform(1, 2.4), r.uniform(.12, .35)) for _ in range(n))


DEFS = ('<defs>'
        '<radialGradient id="halo"><stop offset="0" stop-color="#ffe08a" stop-opacity=".75"/>'
        '<stop offset=".45" stop-color="#ffc83d" stop-opacity=".22"/><stop offset="1" stop-color="#ffc83d" stop-opacity="0"/></radialGradient>'
        '<linearGradient id="beam" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffe9a3" stop-opacity=".9"/>'
        '<stop offset="1" stop-color="#ffe9a3" stop-opacity=".05"/></linearGradient>'
        '<linearGradient id="lawn" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#6fae52" stop-opacity=".6"/>'
        '<stop offset="1" stop-color="#2f5e2a" stop-opacity=".5"/></linearGradient>'
        '<linearGradient id="foot" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#0b1d47" stop-opacity="0"/>'
        '<stop offset="1" stop-color="#0b1d47" stop-opacity=".85"/></linearGradient>'
        '</defs>')


def page(w, h, bg, svg):
    return ('<html><body style="margin:0;width:%dpx;height:%dpx;overflow:hidden;%s">'
            '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d">%s%s</svg></body></html>' % (w, h, bg, w, h, DEFS, svg))


def card():
    # Apple lays the badge top left and the title over the lower left: keep both clear.
    W, H = 1920, 1080
    sx, sy = 1700, 150
    house, targets = roof(800, 320, 0.90)
    svg = ('<rect x="0" y="%d" width="%d" height="%d" fill="url(#foot)"/>' % (H * .62, W, H * .38)
           + specks(W, H, 40, 11) + house + beams(sx, sy, targets) + flow(866, 820, 840, 30) + sun(sx, sy, 88))
    return W, H, page(W, H, sky(W, H, sx, sy), svg)


def details():
    W, H = 1080, 1920
    sx, sy = 820, 300
    house, targets = roof(90, 760, 0.97)
    svg = ('<rect x="0" y="%d" width="%d" height="%d" fill="url(#foot)"/>' % (H * .70, W, H * .30)
           + specks(W, H, 40, 5) + house + beams(sx, sy, targets) + flow(150, 1330, 780, 30) + sun(sx, sy, 96))
    return W, H, page(W, H, sky(W, H, sx, sy), svg)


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
