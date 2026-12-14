// Roof sides from Danmarks Højdemodel surface heights (0.4 m cells): which way each side faces, its tilt,
// its area and how many panels fit on it.
//
// A port of research/roof/roof.py (checked on 126 Danish houses): the slope of every cell from a 3x3 plane fit,
// cells grown into sides of one direction, each side refitted as a plane, every roof cell given to the plane it
// fits best, ridge-only "sides" dropped, then panels (1.134 x 1.722 m, 30 cm from the side's edges) packed in the
// side's own plane. Morphology follows scipy.ndimage (cross-shaped neighbourhood, outside counts as empty).

export const RES = 0.4; // DSM cell, m
export const PANEL = [1.134, 1.722]; // a common 430 W panel, m
export const PANEL_W = 430;
export const OPTS = { panel: PANEL, margin: 0.15, minRun: 2, minSide: 4 }; // panel size and the gap kept free along every edge of a side, m
const FLAT = 7.0; // degrees: below this a side counts as flat

// ---------------------------------------------------------------------------------------------------------------
// WGS84 <-> ETRS89 / UTM zone 32N (EPSG:25832). Krüger series; well under a centimetre in Denmark.

const A = 6378137.0;
const F = 1 / 298.257222101; // GRS80
const K0 = 0.9996;
const LON0 = (9 * Math.PI) / 180;
const N_ = F / (2 - F);
const AA = (A / (1 + N_)) * (1 + N_ ** 2 / 4 + N_ ** 4 / 64);
const ALPHA = [N_ / 2 - (2 / 3) * N_ ** 2 + (5 / 16) * N_ ** 3, (13 / 48) * N_ ** 2 - (3 / 5) * N_ ** 3, (61 / 240) * N_ ** 3];
const BETA = [N_ / 2 - (2 / 3) * N_ ** 2 + (37 / 96) * N_ ** 3, (1 / 48) * N_ ** 2 + (1 / 15) * N_ ** 3, (17 / 480) * N_ ** 3];
const DELTA = [2 * N_ - (2 / 3) * N_ ** 2 - 2 * N_ ** 3, (7 / 3) * N_ ** 2 - (8 / 5) * N_ ** 3, (56 / 15) * N_ ** 3];

export function toUtm(lat, lon) {
  const phi = (lat * Math.PI) / 180;
  const lam = (lon * Math.PI) / 180 - LON0;
  const e = (2 * Math.sqrt(N_)) / (1 + N_);
  const t = Math.sinh(Math.atanh(Math.sin(phi)) - e * Math.atanh(e * Math.sin(phi)));
  const xi = Math.atan2(t, Math.cos(lam));
  const eta = Math.atanh(Math.sin(lam) / Math.sqrt(1 + t * t));
  let x = eta, y = xi;
  for (let j = 1; j <= 3; j++) {
    x += ALPHA[j - 1] * Math.cos(2 * j * xi) * Math.sinh(2 * j * eta);
    y += ALPHA[j - 1] * Math.sin(2 * j * xi) * Math.cosh(2 * j * eta);
  }
  return [500000 + K0 * AA * x, K0 * AA * y];
}

export function toWgs(E, Nn) {
  const xi = Nn / (K0 * AA);
  const eta = (E - 500000) / (K0 * AA);
  let xp = xi, ep = eta;
  for (let j = 1; j <= 3; j++) {
    xp -= BETA[j - 1] * Math.sin(2 * j * xi) * Math.cosh(2 * j * eta);
    ep -= BETA[j - 1] * Math.cos(2 * j * xi) * Math.sinh(2 * j * eta);
  }
  const chi = Math.asin(Math.sin(xp) / Math.cosh(ep));
  let phi = chi;
  for (let j = 1; j <= 3; j++) phi += DELTA[j - 1] * Math.sin(2 * j * chi);
  const lam = LON0 + Math.atan2(Math.sinh(ep), Math.cos(xp));
  return [(phi * 180) / Math.PI, (lam * 180) / Math.PI];
}

// ---------------------------------------------------------------------------------------------------------------
// Uncompressed single-band float32 GeoTIFF (what the Datafordeler WCS sends) -> Float32Array, NaN where unknown.

export function readTiff(bytes) {
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const le = bytes[0] === 0x49;
  if (!le && bytes[0] !== 0x4d) throw new Error("not a TIFF");
  const u16 = (o) => dv.getUint16(o, le);
  const u32 = (o) => dv.getUint32(o, le);
  const ifd = u32(4);
  const n = u16(ifd);
  const tags = {};
  for (let k = 0; k < n; k++) {
    const o = ifd + 2 + k * 12;
    const tag = u16(o), type = u16(o + 2), count = u32(o + 4);
    const size = { 3: 2, 4: 4 }[type] || 1;
    const at = count * size > 4 ? u32(o + 8) : o + 8;
    const vals = [];
    for (let i = 0; i < Math.min(count, 100000); i++) vals.push(type === 3 ? u16(at + i * 2) : type === 4 ? u32(at + i * 4) : bytes[at + i]);
    tags[tag] = vals;
  }
  const w = tags[256][0], h = tags[257][0];
  const bits = (tags[258] || [32])[0], format = (tags[339] || [1])[0], comp = (tags[259] || [1])[0];
  const spp = (tags[277] || [1])[0];
  if (comp !== 1 || bits !== 32 || format !== 3 || spp !== 1) throw new Error(`unsupported TIFF ${comp}/${bits}/${format}/${spp}`);
  const offsets = tags[273], counts = tags[279];
  if (!offsets) throw new Error("tiled TIFF not supported");
  const out = new Float32Array(w * h);
  let k = 0;
  for (let s = 0; s < offsets.length; s++) {
    for (let b = 0; b < counts[s] && k < out.length; b += 4) out[k++] = dv.getFloat32(offsets[s] + b, le);
  }
  for (let i = 0; i < out.length; i++) if (!(out[i] > -100 && out[i] < 500)) out[i] = NaN;
  return { z: out, w, h };
}

// ---------------------------------------------------------------------------------------------------------------
// The aerial photo as a PNG over the same box as the heights, at twice their resolution -> brightness per cell.

export async function readPngLuminance(bytes, cellsW, cellsH) {
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  if (dv.getUint32(0) !== 0x89504e47) throw new Error("not a PNG");
  let o = 8, W = 0, H = 0, depth = 0, type = 0, palette = null;
  const idat = [];
  while (o < bytes.length) {
    const len = dv.getUint32(o), kind = String.fromCharCode(...bytes.subarray(o + 4, o + 8));
    const data = bytes.subarray(o + 8, o + 8 + len);
    if (kind === "IHDR") { W = dv.getUint32(o + 8); H = dv.getUint32(o + 12); depth = data[8]; type = data[9]; if (data[12]) throw new Error("interlaced PNG"); }
    else if (kind === "PLTE") palette = data;
    else if (kind === "IDAT") idat.push(data);
    else if (kind === "IEND") break;
    o += 12 + len;
  }
  if (depth !== 8 || ![2, 3, 6].includes(type)) throw new Error(`PNG type ${type}/${depth}`);
  const raw = new Uint8Array(await new Response(new Blob(idat).stream().pipeThrough(new DecompressionStream("deflate"))).arrayBuffer());
  const bpp = type === 2 ? 3 : type === 6 ? 4 : 1, stride = W * bpp, img = new Uint8Array(H * stride);
  for (let y = 0; y < H; y++) {
    const f = raw[y * (stride + 1)], src = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1)), row = img.subarray(y * stride, (y + 1) * stride);
    const up = y ? img.subarray((y - 1) * stride, y * stride) : null;
    for (let x = 0; x < stride; x++) {
      const a = x >= bpp ? row[x - bpp] : 0, b = up ? up[x] : 0, c = up && x >= bpp ? up[x - bpp] : 0;
      let v = src[x];
      if (f === 1) v += a; else if (f === 2) v += b; else if (f === 3) v += (a + b) >> 1;
      else if (f === 4) { const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c; }
      row[x] = v & 255;
    }
  }
  const lum = new Float32Array(cellsW * cellsH).fill(NaN);
  const sx = W / cellsW, sy = H / cellsH;
  for (let i = 0; i < cellsH; i++)
    for (let j = 0; j < cellsW; j++) {
      let sum = 0, n = 0;
      for (let y = Math.floor(i * sy); y < Math.floor((i + 1) * sy); y++)
        for (let x = Math.floor(j * sx); x < Math.floor((j + 1) * sx); x++) {
          let r, g, b;
          if (type === 3) { const k = img[y * stride + x] * 3; r = palette[k]; g = palette[k + 1]; b = palette[k + 2]; }
          else { const k = y * stride + x * bpp; r = img[k]; g = img[k + 1]; b = img[k + 2]; }
          sum += 0.299 * r + 0.587 * g + 0.114 * b; n++;
        }
      if (n) lum[i * cellsW + j] = sum / n;
    }
  return lum;
}

// ---------------------------------------------------------------------------------------------------------------
// Boolean grids (Uint8Array, row-major) with scipy-like morphology: cross neighbourhood, outside = 0.

// Repeating a cross-shaped dilation k times is a diamond of radius k, so both come straight from the city-block
// distance (two passes), whatever k is. Erosion treats everything outside the grid as empty, like scipy.
function cityBlock(target, w, h, borderIsTarget) {
  const INF = 1 << 29, d = new Int32Array(w * h);
  for (let i = 0; i < h; i++)
    for (let j = 0; j < w; j++) {
      const p = i * w + j;
      let v = target[p] ? 0 : INF;
      if (borderIsTarget) v = Math.min(v, i + 1, j + 1);
      if (i > 0 && d[p - w] + 1 < v) v = d[p - w] + 1;
      if (j > 0 && d[p - 1] + 1 < v) v = d[p - 1] + 1;
      d[p] = v;
    }
  for (let i = h - 1; i >= 0; i--)
    for (let j = w - 1; j >= 0; j--) {
      const p = i * w + j;
      let v = d[p];
      if (borderIsTarget) v = Math.min(v, h - i, w - j);
      if (i < h - 1 && d[p + w] + 1 < v) v = d[p + w] + 1;
      if (j < w - 1 && d[p + 1] + 1 < v) v = d[p + 1] + 1;
      d[p] = v;
    }
  return d;
}

function dilate(g, w, h, it = 1) {
  const d = cityBlock(g, w, h, false), out = new Uint8Array(g.length);
  for (let p = 0; p < g.length; p++) out[p] = d[p] <= it ? 1 : 0;
  return out;
}

function erode(g, w, h, it = 1) {
  const empty = new Uint8Array(g.length);
  for (let p = 0; p < g.length; p++) empty[p] = g[p] ? 0 : 1;
  const d = cityBlock(empty, w, h, true), out = new Uint8Array(g.length);
  for (let p = 0; p < g.length; p++) out[p] = d[p] > it ? 1 : 0;
  return out;
}

function fillHoles(g, w, h) {
  // Empty cells not reachable from the border (cross steps) are holes.
  const seen = new Uint8Array(g.length);
  const q = [];
  const push = (p) => { if (!g[p] && !seen[p]) { seen[p] = 1; q.push(p); } };
  for (let j = 0; j < w; j++) { push(j); push((h - 1) * w + j); }
  for (let i = 0; i < h; i++) { push(i * w); push(i * w + w - 1); }
  while (q.length) {
    const p = q.pop(), i = (p / w) | 0, j = p % w;
    if (j > 0) push(p - 1);
    if (j < w - 1) push(p + 1);
    if (i > 0) push(p - w);
    if (i < h - 1) push(p + w);
  }
  const out = new Uint8Array(g.length);
  for (let p = 0; p < g.length; p++) out[p] = g[p] || !seen[p] ? 1 : 0;
  return out;
}

function inPolygon(x, y, poly) {
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const [xi, yi] = poly[i], [xj, yj] = poly[j];
    if (yi > y !== yj > y && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}

// numpy's default (linear) percentile of the finite values.
function percentile(vals, q) {
  const v = vals.filter(Number.isFinite).sort((a, b) => a - b);
  if (!v.length) return NaN;
  const r = (q / 100) * (v.length - 1), lo = Math.floor(r), hi = Math.ceil(r);
  return v[lo] + (v[hi] - v[lo]) * (r - lo);
}

// Least-squares plane z = a (x - mx) + b (y - my) + c with two rounds of dropping outliers, like fit_plane.
function fitPlane(X, Y, Z) {
  const n = X.length;
  let mx = 0, my = 0;
  for (let k = 0; k < n; k++) { mx += X[k]; my += Y[k]; }
  mx /= n; my /= n;
  let keep = new Uint8Array(n).fill(1);
  let coef = [0, 0, 0], res = new Float64Array(n), err = 0;
  for (let round = 0; round < 3; round++) {
    let sxx = 0, sxy = 0, sx = 0, syy = 0, sy = 0, s1 = 0, sxz = 0, syz = 0, sz = 0;
    for (let k = 0; k < n; k++) {
      if (!keep[k]) continue;
      const x = X[k] - mx, y = Y[k] - my, z = Z[k];
      sxx += x * x; sxy += x * y; sx += x; syy += y * y; sy += y; s1 += 1; sxz += x * z; syz += y * z; sz += z;
    }
    coef = solve3([[sxx, sxy, sx], [sxy, syy, sy], [sx, sy, s1]], [sxz, syz, sz]) || coef;
    const kept = [];
    for (let k = 0; k < n; k++) {
      res[k] = Math.abs(coef[0] * (X[k] - mx) + coef[1] * (Y[k] - my) + coef[2] - Z[k]);
      if (keep[k]) kept.push(res[k]);
    }
    kept.sort((a, b) => a - b);
    const med = kept.length % 2 ? kept[(kept.length - 1) / 2] : (kept[kept.length / 2 - 1] + kept[kept.length / 2]) / 2;
    const lim = Math.max(0.12, 2.5 * med);
    keep = new Uint8Array(n);
    for (let k = 0; k < n; k++) keep[k] = res[k] < lim ? 1 : 0;
  }
  let ss = 0, cnt = 0;
  for (let k = 0; k < n; k++) if (keep[k]) { ss += res[k] * res[k]; cnt++; }
  err = cnt ? Math.sqrt(ss / cnt) : 0;
  return { coef, keep, err, mx, my };
}

function solve3(M, b) {
  const [[a, b1, c], [d, e, f], [g, h, i]] = M;
  const det = a * (e * i - f * h) - b1 * (d * i - f * g) + c * (d * h - e * g);
  if (Math.abs(det) < 1e-12) return null;
  const inv = [
    [(e * i - f * h) / det, (c * h - b1 * i) / det, (b1 * f - c * e) / det],
    [(f * g - d * i) / det, (a * i - c * g) / det, (c * d - a * f) / det],
    [(d * h - e * g) / det, (b1 * g - a * h) / det, (a * e - b1 * d) / det],
  ];
  return inv.map((r) => r[0] * b[0] + r[1] * b[1] + r[2] * b[2]);
}

function tiltAz(gx, gy) {
  const tilt = (Math.atan(Math.hypot(gx, gy)) * 180) / Math.PI;
  const az = ((Math.atan2(-gx, -gy) * 180) / Math.PI + 360) % 360; // the way the side faces (downhill), 0 = north
  return [tilt, az];
}

const NAMES = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"];
export const facing = (az) => NAMES[Math.floor((az + 11.25) / 22.5) % 16];

// How many panels fit on a side given its cells (ground coords), laid out in the side's own plane.
function pack(Xs, Ys, tilt, az, blocked = []) {
  const t = ((tilt >= FLAT ? tilt : 0) * Math.PI) / 180;
  const a = (az * Math.PI) / 180;
  const f = [Math.sin(a), Math.cos(a)]; // downhill, horizontal
  const hz = [Math.cos(a), -Math.sin(a)]; // along the side, horizontal
  const sub = [0, 1, 2, 3].map((k) => ((k + 0.5) / 4) * RES - RES / 2);
  const us = new Float64Array(Xs.length * 16), vs = new Float64Array(Xs.length * 16);
  let umin = Infinity, vmin = Infinity, q = 0;
  const ct = Math.cos(t);
  for (let k = 0; k < Xs.length; k++)
    for (let a1 = 0; a1 < 4; a1++)
      for (let a2 = 0; a2 < 4; a2++) {
        const px = Xs[k] + sub[a2], py = Ys[k] + sub[a1];
        const u = px * hz[0] + py * hz[1], v = (px * f[0] + py * f[1]) / ct;
        us[q] = u; vs[q++] = v;
        if (u < umin) umin = u;
        if (v < vmin) vmin = v;
      }
  const cell = 0.1;
  let W = 0, H = 0;
  const iu = new Int32Array(us.length), iv = new Int32Array(us.length);
  for (let k = 0; k < us.length; k++) {
    iu[k] = Math.floor((us[k] - umin) / cell); iv[k] = Math.floor((vs[k] - vmin) / cell);
    if (iu[k] + 1 > W) W = iu[k] + 1;
    if (iv[k] + 1 > H) H = iv[k] + 1;
  }
  let grid = new Uint8Array(W * H);
  for (let k = 0; k < us.length; k++) grid[iv[k] * W + iu[k]] = 1;
  grid = erode(dilate(grid, W, H, 2), W, H, 2);
  grid = fillHoles(grid, W, H);
  // Skylights stay free (filling the side's small holes must not cover them).
  for (const [bx, by] of blocked)
    for (let a1 = 0; a1 < 4; a1++)
      for (let a2 = 0; a2 < 4; a2++) {
        const px = bx + sub[a2], py = by + sub[a1];
        const u = px * hz[0] + py * hz[1], v = (px * f[0] + py * f[1]) / ct;
        const cu = Math.floor((u - umin) / cell), cv = Math.floor((v - vmin) / cell);
        for (let dv = -1; dv <= 1; dv++) for (let du = -1; du <= 1; du++) {
          const r = cv + dv, c = cu + du;
          if (r >= 0 && r < H && c >= 0 && c < W) grid[r * W + c] = 0;
        }
      }
  const m = Math.round(OPTS.margin / cell);
  const free = m ? erode(grid, W, H, m) : grid;
  const frame = { u0: umin, v0: vmin, hz, f, t };
  if (!free.some(Boolean)) return { n: 0, rects: [], frame };
  const S = new Int32Array((W + 1) * (H + 1)); // summed-area table
  for (let i = 0; i < H; i++) {
    let row = 0;
    for (let j = 0; j < W; j++) {
      row += free[i * W + j];
      S[(i + 1) * (W + 1) + j + 1] = S[i * (W + 1) + j + 1] + row;
    }
  }
  // How an installer lays panels: on one grid of rows and columns, as one block per side. A row only gets panels in
  // stretches of at least two (no lone panels), the rows of the block touch each other (a hip end becomes a
  // staircase, a skylight a hole in the block), and a side whose block has fewer than four panels gets none.
  // Tried for both ways of turning the panels and every grid offset in 10 cm steps; the most panels win.
  const fits = (r0, c0, w, h) => S[(r0 + h) * (W + 1) + c0 + w] - S[r0 * (W + 1) + c0 + w] - S[(r0 + h) * (W + 1) + c0] + S[r0 * (W + 1) + c0] === w * h;
  let best = 0, bestRects = [];
  for (const [pw, ph] of [OPTS.panel, [OPTS.panel[1], OPTS.panel[0]]]) {
    const w = Math.round(pw / cell), h = Math.round(ph / cell);
    if (w > W || h > H) continue;
    for (let ov = 0; ov < h; ov++)
      for (let ou = 0; ou < w; ou++) {
        // Runs of free grid places in each row: [row, firstCol, lastCol].
        const runs = [];
        for (let r = 0, r0 = ov; r0 + h <= H; r++, r0 += h) {
          let start = -1, k = 0;
          for (let c0 = ou; ; c0 += w, k++) {
            const free = c0 + w <= W && fits(r0, c0, w, h);
            if (free && start < 0) start = k;
            if (!free && start >= 0) { if (k - start >= OPTS.minRun) runs.push([r, start, k - 1]); start = -1; }
            if (c0 + w > W) break;
          }
        }
        if (!runs.length) continue;
        // The biggest block of runs that touch (next row, overlapping columns).
        const group = runs.map((_, i) => i);
        const find = (i) => (group[i] === i ? i : (group[i] = find(group[i])));
        for (let i = 0; i < runs.length; i++)
          for (let j = i + 1; j < runs.length; j++) {
            const [ra, a0, a1] = runs[i], [rb, b0, b1] = runs[j];
            if ((Math.abs(ra - rb) === 1 && a0 <= b1 && b0 <= a1) || (ra === rb)) group[find(i)] = find(j);
          }
        const size = new Map();
        runs.forEach((r, i) => size.set(find(i), (size.get(find(i)) || 0) + r[2] - r[1] + 1));
        let top = -1, n = 0;
        for (const [g, c] of size) if (c > n) { n = c; top = g; }
        if (n <= best) continue;
        best = n;
        bestRects = [];
        runs.forEach(([r, c0, c1], i) => {
          if (find(i) !== top) return;
          for (let c = c0; c <= c1; c++) bestRects.push([(ou + c * w) * cell, (ov + r * h) * cell, w * cell, h * cell]);
        });
      }
  }
  if (best < OPTS.minSide) { best = 0; bestRects = []; }
  return { n: best, rects: bestRects, frame };
}

// A packed panel back to ground coordinates (four corners).
function toGround(rect, frame) {
  const { u0, v0, hz, f, t } = frame;
  const [c0, r0, w, h] = rect;
  return [[0, 0], [w, 0], [w, h], [0, h]].map(([du, dv]) => {
    const u = u0 + c0 + du, v = v0 + r0 + dv, d = v * Math.cos(t);
    return [u * hz[0] + d * f[0], u * hz[1] + d * f[1]];
  });
}

// ---------------------------------------------------------------------------------------------------------------

/**
 * poly: the building's outline in EPSG:25832 metres. z/w/h: the DSM over [minx, maxy] (row 0 = north).
 * Returns the sides, biggest first, with panel corners in ground metres.
 */
export function analyse(outline, z, w, h, minx, maxy, debug = null, lum = null) {
  // One outline, or the parts of one house (the main part first).
  const parts = Array.isArray(outline[0][0]) ? outline : [outline];
  const poly = parts[0];
  const n = w * h;
  const X = new Float64Array(n), Y = new Float64Array(n);
  const inside = new Uint8Array(n);
  for (let i = 0; i < h; i++) {
    const y = maxy - (i + 0.5) * RES;
    for (let j = 0; j < w; j++) { X[i * w + j] = minx + (j + 0.5) * RES; Y[i * w + j] = y; }
    // Cells whose centre is inside (even-odd, same rule as inPolygon): crossings of this row with each outline.
    for (const part of parts) {
    const xs = [];
    for (let a = 0, b = part.length - 1; a < part.length; b = a++) {
      const [xa, ya] = part[a], [xb, yb] = part[b];
      if (ya > y !== yb > y) xs.push(((xb - xa) * (y - ya)) / (yb - ya) + xa);
    }
    xs.sort((p, q) => p - q);
    for (let k = 0; k + 1 < xs.length; k += 2) {
      // centre x = minx + (j + 0.5) RES must satisfy xs[k] < x < xs[k+1] ... inPolygon counts x < crossing.
      const j0 = Math.max(0, Math.floor((xs[k] - minx) / RES - 0.5) + 1);
      const j1 = Math.min(w - 1, Math.ceil((xs[k + 1] - minx) / RES - 0.5) - 1);
      for (let j = j0; j <= j1; j++) inside[i * w + j] = 1;
    }
    }
  }
  const inner = erode(inside, w, h, 1);

  // Slope and fit error of a plane through each 3x3 block (edge-padded), NaN-aware like nanmean.
  const gx = new Float64Array(n), gy = new Float64Array(n), rms = new Float64Array(n);
  const v = new Float64Array(9);
  const DJ = [-1, 0, 1, -1, 0, 1, -1, 0, 1], DI = [-1, -1, -1, 0, 0, 0, 1, 1, 1];
  for (let i = 0; i < h; i++)
    for (let j = 0; j < w; j++) {
      let s = 0, c = 0;
      for (let k = 0; k < 9; k++) {
        const ii = Math.min(h - 1, Math.max(0, i + DI[k])), jj = Math.min(w - 1, Math.max(0, j + DJ[k]));
        const q = z[ii * w + jj];
        v[k] = q;
        if (q === q) { s += q; c++; }
      }
      const p = i * w + j;
      if (!c) { gx[p] = gy[p] = rms[p] = NaN; continue; }
      const mean = s / c;
      let ax = 0, ay = 0;
      for (let k = 0; k < 9; k++) { const d = v[k] - mean; ax += DJ[k] * RES * d; ay += -DI[k] * RES * d; }
      const a = ax / (6 * RES * RES), b = ay / (6 * RES * RES);
      gx[p] = a; gy[p] = b;
      let e = 0, ce = 0;
      for (let k = 0; k < 9; k++) {
        if (v[k] !== v[k]) continue;
        const pr = mean + a * DJ[k] * RES - b * DI[k] * RES;
        e += (v[k] - pr) ** 2; ce++;
      }
      rms[p] = Math.sqrt(e / ce);
    }

  // The roof, not a tree or a car beside the wall: above the ground around the house.
  const ring = dilate(inside, w, h, 6), ringIn = dilate(inside, w, h, 2);
  const ringVals = [];
  for (let p = 0; p < n; p++) if (ring[p] && !ringIn[p]) ringVals.push(z[p]);
  let ground = percentile(ringVals, 20);
  if (!Number.isFinite(ground)) ground = Math.min(...Array.from(z).filter(Number.isFinite));
  const valid = new Uint8Array(n);
  for (let p = 0; p < n; p++) valid[p] = inner[p] && Number.isFinite(z[p]) && rms[p] < 0.08 && z[p] > ground + 1.8 ? 1 : 0;

  // The house's long side, for laying out panels on flat roofs.
  let longest = -1, axis = 0;
  for (let k = 0; k < poly.length; k++) {
    const a = poly[k], b = poly[(k + 1) % poly.length];
    const len = Math.hypot(b[0] - a[0], b[1] - a[1]);
    if (len > longest) { longest = len; axis = (((Math.atan2(b[0] - a[0], b[1] - a[1]) * 180) / Math.PI) % 180 + 180) % 180; }
  }
  axis += 90;

  // Unit normals.
  const nx = new Float64Array(n), ny = new Float64Array(n), nz = new Float64Array(n);
  for (let p = 0; p < n; p++) {
    const l = Math.sqrt(gx[p] ** 2 + gy[p] ** 2 + 1);
    nx[p] = -gx[p] / l; ny[p] = -gy[p] / l; nz[p] = 1 / l;
  }

  // Grow sides: neighbours join while their normal is within 12° of the side's mean normal. Flattest seeds first.
  const lab = new Int32Array(n);
  const cosLim = Math.cos((12 * Math.PI) / 180);
  const order = [];
  for (let p = 0; p < n; p++) if (valid[p]) order.push(p);
  order.sort((a, b) => nz[b] - nz[a] || a - b);
  let K = 0;
  for (const p0 of order) {
    if (!valid[p0] || lab[p0]) continue;
    lab[p0] = ++K;
    let sx = nx[p0], sy = ny[p0], sz = nz[p0];
    const q = [p0];
    for (let qi = 0; qi < q.length; qi++) {
      const p = q[qi], i = (p / w) | 0, j = p % w;
      for (const [di, dj] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
        const c = i + di, d = j + dj;
        if (c < 0 || c >= h || d < 0 || d >= w) continue;
        const r = c * w + d;
        if (!valid[r] || lab[r]) continue;
        const l = Math.sqrt(sx * sx + sy * sy + sz * sz);
        if (nx[r] * (sx / l) + ny[r] * (sy / l) + nz[r] * (sz / l) >= cosLim) {
          lab[r] = K; sx += nx[r]; sy += ny[r]; sz += nz[r]; q.push(r);
        }
      }
    }
  }

  // First planes from the clean middle of each side.
  const byLabel = Array.from({ length: K + 1 }, () => []);
  for (let p = 0; p < n; p++) if (lab[p]) byLabel[lab[p]].push(p);
  let planes = [];
  for (let k = 1; k <= K; k++) {
    const idx = byLabel[k];
    if (idx.length * RES * RES < 3.0) continue;
    const fp = fitPlane(idx.map((p) => X[p]), idx.map((p) => Y[p]), idx.map((p) => z[p]));
    const sel = new Uint8Array(n);
    let i0 = h, i1 = 0, j0 = w, j1 = 0;
    for (const p of idx) {
      sel[p] = 1;
      const i = (p / w) | 0, j = p % w;
      if (i < i0) i0 = i; if (i > i1) i1 = i; if (j < j0) j0 = j; if (j > j1) j1 = j;
    }
    planes.push({ sel, coef: fp.coef, mx: fp.mx, my: fp.my, box: [Math.max(0, i0 - 3), Math.min(h - 1, i1 + 3), Math.max(0, j0 - 3), Math.min(w - 1, j1 + 3)] });
  }

  // Then every roof cell (edges, ridge and eaves too, a little past the outline for the overhang) goes to the
  // plane it fits best, if one fits within 15 cm close to where that plane was found.
  const candBase = dilate(inside, w, h, 2);
  const cand = new Uint8Array(n);
  for (let p = 0; p < n; p++) cand[p] = candBase[p] && Number.isFinite(z[p]) && z[p] > ground + 1.8 ? 1 : 0;
  const residual = (pl, p) => Math.abs(z[p] - (pl.coef[0] * (X[p] - pl.mx) + pl.coef[1] * (Y[p] - pl.my) + pl.coef[2]));
  const assign = (pls) => {
    const best = new Float64Array(n).fill(Infinity);
    const owner = new Int32Array(n);
    pls.forEach((pl, k) => {
      const near = dilate(pl.sel, w, h, 3);
      const l = Math.sqrt(pl.coef[0] ** 2 + pl.coef[1] ** 2 + 1);
      const pn = [-pl.coef[0] / l, -pl.coef[1] / l, 1 / l];
      const cos25 = Math.cos((25 * Math.PI) / 180);
      const [i0, i1, j0, j1] = pl.box;
      for (let i = i0; i <= i1; i++) for (let p = i * w + j0, pe = i * w + j1; p <= pe; p++) {
        if (!near[p] || !cand[p]) continue;
        const res = residual(pl, p);
        const agree = nx[p] * pn[0] + ny[p] * pn[1] + nz[p] * pn[2] > cos25 || res < 0.06;
        if (res < 0.15 && agree && res < best[p]) { best[p] = res; owner[p] = k + 1; }
      }
    });
    return owner;
  };
  let owner = assign(planes);

  // A small "side" that is only the ridge or an edge of bigger sides (its cells fit them too) is not a side.
  const sizes = planes.map((_, k) => { let c = 0; for (let p = 0; p < n; p++) if (owner[p] === k + 1) c++; return c; });
  const drop = new Set();
  planes.forEach((pl, k) => {
    if (!sizes[k] || sizes[k] * RES * RES >= 10) return;
    const others = planes.filter((_, m) => m !== k && sizes[m] > sizes[k]);
    if (!others.length) return;
    let mine = 0, fits = 0;
    for (let p = 0; p < n; p++) {
      if (owner[p] !== k + 1) continue;
      mine++;
      if (Math.min(...others.map((o) => residual(o, p))) < 0.25) fits++;
    }
    if (fits / mine > 0.7) drop.add(k);
  });
  if (drop.size) {
    planes = planes.filter((_, k) => !drop.has(k));
    owner = assign(planes);
  }

  const edge = dilate(inside, w, h, 1); // a cell's centre may lie just past the roof's edge line
  const skylight = lum ? dilate(skylights(owner, lum, w, h, planes.length), w, h, 1) : new Uint8Array(n); // with 40 cm round
  const sides = [];
  const owned = Array.from({ length: planes.length + 1 }, () => []);
  for (let p = 0; p < n; p++) if (owner[p]) owned[owner[p]].push(p);
  planes.forEach((_, k) => {
    const idx = owned[k + 1];
    if (idx.length * RES * RES < 4.0) return;
    const Xs = idx.map((p) => X[p]), Ys = idx.map((p) => Y[p]);
    const fp = fitPlane(Xs, Ys, idx.map((p) => z[p]));
    const [tilt, az] = tiltAz(fp.coef[0], fp.coef[1]);
    const flat = tilt < FLAT;
    // Panels go on the side's cells inside the outline (GeoDanmark draws it at the roof's edge), so the free gap
    // is measured from the real edge.
    const kx = [], ky = [];
    for (let m = 0; m < idx.length; m++) if (fp.keep[m] && edge[idx[m]] && !skylight[idx[m]]) { kx.push(Xs[m]); ky.push(Ys[m]); }
    const area = (idx.filter((p, m) => fp.keep[m]).length * RES * RES) / Math.cos((tilt * Math.PI) / 180);
    // A flat side gets its panels in rows along the house, not along the noise in its slope.
    const bx = [], by = [];
    for (const p of idx) if (skylight[p]) bx.push([X[p], Y[p]]);
    const pk = kx.length ? pack(kx, ky, tilt, flat ? axis : az, bx) : { n: 0, rects: [] };
    sides.push({
      plane: k + 1,
      tilt: Math.round(tilt * 10) / 10,
      azimuth: flat ? null : Math.round(az) % 360,
      facing: flat ? "flat" : facing(az),
      area_m2: Math.round(area * 10) / 10,
      fit_rms_m: Math.round(fp.err * 1000) / 1000,
      panels: pk.n,
      quads: pk.rects.map((r) => toGround(r, pk.frame)),
    });
  });
  sides.sort((a, b) => b.area_m2 - a.area_m2);
  if (debug) { debug.owner = owner; debug.sidePlanes = sides.map((s) => s.plane); debug.skylight = skylight; }
  for (const s of sides) delete s.plane;
  return sides;
}

/**
 * Skylights and roof windows: flush with the roof, so the heights don't show them, but on the photo they are bright
 * patches on the side. A patch counts when it is much brighter than the side (more than 40 grey levels and five
 * times the side's usual spread above its median), lies inside the side without touching its edge (sunlit ridges and
 * edges are bright too), and is 0.3 to 6 m².
 */
function skylights(owner, lum, w, h, planes) {
  const n = w * h, out = new Uint8Array(n);
  for (let k = 1; k <= planes; k++) {
    const vals = [];
    for (let p = 0; p < n; p++) if (owner[p] === k && Number.isFinite(lum[p])) vals.push(lum[p]);
    if (vals.length < 20) continue;
    vals.sort((a, b) => a - b);
    const med = vals[vals.length >> 1];
    const dev = vals.map((v) => Math.abs(v - med)).sort((a, b) => a - b)[vals.length >> 1] + 1;
    const bright = new Uint8Array(n);
    for (let p = 0; p < n; p++) if (owner[p] === k && lum[p] > med + Math.max(40, 5 * dev)) bright[p] = 1;
    const seen = new Uint8Array(n);
    for (let p0 = 0; p0 < n; p0++) {
      if (!bright[p0] || seen[p0]) continue;
      const blob = [p0];
      seen[p0] = 1;
      let touches = false;
      for (let q = 0; q < blob.length; q++) {
        const p = blob[q], i = (p / w) | 0, j = p % w;
        for (const [di, dj] of [[1, 0], [-1, 0], [0, 1], [0, -1]]) {
          const c = i + di, d = j + dj;
          if (c < 0 || c >= h || d < 0 || d >= w) { touches = true; continue; }
          const r = c * w + d;
          if (owner[r] !== k) touches = true;
          else if (bright[r] && !seen[r]) { seen[r] = 1; blob.push(r); }
        }
      }
      const m2 = blob.length * RES * RES;
      if (!touches && m2 >= 0.3 && m2 <= 6) for (const p of blob) out[p] = 1;
    }
  }
  return out;
}

/** Parts under this many m² (an annex, a porch, a flat-roofed extension) count as part of a house they touch. */
const SMALL_PART = 60;

export function area(poly) {
  let s = 0;
  for (let k = 0; k < poly.length; k++) {
    const [x1, y1] = poly[k], [x2, y2] = poly[(k + 1) % poly.length];
    s += x1 * y2 - x2 * y1;
  }
  return Math.abs(s) / 2;
}

function touches(a, b, gap = 0.5) {
  for (const p of a) for (let k = 0; k < b.length; k++) if (segDist(p[0], p[1], b[k], b[(k + 1) % b.length]) <= gap) return true;
  for (const p of b) for (let k = 0; k < a.length; k++) if (segDist(p[0], p[1], a[k], a[(k + 1) % a.length]) <= gap) return true;
  return false;
}

/** The building to use: the one around the point, else the nearest within 25 m. Outlines in UTM metres. */
export function pickBuilding(buildings, x, y) {
  let best = null, bestD = Infinity;
  for (const b of buildings) {
    if (b.length < 3) continue;
    if (inPolygon(x, y, b)) return b;
    for (let k = 0; k < b.length; k++) {
      const d = segDist(x, y, b[k], b[(k + 1) % b.length]);
      if (d < bestD) { bestD = d; best = b; }
    }
  }
  return bestD <= 25 ? best : null;
}

/**
 * The house at a point, as the parts GeoDanmark draws it in: the building there, the big part it is attached to when
 * it is itself only a small part, and the small parts touching it. Two big parts are never joined, so terraced
 * neighbours stay apart. Main part first.
 */
export function pickHouse(buildings, x, y) {
  let main = pickBuilding(buildings, x, y);
  if (!main) return null;
  const big = (b) => area(b) >= SMALL_PART;
  if (!big(main)) {
    const host = buildings.filter((b) => b !== main && big(b) && touches(main, b)).sort((a, b) => area(b) - area(a))[0];
    if (host) main = host;
  }
  const parts = [main];
  for (let grew = true; grew; ) {
    grew = false;
    for (const b of buildings) {
      if (parts.includes(b) || big(b)) continue;
      if (parts.some((p) => touches(p, b))) { parts.push(b); grew = true; }
    }
  }
  return parts;
}

function segDist(x, y, [ax, ay], [bx, by]) {
  const dx = bx - ax, dy = by - ay, l = dx * dx + dy * dy;
  const t = l ? Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / l)) : 0;
  return Math.hypot(x - (ax + t * dx), y - (ay + t * dy));
}
