// Roof lab probe: what BBR (via Datafordeler) knows about solar plants at an address, and how to find them.
import fs from "node:fs";
import { toUtm } from "../src/roof.js";
const key = process.env.DATAFORDELER_APIKEY, out = process.argv[2];
const log = [];
const say = (...a) => { const s = a.join(" ").replaceAll(key, "***"); log.push(s); };
async function get(url, body) {
  try {
    const r = await fetch(url, body ? { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) } : {});
    return [r.status, await r.text()];
  } catch (e) { return [0, String(e)]; }
}
// 1. GeoDanmark building attributes (any link to BBR?)
const [x, y] = toUtm(55.638921, 12.596145);
const b = [x - 5, y - 5, x + 5, y + 5].map((v) => v.toFixed(1)).join(",");
const [s1, t1] = await get(`https://wfs.datafordeler.dk/GEODKV/GEODKV_WFS/1.0.0/WFS?service=WFS&version=2.0.0&request=GetFeature&typeNames=bygning_current&srsName=EPSG:25832&bbox=${b},EPSG:25832&count=5&outputFormat=application/json&apikey=${key}`);
say("GDK", s1, t1.replace(/"coordinates":\[[^a-z]*\]/g, "").slice(0, 1500));
// 2. GraphQL endpoints
const q = { query: "{ __type(name: \"BBR_TekniskAnlaeg\") { fields { name } } }" };
for (const ep of ["https://graphql.datafordeler.dk/BBR/v2", "https://graphql.datafordeler.dk/BBR/v1", "https://graphql.datafordeler.dk/BBR/v3"]) {
  const [s, t] = await get(`${ep}?apiKey=${key}`, q);
  say("GQL", ep, s, t.slice(0, 3000));
}
// 3. Old REST
for (const u of [
  `https://services.datafordeler.dk/BBR/BBRPublic/1/rest/tekniskanlaeg?format=json&kommunekode=0101&TekniskAnlaegKlassifikation=1960&pagesize=3&apikey=${key}`,
]) { const [s, t] = await get(u); say("REST", s, t.slice(0, 1500)); }
fs.mkdirSync(out, { recursive: true });
fs.writeFileSync(`${out}/bbr.txt`, log.join("\n\n") + "\n");
console.log(log.map((l) => l.slice(0, 200)).join("\n"));
