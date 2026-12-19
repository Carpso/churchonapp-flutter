// @ts-nocheck
// verse-align: build the verse timestamp map for a recorded chapter audio file.
//
// The TTS player is synced by the engine, but the R2 recordings are plain MP3s
// (one file can span a RANGE of chapters), so highlighting the verse being
// heard needs timestamps. This function transcribes the audio with Whisper on
// Workers AI and matches the transcript to the verse text, then caches the
// result in `verse_timestamps` (read by the app, written only here).
//
// Callers: platform staff (JWT) or cron (x-cron-secret).
// Body: { book_name, chapter, verses: [{verse, text}], audio_url, translation_code? }
//
// GET ?health=align -> secret-free booleans (never echoes a secret).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getCorsHeaders } from "../_shared/cors.ts";

const AI_MODEL =
  Deno.env.get("CF_ALIGN_MODEL") ?? "@cf/openai/whisper-large-v3-turbo";

function json(body: unknown, status = 200, cors: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

/** Base64 without blowing the stack on multi-MB audio. */
function toBase64(bytes: Uint8Array): string {
  let binary = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

const normalize = (s: string) =>
  s
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .replace(/\s+/g, " ")
    .trim();

type Segment = { start: number; end: number; text: string };

/**
 * Flattens the transcript into a token stream that remembers when each token
 * was spoken. Whisper gives segments (and sometimes words); segments are always
 * present, so tokens inside a segment are spread evenly by character count.
 */
function buildTokenTimeline(segments: Segment[]): {
  tokens: string[];
  starts: number[];
} {
  const tokens: string[] = [];
  const starts: number[] = [];
  for (const seg of segments) {
    const words = normalize(seg.text).split(" ").filter(Boolean);
    if (words.length === 0) continue;
    const totalChars = words.reduce((n, w) => n + w.length + 1, 0);
    let consumed = 0;
    for (const w of words) {
      tokens.push(w);
      starts.push(seg.start + ((seg.end - seg.start) * consumed) / totalChars);
      consumed += w.length + 1;
    }
  }
  return { tokens, starts };
}

/**
 * Finds where `needle` starts in `haystack`, searching from `from`.
 * Uses the first few significant words so a mis-transcribed name does not
 * break the match, and falls back to -1 when nothing plausible is found.
 */
function findVerseStart(
  haystack: string[],
  needle: string[],
  from: number,
): number {
  const significant = needle.filter((w) => w.length > 2);
  const probe = (significant.length >= 3 ? significant : needle).slice(0, 4);
  if (probe.length === 0) return -1;
  outer: for (let i = from; i <= haystack.length - probe.length; i++) {
    for (let k = 0; k < probe.length; k++) {
      if (haystack[i + k] !== probe[k]) continue outer;
    }
    return i;
  }
  // Retry with just the first significant word (Whisper paraphrases numbers).
  if (significant.length > 0) {
    for (let i = from; i < haystack.length; i++) {
      if (haystack[i] === significant[0]) return i;
    }
  }
  return -1;
}

Deno.serve(async (req: Request) => {
  const cors = getCorsHeaders(req.headers.get("Origin") ?? "");
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: cors });
  }

  const url = new URL(req.url);
  if (url.searchParams.get("health") === "align") {
    return json(
      {
        status: "ok",
        model: AI_MODEL,
        secrets: {
          CF_AI_GATEWAY_URL: Boolean(Deno.env.get("CF_AI_GATEWAY_URL")),
          CLOUDFLARE_AI_TOKEN: Boolean(Deno.env.get("CLOUDFLARE_AI_TOKEN")),
          R2_PUBLIC_DOMAIN: Boolean(Deno.env.get("R2_PUBLIC_DOMAIN")),
          SUPABASE_SERVICE_ROLE_KEY: Boolean(
            Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),
          ),
        },
      },
      200,
      cors,
    );
  }

  if (req.method !== "POST") {
    return json({ error: "method_not_allowed" }, 405, cors);
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(supabaseUrl, serviceKey);

  // ---- authorization: platform staff JWT or cron secret -------------------
  const cronSecret = Deno.env.get("CRON_SECRET") ?? "";
  const providedCron = req.headers.get("x-cron-secret") ?? "";
  const authHeader = req.headers.get("Authorization") ?? "";
  let authorized = Boolean(cronSecret) && providedCron === cronSecret;

  if (!authorized && authHeader.startsWith("Bearer ")) {
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
    const asUser = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
    });
    const { data: isStaff } = await asUser.rpc("is_platform_staff");
    authorized = isStaff === true;
  }
  if (!authorized) {
    return json({ error: "forbidden" }, 403, cors);
  }

  // ---- inputs ------------------------------------------------------------
  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400, cors);
  }

  const bookName = String(body.book_name ?? "").trim();
  const chapter = Number(body.chapter ?? 0);
  const translation = String(body.translation_code ?? "kjv").trim() || "kjv";
  const audioUrl = String(body.audio_url ?? "").trim();
  const verses = Array.isArray(body.verses) ? body.verses : [];

  if (!bookName || !Number.isInteger(chapter) || chapter < 1) {
    return json({ error: "book_and_chapter_required" }, 400, cors);
  }
  if (verses.length === 0 || verses.length > 200) {
    return json({ error: "verses_required" }, 400, cors);
  }

  // Only our own recording bucket may be fetched (no open fetch proxy).
  const publicDomain = (Deno.env.get("R2_PUBLIC_DOMAIN") ?? "").replace(
    /^https?:\/\//,
    "",
  );
  let audio: Uint8Array;
  try {
    const parsed = new URL(audioUrl);
    if (
      !publicDomain ||
      parsed.host !== publicDomain ||
      !parsed.pathname.startsWith("/bible-audio/") ||
      !parsed.pathname.endsWith(".mp3")
    ) {
      return json({ error: "audio_url_not_allowed" }, 400, cors);
    }
    const res = await fetch(audioUrl);
    if (!res.ok) return json({ error: `audio_fetch_${res.status}` }, 502, cors);
    audio = new Uint8Array(await res.arrayBuffer());
  } catch (e) {
    return json({ error: "audio_unreachable", detail: String(e) }, 502, cors);
  }
  if (audio.length === 0) {
    return json({ error: "audio_empty" }, 400, cors);
  }

  const gateway = (Deno.env.get("CF_AI_GATEWAY_URL") ?? "").replace(/\/+$/, "");
  const aiToken = Deno.env.get("CLOUDFLARE_AI_TOKEN") ?? "";
  if (!gateway || !aiToken) {
    return json({ error: "ai_not_configured" }, 503, cors);
  }

  // ---- transcribe --------------------------------------------------------
  let transcript: Record<string, unknown>;
  try {
    const aiRes = await fetch(`${gateway}/${encodeURIComponent(AI_MODEL)}`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${aiToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ audio: toBase64(audio) }),
    });
    if (!aiRes.ok) {
      const detail = (await aiRes.text()).slice(0, 300);
      return json({ error: `ai_${aiRes.status}`, detail }, 502, cors);
    }
    transcript = await aiRes.json();
  } catch (e) {
    return json({ error: "ai_unreachable", detail: String(e) }, 502, cors);
  }

  // Whisper returns segments (and sometimes words). Accept both shapes.
  const rawSegments = (transcript.segments ??
    transcript.result?.segments ??
    []) as Array<Record<string, unknown>>;
  const segments: Segment[] = rawSegments
    .map((s) => ({
      start: Number(s.start ?? 0),
      end: Number(s.end ?? s.start ?? 0),
      text: String(s.text ?? ""),
    }))
    .filter((s) => s.text.trim().length > 0);
  if (segments.length === 0 && typeof transcript.text === "string") {
    // No segment timings: one block for the whole file (all verses get the
    // same bracket, which the client renders as "no sync" rather than lying).
    segments.push({ start: 0, end: 0, text: transcript.text });
  }
  if (segments.length === 0) {
    return json({ error: "no_transcript" }, 502, cors);
  }

  // ---- align -------------------------------------------------------------
  const { tokens, starts } = buildTokenTimeline(segments);
  const ordered = [...verses]
    .map((v) => ({
      verse: Number(v.verse ?? 0),
      text: String(v.text ?? ""),
    }))
    .filter((v) => v.verse > 0 && v.text.trim().length > 0)
    .sort((a, b) => a.verse - b.verse);

  const found: Array<{ verse: number; start: number }> = [];
  let cursor = 0;
  for (const v of ordered) {
    const needle = normalize(v.text).split(" ").filter(Boolean);
    const at = findVerseStart(tokens, needle, cursor);
    if (at >= 0) {
      found.push({ verse: v.verse, start: starts[at] });
      cursor = at + 1;
    }
  }

  const durationSec = Number(transcript.duration ?? 0) ||
    (segments.length ? segments[segments.length - 1].end : 0);

  // Fill unmatched verses by interpolation between their matched neighbours,
  // and label every row with how it was produced.
  const rows: Array<Record<string, unknown>> = [];
  let estimated = 0;
  for (let i = 0; i < ordered.length; i++) {
    const v = ordered[i];
    const hit = found.find((f) => f.verse === v.verse);
    let startSec: number;
    let method = "whisper";
    if (hit) {
      startSec = hit.start;
    } else {
      const prev = [...found].reverse().find((f) => f.verse < v.verse);
      const next = found.find((f) => f.verse > v.verse);
      const lo = prev?.start ?? 0;
      const hi = next?.start ?? durationSec;
      const between = ordered.filter(
        (o) => o.verse >= (prev?.verse ?? 0) && o.verse <= (next?.verse ?? 1e9),
      ).length;
      const idx = between > 0 ? (ordered.indexOf(v) % between) : 0;
      startSec = lo + ((hi - lo) * (idx + 1)) / (between + 1);
      method = "estimated";
      estimated++;
    }
    rows.push({ verse: v.verse, start_ms: Math.round(startSec * 1000), method });
  }

  // end_ms = next verse start (or the end of the audio).
  const endFallback = Math.round((durationSec || 0) * 1000);
  for (let i = 0; i < rows.length; i++) {
    const nextStart = i + 1 < rows.length ? rows[i + 1].start_ms : endFallback;
    rows[i].end_ms = Math.max(rows[i].start_ms, nextStart);
  }

  const payload = rows.map((r) => ({
    translation_code: translation,
    book_name: bookName,
    chapter,
    verse: r.verse,
    start_ms: r.start_ms,
    end_ms: r.end_ms,
    method: r.method,
    audio_url: audioUrl,
  }));

  const { error: upsertError } = await admin
    .from("verse_timestamps")
    .upsert(payload, {
      onConflict: "translation_code,book_name,chapter,verse",
    });
  if (upsertError) {
    return json({ error: "store_failed", detail: upsertError.message }, 500, cors);
  }

  return json(
    {
      ok: true,
      book_name: bookName,
      chapter,
      aligned: payload.length,
      matched: found.length,
      estimated,
      duration_ms: endFallback,
      audio_bytes: audio.length,
    },
    200,
    cors,
  );
});
