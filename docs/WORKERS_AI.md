# Workers AI for Church On App (the token-free bridge)

**Status: LIVE (2026-12-03).** `GET .../functions/v1/kael-ai?health=ai&probe=1`
returns `active_provider: workers-ai` with `inference: {ok: true}`.

---

## 1. Why this exists

Kael (and quiz generation, document extraction, data import) needs a language
model. The chain in `supabase/functions/_shared/ai.ts` is:

```
Workers AI → HuggingFace → clear error
```

Workers AI was never switched on because it needs a credential the Edge
Functions can hold, and there were two blockers:

1. **A Cloudflare API token has to be created in the dashboard.** OAuth tokens
   (wrangler) are explicitly forbidden from minting API tokens — every attempt
   returns `9109 Unauthorized to access requested resource`, on
   `/user/tokens`, `/user/tokens/permission_groups` and `/accounts/{id}/tokens`.
2. **Supabase Edge Functions run on Deno** and therefore cannot hold a
   Cloudflare Workers `[ai]` binding, which is the standard token-free way to
   reach Workers AI.

The result was Kael silently degrading to HuggingFace, whose free inference
credits ran out (HTTP 402), so Kael returned "resting right now" for every call.

## 2. The bridge

`cloudflare/coa-workers-ai/` is a ~3 KB Worker with an `[ai]` binding. It needs
**no API token of its own** — the binding is granted by the platform.

```
Supabase Edge Function (Deno)
   │  POST https://coa-workers-ai.godfreymoseskalambo.workers.dev/<model>
   │  Authorization: Bearer <AI_SHARED_SECRET>
   ▼
Cloudflare Worker  ── env.AI.run(model, body) ──▶  Workers AI
```

It passes bytes through rather than reshaping them, because
`_shared/ai.ts` already understands both Workers AI response shapes:

| Request | Worker returns | Parsed by |
|---|---|---|
| `stream: false` | the raw result JSON (`{response}` **or** `{choices:[{message:{content}}]}`) | `extractWorkersAiText` |
| `stream: true` | the raw Workers AI SSE body, unchanged | `extractWorkersAiDelta` |

`GET /health` is a secret-free probe (`ai_binding`, `shared_secret_set`) and
never echoes the secret.

## 3. Configuration

**Worker** (already applied):

```bash
cd cloudflare/coa-workers-ai
npx wrangler deploy
npx wrangler secret put AI_SHARED_SECRET     # paste a 64-char random hex
```

**Supabase secrets** (already applied):

```bash
supabase secrets set \
  CLOUDFLARE_AI_TOKEN=<the same AI_SHARED_SECRET> \
  CF_AI_GATEWAY_URL=https://coa-workers-ai.godfreymoseskalambo.workers.dev
```

`getAiConfig()` needs **both** `CLOUDFLARE_ACCOUNT_ID` and
`CLOUDFLARE_AI_TOKEN` to consider Workers AI configured, and
`workersAiEndpoint()` appends `/<model>`, which is exactly the Worker's route.
So `CLOUDFLARE_AI_TOKEN` here is the *Worker's* shared secret, not a Cloudflare
token. That is deliberate — do not "fix" it.

**Redeploy the AI functions after changing either secret** (they read
`Deno.env.get()` at cold start):

```bash
supabase functions deploy kael-ai --no-verify-jwt
supabase functions deploy generate-quiz-batch --no-verify-jwt
supabase functions deploy quiz-import --no-verify-jwt
supabase functions deploy data-import --no-verify-jwt
supabase functions deploy hf-keep-warm --no-verify-jwt
```

**Verify:**

```bash
curl ".../functions/v1/kael-ai?health=ai&probe=1"
# → {"status":"ok","active_provider":"workers-ai",
#    "providers":{"workers_ai":{"configured":true,"gateway":true},...},
#    "inference":{"ok":true,"provider":"workers-ai","ms":873}}
```

`&probe=1` runs a **real** 1-token inference, so it reports the actual upstream
result. A config-only probe lied for weeks while HuggingFace was returning 402.

## 4. Known-good models

| Model | Notes |
|---|---|
| `@cf/meta/llama-3.3-70b-instruct-fp8-fast` | repo default (`CF_DEFAULT_MODEL`); verified working |
| `@cf/meta/llama-3.1-8b-instruct` | **DEPRECATED 2026-05-30** — `5028` from `env.AI.run`. Do not use. |
| `@cf/meta/llama-3.1-8b-fast-v2` | what the REST `ai/run` path auto-routed to; content/tool-calling only |

Override with `CF_AI_MODEL`. Wrong or retired model ids surface as
`5028: ... was deprecated`, which the Worker returns as
`{"error":"workers_ai_failed","message":"..."}` with HTTP 502, and
`_shared/ai.ts` then falls back to HuggingFace (still 402 until HF credits are
topped up) — so a deprecated model looks like "Kael is down", not like a model
problem. Check the `message` first.

## 5. Switching to a real Cloudflare API token later

If someone with dashboard access creates a token with
**Account → Workers AI → Read**:

```bash
supabase secrets unset CF_AI_GATEWAY_URL
supabase secrets set CLOUDFLARE_AI_TOKEN=<real token>
# redeploy the AI functions
```

Nothing else changes — `_shared/ai.ts` uses the raw
`api.cloudflare.com/.../ai/run/<model>` endpoint when `CF_AI_GATEWAY_URL` is
absent. The Worker can then be deleted (`npx wrangler delete coa-workers-ai`)
or kept as a fallback.

## 6. Cost

Workers AI is included in the **Workers Paid** plan: 10,000 neurons/day, then
$0.011 per 1,000 neurons. Observed cost per short reply on the 70B model:
~1.5–4 neurons. The probed `llama-3.3-70b-instruct-fp8-fast` call used
1.5 neurons; a 15-token streaming reply used ~4.2.

## 7. Security notes

- The Worker is public but requires `Authorization: Bearer <AI_SHARED_SECRET>`;
  an unauthenticated POST returns `{"error":"unauthorized"}` (verified).
- The secret lives only in (a) the Worker secret store and (b) the Supabase
  secret store. It is never in `.env`, the app bundle, or the repo.
- The Worker does not log prompts or completions; it logs only the model name
  and an error message on failure.
- Rotate by rerunning `wrangler secret put AI_SHARED_SECRET` **and**
  `supabase secrets set CLOUDFLARE_AI_TOKEN=<new>` (both sides must match, or
  every call 401s and falls back to HuggingFace).
