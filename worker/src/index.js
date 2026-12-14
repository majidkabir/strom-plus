// Strøm+ API (api.stromplus.dk)
//
// The app checks a roof from Danmarks Højdemodel (surface heights, 0.4 m) and shows the aerial photo.
// Both live on Datafordeleren and need an API key, which must not ship inside the app. This Worker adds
// the key (secret DATAFORDELER_APIKEY) to small requests and caches the answers.
//
//   GET /v1/dsm?bbox=minx,miny,maxx,maxy    surface heights, GeoTIFF float32, 0.4 m cells
//   GET /v1/ortho?bbox=minx,miny,maxx,maxy  aerial photo (spring), JPEG, 0.1 m pixels
//   GET /v1/roof?lat=..&lon=..             the building at that point: roof sides, tilt, room for panels, and any
//                                          solar plant BBR has registered on it (JSON)
//   GET /health
//
// bbox is in EPSG:25832 (ETRS89 / UTM 32N) metres, at most MAX_SIDE m on each side, inside Denmark.
// It is snapped outwards to the cell grid; the snapped box is returned in the X-Bbox header.

import { analyse, pickHouse, area, toUtm, readTiff, readPngLuminance, RES, PANEL, PANEL_W, OPTS } from "./roof.js";

const GDK = "https://wfs.datafordeler.dk/GEODKV/GEODKV_WFS/1.0.0/WFS";
const WCS = "https://wcs.datafordeler.dk/DHMNedboer/dhm_wcs/1.0.0/WCS";
const WMS = "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS";
const BBR = "https://graphql.datafordeler.dk/BBR/v2";
const MAX_SIDE = 120; // metres: a house with its garden
const DK = { minx: 400000, miny: 6030000, maxx: 900000, maxy: 6420000 }; // Denmark incl. Bornholm, EPSG:25832
const CACHE_SECONDS = 30 * 24 * 3600;

const KINDS = {
  dsm: {
    cell: 0.4,
    type: "image/tiff",
    upstream: (b, w, h, key) =>
      `${WCS}?SERVICE=WCS&VERSION=1.0.0&REQUEST=GetCoverage&COVERAGE=dhm_overflade&CRS=EPSG:25832` +
      `&BBOX=${b.join(",")}&WIDTH=${w}&HEIGHT=${h}&FORMAT=GTiff&apikey=${encodeURIComponent(key)}`,
    ok: (bytes) => (bytes[0] === 0x49 && bytes[1] === 0x49) || (bytes[0] === 0x4d && bytes[1] === 0x4d),
  },
  ortho: {
    cell: 0.1,
    type: "image/jpeg",
    upstream: (b, w, h, key) =>
      `${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=orto_foraar&STYLES=&SRS=EPSG:25832` +
      `&BBOX=${b.join(",")}&WIDTH=${w}&HEIGHT=${h}&FORMAT=image/jpeg&apikey=${encodeURIComponent(key)}`,
    ok: (bytes) => bytes[0] === 0xff && bytes[1] === 0xd8,
  },
};

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (request.method !== "GET" && request.method !== "HEAD") return text(405, "Only GET.");
    if (url.pathname === "/health") return json(200, { ok: true, key: Boolean(env.DATAFORDELER_APIKEY) });
    if (url.pathname === "/") return text(200, "Strøm+ API. See https://stromplus.dk");

    if (url.pathname === "/v1/roof") return roof(url, request, env, ctx);

    const m = url.pathname.match(/^\/v1\/(dsm|ortho)$/);
    if (!m) return text(404, "Not found.");
    const kind = KINDS[m[1]];

    const box = parseBox(url.searchParams.get("bbox"), kind.cell);
    if (typeof box === "string") return text(400, box);

    // Cached answers don't count against the limit.
    const cacheKey = new Request(`https://api.stromplus.dk/v1/${m[1]}?bbox=${box.join(",")}`);
    const cache = caches.default;
    const hit = await cache.match(cacheKey);
    if (hit) return hit;

    const ip = request.headers.get("CF-Connecting-IP") || "unknown";
    if (env.LIMITER) {
      const { success } = await env.LIMITER.limit({ key: ip });
      if (!success) return text(429, "Too many requests. Try again in a minute.", { "Retry-After": "60" });
    }
    if (!env.DATAFORDELER_APIKEY) return text(503, "Not configured.");

    const w = Math.round((box[2] - box[0]) / kind.cell);
    const h = Math.round((box[3] - box[1]) / kind.cell);
    let res;
    try {
      res = await fetch(kind.upstream(box, w, h, env.DATAFORDELER_APIKEY), { cf: { cacheTtl: 0 } });
    } catch {
      return text(502, "Height data service unreachable.");
    }
    const bytes = new Uint8Array(await res.arrayBuffer());
    if (!res.ok || !kind.ok(bytes)) {
      // Never pass the upstream text on: it can echo the request URL with the key.
      console.log(`upstream ${m[1]} ${res.status} ${bytes.length} bytes`);
      return text(502, "Height data service answered with an error.");
    }

    const out = new Response(bytes, {
      headers: {
        "Content-Type": kind.type,
        "Cache-Control": `public, max-age=${CACHE_SECONDS}`,
        "X-Bbox": box.join(","),
        "X-Size": `${w}x${h}`,
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Expose-Headers": "X-Bbox, X-Size",
      },
    });
    ctx.waitUntil(cache.put(cacheKey, out.clone()));
    return out;
  },
};

// The roof of the building at a point: outline from GeoDanmark, heights from Danmarks Højdemodel.
async function roof(url, request, env, ctx) {
  const lat = Number(url.searchParams.get("lat")), lon = Number(url.searchParams.get("lon"));
  if (!Number.isFinite(lat) || !Number.isFinite(lon) || lat < 54.4 || lat > 57.9 || lon < 7.8 || lon > 15.3)
    return json(400, { error: "bad_place", message: "lat and lon must be a place in Denmark." });
  const cacheKey = new Request(`https://api.stromplus.dk/v1/roof?lat=${lat.toFixed(5)}&lon=${lon.toFixed(5)}&v=${ROOF_VERSION}`);
  const cache = caches.default;
  const hit = await cache.match(cacheKey);
  if (hit) return hit;
  if (env.LIMITER) {
    const { success } = await env.LIMITER.limit({ key: request.headers.get("CF-Connecting-IP") || "unknown" });
    if (!success) return json(429, { error: "busy", message: "Too many requests. Try again in a minute." }, { "Retry-After": "60" });
  }
  if (!env.DATAFORDELER_APIKEY) return json(503, { error: "not_configured" });

  const keep = (res, seconds) => {
    const out = new Response(res.body, res);
    out.headers.set("Cache-Control", `public, max-age=${seconds}`);
    ctx.waitUntil(cache.put(cacheKey, out.clone()));
    return out;
  };

  // Buildings near the point.
  const [x, y] = toUtm(lat, lon);
  let buildings;
  try {
    buildings = await gdkBuildings(x, y, env.DATAFORDELER_APIKEY);
  } catch (e) {
    console.log(`roof outline: ${e.message}`);
    return json(502, { error: "map_unavailable", message: "The building map didn't answer. Try again in a moment." });
  }
  const parts = pickHouse(buildings, x, y);
  if (!parts) return keep(json(404, { error: "no_building", message: "No building found at this spot." }), 24 * 3600);

  const xs = parts.flat().map((p) => p[0]), ys = parts.flat().map((p) => p[1]);
  const box = (pad) => [
    Number((Math.floor((Math.min(...xs) - pad) / RES) * RES).toFixed(1)),
    Number((Math.floor((Math.min(...ys) - pad) / RES) * RES).toFixed(1)),
    Number((Math.ceil((Math.max(...xs) + pad) / RES) * RES).toFixed(1)),
    Number((Math.ceil((Math.max(...ys) + pad) / RES) * RES).toFixed(1)),
  ];
  const d = box(3);
  if (d[2] - d[0] > MAX_SIDE || d[3] - d[1] > MAX_SIDE)
    return keep(json(422, { error: "too_big", message: "This building is too big to check here." }), 24 * 3600);

  const w = Math.round((d[2] - d[0]) / RES), h = Math.round((d[3] - d[1]) / RES);
  const key = env.DATAFORDELER_APIKEY;
  // Heights, the photo for skylights (as PNG over the same box) and BBR's solar plants, side by side.
  const [heights, light, plants] = await Promise.all([
    (async () => {
      const res = await fetch(KINDS.dsm.upstream(d, w, h, key));
      const bytes = new Uint8Array(await res.arrayBuffer());
      if (!res.ok || !KINDS.dsm.ok(bytes)) throw new Error(`dsm ${res.status}`);
      return readTiff(bytes);
    })().catch((e) => e),
    (async () => {
      const url = `${WMS}?SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap&LAYERS=orto_foraar&STYLES=&SRS=EPSG:25832` +
        `&BBOX=${d.join(",")}&WIDTH=${w * 2}&HEIGHT=${h * 2}&FORMAT=image/png&apikey=${encodeURIComponent(key)}`;
      const res = await fetch(url);
      if (!res.ok) return null;
      return readPngLuminance(new Uint8Array(await res.arrayBuffer()), w, h);
    })().catch(() => null),
    bbrSolar(parts.map((p) => p.bbr).filter(Boolean), key).catch((e) => { console.log(`roof bbr: ${e.message}`); return null; }),
  ]);
  if (heights instanceof Error) {
    console.log(`roof dsm: ${heights.message}`);
    return json(502, { error: "heights_unavailable", message: "The height data didn't answer. Try again in a moment." });
  }
  const grid = heights;
  const sides = analyse(parts, grid.z, grid.w, grid.h, d[0], d[3], null, light);

  // Everything drawn on the photo is given as fractions of it (0..1 from the top left).
  const p = box(6);
  const photo = p[2] - p[0] > MAX_SIDE || p[3] - p[1] > MAX_SIDE ? d : p;
  const norm = ([px, py]) => [
    Math.round(((px - photo[0]) / (photo[2] - photo[0])) * 10000) / 10000,
    Math.round(((photo[3] - py) / (photo[3] - photo[1])) * 10000) / 10000,
  ];
  const body = {
    version: ROOF_VERSION,
    building: {
      outline: parts[0].map(norm),
      outlines: parts.map((p) => p.map(norm)),
      area_m2: Math.round(parts.reduce((a, p) => a + area(p), 0) * 10) / 10,
    },
    photo: { bbox: photo, path: `/v1/ortho?bbox=${photo.join(",")}`, width_m: Math.round((photo[2] - photo[0]) * 10) / 10 },
    panel: { width_m: PANEL[0], height_m: PANEL[1], watt: PANEL_W, edge_m: OPTS.margin },
    ...(plants ? { solar: plants } : {}),
    sides: sides.map((s) => ({
      facing: s.facing, azimuth: s.azimuth, tilt: s.tilt, area_m2: s.area_m2, panels: s.panels,
      quads: s.quads.map((q) => q.map(norm)),
    })),
    sources: "Outline, heights and photo: GeoDanmark, Danmarks Højdemodel and GeoDanmark Ortofoto, Klimadatastyrelsen." +
      (plants ? " Solar plant: BBR (Bygnings- og Boligregistret)." : ""),
  };
  return keep(json(200, body), CACHE_SECONDS);
}

const ROOF_VERSION = 4;

// GeoDanmark building outlines (drawn at the roof's edge) within 40 m of a point, in EPSG:25832 metres.
async function gdkBuildings(x, y, key) {
  const bbox = [x - 40, y - 40, x + 40, y + 40].map((v) => v.toFixed(1)).join(",");
  const url = `${GDK}?service=WFS&version=2.0.0&request=GetFeature&typeNames=bygning_current&srsName=EPSG:25832` +
    `&bbox=${bbox},EPSG:25832&count=200&outputFormat=application/json&apikey=${encodeURIComponent(key)}`;
  const res = await fetch(url);
  if (!res.ok) throw new Error(`gdk ${res.status}`);
  const data = await res.json();
  const out = [];
  for (const f of data.features || []) {
    const g = f.geometry;
    if (!g) continue;
    const polys = g.type === "Polygon" ? [g.coordinates] : g.type === "MultiPolygon" ? g.coordinates : [];
    for (const rings of polys) {
      const pts = (rings[0] || []).map((c) => [c[0], c[1]]);
      if (pts.length > 1 && pts[0][0] === pts.at(-1)[0] && pts[0][1] === pts.at(-1)[1]) pts.pop();
      // BBR's id of the building, to find what BBR has registered on it.
      if (f.properties && f.properties.BBRUUID) pts.bbr = String(f.properties.BBRUUID).toLowerCase();
      if (pts.length >= 3) out.push(pts);
    }
  }
  return out;
}

// Solar plants BBR has registered on these buildings ("tekniske anlæg" classified 1230, solcelleanlæg): power in kW,
// the year it was set up and its area when given. Null when there are none.
const SOLAR_PV = "1230";
async function bbrSolar(ids, key) {
  if (!ids.length) return null;
  const at = new Date().toISOString();
  const lists = await Promise.all([...new Set(ids)].map(async (id) => {
    if (!/^[0-9a-f-]{36}$/.test(id)) return [];
    const query = `{ BBR_TekniskAnlaeg(first: 50, virkningstid: "${at}", where: { bygning: { eq: "${id}" } }) ` +
      `{ nodes { id_lokalId tek020Klassifikation tek024Etableringsaar tek037Areal tek039Effekt tek110Driftstatus } } }`;
    const res = await fetch(`${BBR}?apiKey=${encodeURIComponent(key)}`, {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ query }),
    });
    if (!res.ok) throw new Error(`bbr ${res.status}`);
    const data = await res.json();
    return data?.data?.BBR_TekniskAnlaeg?.nodes || [];
  }));
  return solarFrom(lists.flat());
}

// One entry per plant (BBR returns a row per registration), in use, solar cells only.
export function solarFrom(rows) {
  const seen = new Map();
  for (const r of rows) {
    if (r && r.tek020Klassifikation === SOLAR_PV && r.id_lokalId && !seen.has(r.id_lokalId)) seen.set(r.id_lokalId, r);
  }
  const plants = [...seen.values()].filter((r) => r.tek110Driftstatus == null || String(r.tek110Driftstatus) === "1");
  if (!plants.length) return null;
  const sum = (k) => plants.some((p) => Number(p[k]) > 0) ? plants.reduce((a, p) => a + (Number(p[k]) > 0 ? Number(p[k]) : 0), 0) : null;
  const years = plants.map((p) => Number(p.tek024Etableringsaar)).filter((y) => y > 1980);
  return { plants: plants.length, kw: sum("tek039Effekt"), area_m2: sum("tek037Areal"), year: years.length ? Math.min(...years) : null };
}

// Returns [minx, miny, maxx, maxy] snapped outwards to the cell grid, or an error text.
export function parseBox(s, cell) {
  if (!s) return "bbox is required: minx,miny,maxx,maxy in EPSG:25832 metres.";
  const v = s.split(",").map((x) => Number(x.trim()));
  if (v.length !== 4 || v.some((x) => !Number.isFinite(x))) return "bbox must be four numbers: minx,miny,maxx,maxy.";
  let [minx, miny, maxx, maxy] = v;
  if (maxx <= minx || maxy <= miny) return "bbox: max must be larger than min.";
  if (maxx - minx > MAX_SIDE || maxy - miny > MAX_SIDE) return `bbox: at most ${MAX_SIDE} m on each side.`;
  if (minx < DK.minx || maxx > DK.maxx || miny < DK.miny || maxy > DK.maxy) return "bbox must be in Denmark (EPSG:25832).";
  // Small tolerance: 6175020 / 0.4 is 15437550.000000002 in floating point.
  const down = (x) => Number((Math.floor(x / cell + 1e-6) * cell).toFixed(1));
  const up = (x) => Number((Math.ceil(x / cell - 1e-6) * cell).toFixed(1));
  minx = down(minx);
  miny = down(miny);
  maxx = up(maxx);
  maxy = up(maxy);
  return [minx, miny, maxx, maxy];
}

function text(status, body, headers = {}) {
  return new Response(body + "\n", { status, headers: { "Content-Type": "text/plain; charset=utf-8", ...headers } });
}

function json(status, body, headers = {}) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", ...headers } });
}
