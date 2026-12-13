"""Frames each custom product page's screenshots from the raw ones (the `store-shots` branch).

  python3 cpp/build.py <raw folder>   → store/cpp/<page>/<locale>/<n>-<name>.png"""
import json, os, sys
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(here))
from frame import frame  # noqa: E402

caps = json.load(open(os.path.join(here, "..", "captions.json"), encoding="utf-8"))
raw = sys.argv[1]
for slug in sorted(os.listdir(here)):
    cfg_path = os.path.join(here, slug, "page.json")
    if not os.path.exists(cfg_path):
        continue
    cfg = json.load(open(cfg_path, encoding="utf-8"))
    for loc in cfg["promotionalText"]:
        out = os.path.join(here, slug, loc)
        os.makedirs(out, exist_ok=True)
        for old in os.listdir(out):
            os.remove(os.path.join(out, old))
        for i, name in enumerate(cfg["shots"], 1):
            title, sub = caps[loc][name]
            frame(os.path.join(raw, f"{caps[loc]['raw']}-{name}.png"), os.path.join(out, f"{i}-{name.split('-', 1)[1]}.png"), title, sub)
        print(slug, loc, len(cfg["shots"]))
