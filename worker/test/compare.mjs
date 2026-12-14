// Compares the JS roof port with the Python research results saved by prepare.py.
//   node compare.mjs out/
import fs from "node:fs";
import { analyse, readTiff, toUtm, toWgs } from "../src/roof.js";

const dir = process.argv[2];
const houses = JSON.parse(fs.readFileSync(`${dir}/manifest.json`));
const angle = (a, b) => Math.abs(((a - b + 540) % 360) - 180);
let utmErr = 0, backErr = 0, sideMatch = 0, sidePy = 0, tiltD = [], azD = [], panelsPy = 0, panelsJs = 0, exact = 0;
const times = [];
const worst = [];
for (const h of houses) {
  const [lon, lat] = h.lonlat;
  const [x, y] = toUtm(lat, lon);
  utmErr = Math.max(utmErr, Math.hypot(x - h.utm0[0], y - h.utm0[1]));
  const [la, lo] = toWgs(x, y);
  backErr = Math.max(backErr, Math.hypot((la - lat) * 111000, (lo - lon) * 63000));
  const g = readTiff(new Uint8Array(fs.readFileSync(`${dir}/${h.tiff}`)));
  const t0 = performance.now();
  const js = analyse(h.poly, g.z, g.w, g.h, h.minx, h.maxy);
  times.push(performance.now() - t0);
  const big = (s) => s.filter((v) => v.area_m2 >= 10);
  const py = big(h.python), jb = big(js);
  let housePanelsPy = 0, housePanelsJs = 0;
  for (const s of py) {
    sidePy++;
    housePanelsPy += s.panels;
    const m = jb.find((j) => (j.azimuth === null) === (s.azimuth === null) && (s.azimuth === null || angle(j.azimuth, s.azimuth) <= 10) && Math.abs(j.tilt - s.tilt) <= 3);
    if (m) {
      sideMatch++;
      tiltD.push(Math.abs(m.tilt - s.tilt));
      if (s.azimuth !== null) azD.push(angle(m.azimuth, s.azimuth));
    }
  }
  for (const s of jb) housePanelsJs += s.panels;
  panelsPy += housePanelsPy; panelsJs += housePanelsJs;
  if (housePanelsPy === housePanelsJs && py.length === jb.length) exact++;
  worst.push({ a: h.address, py: housePanelsPy, js: housePanelsJs, sp: py.length, sj: jb.length });
}
const pct = (v, q) => { const s = [...v].sort((a, b) => a - b); return s.length ? s[Math.min(s.length - 1, Math.floor(q * s.length))] : 0; };
worst.sort((a, b) => Math.abs(b.py - b.js) - Math.abs(a.py - a.js));
const lines = [
  `houses ${houses.length}; same sides and panels ${exact}`,
  `utm vs pyproj max ${utmErr.toFixed(3)} m, round trip max ${backErr.toFixed(3)} m`,
  `big sides found ${sideMatch}/${sidePy}; tilt diff median ${pct(tiltD, 0.5).toFixed(2)} max ${pct(tiltD, 1).toFixed(2)}; azimuth diff median ${pct(azD, 0.5)} max ${pct(azD, 1)}`,
  `panels python ${panelsPy}, js ${panelsJs}`,
  `js time per house median ${pct(times, 0.5).toFixed(1)} ms, 90% ${pct(times, 0.9).toFixed(1)} ms, max ${pct(times, 1).toFixed(1)} ms`,
  `most different: ${worst.slice(0, 4).map((w) => `${w.a} ${w.sp}/${w.py}p vs ${w.sj}/${w.js}p`).join("; ")}`,
];
for (const l of lines) console.log(l);
fs.writeFileSync(`${dir}/summary.txt`, lines.join("\n") + "\n");
