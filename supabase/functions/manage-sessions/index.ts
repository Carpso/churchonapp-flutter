import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function decodeJwtPayload(token: string): Record<string, unknown> {
  try {
    const part = token.split(".")[1];
    if (!part) return {};
    const b64 = part.replace(/-/g, "+").replace(/_/g, "/");
    const json = atob(b64.padEnd(b64.length + (4 - (b64.length % 4)) % 4, "="));
    return JSON.parse(json);
  } catch {
    return {};
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const jwt = authHeader.replace(/^Bearer\s+/i, "");
    const payload = decodeJwtPayload(jwt);
    const currentSessionId = String(payload.session_id ?? "");

    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !anonKey || !serviceKey) {
      return Response.json({ error: "Server not configured" }, { status: 500, headers: corsHeaders });
    }

    const userClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: { user }, error: userErr } = await userClient.auth.getUser();
    if (userErr || !user) {
      return Response.json({ error: "Unauthorized" }, { status: 401, headers: corsHeaders });
    }

    const body = await req.json().catch(() => ({}));
    const action = String(body?.action ?? "list");
    const admin = createClient(supabaseUrl, serviceKey);

    if (action === "list") {
      const { data, error } = await admin.auth.admin.listUserSessions(user.id);
      if (error) return Response.json({ error: error.message }, { status: 400, headers: corsHeaders });
      const sessions = (data?.sessions ?? []).map((s: any) => ({
        id: s.id,
        created_at: s.created_at,
        updated_at: s.updated_at,
        aal: s.aal,
        ip: s.ip ?? null,
        user_agent: s.user_agent ?? null,
        is_current: currentSessionId ? s.id === currentSessionId : false,
      }));
      return Response.json({ sessions, current_session_id: currentSessionId || null }, { headers: corsHeaders });
    }

    if (action === "revoke") {
      const sessionId = String(body?.session_id ?? "");
      if (!sessionId) return Response.json({ error: "session_id required" }, { status: 400, headers: corsHeaders });
      if (currentSessionId && sessionId === currentSessionId) {
        return Response.json({ error: "Cannot revoke current session here. Use sign out." }, { status: 400, headers: corsHeaders });
      }
      const { data, error: listErr } = await admin.auth.admin.listUserSessions(user.id);
      if (listErr) return Response.json({ error: listErr.message }, { status: 400, headers: corsHeaders });
      const owns = (data?.sessions ?? []).some((s: any) => s.id === sessionId);
      if (!owns) return Response.json({ error: "Session not found" }, { status: 404, headers: corsHeaders });
      const { error } = await admin.auth.admin.deleteSession(sessionId);
      if (error) return Response.json({ error: error.message }, { status: 400, headers: corsHeaders });
      return Response.json({ success: true }, { headers: corsHeaders });
    }

    if (action === "revoke_others") {
      const keepId = String(body?.keep_session_id ?? currentSessionId ?? "");
      const { data, error: listErr } = await admin.auth.admin.listUserSessions(user.id);
      if (listErr) return Response.json({ error: listErr.message }, { status: 400, headers: corsHeaders });
      const targets = (data?.sessions ?? []).filter((s: any) => !keepId || s.id !== keepId);
      let revoked = 0;
      for (const s of targets) {
        const { error } = await admin.auth.admin.deleteSession(s.id);
        if (!error) revoked++;
      }
      return Response.json({ success: true, revoked }, { headers: corsHeaders });
    }

    return Response.json({ error: "Unknown action" }, { status: 400, headers: corsHeaders });
  } catch (e) {
    return Response.json({ error: String(e) }, { status: 500, headers: corsHeaders });
  }
});
