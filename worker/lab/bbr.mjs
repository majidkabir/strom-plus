// Roof lab probe: BBR's technical installations (solar plants) on a GeoDanmark building, via Datafordeler GraphQL.
import fs from "node:fs";
const key = process.env.DATAFORDELER_APIKEY, out = process.argv[2];
const EP = `https://graphql.datafordeler.dk/BBR/v2?apiKey=${key}`;
const log = [];
const say = (...a) => { log.push(a.join(" ").replaceAll(key, "***")); };
async function gql(query) {
  const r = await fetch(EP, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query }) });
  return [r.status, await r.text()];
}
let fields = ["id_lokalId", "status", "bygning", "grund", "husnummer", "tek020Klassifikation", "tek021FabrikatType", "tek024Etableringsaar",
  "tek025TilOmbygAar", "tek026Placering", "tek032Stoerrelse", "tek033Type", "tek104FabrikatSolcelleanlaegSolvarme", 
  "tek110Driftstatus", "tek500Notatlinjer", "tek027Placering", "tek102FabrikatVindmoelle", "tek066Ejerforhold", "tek034IndvendigBeklaedning", "tek067Fabrikationsnummer", "tek068Materiale", "tek007Anlaegsnummer", "tek036Rumfang", "tek037Areal", "tek038Hoejde", "tek039Effekt", "tek040Fredning", "tek035SloejfningOlietank", "tek101Gyldighedsdato", "tek103Vindmoellenummer", "tek105Effekt", "tek106Effekt", "tek107Effekt", "tek108Effekt", "tek111DatoForSenesteInspektion"];
const now = new Date().toISOString();
const ids = { kaalagervej24: "b16ddf17-f28f-474b-ace7-cffc06c019ec" };
for (const [name, id] of Object.entries(ids)) {
  for (const where of [`bygning: { eq: "${id}" }`, `bygning: { eq: "${id.toUpperCase()}" }`]) {
    for (let i = 0; i < 25; i++) {
      const [s, t] = await gql(`{ BBR_TekniskAnlaeg(first: 20, virkningstid: "${now}", where: { ${where} }) { nodes { ${fields.join(" ")} } } }`);
      const bad = [...t.matchAll(/field `(\w+)` does not exist|`(\w+)`[^"]*does not exist|argument `(\w+)` does not exist|Field \\"(\w+)\\" of type/gi)].map((m) => m[1] || m[2] || m[3] || m[4]);
      if (s === 200 && !t.includes("\"errors\"")) { say(name, where, s, t.slice(0, 3000)); break; }
      if (!bad.length) { say(name, where, "ERR", s, t.slice(0, 1500)); break; }
      say("drop", bad.join(","));
      fields = fields.filter((f) => !bad.includes(f));
      if (bad.includes("registreringstid")) break;
    }
  }
}
fs.mkdirSync(out, { recursive: true });
fs.writeFileSync(`${out}/bbr.txt`, log.join("\n\n") + "\n");
console.log(log.map((l) => l.slice(0, 200)).join("\n"));
// Which classification codes carry power and area like home solar plants?
for (const code of ["1230", "1235", "1240", "1250", "1220"]) {
  const [s, t] = await gql(`{ BBR_TekniskAnlaeg(first: 40, virkningstid: "${now}", where: { tek020Klassifikation: { eq: "${code}" } }) { nodes { tek039Effekt tek037Areal tek024Etableringsaar } } }`);
  let rows = []; try { rows = JSON.parse(t).data.BBR_TekniskAnlaeg.nodes; } catch { }
  const eff = rows.map((r) => r.tek039Effekt).filter((v) => v != null), ar = rows.map((r) => r.tek037Areal).filter((v) => v != null);
  say("code", code, s, rows.length, "rows; kW", eff.slice(0, 20).join(","), "; m2", ar.slice(0, 20).join(","), "; years", rows.slice(0, 10).map((r) => r.tek024Etableringsaar).join(","));
}
fs.writeFileSync(`${out}/bbr.txt`, log.join("\n\n") + "\n");
