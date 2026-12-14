import assert from "node:assert/strict";
import { parseBox, solarFrom } from "./index.js";

assert.deepEqual(parseBox("724000.13,6175000.2,724030.5,6175020", 0.4), [724000, 6175000, 724030.8, 6175020]);
assert.deepEqual(parseBox("724000,6175000,724010,6175010", 0.1), [724000, 6175000, 724010, 6175010]);
assert.match(parseBox("", 0.4), /required/);
assert.match(parseBox("1,2,3", 0.4), /four numbers/);
assert.match(parseBox("724000,6175000,724200,6175010", 0.4), /at most/);
assert.match(parseBox("100,6175000,110,6175010", 0.4), /Denmark/);
assert.match(parseBox("724010,6175000,724000,6175010", 0.4), /larger/);
console.log("parseBox ok");

// BBR returns one row per registration; a plant counts once, solar cells only, only in use.
const row = (id, kind, kw, year, drift = "1", m2 = null) => ({ id_lokalId: id, tek020Klassifikation: kind, tek039Effekt: kw, tek024Etableringsaar: year, tek110Driftstatus: drift, tek037Areal: m2 });
assert.deepEqual(solarFrom([row("a", "1230", 5, 2012), row("a", "1230", 5, 2012), row("a", "1230", 5, 2012)]), { plants: 1, kw: 5, area_m2: null, year: 2012 });
assert.deepEqual(solarFrom([row("a", "1230", 4, 2013, "1", 30), row("b", "1230", 2, 2020, "1", 12), row("c", "1235", 3, 2009)]), { plants: 2, kw: 6, area_m2: 42, year: 2013 });
assert.equal(solarFrom([row("c", "1235", 3, 2009)]), null);
assert.equal(solarFrom([row("d", "1230", 3, 2009, "2")]), null);
assert.equal(solarFrom([]), null);
console.log("solarFrom ok");
