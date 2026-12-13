"""Roof sides, their direction and tilt, and how many panels fit, from Danmarks Højdemodel (laser heights, 0.4 m).

  python3 roof.py houses.json out/          (needs DATAFORDELER_APIKEY; GOOGLE_SOLAR_KEY optional)

For each house: heights over its outline (DHM/Overflade via WCS), the slope of every 0.4 m cell from a 3x3 plane
fit, cells grown into roof sides of one direction, each side refitted as a plane, then panels (1.134 x 1.722 m,
30 cm from the side's edges) packed on it in the roof's own plane. A picture per house (spring orthophoto with the
sides and panels drawn) is written for checking by eye; Google's Solar API is asked too when a key is given.
"""
import io, json, math, os, sys, time, urllib.parse, urllib.request
from collections import deque

import numpy as np
from pyproj import Transformer
from scipy import ndimage

TOKEN = os.environ.get("DATAFORDELER_APIKEY", "")   # Datafordeleren API key (DHM and orthophotos live there)
GKEY = os.environ.get("GOOGLE_SOLAR_KEY", "")
RES = 0.4                      # DSM cell, m
PANEL = (1.134, 1.722)         # a common 430 W panel, m
PANEL_KW = 0.43
MARGIN = 0.3                   # kept free along every edge of a roof side, m
FLAT = 7.0                     # degrees: below this a side counts as flat
TO_UTM = Transformer.from_crs("EPSG:4326", "EPSG:25832", always_xy=True)
TO_WGS = Transformer.from_crs("EPSG:25832", "EPSG:4326", always_xy=True)
WCS = "https://wcs.datafordeler.dk/DHMNedboer/dhm_wcs/1.0.0/WCS"
ORTO = "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS"
COVERAGE = None


def get(url, binary=True, tries=4):
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "strom-plus-roof-research/1.0"})
            with urllib.request.urlopen(req, timeout=90) as r:
                data = r.read()
                return data if binary else data.decode()
        except urllib.error.HTTPError as e:
            if e.code in (400, 401, 403, 404):
                raise
            time.sleep(3 * (i + 1))
        except Exception:  # noqa: BLE001
            time.sleep(3 * (i + 1))
    raise RuntimeError("failed " + url.split("token=")[0])


def coverage():
    global COVERAGE
    if COVERAGE:
        return COVERAGE
    caps = get(f"{WCS}?SERVICE=WCS&VERSION=1.0.0&REQUEST=GetCapabilities&apikey={TOKEN}", binary=False)
    import re
    names = re.findall(r"<(?:wcs:)?[Nn]ame>([^<]+)</(?:wcs:)?[Nn]ame>", caps)
    surf = [n for n in names if "overflade" in n.lower()]
    print("WCS coverages:", names, file=sys.stderr)
    COVERAGE = surf[0] if surf else "dhm_overflade"
    return COVERAGE


def dsm(minx, miny, maxx, maxy):
    import tifffile
    w, h = round((maxx - minx) / RES), round((maxy - miny) / RES)
    url = (f"{WCS}?SERVICE=WCS&VERSION=1.0.0&REQUEST=GetCoverage&COVERAGE={coverage()}&CRS=EPSG:25832"
           f"&BBOX={minx},{miny},{maxx},{maxy}&WIDTH={w}&HEIGHT={h}&FORMAT=GTiff&apikey={TOKEN}")
    data = get(url)
    if not data.startswith((b"II", b"MM")):
        raise RuntimeError("WCS: " + data[:300].decode(errors="replace"))
    z = tifffile.imread(io.BytesIO(data)).astype(float)
    if z.ndim == 3:
        z = z[..., 0] if z.shape[-1] < 5 else z[0]
    z[(z < -100) | (z > 500)] = np.nan
    return z


def orto(minx, miny, maxx, maxy, px=0.1):
    w, h = round((maxx - minx) / px), round((maxy - miny) / px)
    url = (f"{ORTO}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=orto_foraar&STYLES=&SRS=EPSG:25832"
           f"&BBOX={minx},{miny},{maxx},{maxy}&WIDTH={w}&HEIGHT={h}&FORMAT=image/jpeg&apikey={TOKEN}")
    from PIL import Image
    return Image.open(io.BytesIO(get(url))).convert("RGB")


def footprint_mask(poly_utm, minx, maxy, shape):
    from matplotlib.path import Path
    h, w = shape
    xs = minx + (np.arange(w) + 0.5) * RES
    ys = maxy - (np.arange(h) + 0.5) * RES
    X, Y = np.meshgrid(xs, ys)
    m = Path(poly_utm).contains_points(np.c_[X.ravel(), Y.ravel()]).reshape(shape)
    return m, X, Y


def local_planes(z):
    """Slope (gx east, gy north, m/m) and fit error of a plane through each 3x3 block."""
    pad = np.pad(z, 1, mode="edge")
    offs = [(di, dj) for di in (-1, 0, 1) for dj in (-1, 0, 1)]
    stack = np.stack([pad[1 + di:1 + di + z.shape[0], 1 + dj:1 + dj + z.shape[1]] for di, dj in offs])
    ex = np.array([dj for _, dj in offs], float) * RES
    ny = np.array([-di for di, _ in offs], float) * RES
    mean = np.nanmean(stack, 0)
    gx = np.tensordot(ex, stack - mean, 1) / (ex @ ex)
    gy = np.tensordot(ny, stack - mean, 1) / (ny @ ny)
    pred = mean + gx * ex[:, None, None] + gy * ny[:, None, None]
    rms = np.sqrt(np.nanmean((stack - pred) ** 2, 0))
    return gx, gy, rms


def normal(gx, gy):
    n = np.stack([-gx, -gy, np.ones_like(gx)], -1)
    return n / np.linalg.norm(n, axis=-1, keepdims=True)


def tilt_az(gx, gy):
    tilt = math.degrees(math.atan(math.hypot(gx, gy)))
    az = (math.degrees(math.atan2(-gx, -gy)) + 360) % 360   # the way the side faces (downhill), 0 = north
    return tilt, az


def grow(valid, nrm, max_angle=12.0):
    lab = np.zeros(valid.shape, int)
    cos_lim = math.cos(math.radians(max_angle))
    k = 0
    order = np.argsort(-(nrm[..., 2] * valid).ravel())    # flattest seeds first is fine; any order works
    for idx in order:
        i, j = divmod(idx, valid.shape[1])
        if not valid[i, j] or lab[i, j]:
            continue
        k += 1
        lab[i, j] = k
        s = nrm[i, j].copy()
        cnt = 1
        q = deque([(i, j)])
        while q:
            a, b = q.popleft()
            for da, db in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                c, d = a + da, b + db
                if 0 <= c < valid.shape[0] and 0 <= d < valid.shape[1] and valid[c, d] and not lab[c, d]:
                    mean = s / np.linalg.norm(s)
                    if nrm[c, d] @ mean >= cos_lim:
                        lab[c, d] = k
                        s += nrm[c, d]
                        cnt += 1
                        q.append((c, d))
    return lab


def fit_plane(X, Y, Z):
    A = np.c_[X - X.mean(), Y - Y.mean(), np.ones_like(X)]
    keep = np.ones(len(Z), bool)
    for _ in range(3):
        coef, *_ = np.linalg.lstsq(A[keep], Z[keep], rcond=None)
        res = np.abs(A @ coef - Z)
        keep = res < max(0.12, 2.5 * np.median(res[keep]))
    return coef, keep, float(np.sqrt(np.mean(res[keep] ** 2)))


def pack(Xs, Ys, tilt, az):
    """How many panels fit on a side given its cells (ground coords), in the side's own plane."""
    t = math.radians(tilt if tilt >= FLAT else 0.0)
    a = math.radians(az)
    f = np.array([math.sin(a), math.cos(a)])            # downhill, horizontal
    hz = np.array([math.cos(a), -math.sin(a)])           # along the side, horizontal
    # each 0.4 m cell sampled 4x4 so the stretched slope leaves no holes
    sub = (np.arange(4) + 0.5) / 4 * RES - RES / 2
    sx, sy = np.meshgrid(sub, sub)
    px = (Xs[:, None] + sx.ravel()[None]).ravel()
    py = (Ys[:, None] + sy.ravel()[None]).ravel()
    u = px * hz[0] + py * hz[1]
    v = (px * f[0] + py * f[1]) / math.cos(t)
    cell = 0.1
    iu = np.floor((u - u.min()) / cell).astype(int)
    iv = np.floor((v - v.min()) / cell).astype(int)
    grid = np.zeros((iv.max() + 1, iu.max() + 1), bool)
    grid[iv, iu] = True
    grid = ndimage.binary_closing(grid, iterations=2)
    grid = ndimage.binary_fill_holes(grid)
    m = int(round(MARGIN / cell))
    free = ndimage.binary_erosion(grid, iterations=m) if m else grid
    if not free.any():
        return 0, None, (u.min(), v.min(), hz, f, t)
    ii = np.pad(free.astype(int), ((1, 0), (1, 0))).cumsum(0).cumsum(1)
    best, best_layout = 0, None
    for pw, ph in (PANEL, PANEL[::-1]):
        w, h = int(round(pw / cell)), int(round(ph / cell))
        if w > free.shape[1] or h > free.shape[0]:
            continue
        for ov in range(0, h, 2):
            for ou in range(0, w, 2):
                rects = []
                for r0 in range(ov, free.shape[0] - h + 1, h):
                    for c0 in range(ou, free.shape[1] - w + 1, w):
                        s = ii[r0 + h, c0 + w] - ii[r0, c0 + w] - ii[r0 + h, c0] + ii[r0, c0]
                        if s == w * h:
                            rects.append((c0 * cell, r0 * cell, w * cell, h * cell))
                if len(rects) > best:
                    best, best_layout = len(rects), rects
    return best, best_layout, (u.min(), v.min(), hz, f, t)


def to_ground(rect, frame, Zfun):
    u0, v0, hz, f, t = frame
    c0, r0, w, h = rect
    out = []
    for du, dv in ((0, 0), (w, 0), (w, h), (0, h)):
        u, v = u0 + c0 + du, v0 + r0 + dv
        d = v * math.cos(t)
        out.append((u * hz[0] + d * f[0], u * hz[1] + d * f[1]))
    return out


def google(lat, lon):
    if not GKEY:
        return None
    url = ("https://solar.googleapis.com/v1/buildingInsights:findClosest?"
           + urllib.parse.urlencode({"location.latitude": lat, "location.longitude": lon, "requiredQuality": "HIGH", "key": GKEY}))
    try:
        d = json.loads(get(url, binary=False))
    except urllib.error.HTTPError as e:
        return {"error": e.code}
    sp = d.get("solarPotential", {})
    return {
        "quality": d.get("imageryQuality"), "imagery_date": d.get("imageryDate"),
        "max_panels": sp.get("maxArrayPanelsCount"), "panel_m": [sp.get("panelWidthMeters"), sp.get("panelHeightMeters")],
        "segments": [{"tilt": s.get("pitchDegrees"), "az": s.get("azimuthDegrees"),
                      "area": s.get("stats", {}).get("areaMeters2")} for s in sp.get("roofSegmentStats", [])],
        "panels_per_segment": _per_segment(sp),
    }


def _per_segment(sp):
    counts = {}
    for p in sp.get("solarPanels", []):
        counts[p.get("segmentIndex", 0)] = counts.get(p.get("segmentIndex", 0), 0) + 1
    return counts


def analyse(house, outdir):
    poly = [TO_UTM.transform(x, y) for x, y in house["polygon"]]
    xs, ys = [p[0] for p in poly], [p[1] for p in poly]
    pad = 3.0
    minx, miny = math.floor((min(xs) - pad) / RES) * RES, math.floor((min(ys) - pad) / RES) * RES
    maxx, maxy = math.ceil((max(xs) + pad) / RES) * RES, math.ceil((max(ys) + pad) / RES) * RES
    z = dsm(minx, miny, maxx, maxy)
    inside, X, Y = footprint_mask(poly, minx, maxy, z.shape)
    inner = ndimage.binary_erosion(inside, iterations=1)
    gx, gy, rms = local_planes(z)
    valid = inner & np.isfinite(z) & (rms < 0.08)
    # the roof, not a tree or a car beside the wall: above the ground around the house
    ring = ndimage.binary_dilation(inside, iterations=6) & ~ndimage.binary_dilation(inside, iterations=2)
    ground = np.nanpercentile(z[ring], 20) if np.isfinite(z[ring]).any() else np.nanmin(z)
    valid &= z > ground + 1.8
    # the house's long side, for laying out panels on flat roofs
    edges = [(math.hypot(b[0] - a[0], b[1] - a[1]), math.degrees(math.atan2(b[0] - a[0], b[1] - a[1])) % 180)
             for a, b in zip(poly, poly[1:] + poly[:1])]
    axis = max(edges)[1] + 90
    nrm = normal(gx, gy)
    lab = grow(valid, nrm)
    # first planes from the clean middle of each side
    planes = []
    for k in range(1, lab.max() + 1):
        sel = lab == k
        if sel.sum() * RES * RES < 3.0:
            continue
        coef, keep, err = fit_plane(X[sel], Y[sel], z[sel])
        planes.append((sel, coef, X[sel].mean(), Y[sel].mean()))
    # then every roof cell (edges, ridge and eaves too, a little past the outline for the overhang) goes to the
    # plane it fits best, if one fits within 15 cm close to where that plane was found
    cand = ndimage.binary_dilation(inside, iterations=2) & np.isfinite(z) & (z > ground + 1.8)

    def residual(coef, mx, my):
        return np.abs(z - (coef[0] * (X - mx) + coef[1] * (Y - my) + coef[2]))

    def assign(planes):
        best = np.full(z.shape, np.inf)
        owner = np.zeros(z.shape, int)
        for n, (sel, coef, mx, my) in enumerate(planes, 1):
            near = ndimage.binary_dilation(sel, iterations=3) & cand
            res = residual(coef, mx, my)
            pn = np.array([-coef[0], -coef[1], 1.0]) / math.sqrt(coef[0] ** 2 + coef[1] ** 2 + 1)
            agree = ((nrm @ pn) > math.cos(math.radians(25))) | (res < 0.06)
            take = near & (res < 0.15) & agree & (res < best)
            best[take] = res[take]
            owner[take] = n
        return owner

    owner = assign(planes)
    # a small "side" that is only the ridge or an edge of bigger sides (its cells fit them too) is not a side
    sizes = [(owner == n).sum() for n in range(1, len(planes) + 1)]
    drop = set()
    for n, (sel, coef, mx, my) in enumerate(planes, 1):
        mine = owner == n
        if not mine.any() or sizes[n - 1] * RES * RES >= 10:
            continue
        others = [residual(c, a, b) for m, (_, c, a, b) in enumerate(planes, 1) if m != n and sizes[m - 1] > sizes[n - 1]]
        if others and (np.min(np.stack(others), 0)[mine] < 0.25).mean() > 0.7:
            drop.add(n)
    if drop:
        planes = [p for n, p in enumerate(planes, 1) if n not in drop]
        owner = assign(planes)
    sides = []
    for n in range(1, len(planes) + 1):
        sel = owner == n
        if sel.sum() * RES * RES < 4.0:
            continue
        coef, keep, err = fit_plane(X[sel], Y[sel], z[sel])
        tilt, az = tilt_az(coef[0], coef[1])
        flat = tilt < FLAT
        area = keep.sum() * RES * RES / math.cos(math.radians(tilt))
        # a flat side gets its panels in rows along the house, not along the noise in its slope
        n_p, layout, frame = pack(X[sel][keep], Y[sel][keep], tilt, axis if flat else az)
        sides.append({
            "tilt": round(tilt, 1), "azimuth": None if flat else round(az) % 360, "facing": "flat" if flat else facing(az),
            "area_m2": round(float(area), 1), "fit_rms_m": round(err, 3), "panels": n_p, "kwp": round(n_p * PANEL_KW, 2),
            "_layout": layout, "_frame": frame, "_cells": (X[sel][keep], Y[sel][keep]),
        })
    sides.sort(key=lambda s: -s["area_m2"])
    # merge into the pair check: a plain gable roof has two big sides facing opposite ways at the same tilt
    big = [s for s in sides if s["area_m2"] >= 10]
    check = None
    if len(big) >= 2 and big[0]["azimuth"] is not None and big[1]["azimuth"] is not None:
        d = abs((big[0]["azimuth"] - big[1]["azimuth"] + 180) % 360 - 180)
        check = {"az_diff": d, "tilt_diff": round(abs(big[0]["tilt"] - big[1]["tilt"]), 1)}
    lon, lat = TO_WGS.transform(sum(xs) / len(xs), sum(ys) / len(ys))
    g = google(lat, lon)
    picture(house, poly, sides, (minx, miny, maxx, maxy), outdir)
    return {
        "address": house["address"], "area": house["area"], "lat": round(lat, 6), "lon": round(lon, 6),
        "footprint_m2": house["footprint_m2"], "osm_roof": house["osm_roof"],
        "sides": [{k: v for k, v in s.items() if not k.startswith("_")} for s in sides],
        "panels_total": sum(s["panels"] for s in sides if s["facing"] not in ("N", "NNE", "NNW")),
        "gable_check": check, "google": g,
    }


def facing(az):
    names = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"]
    return names[int((az + 11.25) // 22.5) % 16]


def colour(az):
    if az is None:
        return (160, 160, 160)
    import colorsys
    r, g, b = colorsys.hsv_to_rgb(az / 360, 0.85, 1)
    return int(r * 255), int(g * 255), int(b * 255)


def picture(house, poly, sides, box, outdir):
    from PIL import ImageDraw, ImageFont
    minx, miny, maxx, maxy = box
    try:
        img = orto(minx, miny, maxx, maxy)
    except Exception as e:  # noqa: BLE001
        print("orto failed", e, file=sys.stderr)
        return
    sc = img.width / (maxx - minx)
    P = lambda x, y: ((x - minx) * sc, (maxy - y) * sc)
    base = img.copy()
    over = img.convert("RGBA")
    layer = __import__("PIL.Image", fromlist=["Image"]).new("RGBA", over.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    d.line([P(*p) for p in poly + poly[:1]], fill=(255, 255, 255, 255), width=2)
    for s in sides:
        col = colour(s["azimuth"])
        cx, cy = s["_cells"]
        for x, y in zip(cx[::2], cy[::2]):
            a, b = P(x - RES / 2, y + RES / 2)
            d.rectangle([a, b, a + RES * sc, b + RES * sc], fill=col + (70,))
        for r in s["_layout"] or []:
            d.polygon([P(*q) for q in to_ground(r, s["_frame"], None)], outline=col + (255,), fill=(20, 30, 60, 120))
        if s["azimuth"] is not None and s["area_m2"] >= 6:
            mx, my = float(np.mean(cx)), float(np.mean(cy))
            a = math.radians(s["azimuth"])
            p0, p1 = P(mx, my), P(mx + 2.0 * math.sin(a), my + 2.0 * math.cos(a))
            d.line([p0, p1], fill=(255, 255, 255, 255), width=4)
            d.ellipse([p1[0] - 5, p1[1] - 5, p1[0] + 5, p1[1] + 5], fill=(255, 255, 255, 255))
            d.text((p0[0] + 6, p0[1] - 22), f'{s["facing"]} {s["tilt"]:.0f}° {s["panels"]}p', fill=(255, 255, 255, 255))
    over = __import__("PIL.Image", fromlist=["Image"]).alpha_composite(over, layer).convert("RGB")
    both = __import__("PIL.Image", fromlist=["Image"]).new("RGB", (img.width * 2 + 10, img.height), "white")
    both.paste(base, (0, 0))
    both.paste(over, (img.width + 10, 0))
    name = "".join(c if c.isalnum() else "_" for c in house["address"])[:60]
    both.save(os.path.join(outdir, f'{house["area"].replace(" ", "_")}-{name}.jpg'), quality=80)


def main():
    houses = json.load(open(sys.argv[1]))
    outdir = sys.argv[2]
    os.makedirs(outdir, exist_ok=True)
    results = []
    for h in houses:
        try:
            r = analyse(h, outdir)
        except Exception as e:  # noqa: BLE001
            r = {"address": h["address"], "area": h["area"], "error": str(e)[:300]}
        results.append(r)
        print(json.dumps({k: r.get(k) for k in ("address", "panels_total", "gable_check", "error")}, ensure_ascii=False), file=sys.stderr)
    json.dump(results, open(os.path.join(outdir, "results.json"), "w"), ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
