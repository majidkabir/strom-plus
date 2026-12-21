// stromplus.dk: our own pages (support, privacy, Tesla callback, …) are static files in public/ and are served
// before this script runs. Everything else, the home page included, is the web app on CloudFront, fetched and
// passed on so the address stays stromplus.dk. Nothing is logged or stored here.
const ORIGIN = "https://d1sbjnlykaqs2l.cloudfront.net";

export default {
  async fetch(request) {
    const url = new URL(request.url);
    const target = new URL(url.pathname + url.search, ORIGIN);
    const headers = new Headers(request.headers);
    for (const h of [...headers.keys()]) if (h === "host" || h.startsWith("cf-") || h === "x-forwarded-host") headers.delete(h);
    const res = await fetch(target, {
      method: request.method,
      headers,
      body: ["GET", "HEAD"].includes(request.method) ? undefined : request.body,
      redirect: "manual",
    });
    const out = new Response(res.body, res);
    const loc = out.headers.get("location");
    if (loc && loc.startsWith(ORIGIN)) out.headers.set("location", url.origin + loc.slice(ORIGIN.length));
    return out;
  },
};
