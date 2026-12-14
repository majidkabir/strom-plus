// Roof lab: saves the raw inputs of /v1/roof (GeoDanmark parts, DSM, aerial photo) for places, so the analysis
// can be tried locally without deploying. Needs DATAFORDELER_APIKEY.   node fetch.mjs places.txt out/
import fs from "node:fs";
import { pickHouse, toUtm, RES } from "../src/roof.js";
const key = process.env.DATAFORDELER_APIKEY, [, , list, out] = process.argv;
fs.mkdirSync(out, { recursive: true });
const WCS = "https://wcs.datafordeler.dk/DHMNedboer/dhm_wcs/1.0.0/WCS", WMS = "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS";
const GDK = "https://wfs.datafordeler.dk/GEODKV/GEODKV_WFS/1.0.0/WFS";
for (const line of fs.readFileSync(list, "utf8").split("\n")) {
  if (!line.trim() || line.startsWith("#")) continue;
  const [lat, lon, name] = line.trim().split(/\s+/);
  const [x, y] = toUtm(+lat, +lon);
  const b = [x - 40, y - 40, x + 40, y + 40].map((v) => v.toFixed(1)).join(",");
  const gj = await (await fetch(`${GDK}?service=WFS&version=2.0.0&request=GetFeature&typeNames=bygning_current&srsName=EPSG:25832&bbox=${b},EPSG:25832&count=200&outputFormat=application/json&apikey=${key}`)).json();
  const buildings = [];
  for (const f of gj.features || []) {
    const g = f.geometry; if (!g) continue;
    for (const rings of g.type === "Polygon" ? [g.coordinates] : g.coordinates) {
      const pts = rings[0].map((c) => [c[0], c[1]]); pts.pop(); buildings.push(pts);
    }
  }
  const parts = pickHouse(buildings, x, y);
  const xs = parts.flat().map((p) => p[0]), ys = parts.flat().map((p) => p[1]);
  const box = (pad, cell) => [Math.floor((Math.min(...xs) - pad) / cell) * cell, Math.floor((Math.min(...ys) - pad) / cell) * cell,
    Math.ceil((Math.max(...xs) + pad) / cell) * cell, Math.ceil((Math.max(...ys) + pad) / cell) * cell].map((v) => +v.toFixed(1));
  const d = box(3, RES), w = Math.round((d[2] - d[0]) / RES), h = Math.round((d[3] - d[1]) / RES);
  const tif = await (await fetch(`${WCS}?SERVICE=WCS&VERSION=1.0.0&REQUEST=GetCoverage&COVERAGE=dhm_overflade&CRS=EPSG:25832&BBOX=${d.join(",")}&WIDTH=${w}&HEIGHT=${h}&FORMAT=GTiff&apikey=${key}`)).arrayBuffer();
  const p = box(6, RES), pw = Math.round((p[2] - p[0]) / 0.1), ph = Math.round((p[3] - p[1]) / 0.1);
  const jpg = await (await fetch(`${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=orto_foraar&STYLES=&SRS=EPSG:25832&BBOX=${p.join(",")}&WIDTH=${pw}&HEIGHT=${ph}&FORMAT=image/jpeg&apikey=${key}`)).arrayBuffer();
  const png = await (await fetch(`${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=orto_foraar&STYLES=&SRS=EPSG:25832&BBOX=${d.join(",")}&WIDTH=${w * 2}&HEIGHT=${h * 2}&FORMAT=image/png&apikey=${key}`)).arrayBuffer();
  fs.writeFileSync(`${out}/${name}.png`, Buffer.from(png));
  fs.writeFileSync(`${out}/${name}.tif`, Buffer.from(tif));
  fs.writeFileSync(`${out}/${name}.jpg`, Buffer.from(jpg));
  fs.writeFileSync(`${out}/${name}.json`, JSON.stringify({ lat: +lat, lon: +lon, parts, dsm: d, photo: p, near: buildings }));
  console.log(name, parts.length, "parts", w, "x", h, tif.byteLength, jpg.byteLength);
}
