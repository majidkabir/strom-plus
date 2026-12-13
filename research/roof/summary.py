"""Sums up results.json: how often the roof could be read, and how well it agrees with itself and with Google.

  python3 summary.py results.json > summary.md"""
import json, statistics as st, sys

R = json.load(open(sys.argv[1]))
ok = [r for r in R if "sides" in r]
err = [r for r in R if "error" in r]
lines = [f"# Roof sides from Danmarks Højdemodel: {len(R)} houses", ""]
lines.append(f"- Read: {len(ok)}; failed: {len(err)}")
for r in err[:10]:
    lines.append(f"  - {r['address']}: {r['error'][:120]}")
with_sides = [r for r in ok if any(s["area_m2"] >= 10 for s in r["sides"])]
lines.append(f"- With at least one side of 10 m² or more: {len(with_sides)}")
flat = [r for r in ok if r["sides"] and r["sides"][0]["facing"] == "flat"]
lines.append(f"- Largest side flat: {len(flat)}")
g = [r for r in ok if r.get("gable_check")]
good = [r for r in g if abs(r["gable_check"]["az_diff"] - 180) <= 10 and r["gable_check"]["tilt_diff"] <= 3]
lines.append(f"- Two biggest sides face opposite ways (±10°) at the same tilt (±3°): {len(good)} of {len(g)} pitched roofs")
# every pitched side of a gable or hip roof has a twin facing the other way at the same tilt
pitched = [(r, s) for r in ok for s in r["sides"] if s["area_m2"] >= 10 and s["azimuth"] is not None]
twin = sum(1 for r, s in pitched if any(
    t is not s and t["azimuth"] is not None and abs((t["azimuth"] - s["azimuth"]) % 360 - 180) <= 10 and abs(t["tilt"] - s["tilt"]) <= 3
    for t in r["sides"]))
lines.append(f"- Pitched sides (10 m² or more) with a twin facing the other way at the same tilt: {twin} of {len(pitched)}")
rms = sorted(s["fit_rms_m"] for _, s in pitched)
if rms:
    lines.append(f"- How flat the found sides are: median {rms[len(rms) // 2] * 100:.1f} cm off a perfect plane, 90% within {rms[int(.9 * len(rms))] * 100:.1f} cm")
tilts = [r["sides"][0]["tilt"] for r in ok if r["sides"] and r["sides"][0]["facing"] != "flat"]
if tilts:
    lines.append(f"- Tilt of the biggest side: median {st.median(tilts):.0f}°, range {min(tilts):.0f}–{max(tilts):.0f}°")
panels = [r["panels_total"] for r in ok]
if panels:
    lines.append(f"- Panels (not on north sides): median {st.median(panels):.0f}, range {min(panels)}–{max(panels)}")
osm = [r for r in ok if r.get("osm_roof")]
lines.append(f"- Houses whose OpenStreetMap outline says anything about the roof: {len(osm)}")

# Google
gg = [r for r in ok if r.get("google") and r["google"].get("segments")]
if gg:
    lines += ["", f"## Against Google's Solar API ({len(gg)} houses with data)", ""]
    dt, da, ratio = [], [], []
    for r in gg:
        segs = [s for s in r["google"]["segments"] if (s.get("area") or 0) >= 10]
        for s in [x for x in r["sides"] if x["area_m2"] >= 10 and x["azimuth"] is not None]:
            m = min(segs, key=lambda q: abs((q["az"] - s["azimuth"] + 180) % 360 - 180), default=None)
            if m and abs((m["az"] - s["azimuth"] + 180) % 360 - 180) <= 30:
                da.append(abs((m["az"] - s["azimuth"] + 180) % 360 - 180))
                dt.append(abs(m["tilt"] - s["tilt"]))
        gp = r["google"].get("max_panels")
        gw, gh = r["google"].get("panel_m") or (None, None)
        ours = sum(s["panels"] for s in r["sides"])
        if gp and gw and gh and ours:
            ratio.append(ours * 1.134 * 1.722 / (gp * gw * gh))
    if da:
        lines.append(f"- Matched sides: {len(da)}; direction difference median {st.median(da):.0f}°, 90% within {sorted(da)[int(.9 * len(da)) - 1]:.0f}°")
        lines.append(f"- Tilt difference median {st.median(dt):.1f}°, 90% within {sorted(dt)[int(.9 * len(dt)) - 1]:.1f}°")
    if ratio:
        lines.append(f"- Panel area, ours ÷ Google's maximum: median {st.median(ratio):.2f}")
lines += ["", "## Each house", "", "| Area | Address | Sides (facing tilt° m² panels) | Pair check |", "|---|---|---|---|"]
for r in ok:
    sides = "; ".join(f'{s["facing"]} {s["tilt"]:.0f}° {s["area_m2"]:.0f} m² {s["panels"]}' for s in r["sides"] if s["area_m2"] >= 6)
    gc = r.get("gable_check")
    lines.append(f'| {r["area"]} | {r["address"]} | {sides} | {"" if not gc else str(gc["az_diff"]) + "° / " + str(gc["tilt_diff"]) + "°"} |')
print("\n".join(lines))
