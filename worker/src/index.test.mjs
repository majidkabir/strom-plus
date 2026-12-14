import assert from "node:assert/strict";
import { parseBox } from "./index.js";

assert.deepEqual(parseBox("724000.13,6175000.2,724030.5,6175020", 0.4), [724000, 6175000, 724030.8, 6175020]);
assert.deepEqual(parseBox("724000,6175000,724010,6175010", 0.1), [724000, 6175000, 724010, 6175010]);
assert.match(parseBox("", 0.4), /required/);
assert.match(parseBox("1,2,3", 0.4), /four numbers/);
assert.match(parseBox("724000,6175000,724200,6175010", 0.4), /at most/);
assert.match(parseBox("100,6175000,110,6175010", 0.4), /Denmark/);
assert.match(parseBox("724010,6175000,724000,6175010", 0.4), /larger/);
console.log("parseBox ok");
