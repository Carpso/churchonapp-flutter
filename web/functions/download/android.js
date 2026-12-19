// Cloudflare Pages Function — same-origin Android download entry point.
//
//   GET /download/android            -> latest APK
//   GET /download/android?src=...    -> tagged source (landing | update | ...)
//   GET /download/appbundle          -> latest AAB (internal/testing only)
//
// WHY A PROXY INSTEAD OF LINKING THE SUPABASE FUNCTION DIRECTLY
//   * the download URL stays on our own domain (no `*.supabase.co` in the
//     share text, no third-party hostname to be blocked by a network filter)
//   * the real visitor IP + Cloudflare edge country are forwarded, so the
//     analytics row attributes the download to the actual person and not to
//     this Pages Function
//   * we can swap the backend later without republishing the website
//
// The artifact itself is never served from here: the Edge Function mints a
// short-lived presigned URL for the PRIVATE bucket and we re-emit its 302.

const DEFAULT_SUPABASE_URL = "https://daboihiudmglwhdfvsku.supabase.co";

function errorPage(message) {
  return new Response(
    `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Download unavailable</title>
<body style="font-family:system-ui,-apple-system,'Segoe UI',sans-serif;background:#FFFDF5;color:#1A1A1A;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0">
<div style="max-width:420px;padding:32px;text-align:center">
<div style="font-size:40px;margin-bottom:12px">⛪</div>
<h1 style="font-size:20px;margin:0 0 10px">Download is temporarily unavailable</h1>
<p style="font-size:14px;line-height:1.55;color:#555;margin:0 0 18px">${message}</p>
<a href="/download/android" style="display:inline-block;background:#FFDA03;color:#1A1A1A;text-decoration:none;font-weight:700;padding:12px 22px;border-radius:999px">Try again</a>
</div></body>`,
    {
      status: 503,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
      },
    },
  );
}

async function proxyDownload(context, kind) {
  const { request, env } = context;
  const url = new URL(request.url);
  const src = (url.searchParams.get("src") || url.searchParams.get("source") || "landing")
    .slice(0, 40);

  const supabaseUrl = (env && env.SUPABASE_URL) || DEFAULT_SUPABASE_URL;
  const upstreamUrl =
    `${supabaseUrl}/functions/v1/app-download?kind=${kind}&source=${encodeURIComponent(src)}`;

  const cf = request.cf || {};
  const clientIp =
    request.headers.get("cf-connecting-ip") ||
    request.headers.get("x-forwarded-for") ||
    "";

  let upstream;
  try {
    upstream = await fetch(upstreamUrl, {
      method: "GET",
      redirect: "manual",
      headers: {
        // Forwarded so the Edge Function records the real visitor, not this
        // Worker's egress IP.
        "x-forwarded-for": clientIp,
        "x-client-country": cf.country || "",
        // Tells the gateway this came through the public website, so the COA
        // on/off switch (public_download_enabled) can refuse it when off.
        "x-coa-web": "1",
        "user-agent": request.headers.get("user-agent") || "",
        referer: request.headers.get("referer") || url.origin + url.pathname,
      },
    });
  } catch (e) {
    return errorPage("We could not reach the download service. Please try again in a moment.");
  }

  const location = upstream.headers.get("location");
  if (upstream.status >= 300 && upstream.status < 400 && location) {
    return new Response(null, {
      status: 302,
      headers: {
        location,
        // Never let a browser or the edge cache a signed URL — it expires in
        // ten minutes and must be minted per download.
        "cache-control": "no-store, max-age=0",
        "referrer-policy": "no-referrer",
      },
    });
  }

  let detail = "";
  let message = "";
  try {
    const body = await upstream.json();
    detail = body && body.error ? String(body.error) : "";
    message = body && body.message ? String(body.message) : "";
  } catch (_) {
    /* non-JSON upstream error */
  }

  if (detail === "Downloads disabled") {
    return new Response(
      `<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Download unavailable</title>
<body style="font-family:system-ui,-apple-system,'Segoe UI',sans-serif;background:#FFFDF5;color:#1A1A1A;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0">
<div style="max-width:440px;padding:32px;text-align:center">
<div style="font-size:40px;margin-bottom:12px">⛪</div>
<h1 style="font-size:20px;margin:0 0 10px">Android download is paused</h1>
<p style="font-size:14px;line-height:1.55;color:#555;margin:0 0 18px">${
        (message || "The Android download is temporarily unavailable. Please check back soon.").replace(
          /[<>&]/g,
          (c) => ({ "<": "&lt;", ">": "&gt;", "&": "&amp;" })[c],
        )
      }</p>
<a href="/" style="display:inline-block;background:#FFDA03;color:#1A1A1A;text-decoration:none;font-weight:700;padding:12px 22px;border-radius:999px">Back to Church On App</a>
</div></body>`,
      {
        status: 503,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "no-store",
        },
      },
    );
  }

  return errorPage(
    detail === "Build not available"
      ? "The current build is not published yet. Please check back shortly."
      : "The download service returned an unexpected response. Please try again in a moment.",
  );
}

export async function onRequestGet(context) {
  return proxyDownload(context, "apk");
}

export async function onRequestHead(context) {
  return proxyDownload(context, "apk");
}
