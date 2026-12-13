"""Picks houses with an address across Denmark from OpenStreetMap: building outline + its address.

  python3 addresses.py out.json [per_area]

Areas are fixed (towns, suburbs and countryside in every region) and the pick within each is seeded, so a
rerun gives the same houses."""
import json, random, sys, time, urllib.parse, urllib.request

AREAS = [  # name, south, west, north, east
    ("Gentofte", 55.740, 12.540, 55.760, 12.575),
    ("Lyngby", 55.765, 12.480, 55.785, 12.515),
    ("Roskilde", 55.635, 12.060, 55.655, 12.100),
    ("Køge", 55.450, 12.165, 55.470, 12.200),
    ("Holbæk", 55.705, 11.690, 55.725, 11.730),
    ("Odense", 55.380, 10.340, 55.400, 10.380),
    ("Svendborg", 55.050, 10.590, 55.070, 10.630),
    ("Aarhus Risskov", 56.185, 10.215, 56.205, 10.250),
    ("Vejle", 55.700, 9.515, 55.720, 9.555),
    ("Herning", 56.130, 8.960, 56.150, 9.000),
    ("Esbjerg", 55.480, 8.430, 55.500, 8.470),
    ("Aalborg", 57.030, 9.880, 57.050, 9.920),
    ("Thisted", 56.950, 8.680, 56.970, 8.720),
    ("Rønne", 55.090, 14.700, 55.110, 14.740),
]
HOUSE = "house|detached|semidetached_house|terrace|farm|residential|bungalow"
OVERPASS = "https://overpass-api.de/api/interpreter"


def overpass(q):
    for attempt in range(5):
        try:
            data = urllib.parse.urlencode({"data": q}).encode()
            req = urllib.request.Request(OVERPASS, data=data, headers={"User-Agent": "strom-plus-roof-research/1.0"})
            return json.load(urllib.request.urlopen(req, timeout=180))
        except Exception as e:  # noqa: BLE001
            print("overpass retry", attempt, e, file=sys.stderr)
            time.sleep(20 * (attempt + 1))
    raise RuntimeError("overpass failed")


def inside(pt, poly):
    x, y = pt
    c = False
    for (x1, y1), (x2, y2) in zip(poly, poly[1:] + poly[:1]):
        if (y1 > y) != (y2 > y) and x < (x2 - x1) * (y - y1) / (y2 - y1) + x1:
            c = not c
    return c


def area_m2(poly):
    import math
    lat0 = sum(p[1] for p in poly) / len(poly)
    kx, ky = 111320 * math.cos(math.radians(lat0)), 110540
    pts = [(x * kx, y * ky) for x, y in poly]
    return abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(pts, pts[1:] + pts[:1]))) / 2


def pick(per_area):
    out = []
    for name, s, w, n, e in AREAS:
        q = f"""[out:json][timeout:120];
(way["building"~"^({HOUSE})$"]({s},{w},{n},{e}););out geom;
node["addr:housenumber"]["addr:street"]({s},{w},{n},{e});out;"""
        res = overpass(q)
        ways = [el for el in res["elements"] if el["type"] == "way" and len(el.get("geometry", [])) >= 4]
        nodes = [el for el in res["elements"] if el["type"] == "node"]
        rng = random.Random(name)
        rng.shuffle(ways)
        got = 0
        for wy in ways:
            poly = [(g["lon"], g["lat"]) for g in wy["geometry"]][:-1]
            a = area_m2(poly)
            if not 60 <= a <= 400:
                continue
            tags = wy.get("tags", {})
            addr = None
            if "addr:street" in tags and "addr:housenumber" in tags:
                addr = tags
            else:
                hits = [nd for nd in nodes if inside((nd["lon"], nd["lat"]), poly)]
                if len(hits) == 1:
                    addr = hits[0]["tags"]
            if not addr:
                continue
            out.append({
                "area": name, "osm_way": wy["id"], "footprint_m2": round(a, 1),
                "address": f'{addr["addr:street"]} {addr["addr:housenumber"]}, {addr.get("addr:postcode", "")} {addr.get("addr:city", "")}'.strip(),
                "polygon": poly,
                "osm_roof": {k: v for k, v in tags.items() if k.startswith("roof:")},
            })
            got += 1
            if got >= per_area:
                break
        print(name, got, "of", len(ways), "buildings", file=sys.stderr)
        time.sleep(5)
    return out


if __name__ == "__main__":
    houses = pick(int(sys.argv[2]) if len(sys.argv) > 2 else 9)
    json.dump(houses, open(sys.argv[1], "w"), ensure_ascii=False, indent=1)
    print(len(houses), "houses", file=sys.stderr)
