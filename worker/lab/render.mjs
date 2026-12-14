// node lab/render.mjs /tmp/lab name  -> /tmp/lab/name-out.json (sides + owner grid) for draw.py
import fs from "node:fs";
import { analyse, readTiff, readPngLuminance, OPTS } from "../src/roof.js";
if (process.env.PANEL) OPTS.panel = process.env.PANEL.split("x").map(Number);
if (process.env.GAP) OPTS.margin = Number(process.env.GAP);
const [, , dir, name] = process.argv;
const m = JSON.parse(fs.readFileSync(`${dir}/${name}.json`));
const g = readTiff(new Uint8Array(fs.readFileSync(`${dir}/${name}.tif`)));
const dbg = {};
const lum = fs.existsSync(`${dir}/${name}.png`) ? await readPngLuminance(new Uint8Array(fs.readFileSync(`${dir}/${name}.png`)), g.w, g.h) : null;
const t0 = performance.now();
const sides = analyse(m.parts, g.z, g.w, g.h, m.dsm[0], m.dsm[3], dbg, lum);
const ms = performance.now() - t0;
fs.writeFileSync(`${dir}/${name}-out.json`, JSON.stringify({ sides, owner: Array.from(dbg.owner), sidePlanes: dbg.sidePlanes, skylight: Array.from(dbg.skylight), w: g.w, h: g.h, dsm: m.dsm, photo: m.photo, parts: m.parts, ms, panel: OPTS.panel, gap: OPTS.margin }));
console.log(name, ms.toFixed(1) + " ms");
for (const s of sides) console.log(`  ${s.facing.padEnd(4)} az ${String(s.azimuth).padStart(4)} tilt ${s.tilt.toFixed(1).padStart(5)} area ${s.area_m2.toFixed(1).padStart(6)} panels ${s.panels}`);
