// Cloudflare Worker: coa-workers-ai
//
// A thin, authenticated pass-through to Workers AI via the native `[ai]`
// binding (`env.AI`). It exists because Supabase Edge Functions run on Deno and
// cannot hold a Workers AI binding, and minting an API token requires dashboard
// access. This Worker needs no token of its own — only the shared secret below.
//
// Contract (matches `supabase/functions/_shared/ai.ts` exactly):
//
//   POST /<model>                        e.g. POST /@cf/meta/llama-3.3-70b-instruct-fp8-fast
//   Authorization: Bearer <AI_SHARED_SECRET>
//   body: { messages, max_tokens, temperature, top_p, stream }
//   (or for ASR models — e.g. POST /@cf/openai/whisper-large-v3-turbo —
//    body: { audio: <base64>, vad_filter?, condition_on_previous_text? })
//
//   stream: false  → the raw Workers AI result object as JSON
//                    (`{ "response": "..." }` or `{ choices: [...] }`)
//   stream: true   → the raw Workers AI SSE body, unchanged
//                    (`data: {"response":"..."}` … `data: [DONE]`)
//
// `_shared/ai.ts` already parses BOTH shapes (`extractWorkersAiText` /
// `extractWorkersAiDelta`), so this proxies bytes rather than reshaping them.
//
// GET /health → secret-free status (never echoes the secret).
//
// Wired into Supabase as:
//   CF_AI_GATEWAY_URL = https://<this-worker>.<subdomain>.workers.dev
//   CLOUDFLARE_AI_TOKEN = <AI_SHARED_SECRET>
//
// Deploy: npx wrangler deploy   (from this directory)
// Secret: npx wrangler secret put AI_SHARED_SECRET

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
  "Access-Control-Allow-Headers": "Authorization, Content-Type",
};

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, "Content-Type": "application/json" },
  });
}

/** Constant-time-ish string compare (avoids leaking length/prefix via timing). */
function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response("ok", { headers: CORS });
    }

    // Secret-free health probe: booleans only.
    if (request.method === "GET") {
      return json({
        status: env.AI && env.AI_SHARED_SECRET ? "ok" : "unconfigured",
        worker: "coa-workers-ai",
        ai_binding: Boolean(env.AI),
        shared_secret_set: Boolean(env.AI_SHARED_SECRET),
      });
    }

    if (request.method !== "POST") {
      return json({ error: "method_not_allowed" }, 405);
    }

    const provided = (request.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
    if (!env.AI_SHARED_SECRET || !safeEqual(provided, env.AI_SHARED_SECRET)) {
      return json({ error: "unauthorized" }, 401);
    }

    const model = decodeURIComponent(url.pathname.replace(/^\/+/, ""));
    if (!model || !model.includes("/")) {
      return json({ error: "model_required", hint: "POST /<@cf/model>" }, 400);
    }

    let body;
    try {
      body = await request.json();
    } catch {
      return json({ error: "invalid_json" }, 400);
    }
    // Chat models take `messages`; speech-to-text models (Whisper) take
    // `audio` (base64 or byte array) and no messages at all. Accept either
    // shape, and let Workers AI report model-specific validation errors.
    const hasMessages = body && Array.isArray(body.messages) && body.messages.length > 0;
    const hasAudio = body && (typeof body.audio === "string" || Array.isArray(body.audio));
    if (!hasMessages && !hasAudio) {
      return json({ error: "messages_required" }, 400);
    }

    const wantsStream = body.stream === true;

    try {
      const result = await env.AI.run(model, body);

      if (wantsStream) {
        if (!result || typeof result.getReader !== "function") {
          return json({ error: "stream_unavailable", model }, 502);
        }
        return new Response(result, {
          headers: {
            ...CORS,
            "Content-Type": "text/event-stream",
            "Cache-Control": "no-cache",
            "X-Model": model,
          },
        });
      }

      return new Response(JSON.stringify(result), {
        headers: { ...CORS, "Content-Type": "application/json", "X-Model": model },
      });
    } catch (e) {
      const message = e && e.message ? e.message : String(e);
      console.error(`[coa-workers-ai] ${model} failed: ${message}`);
      return json({ error: "workers_ai_failed", message, model }, 502);
    }
  },
};
