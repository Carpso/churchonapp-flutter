// Lenco webhook - HMAC-SHA512 signature (x-lenco-signature) with ?secret= fallback.
// Never 502. Never create coa_payments from payout webhooks. Audit details jsonb.
// @ts-ignore Deno global declaration for non-Deno IDEs
declare const Deno: { env: { get(key: string): string | undefined } };
// @ts-ignore
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
// @ts-ignore
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { settleReference, enqueueChurchAutoPayouts, sweepPlatformFees } from "../_shared/settlement.ts";
import { verifyLencoWebhook, lencoCollectionStatus, lencoTransferStatus, lencoConfigured } from "../_shared/lenco.ts";

interface LencoWebhookPayload {
  event?: string;
  type?: string;
  status?: string;
  data?: Record<string, unknown>;
  reference?: string;
  referenceId?: string;
  [key: string]: unknown;
}

const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const supabase = createClient(supabaseUrl, supabaseServiceKey);

function mapStatus(raw: string): "settled" | "failed" | "pending" {
  const s = raw.toLowerCase();
  if (["successful", "success", "paid", "completed", "settled"].includes(s)) return "settled";
  if (["failed", "rejected", "cancelled", "declined", "error", "expired", "timeout"].includes(s)) return "failed";
  return "pending";
}

function isPayoutLike(payload: LencoWebhookPayload): boolean {
  const ev = `${payload.event ?? ""} ${payload.type ?? ""}`.toLowerCase();
  return ev.includes("transfer") || ev.includes("disbursement") || ev.includes("payout") || ev.includes("settlement");
}

async function audit(action: string, entityId: string | null, details: Record<string, unknown>, clientIp: string): Promise<void> {
  try {
    await supabase.from("audit_logs").insert({
      action,
      entity_type: "coa_payments",
      entity_id: entityId || null,
      details: { ...details, user_agent: "lenco-webhook" },
      ip_address: clientIp,
    });
  } catch { /* non-critical */ }
}

async function processWebhook(payload: LencoWebhookPayload, clientIp: string): Promise<Response> {
  const startTime = Date.now();
  const data = (payload.data ?? {}) as Record<string, unknown>;
  const reference = String(data.reference ?? data.referenceId ?? payload.reference ?? payload.referenceId ?? "");
  const idempotencyKey = `lenco-${reference}`;
  const statusRaw = String(data.status ?? payload.status ?? "").toLowerCase();
  const newStatus = mapStatus(statusRaw);

  console.log(`[LencoWebhook] ref=${reference} status=${statusRaw} event=${payload.event ?? payload.type ?? ""}`);

  if (!reference) {
    await audit("webhook_received", null, { event: payload.event ?? payload.type, status: statusRaw, reason: "missing_reference" }, clientIp);
    return new Response(JSON.stringify({ status: "ignored", reason: "missing_reference" }), { headers: { "Content-Type": "application/json" } });
  }

  if (newStatus === "pending") {
    return new Response(JSON.stringify({ status: "ignored", reason: "pending_status", reference }), { headers: { "Content-Type": "application/json" } });
  }

  // Payout/transfer confirmations: update payout_tasks, never create coa_payments.
  const { data: payoutTask } = await supabase
    .from("payout_tasks")
    .select("id, user_id, source, source_ref, status")
    .eq("payout_ref", reference)
    .maybeSingle();

  if (payoutTask || isPayoutLike(payload)) {
    if (payoutTask) {
      // Re-verify with Lenco before finalizing (never trust body alone).
      let verified: "settled" | "failed" | "pending" = newStatus;
      if (lencoConfigured()) {
        try {
          const st = await lencoTransferStatus(undefined, reference);
          if (st.status === "success") verified = "settled";
          else if (st.status === "failed") verified = "failed";
          else verified = "pending";
        } catch { /* use mapped status */ }
      }
      if (verified === "pending") {
        return new Response(JSON.stringify({ status: "ignored", reason: "payout_pending", reference }), { headers: { "Content-Type": "application/json" } });
      }
      const now = new Date().toISOString();
      if (verified === "settled") {
        await supabase.from("payout_tasks").update({ status: "paid", processed_at: now, updated_at: now, last_error: null })
          .eq("id", payoutTask.id).in("status", ["processing", "pending"]);
        if (payoutTask.source === "church_payout" && payoutTask.source_ref) {
          await supabase.from("church_withdrawals").update({ status: "paid", processed_at: now, updated_at: now, lipila_reference: reference }).eq("id", payoutTask.source_ref);
          try { await sweepPlatformFees(supabase); } catch (sweepErr) { console.error(`[LencoWebhook] Fee sweep failed: ${sweepErr}`); }
        }
      } else if (verified === "failed") {
        await supabase.from("payout_tasks").update({ status: "pending", last_error: String(data.reasonForFailure ?? payload.event ?? "lenco_failed").slice(0, 400), updated_at: now })
          .eq("id", payoutTask.id).eq("status", "processing");
        if (payoutTask.source === "church_payout" && payoutTask.source_ref) {
          await supabase.from("church_withdrawals").update({ status: "failed", last_error: String(data.reasonForFailure ?? "lenco_failed").slice(0, 400), updated_at: now }).eq("id", payoutTask.source_ref);
        }
      }
    } else {
      await audit("webhook_received", null, { event: payload.event ?? payload.type, status: statusRaw, reference, reason: "payout_confirmation" }, clientIp);
      return new Response(JSON.stringify({ status: "ignored", reason: "payout_confirmation" }), { headers: { "Content-Type": "application/json" } });
    }
    await audit("webhook_processed", null, { event: payload.event ?? payload.type, status: statusRaw, reference, payout_task_id: payoutTask.id }, clientIp);
    return new Response(JSON.stringify({ status: "ok", reference, payout_status: newStatus }), { headers: { "Content-Type": "application/json" } });
  }

  // Collection: find pre-created coa_payments row. Never create from payout webhook; also do not create orphan collections.
  const { data: payment } = await supabase.from("coa_payments").select("id, status, user_id").eq("payment_ref", reference).maybeSingle();
  if (!payment) {
    await audit("webhook_received", null, { event: payload.event ?? payload.type, status: statusRaw, reference, reason: "unknown_collection" }, clientIp);
    return new Response(JSON.stringify({ status: "ignored", reason: "unknown_collection" }), { headers: { "Content-Type": "application/json" } });
  }

  const terminal = ["settled", "failed", "refunded"];
  if (terminal.includes(String(payment.status ?? "").toLowerCase())) {
    await audit("webhook_duplicate", payment.id, { event: payload.event ?? payload.type, status: statusRaw, reference, existing_status: payment.status }, clientIp);
    return new Response(JSON.stringify({ status: "duplicate", reference }), { headers: { "Content-Type": "application/json" } });
  }

  // Re-verify collection with Lenco before settling (never trust body alone).
  let verifiedStatus: "settled" | "failed" | "pending" = newStatus;
  if (lencoConfigured()) {
    try {
      const st = await lencoCollectionStatus(undefined, reference);
      if (st.status === "success") verifiedStatus = "settled";
      else if (st.status === "failed") verifiedStatus = "failed";
      else verifiedStatus = "pending";
    } catch { /* use mapped */ }
  }
  if (verifiedStatus === "pending") {
    return new Response(JSON.stringify({ status: "ignored", reason: "collection_pending", reference }), { headers: { "Content-Type": "application/json" } });
  }

  const now = new Date().toISOString();
  const updateData: Record<string, unknown> = {
    status: verifiedStatus,
    updated_at: now,
    webhook_idempotency: idempotencyKey,
  };
  if (verifiedStatus === "settled") updateData.settled_at = now;

  const { data: updated, error: updateError } = await supabase
    .from("coa_payments")
    .update(updateData)
    .eq("payment_ref", reference)
    .in("status", ["pending", "initiated", "processing", ""])
    .select("id, user_id, amount, service_type, category")
    .maybeSingle();

  if (updateError) {
    console.error(`[LencoWebhook] Update failed: ${updateError.message}`);
    await audit("webhook_error", payment.id, { reference, error: updateError.message }, clientIp);
    return new Response(JSON.stringify({ status: "error", reference }), { status: 200, headers: { "Content-Type": "application/json" } });
  }

  const paymentId = (updated as any)?.id ?? payment.id;

  if (verifiedStatus === "settled" && paymentId) {
    try {
      const settle = await settleReference(supabase, reference);
      console.log(`[LencoWebhook] Settlement for ref=${reference}: checked=${settle.checked}, paid=${settle.paid}, failed=${settle.failed}`);
    } catch (settleErr) {
      console.error(`[LencoWebhook] Settlement failed for ref=${reference}: ${settleErr}`);
    }
    try {
      const enqueued = await enqueueChurchAutoPayouts(supabase);
      if (enqueued.enqueued > 0) console.log(`[LencoWebhook] Church auto-payout: enqueued=${enqueued.enqueued}`);
    } catch (enqueueErr) {
      console.error(`[LencoWebhook] Church auto-payout enqueue failed: ${enqueueErr}`);
    }
  }

  await audit("webhook_processed", paymentId, { event: payload.event ?? payload.type, status: statusRaw, reference, processing_time_ms: Date.now() - startTime }, clientIp);
  return new Response(JSON.stringify({ status: "ok", reference, payment_status: verifiedStatus }), { headers: { "Content-Type": "application/json" } });
}

serve(async (req: Request) => {
  const startTime = Date.now();
  const clientIp = req.headers.get("x-forwarded-for") ?? req.headers.get("cf-connecting-ip") ?? "unknown";

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), { status: 405, headers: { "Content-Type": "application/json" } });
  }

  const rawBody = await req.text();
  let payload: LencoWebhookPayload;
  try {
    payload = JSON.parse(rawBody);
  } catch {
    await audit("webhook_rejected", null, { reason: "invalid_json" }, clientIp);
    return new Response(JSON.stringify({ error: "Invalid JSON" }), { status: 400, headers: { "Content-Type": "application/json" } });
  }

  // Auth: X-Lenco-Signature HMAC-SHA512 (primary) or ?secret= fallback.
  const signature = req.headers.get("x-lenco-signature") ?? req.headers.get("X-Lenco-Signature") ?? "";
  const url = new URL(req.url);
  const urlSecret = url.searchParams.get("secret") ?? "";
  const webhookKey = Deno.env.get("LENCO_WEBHOOK_KEY") ?? Deno.env.get("LIPILA_WEBHOOK_SECRET") ?? "";

  let authenticated = false;
  let authMethod = "none";
  if (signature) {
    authenticated = await verifyLencoWebhook(undefined, rawBody, signature);
    authMethod = "lenco-signature";
  }
  if (!authenticated && urlSecret && webhookKey && urlSecret === webhookKey) {
    authenticated = true;
    authMethod = "url-secret";
  }
  // If no webhook key configured at all, reject - never process unauthenticated money webhooks.
  if (!authenticated) {
    await audit("webhook_rejected", null, { reason: "auth_failed", auth_method: authMethod }, clientIp);
    return new Response(JSON.stringify({ error: "Unauthorized" }), { status: 401, headers: { "Content-Type": "application/json" } });
  }

  await audit("webhook_received", null, { event: payload.event ?? payload.type, reference: (payload.data as any)?.reference ?? payload.reference, auth_method: authMethod }, clientIp);

  try {
    const result = await processWebhook(payload, clientIp);
    console.log(`[LencoWebhook] Responding ${result.status} (${Date.now() - startTime}ms) via ${authMethod}`);
    return result;
  } catch (err) {
    console.error(`[LencoWebhook] Error: ${err}`);
    await audit("webhook_error", null, { message: err instanceof Error ? err.message : String(err) }, clientIp).catch(() => {});
    return new Response(JSON.stringify({ error: "Internal server error" }), { status: 500, headers: { "Content-Type": "application/json" } });
  }
});
