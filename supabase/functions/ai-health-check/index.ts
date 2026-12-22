// ============================================================================
// ai-health-check — Kael AI provider health probe + staff alerts
//
// DropOff pattern (workers/src/index.ts `runUptimeProbe`): a lightweight
// health endpoint plus a 5-minute cron probe that records every result in a
// table and alerts the owner on the first failure and every 6th consecutive
// failure. Here the "health endpoint" is `?health=ai` (config snapshot, no
// inference) and the probe runs REAL tiny inference per provider:
//
//   Workers AI (primary — our own Cloudflare Worker bridge, free tier)
//     → HuggingFace (fallback, free tier when it has credits)
//
// Endpoints:
//   GET  ?health=ai          config snapshot (secret-free), no inference
//   GET  ?probe=1            staff JWT only: run one probe round now
//   POST {action:"probe"}    pg_cron only (`x-cron-secret` header)
//
// Alerting: consecutive summary failures are counted from `ai_health_checks`.
// On failure #1 and every 6th after that, every superadmin/coa_employee gets
// an in-app notification + push. A dead FALLBACK while the primary is healthy
// is recorded as a degraded summary detail (visible in the COA console) but
// does not page staff — Kael is still serving.
// ============================================================================

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getCorsHeaders } from "../_shared/cors.ts";
import {
  activeProvider,
  getAiConfig,
  getAiHealth,
  hasAnyProvider,
  probeProvider,
  type AiProvider,
} from "../_shared/ai.ts";

const SUPABASE_URL =
  Deno.env.get("SUPABASE_URL") ?? "https://daboihiudmglwhdfvsku.supabase.co";
const SERVICE_ROLE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const CRON_SECRET = Deno.env.get("CRON_SECRET") ?? "";

function serviceClient() {
  return createClient(SUPABASE_URL, SERVICE_ROLE, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

function jsonResponse(
  corsHeaders: Record<string, string>,
  body: unknown,
  status = 200,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

interface ProbeRound {
  active: AiProvider | "none";
  workersAi: Awaited<ReturnType<typeof probeProvider>> | null;
  huggingface: Awaited<ReturnType<typeof probeProvider>> | null;
  summaryOk: boolean;
  degraded: boolean;
  detail: string;
  latencyMs: number;
}

async function runProbeRound(): Promise<ProbeRound> {
  const cfg = getAiConfig();
  const active = activeProvider(cfg);
  const started = Date.now();

  const workersAi = cfg.workersAi
    ? await probeProvider("workers-ai")
    : null;

  // Probe the fallback when the primary failed, and once an hour otherwise
  // (every 12th 5-minute slot) — enough to spot a dead fallback without
  // burning free-tier inference on a 5-minute cadence.
  let huggingface = null;
  let degraded = false;
  const slot = Math.floor(new Date().getTime() / (5 * 60 * 1000));
  const probeFallbackNow =
    workersAi === null || !workersAi.ok || slot % 12 === 0;
  if (cfg.huggingface && probeFallbackNow) {
    huggingface = await probeProvider("huggingface");
  }

  const anyOk = Boolean(workersAi?.ok || huggingface?.ok);
  const primaryOk = Boolean(workersAi?.ok);
  // Degraded = serving, but with no working fallback (or no primary config).
  if (primaryOk && cfg.huggingface && huggingface === null) {
    // Fallback not probed this round — not degraded.
  } else if (primaryOk && huggingface !== null && !huggingface.ok) {
    degraded = true;
  } else if (!primaryOk && anyOk) {
    degraded = true;
  }

  const parts: string[] = [];
  if (workersAi) parts.push(`workers-ai:${workersAi.ok ? "ok" : "FAIL"} (${workersAi.latencyMs}ms)`);
  if (huggingface) parts.push(`huggingface:${huggingface.ok ? "ok" : "FAIL"} (${huggingface.latencyMs}ms)`);
  if (!cfg.workersAi) parts.push("workers-ai:not configured");
  if (!cfg.huggingface) parts.push("huggingface:not configured");
  if (degraded) parts.push("DEGRADED (serving without full fallback chain)");

  return {
    active,
    workersAi,
    huggingface,
    summaryOk: anyOk,
    degraded,
    detail: parts.join(" · "),
    latencyMs: Date.now() - started,
  };
}

/** Records one probe round and alerts staff on the DropOff cadence. */
async function recordAndAlert(round: ProbeRound): Promise<{
  consecutiveFailures: number;
  alerted: boolean;
}> {
  const supabase = serviceClient();
  const rows: Array<Record<string, unknown>> = [];

  if (round.workersAi) {
    rows.push({
      provider: "workers-ai",
      ok: round.workersAi.ok,
      latency_ms: round.workersAi.latencyMs,
      detail: round.workersAi.detail,
      active_provider: round.active,
    });
  }
  if (round.huggingface) {
    rows.push({
      provider: "huggingface",
      ok: round.huggingface.ok,
      latency_ms: round.huggingface.latencyMs,
      detail: round.huggingface.detail,
      active_provider: round.active,
    });
  }
  rows.push({
    provider: "summary",
    ok: round.summaryOk,
    latency_ms: round.latencyMs,
    detail: round.detail,
    active_provider: round.active,
  });

  const { error } = await supabase.from("ai_health_checks").insert(rows);
  if (error) {
    console.error("[ai-health] record failed:", error.message);
    return { consecutiveFailures: 0, alerted: false };
  }

  if (round.summaryOk) return { consecutiveFailures: 0, alerted: false };

  // Count consecutive summary failures (including the row just written).
  const { data: recent } = await supabase
    .from("ai_health_checks")
    .select("ok")
    .eq("provider", "summary")
    .order("created_at", { ascending: false })
    .limit(60);
  let consecutive = 0;
  for (const r of (recent ?? []) as Array<{ ok: boolean }>) {
    if (r.ok) break;
    consecutive++;
  }
  if (consecutive === 0) consecutive = 1;

  // DropOff cadence: alert on the first failure, then every 6th (~30 min).
  if (consecutive !== 1 && consecutive % 6 !== 0) {
    return { consecutiveFailures: consecutive, alerted: false };
  }

  const minutes = consecutive * 5;
  const title = "Kael AI is DOWN";
  const body =
    `Both AI providers failed for ~${minutes} min (Workers AI + HuggingFace). ` +
    `Kael features will show errors until this clears. Latest: ${round.detail}`;

  const { data: staff } = await supabase
    .from("profiles")
    .select("id")
    .in("role", ["superadmin", "super_admin", "coa_employee", "employee"]);
  const staffIds = ((staff ?? []) as Array<{ id: string }>).map((s) => s.id);

  for (const userId of staffIds) {
    try {
      await supabase.from("notifications").insert({
        user_id: userId,
        title,
        body,
        type: "ai_health_alert",
      });
    } catch (e) {
      console.error("[ai-health] notification insert failed:", e);
    }
    try {
      await supabase.functions.invoke("push-notifications", {
        body: {
          userId,
          title,
          body,
          data: { type: "ai_health_alert", channel_id: "coa_alerts" },
        },
      });
    } catch (e) {
      console.error("[ai-health] push failed:", e);
    }
  }

  return { consecutiveFailures: consecutive, alerted: staffIds.length > 0 };
}

serve(async (req: Request) => {
  const corsHeaders = getCorsHeaders(req.headers.get("Origin"));
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  const url = new URL(req.url);
  const isCron =
    CRON_SECRET.length > 0 && req.headers.get("x-cron-secret") === CRON_SECRET;

  try {
    // Config snapshot — secret-free, no inference (mirrors kael-ai ?health=ai).
    if (url.searchParams.get("health") === "ai") {
      return jsonResponse(corsHeaders, getAiHealth());
    }

    const wantsProbe =
      url.searchParams.get("probe") === "1" || req.method === "POST";

    if (!wantsProbe) {
      // Bare GET = liveness only.
      return jsonResponse(corsHeaders, {
        ok: hasAnyProvider(),
        active_provider: activeProvider(),
        ts: new Date().toISOString(),
      });
    }

    // POST probe path is cron-only.
    if (req.method === "POST") {
      if (!isCron) {
        return jsonResponse(corsHeaders, { error: "cron_secret_required" }, 401);
      }
      const round = await runProbeRound();
      const { consecutiveFailures, alerted } = await recordAndAlert(round);
      return jsonResponse(corsHeaders, {
        ok: round.summaryOk,
        degraded: round.degraded,
        active_provider: round.active,
        detail: round.detail,
        latency_ms: round.latencyMs,
        consecutive_failures: consecutiveFailures,
        alerted,
        ts: new Date().toISOString(),
      });
    }

    // GET ?probe=1 — staff JWT only (the COA console's "Run probe now").
    const authHeader = req.headers.get("Authorization") ?? "";
    const token = authHeader.replace(/^Bearer\s+/i, "");
    if (!token) {
      return jsonResponse(corsHeaders, { error: "sign_in_required" }, 401);
    }
    const userClient = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_ANON_KEY") ?? "", {
      global: { headers: { Authorization: `Bearer ${token}` } },
      auth: { persistSession: false, autoRefreshToken: false },
    });
    const { data: userData } = await userClient.auth.getUser(token);
    const uid = userData?.user?.id;
    if (!uid) {
      return jsonResponse(corsHeaders, { error: "invalid_session" }, 401);
    }
    const { data: profile } = await userClient
      .from("profiles")
      .select("role")
      .eq("id", uid)
      .maybeSingle();
    const role = (profile as { role?: string } | null)?.role ?? "";
    if (!["superadmin", "super_admin", "coa_employee", "employee"].includes(role)) {
      return jsonResponse(corsHeaders, { error: "staff_only" }, 403);
    }

    const round = await runProbeRound();
    const { consecutiveFailures, alerted } = await recordAndAlert(round);
    return jsonResponse(corsHeaders, {
      ok: round.summaryOk,
      degraded: round.degraded,
      active_provider: round.active,
      detail: round.detail,
      latency_ms: round.latencyMs,
      consecutive_failures: consecutiveFailures,
      alerted,
      ts: new Date().toISOString(),
    });
  } catch (e) {
    console.error("[ai-health] error:", e);
    return jsonResponse(
      corsHeaders,
      { error: e instanceof Error ? e.message : "unknown error" },
      500,
    );
  }
});
