import assert from "node:assert/strict";
import { analyse, readTiff, toUtm, toWgs, pickBuilding } from "./roof.js";

// A 12 x 8 m house with a 35° gable roof (ridge east-west), eaves 3 m up, on flat ground, 3 m around it.
const RES = 0.4, x0 = 700000, y0 = 6170000;
const poly = [[x0, y0], [x0 + 12, y0], [x0 + 12, y0 + 8], [x0, y0 + 8]];
const minx = x0 - 3, maxy = y0 + 8 + 3, w = Math.round(18 / RES), h = Math.round(14 / RES);
const z = new Float32Array(w * h);
const slope = Math.tan((35 * Math.PI) / 180);
for (let i = 0; i < h; i++)
  for (let j = 0; j < w; j++) {
    const x = minx + (j + 0.5) * RES, y = maxy - (i + 0.5) * RES;
    const inHouse = x > x0 - 0.3 && x < x0 + 12.3 && y > y0 - 0.3 && y < y0 + 8.3;
    z[i * w + j] = inHouse ? 10 + 3 + (4 - Math.abs(y - (y0 + 4))) * slope : 10;
  }
const sides = analyse(poly, z, w, h, minx, maxy);
const big = sides.filter((s) => s.area_m2 >= 10);
assert.equal(big.length, 2, JSON.stringify(sides.map((s) => [s.facing, s.tilt, s.area_m2])));
for (const s of big) {
  assert.ok(Math.abs(s.tilt - 35) < 1, `tilt ${s.tilt}`);
  assert.ok(s.facing === "N" || s.facing === "S", s.facing);
  assert.ok(s.panels >= 16 && s.panels <= 24, `panels ${s.panels}`);
  assert.equal(s.quads.length, s.panels);
}
console.log("gable:", big.map((s) => `${s.facing} ${s.tilt}° ${s.area_m2} m² ${s.panels} panels`).join(", "));

// Minimal uncompressed float32 TIFF round trip (little endian, one strip).
function tiff(vals, W, H) {
  const tags = [[256, 4, W], [257, 4, H], [258, 3, 32], [259, 3, 1], [273, 4, 8 + 2 + 9 * 12 + 4], [277, 3, 1], [278, 4, H], [279, 4, W * H * 4], [339, 3, 3]];
  const ifdSize = 2 + tags.length * 12 + 4, buf = new ArrayBuffer(8 + ifdSize + W * H * 4), dv = new DataView(buf);
  dv.setUint8(0, 0x49); dv.setUint8(1, 0x49); dv.setUint16(2, 42, true); dv.setUint32(4, 8, true);
  dv.setUint16(8, tags.length, true);
  tags.forEach(([t, ty, v], k) => { const o = 10 + k * 12; dv.setUint16(o, t, true); dv.setUint16(o + 2, ty, true); dv.setUint32(o + 4, 1, true); ty === 3 ? dv.setUint16(o + 8, v, true) : dv.setUint32(o + 8, v, true); });
  vals.forEach((v, k) => dv.setFloat32(8 + ifdSize + k * 4, v, true));
  return new Uint8Array(buf);
}
const t = readTiff(tiff([1.5, -9999, 3, 4], 2, 2));
assert.equal(t.w, 2); assert.ok(Number.isNaN(t.z[1])); assert.equal(t.z[3], 4);

// Coordinates: Valby within a few metres of the known UTM 32 value, and back.
const [e, n] = toUtm(55.6637, 12.5157);
assert.ok(Math.abs(e - 721116.27) < 0.05 && Math.abs(n - 6174255.97) < 0.05, `${e} ${n}`);
const [la, lo] = toWgs(e, n);
assert.ok(Math.abs(la - 55.6637) < 1e-7 && Math.abs(lo - 12.5157) < 1e-7);

// The building around the point wins; a far one is not taken.
assert.equal(pickBuilding([poly], x0 + 5, y0 + 5), poly);
assert.equal(pickBuilding([poly], x0 + 100, y0 + 100), null);
console.log("roof ok");

// A house in parts: a small flat extension on a big main part joins it; a terraced neighbour (big) stays apart.
{
  const { pickHouse } = await import("./roof.js");
  const sq = (x, y, w, h) => [[x, y], [x + w, y], [x + w, y + h], [x, y + h]];
  const mainPart = sq(0, 0, 14, 12), ext = sq(14, 2, 6, 6), neighbour = sq(-12, 0, 12, 12), shed = sq(30, 30, 3, 3);
  const all = [neighbour, ext, mainPart, shed];
  const onExt = pickHouse(all, 17, 5);
  assert.equal(onExt[0], mainPart);
  assert.ok(onExt.includes(ext) && !onExt.includes(neighbour) && !onExt.includes(shed));
  const onMain = pickHouse(all, 5, 5);
  assert.deepEqual(onMain, [mainPart, ext]);
  assert.deepEqual(pickHouse(all, -5, 5), [neighbour]);
  console.log("house parts ok");
}
