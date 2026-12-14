"""Runs the research roof analysis (roof.py) on houses and saves its inputs and answers for the JS port to compare.

  python3 prepare.py roof.py houses.json out/ [limit]
"""
import importlib.util, json, math, os, sys

spec = importlib.util.spec_from_file_location("roof", sys.argv[1])
roof = importlib.util.module_from_spec(spec); spec.loader.exec_module(roof)
houses = json.load(open(sys.argv[2]))
out = sys.argv[3]
limit = int(sys.argv[4]) if len(sys.argv) > 4 else len(houses)
os.makedirs(out, exist_ok=True)

raw = {}
orig_get = roof.get
def get(url, binary=True, tries=4):
    data = orig_get(url, binary, tries)
    if "GetCoverage" in url:
        raw["tiff"] = data
    return data
roof.get = get
roof.picture = lambda *a, **k: None
roof.google = lambda *a, **k: None

manifest = []
for k, house in enumerate(houses[:limit]):
    try:
        res = roof.analyse(house, out)
    except Exception as e:  # noqa
        print("skip", house["address"], e, file=sys.stderr)
        continue
    poly = [roof.TO_UTM.transform(x, y) for x, y in house["polygon"]]
    xs, ys = [p[0] for p in poly], [p[1] for p in poly]
    minx = math.floor((min(xs) - 3) / roof.RES) * roof.RES
    maxy = math.ceil((max(ys) + 3) / roof.RES) * roof.RES
    name = f"h{k:03d}.tif"
    open(os.path.join(out, name), "wb").write(raw["tiff"])
    lon, lat = house["polygon"][0]
    manifest.append({"address": house["address"], "poly": poly, "minx": minx, "maxy": maxy, "tiff": name,
                     "lonlat": [lon, lat], "utm0": list(poly[0]), "python": res["sides"]})
json.dump(manifest, open(os.path.join(out, "manifest.json"), "w"))
print(len(manifest), "houses")
