// Same-origin proxy for public R2 media (products, avatars, posts, sermons).
//
// Flutter web draws images cross-origin, so every R2 image needed CORS on the
// bucket AND the browser had to accept the response. Routing web reads through
// `/r2/<key>` on the app's own origin removes that dependency entirely.
//
// Only keys on the public media bucket are served; `..` and empty keys are
// rejected. Responses are cached at the edge and in the browser for a day.

const UPSTREAM = "https://media.carpsosolutions.store";

export async function onRequestGet({ params, request }) {
  const segments = Array.isArray(params.key) ? params.key : [params.key];
  const key = segments.filter(Boolean).join("/");
  if (!key || key.split("/").some((s) => s === ".." || s === ".")) {
    return new Response("Not found", { status: 404 });
  }

  const upstream = await fetch(`${UPSTREAM}/${key}`, {
    method: "GET",
    cf: { cacheEverything: true, cacheTtl: 86400 },
  });

  if (!upstream.ok) {
    return new Response("Not found", {
      status: upstream.status === 404 ? 404 : 502,
    });
  }

  const headers = new Headers();
  headers.set("Content-Type", upstream.headers.get("Content-Type") || "application/octet-stream");
  const length = upstream.headers.get("Content-Length");
  if (length) headers.set("Content-Length", length);
  headers.set("Cache-Control", "public, max-age=86400, stale-while-revalidate=604800");
  headers.set("X-Content-Type-Options", "nosniff");

  if (request.method === "HEAD") {
    return new Response(null, { status: 200, headers });
  }
  return new Response(upstream.body, { status: 200, headers });
}
