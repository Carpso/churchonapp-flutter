// Shared CORS configuration for all Edge Functions.
//
// IMPORTANT: this used to fall back to `https://churchonapp.pages.dev` for any
// origin that was not on the static list. That is worse than refusing the
// request: the browser then rejects the response with
//
//   "The 'Access-Control-Allow-Origin' header has a value
//    'https://churchonapp.pages.dev' that is not equal to the supplied origin"
//
// which looks like a Cloudflare/Supabase outage rather than "this deployment
// domain is not allowlisted". Any new domain (a custom domain on Pages, a
// staging deploy, a white-label host) hit that. So:
//
//   * the allowlist is prefix/suffix-pattern based per brand domain, so a new
//     sub-domain or Pages preview does not need a code change or a redeploy;
//   * extra origins can be added at runtime with the `ALLOWED_ORIGINS_EXTRA`
//     secret (comma-separated), again with no redeploy;
//   * a disallowed origin gets NO `Access-Control-Allow-Origin` header at all,
//     so the browser reports an honest "no ACAO header" failure.

/** Origins that are allowed outright. */
const STATIC_ORIGINS = [
  "https://churchonapp.com",
  "https://www.churchonapp.com",
  "https://app.churchonapp.com",
  "https://churchonapp.pages.dev",
];

/** Host suffixes whose https origins are always allowed (any sub-domain). */
const ALLOWED_HOST_SUFFIXES = [
  // Brand
  "churchonapp.com",
  // Cloudflare Pages project + preview deployments (<hash>.churchonapp.pages.dev)
  "churchonapp.pages.dev",
  // Current custom deployment domain(s).
  "carpsosolutions.store",
];

function originAllowed(origin: string): boolean {
  if (STATIC_ORIGINS.includes(origin)) return true;

  // Local development on any port.
  if (/^https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?$/.test(origin)) return true;

  let host: string;
  try {
    const url = new URL(origin);
    if (url.protocol !== "https:") return false;
    host = url.hostname.toLowerCase();
  } catch {
    return false;
  }

  for (const suffix of ALLOWED_HOST_SUFFIXES) {
    if (host === suffix || host.endsWith(`.${suffix}`)) return true;
  }

  // Runtime additions, e.g. ALLOWED_ORIGINS_EXTRA="https://a.example,https://b.example"
  const extra = (Deno.env.get("ALLOWED_ORIGINS_EXTRA") ?? "")
    .split(",")
    .map((o) => o.trim().replace(/\/$/, ""))
    .filter((o) => o.length > 0);
  return extra.includes(origin);
}

export function getCorsHeaders(
  requestOrigin: string | null,
): Record<string, string> {
  const headers: Record<string, string> = {
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type, x-webhook-signature, x-cron-secret",
    "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
    // Cache the preflight for a day: otherwise every single call from a browser
    // pays an extra round trip.
    "Access-Control-Max-Age": "86400",
    // Vary by Origin so a shared cache never serves one origin's headers to
    // another origin.
    "Vary": "Origin",
  };

  // Echo the caller's origin ONLY when it is really allowed. Never substitute a
  // different origin.
  if (requestOrigin && originAllowed(requestOrigin)) {
    headers["Access-Control-Allow-Origin"] = requestOrigin;
    headers["Access-Control-Expose-Headers"] = "content-length, content-range";
  }

  return headers;
}

/** Convenience for callers that want a JSON content type with CORS. */
export function jsonCorsHeaders(
  requestOrigin: string | null,
): Record<string, string> {
  return { ...getCorsHeaders(requestOrigin), "Content-Type": "application/json" };
}
