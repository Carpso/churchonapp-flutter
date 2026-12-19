// Cloudflare Pages Function — same-origin AAB entry point.
//
//   GET /download/appbundle
//
// The AAB is what Google Play consumes; it is not user-installable. This route
// exists for internal QA / store uploads and is deliberately NOT linked from
// the public website. It goes through the same private-bucket gateway, so it is
// counted and signed exactly like the APK.
//
// See web/functions/download/android.js for the reasoning behind the proxy.

const DEFAULT_SUPABASE_URL = "https://daboihiudmglwhdfvsku.supabase.co";

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const src = (url.searchParams.get("src") || "aab-internal").slice(0, 40);
  const supabaseUrl = (env && env.SUPABASE_URL) || DEFAULT_SUPABASE_URL;

  const cf = request.cf || {};
  const clientIp =
    request.headers.get("cf-connecting-ip") ||
    request.headers.get("x-forwarded-for") ||
    "";

  let upstream;
  try {
    upstream = await fetch(
      `${supabaseUrl}/functions/v1/app-download?kind=aab&source=${encodeURIComponent(src)}`,
      {
        method: "GET",
        redirect: "manual",
        headers: {
          "x-forwarded-for": clientIp,
          "x-client-country": cf.country || "",
          "x-coa-web": "1",
          "user-agent": request.headers.get("user-agent") || "",
          referer: request.headers.get("referer") || url.origin + url.pathname,
        },
      },
    );
  } catch (_) {
    return new Response("Download service unreachable", { status: 503 });
  }

  const location = upstream.headers.get("location");
  if (upstream.status >= 300 && upstream.status < 400 && location) {
    return new Response(null, {
      status: 302,
      headers: { location, "cache-control": "no-store, max-age=0" },
    });
  }

  return new Response("Build not available", { status: 404 });
}
