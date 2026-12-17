// Fetches large aerial photos around one place for the App Store event art, and lists the WMS layers.
// node worker/lab/event-photo.mjs <lat> <lon> <out>
import fs from "node:fs";
const [lat, lon, out] = [Number(process.argv[2]), Number(process.argv[3]), process.argv[4]];
const key = process.env.DATAFORDELER_APIKEY;
const WMS = "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS";
fs.mkdirSync(out, { recursive: true });

// WGS84 -> ETRS89 / UTM 32N
function utm(lat, lon) {
  const a = 6378137, f = 1 / 298.257222101, k0 = 0.9996, e2 = f * (2 - f), ep2 = e2 / (1 - e2);
  const φ = lat * Math.PI / 180, λ = lon * Math.PI / 180, λ0 = 9 * Math.PI / 180;
  const N = a / Math.sqrt(1 - e2 * Math.sin(φ) ** 2), T = Math.tan(φ) ** 2, C = ep2 * Math.cos(φ) ** 2, A = Math.cos(φ) * (λ - λ0);
  const M = a * ((1 - e2 / 4 - 3 * e2 ** 2 / 64 - 5 * e2 ** 3 / 256) * φ - (3 * e2 / 8 + 3 * e2 ** 2 / 32 + 45 * e2 ** 3 / 1024) * Math.sin(2 * φ)
    + (15 * e2 ** 2 / 256 + 45 * e2 ** 3 / 1024) * Math.sin(4 * φ) - (35 * e2 ** 3 / 3072) * Math.sin(6 * φ));
  const x = 500000 + k0 * N * (A + (1 - T + C) * A ** 3 / 6 + (5 - 18 * T + T * T + 72 * C - 58 * ep2) * A ** 5 / 120);
  const y = k0 * (M + N * Math.tan(φ) * (A * A / 2 + (5 - T + 9 * C + 4 * C * C) * A ** 4 / 24 + (61 - 58 * T + T * T + 600 * C - 330 * ep2) * A ** 6 / 720));
  return [x, y];
}

const caps = await (await fetch(`${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetCapabilities&apikey=${key}`)).text();
const layers = [...caps.matchAll(/<Layer[^>]*>\s*<Name>([^<]+)<\/Name>\s*<Title>([^<]*)<\/Title>/g)].map(m => m[1] + " = " + m[2]);
console.log("layers: " + layers.join("; "));
fs.writeFileSync(`${out}/capabilities.xml`, caps);

const [x, y] = utm(lat, lon);
const shots = [["wide", 64, 36, 2560, 1440], ["tall", 30, 53.3, 1440, 2560], ["close", 32, 18, 2560, 1440]];
for (const layer of layers.map(l => l.split(" = ")[0])) {
  for (const [name, w, h, pw, ph] of shots) {
    const bbox = [x - w / 2, y - h / 2, x + w / 2, y + h / 2].map(v => v.toFixed(2)).join(",");
    const r = await fetch(`${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=${layer}&STYLES=&SRS=EPSG:25832&BBOX=${bbox}&WIDTH=${pw}&HEIGHT=${ph}&FORMAT=image/jpeg&apikey=${key}`);
    const buf = Buffer.from(await r.arrayBuffer());
    const ok = (r.headers.get("content-type") || "").startsWith("image/");
    if (ok) fs.writeFileSync(`${out}/event-${layer}-${name}.jpg`, buf);
    console.log(`${layer} ${name}: ${r.status} ${r.headers.get("content-type")} ${buf.length} bytes`);
  }
}
