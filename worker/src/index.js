// Strøm+ API (api.stromplus.dk)
//
// The app checks a roof from Danmarks Højdemodel (surface heights, 0.4 m) and shows the aerial photo.
// Both live on Datafordeleren and need an API key, which must not ship inside the app. This Worker adds
// the key (secret DATAFORDELER_APIKEY) to small requests and caches the answers.
//
//   GET /v1/dsm?bbox=minx,miny,maxx,maxy    surface heights, GeoTIFF float32, 0.4 m cells
//   GET /v1/ortho?bbox=minx,miny,maxx,maxy  aerial photo (spring), JPEG, 0.1 m pixels
//   GET /health
//
// bbox is in EPSG:25832 (ETRS89 / UTM 32N) metres, at most MAX_SIDE m on each side, inside Denmark.
// It is snapped outwards to the cell grid; the snapped box is returned in the X-Bbox header.

const WCS = "https://wcs.datafordeler.dk/DHMNedboer/dhm_wcs/1.0.0/WCS";
const WMS = "https://wms.datafordeler.dk/GeoDanmarkOrto/orto_foraar/1.0.0/WMS";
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

function json(status, body) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}
