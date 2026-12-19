// ============================================================================
// app-download — the production APK/AAB download lane.
//
// WHY THIS EXISTS
//   The Android build used to live in the PUBLIC media bucket at a guessable
//   key (`builds/latest/ChurchOnApp.apk`). Anyone who learned the URL could
//   hotlink, mirror, re-host or scrape our exact artifact, and nobody could
//   answer "how many people downloaded the app this week?".
//
//   This function is the only door to the artifact:
//
//     1. resolve the current release from `app_release_config`
//     2. mint a SHORT-LIVED (10 min) presigned GET for the PRIVATE bucket
//        `choa-app-builds` (no public domain, no public URL anywhere)
//     3. record one analytics row (`app_downloads`) with a salted IP hash
//     4. 302 the client at the signed URL
//
//   Consequences: links cannot be guessed, hotlinked long-term, mirrored or
//   enumerated; every download is countable and the lane is revocable by
//   rotating the R2 keys. Signed URLs expire, so a shared link dies in minutes.
//
// HONEST LIMIT
//   A downloaded APK can always be decompiled by a determined attacker. What
//   raises the cost is `--obfuscate --split-debug-info` in the build (Dart
//   symbol/class/member renaming) + R8/ProGuard + Play App Signing. What THIS
//   function adds is distribution control, not binary secrecy.
//
// ROUTES
//   GET /app-download                       -> latest APK (302)
//   GET /app-download?kind=apk|aab          -> latest of that kind (302)
//   GET /app-download?version=1.0.0+398     -> that exact build if present (302)
//   GET /app-download?info=1                -> JSON metadata (no redirect)
//   GET /app-download?health=download       -> secret-free probe
//
// QUERY
//   source (alias src) — where the click came from: landing | update | direct
//   platform           — optional override, else derived from the User-Agent
// ============================================================================

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  S3Client,
  HeadObjectCommand,
  GetObjectCommand,
} from "npm:@aws-sdk/client-s3@3.600.0";
import { getSignedUrl } from "npm:@aws-sdk/s3-request-presigner@3.600.0";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getCorsHeaders } from "../_shared/cors.ts";

/** Private bucket that holds the release artifacts. No public domain exists. */
const BUILD_BUCKET = Deno.env.get("APP_BUILD_BUCKET") ?? "choa-app-builds";

/** Signed URL lifetime. Long enough for a 240 MB download to start, short
 *  enough that a copied link is worthless. */
const SIGNED_URL_TTL_SEC = 600;

const CONTENT_TYPES: Record<string, string> = {
  apk: "application/vnd.android.package-archive",
  aab: "application/octet-stream",
};

type Kind = "apk" | "aab";

function json(body: unknown, status = 200, extra: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store", ...extra },
  });
}

function sanitizeSource(raw: string | null): string {
  if (!raw) return "direct";
  const cleaned = raw.toLowerCase().replace(/[^a-z0-9_-]+/g, "-").replace(/^-+|-+$/g, "");
  return cleaned.slice(0, 40) || "direct";
}

function detectPlatform(ua: string, override: string | null): string {
  if (override) return sanitizeSource(override);
  const s = ua.toLowerCase();
  if (s.includes("android")) return "android";
  if (s.includes("iphone") || s.includes("ipad") || s.includes("ios")) return "ios";
  if (s.includes("windows")) return "windows";
  if (s.includes("mac os") || s.includes("macintosh")) return "macos";
  if (s.includes("linux")) return "linux";
  return "other";
}

function clientIp(req: Request): string {
  const forwarded = req.headers.get("x-forwarded-for");
  if (forwarded) {
    const first = forwarded.split(",")[0]?.trim();
    if (first) return first;
  }
  return (
    req.headers.get("cf-connecting-ip") ??
    req.headers.get("x-real-ip") ??
    "0.0.0.0"
  );
}

/** sha256(ip|salt) truncated — unique-visitor counting without storing IPs. */
async function hashIp(ip: string): Promise<string> {
  const salt = Deno.env.get("DOWNLOAD_IP_SALT") ?? "coa-app-download-v1";
  const data = new TextEncoder().encode(`${ip}|${salt}`);
  const digest = await crypto.subtle.digest("SHA-256", data);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, "0"))
    .join("")
    .slice(0, 32);
}

/** Runs work after the response is flushed, so analytics never delays a
 *  download. Falls back to awaiting when the runtime lacks waitUntil. */
function background(promise: Promise<unknown>) {
  const runtime = (globalThis as { EdgeRuntime?: { waitUntil?: (p: Promise<unknown>) => void } })
    .EdgeRuntime;
  if (runtime?.waitUntil) {
    runtime.waitUntil(promise.catch(() => {}));
  } else {
    promise.catch(() => {});
  }
}

serve(async (req) => {
  const corsHeaders = getCorsHeaders(req.headers.get("Origin"));
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  const url = new URL(req.url);

  // ---------------------------------------------------------------- health
  // Secret-free probe: booleans only, never a key value or a signed URL.
  if (url.searchParams.get("health") === "download") {
    const accessKey = Deno.env.get("R2_ACCESS_KEY_ID");
    const secretKey = Deno.env.get("R2_SECRET_ACCESS_KEY");
    const endpoint = Deno.env.get("R2_ENDPOINT");
    let bucketReachable: boolean | null = null;
    let probeKey: string | null = null;
    if (accessKey && secretKey && endpoint) {
      try {
        const s3 = new S3Client({
          region: "auto",
          endpoint,
          credentials: { accessKeyId: accessKey, secretAccessKey: secretKey },
          forcePathStyle: true,
        });
        const head = await s3.send(
          new HeadObjectCommand({ Bucket: BUILD_BUCKET, Key: "builds/latest/ChurchOnApp.apk" }),
        );
        bucketReachable = true;
        probeKey = `size=${head.ContentLength ?? 0}`;
      } catch (_) {
        bucketReachable = false;
      }
    }
    return json(
      {
        status: accessKey && secretKey && endpoint ? "ok" : "misconfigured",
        bucket: BUILD_BUCKET,
        bucket_reachable: bucketReachable,
        artifact: probeKey,
        signed_url_ttl_sec: SIGNED_URL_TTL_SEC,
        secrets: {
          R2_ACCESS_KEY_ID: !!accessKey,
          R2_SECRET_ACCESS_KEY: !!secretKey,
          R2_ENDPOINT: !!endpoint,
          DOWNLOAD_IP_SALT: !!Deno.env.get("DOWNLOAD_IP_SALT"),
        },
      },
      200,
      corsHeaders,
    );
  }

  if (req.method !== "GET" && req.method !== "HEAD") {
    return json({ error: "Method not allowed" }, 405, corsHeaders);
  }

  const accessKey = Deno.env.get("R2_ACCESS_KEY_ID");
  const secretKey = Deno.env.get("R2_SECRET_ACCESS_KEY");
  const endpoint = Deno.env.get("R2_ENDPOINT");
  if (!accessKey || !secretKey || !endpoint) {
    return json(
      {
        error: "Download service not configured",
        hint: "Set R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY and R2_ENDPOINT on this function",
      },
      503,
      corsHeaders,
    );
  }

  const supabase = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  const kindParam = (url.searchParams.get("kind") ?? "apk").toLowerCase();
  const kind: Kind = kindParam === "aab" ? "aab" : "apk";
  const source = sanitizeSource(
    url.searchParams.get("source") ?? url.searchParams.get("src"),
  );
  const ua = req.headers.get("user-agent") ?? "";
  const platform = detectPlatform(ua, url.searchParams.get("platform"));

  // ------------------------------------------------------- current release
  const { data: release } = await supabase
    .from("app_release_config")
    .select(
      "latest_build, latest_version, public_download_enabled, public_download_message",
    )
    .limit(1)
    .maybeSingle();

  const latestVersion = (release?.latest_version as string) ?? "1.0.0";
  const latestBuild = (release?.latest_build as number) ?? null;
  const publicEnabled = release?.public_download_enabled !== false;
  const publicMessage =
    ((release?.public_download_message as string | null) ?? "").trim() || null;

  // COA on/off switch: while public_download_enabled is false the gateway
  // refuses EVERY download (website and direct alike) — the switch is
  // absolute. COA re-announces the release to members from the dashboard via
  // a push notification instead (see migration 20261292).
  if (!publicEnabled) {
    return json(
      {
        error: "Downloads disabled",
        message:
          publicMessage ??
          "The Android download is temporarily unavailable. Please check back soon.",
      },
      503,
      corsHeaders,
    );
  }

  // Explicit version, e.g. `?version=1.0.0+398` or `?version=398`.
  const requested = url.searchParams.get("version")?.trim();
  const versionedKey = (() => {
    if (!requested || requested.toLowerCase() === "latest") return null;
    if (requested.includes("+")) {
      return `builds/ChurchOnApp-${requested}.${kind}`;
    }
    if (/^\d+$/.test(requested)) {
      return `builds/ChurchOnApp-${latestVersion}+${requested}.${kind}`;
    }
    return `builds/ChurchOnApp-${requested}.${kind}`;
  })();

  const s3 = new S3Client({
    region: "auto",
    endpoint,
    credentials: { accessKeyId: accessKey, secretAccessKey: secretKey },
    forcePathStyle: true,
  });

  const head = async (key: string) => {
    try {
      return await s3.send(new HeadObjectCommand({ Bucket: BUILD_BUCKET, Key: key }));
    } catch (_) {
      return null;
    }
  };

  // Prefer the immutable versioned object; fall back to the stable pointer.
  let objectKey = versionedKey ?? `builds/ChurchOnApp-${latestVersion}+${latestBuild}.${kind}`;
  let objectHead = versionedKey ? await head(objectKey) : null;
  const resolvedBuild = latestBuild;

  if (!objectHead) {
    // Stable pointer. It may be newer than app_release_config (the release
    // script publishes the config row last), so it is the safer fallback.
    objectKey = `builds/latest/ChurchOnApp.${kind}`;
    objectHead = await head(objectKey);
  }

  if (!objectHead) {
    return json(
      {
        error: "Build not available",
        kind,
        bucket: BUILD_BUCKET,
        hint: "Upload the artifact to choa-app-builds/builds/latest/ first",
      },
      404,
      corsHeaders,
    );
  }

  const bytes = objectHead.ContentLength ?? null;
  const fileName = kind === "apk"
    ? `ChurchOnApp-${latestVersion}${resolvedBuild ? `+${resolvedBuild}` : ""}.apk`
    : `ChurchOnApp-${latestVersion}${resolvedBuild ? `+${resolvedBuild}` : ""}.aab`;

  // ---------------------------------------------------------- info mode
  // Metadata only — no redirect, no analytics row, nothing secret.
  if (url.searchParams.get("info") === "1") {
    return json(
      {
        kind,
        version: latestVersion,
        build: resolvedBuild,
        bytes,
        key: objectKey,
        content_type: CONTENT_TYPES[kind],
        file_name: fileName,
        public_enabled: publicEnabled,
        public_message: publicMessage,
        download: `/app-download?kind=${kind}`,
      },
      200,
      corsHeaders,
    );
  }

  // ------------------------------------------------------ presign + redirect
  let signedUrl: string;
  try {
    signedUrl = await getSignedUrl(
      s3,
      new GetObjectCommand({
        Bucket: BUILD_BUCKET,
        Key: objectKey,
        ResponseContentType: CONTENT_TYPES[kind],
        ResponseContentDisposition: `attachment; filename="${fileName}"`,
      }),
      { expiresIn: SIGNED_URL_TTL_SEC },
    );
  } catch (e) {
    console.error("[app-download] presign failed:", e);
    return json({ error: "Could not prepare the download" }, 500, corsHeaders);
  }

  // --------------------------------------------------------------- analytics
  // Best-effort and off the critical path: a logging failure must never stop
  // a download. One row per visitor per 20s per artifact, so a browser retry
  // or a redirect prefetch cannot inflate the count.
  const ipHash = await hashIp(clientIp(req));
  const referer = req.headers.get("referer") ?? null;
  const country =
    req.headers.get("x-client-country") ||
    req.headers.get("cf-ipcountry") ||
    null;

  background((async () => {
    const { data: recent } = await supabase
      .from("app_downloads")
      .select("id")
      .eq("ip_hash", ipHash)
      .eq("kind", kind)
      .gte("created_at", new Date(Date.now() - 20_000).toISOString())
      .limit(1);
    if (recent && recent.length > 0) return;

    const { error } = await supabase.from("app_downloads").insert({
      kind,
      platform,
      version: latestVersion,
      build_number: resolvedBuild,
      source,
      ip_hash: ipHash,
      country: country ? String(country).slice(0, 8).toUpperCase() : null,
      user_agent: ua.slice(0, 500),
      referer: referer ? referer.slice(0, 500) : null,
      bytes,
    });
    if (error) console.error("[app-download] analytics insert failed:", error.message);
  })());

  return new Response(null, {
    status: 302,
    headers: {
      ...corsHeaders,
      Location: signedUrl,
      "Cache-Control": "no-store, max-age=0",
      "Content-Type": "text/plain; charset=utf-8",
    },
  });
});
