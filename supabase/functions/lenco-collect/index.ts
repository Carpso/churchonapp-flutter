import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { checkRateLimit } from "../_shared/rate-limit.ts";
import { getCorsHeaders } from "../_shared/cors.ts";
import { sanitizeNarration } from "../_shared/sanitize.ts";
import { lencoCollect, lencoConfigured } from "../_shared/lenco.ts";
import {
  reconcileCollection,
  CONFIRMED_STATUSES,
  DECLINED_STATUSES,
} from "../_shared/collection-reconcile.ts";

serve(async (req: Request) => {
  const corsHeaders = getCorsHeaders(req.headers.get("Origin"));
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return new Response(JSON.stringify({ error: "Method not allowed" }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
      status: 405,
    });
  }

  try {
    const authHeader = req.headers.get("Authorization");
    if (!authHeader) {
      return new Response(JSON.stringify({ error: "No authorization header" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseAnonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const supabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    });

    const { data: { user }, error: authError } = await supabase.auth.getUser();
    if (authError || !user) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), {
        status: 401,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const rateLimit = await checkRateLimit(supabase, user.id, "lenco-collect");
    if (!rateLimit.allowed) {
      return new Response(JSON.stringify({ error: "Too many requests. Please wait before retrying." }), {
        status: 429,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const body = await req.json();
    const { action } = body;

    if (action === "status") {
      const { reference } = body;
      if (!reference) {
        return new Response(JSON.stringify({ error: "reference is required for status check" }), {
          status: 400,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const { data: owned, error: ownedErr } = await supabase
        .from("coa_payments")
        .select("id, user_id, status")
        .eq("payment_ref", reference)
        .maybeSingle();

      if (ownedErr) {
        console.error(`[lenco-collect] ownership lookup failed: ${ownedErr.message}`);
        return new Response(JSON.stringify({ error: "Status check failed" }), {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      if (!owned) {
        return new Response(JSON.stringify({ error: "Not found" }), {
          status: 404,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const { data: profile } = await supabase
        .from("profiles")
        .select("role")
        .eq("id", user.id)
        .maybeSingle();
      const role = String(profile?.role ?? "").toLowerCase();
      const isStaff = ["superadmin", "super_admin", "coa_employee", "employee"].includes(role);
      if (owned.user_id !== user.id && !isStaff) {
        return new Response(JSON.stringify({ error: "Not found" }), {
          status: 404,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }

      const { outcome, status: providerStatus } = await reconcileCollection(
        supabase,
        reference,
        { kind: "momo" },
      );

      const finalStatus = String(owned.status ?? "").toLowerCase();
      const resolved = CONFIRMED_STATUSES.includes(finalStatus)
        ? "confirmed"
        : DECLINED_STATUSES.includes(finalStatus)
        ? "declined"
        : outcome;

      return new Response(
        JSON.stringify({ reference, status: resolved, provider_status: providerStatus, outcome }),
        { status: 200, headers: { ...corsHeaders, "Content-Type": "application/json" } },
      );
    }

    if (action !== "initiate") {
      return new Response(JSON.stringify({ error: "Invalid action. Use 'initiate' or 'status'" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const { accountNumber, amount, narration, reference: providedReference, metadata } = body;

    if (!accountNumber || !amount || amount <= 0) {
      return new Response(JSON.stringify({ error: "Invalid collection parameters: accountNumber and amount are required" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (!/^260\d{9}$/.test(accountNumber)) {
      return new Response(JSON.stringify({ error: "Invalid mobile money number. Must be a valid Zambian number (260XXXXXXXXX)" }), {
        status: 400,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    if (!lencoConfigured()) {
      return new Response(JSON.stringify({ error: "Lenco not configured on server" }), {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const referenceId = providedReference ?? crypto.randomUUID();

    const rawMeta: Record<string, unknown> =
      metadata && typeof metadata === "object" && !Array.isArray(metadata)
        ? metadata as Record<string, unknown>
        : {};
    const meta: Record<string, unknown> = { ...rawMeta };
    if (!meta.user_id && user.id) meta.user_id = user.id;

    // Pre-create pending anchor before provider round-trip (invariant).
    const { error: insertError } = await supabase
      .from("coa_payments")
      .upsert({
        user_id: user.id,
        service_type: typeof rawMeta.service_type === "string" ? rawMeta.service_type : "lenco_collect",
        amount: amount,
        payment_ref: referenceId,
        status: "pending",
        phone_number: accountNumber,
        category: typeof rawMeta.category === "string" ? rawMeta.category : null,
        metadata: Object.keys(meta).length > 0 ? meta : null,
      }, { onConflict: "payment_ref", ignoreDuplicates: true });
    if (insertError) {
      console.error(`[lenco-collect] Could not pre-create coa_payments row: ${insertError.message}`);
      return new Response(JSON.stringify({ error: "Could not create payment anchor" }), {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const collectRes = await lencoCollect(
      undefined,
      accountNumber,
      Number(amount),
      referenceId,
      sanitizeNarration(narration ?? "") || "COA payment",
    );

    if (!collectRes.ok) {
      console.error("[lenco-collect] collection failed:", collectRes.status, collectRes.raw);
      return new Response(JSON.stringify({ error: "Collection failed", details: collectRes.raw ?? collectRes.status }), {
        status: 502,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    return new Response(JSON.stringify({ success: true, reference: referenceId, data: collectRes }), {
      status: 200,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    return new Response(JSON.stringify({ error: (error as Error).message }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});
