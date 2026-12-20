// @ts-nocheck
// verse-align — build the verse timestamp map for RECORDED chapter audio.
//
// WHY THIS EXISTS
// The R2 KJV recordings are not per chapter: `bible_audio_r2.dart` maps a RANGE
// of chapters to one file (Exodus 1-10 -> bible_006.mp3) and the dramatized
// files are ~60 MB / ~1 hour. Highlighting the verse being heard therefore
// needs a timestamp per verse, and a single Edge Function invocation cannot
// transcribe an hour inside its wall-clock budget.
//
// So this function works in BYTE RANGES and is RESUMABLE:
//   * it keeps a cursor in `verse_align_jobs` (byte_offset / seconds_offset /
//     last_verse) and processes chunks until its time budget is spent;
//   * call it again and it continues exactly where it stopped;
//   * when the last byte is done it calls `finalize_verse_timestamps()` so the
//     end_ms of every verse is the start of the next one.
//
// Audio -> text uses Whisper on Workers AI through the existing
// `coa-workers-ai` bridge (Supabase Edge Functions cannot hold an `[ai]`
// binding). VAD is deliberately DISABLED: it removes silence and would shift
// every timestamp away from the real audio position.
//
// Auth: cron secret (`x-cron-secret`), the service-role key, or a platform
// staff JWT. GET ?health=align returns secret-free booleans.
//
// Body:
//   {
//     book_name: "Genesis",
//     chapter: 1,
//     verses: [{ verse: 1, text: "In the beginning..." }, ...],
//     audio_url: "https://media.carpsosolutions.store/bible-audio/.../bible_001.mp3",
//     translation_code?: "kjv",
//     reset?: true,          // start the file over
//     max_chunks?: 6         // hard cap for this call
//   }

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getCorsHeaders } from "../_shared/cors.ts";

const AI_MODEL = Deno.env.get("CF_ALIGN_MODEL") ?? "@cf/openai/whisper-large-v3-turbo";

// Bytes per second of the source MP3. Real recordings sit between 32 kbps and
// 256 kbps; anything outside that range means the decoder only consumed part
// of the chunk (truncation), so we shrink the chunk instead of drifting.
const BPS_MIN = 4_000;
const BPS_MAX = 32_000;

// First probe chunk — small on purpose so an unknown bitrate is cheap to learn.
const FIRST_CHUNK_BYTES = 900_000;
const MIN_CHUNK_BYTES = 200_000;
const MAX_CHUNK_BYTES = 4_000_000;

// Target audio per chunk. ~90 s keeps a single Whisper call quick while still
// amortising the round trip.
const TARGET_CHUNK_SECONDS = 90;

// Consecutive chunks overlap by this much audio so a verse cut mid-sentence at
// a chunk boundary is transcribed whole at the start of the next chunk.
const OVERLAP_SECONDS = 20;

// Wall-clock budget per invocation (Supabase kills the request around 150 s).
const BUDGET_MS = Number(Deno.env.get("ALIGN_BUDGET_MS") ?? 100_000);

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

type Word = { text: string; start: number; end: number };
type Segment = { start: number; end: number; text: string; words?: Word[] };

/**
 * Flattens a transcript into (token, absolute start-seconds) pairs.
 * Whisper returns per-word timings for most segments; when it does not, the
 * segment's words are spread evenly by character count.
 */
function buildTokenTimeline(segments: Segment[], offsetSeconds: number) {
  const tokens: string[] = [];
  const starts: number[] = [];
  for (const seg of segments) {
    const words = (seg.words ?? [])
      .map((w) => ({ text: normalize(w.word ?? w.text ?? ""), start: w.start }))
      .filter((w) => w.text.length > 0);
    if (words.length > 0) {
      for (const w of words) {
        tokens.push(w.text);
        starts.push(offsetSeconds + w.start);
      }
      continue;
    }
    const plain = normalize(seg.text).split(" ").filter(Boolean);
    if (plain.length === 0) continue;
    const totalChars = plain.reduce((n, w) => n + w.length + 1, 0);
    let consumed = 0;
    for (const w of plain) {
      tokens.push(w);
      starts.push(offsetSeconds + seg.start + ((seg.end - seg.start) * consumed) / totalChars);
      consumed += w.length + 1;
    }
  }
  return { tokens, starts };
}

/**
 * Fuzzy token equality for scripture alignment.
 *
 * Whisper renders archaic KJV forms inconsistently ("shouldest" -> "shouldst",
 * "shew" -> "show", "unto" -> "to"), so strict string equality silently loses
 * whole verses. Two tokens count as the same word when they share a 3-letter
 * stem and are within 2 characters of each other's length. Genuinely different
 * words stay apart ("teman" vs "demon"), and the skip budget absorbs those.
 */
function tokenEq(a: string, b: string): boolean {
  if (a === b) return true;
  if (a.length < 4 || b.length < 4) return false;
  if (Math.abs(a.length - b.length) > 2) return false;
  return a.slice(0, 3) === b.slice(0, 3);
}

/**
 * Finds where a verse starts inside the token stream, from `from`.
 *
 * The probe is the verse's first six significant words, aligned IN ORDER with
 * a bounded skip budget (max 6 skipped tokens, max 2 lost probe words). The
 * BEST-scoring candidate wins rather than the first acceptable one — taking
 * the first weak partial match is exactly what anchored verse 9 on "and
 * understanding out of the mount of Esau" and then swallowed verse 10.
 *
 * There is deliberately NO bare first-word fallback: a wrong timestamp is
 * worse than a missing one (the client simply shows no highlight), and a bad
 * anchor also poisons the cursor for every verse after it.
 *
 * Returns `{ at, next }`: `at` is the token index of the verse start, `next`
 * is where the following verse search may begin (past the whole match), so
 * one verse can never be consumed twice.
 */
function findVerseStart(
  haystack: string[],
  needle: string[],
  from: number,
): { at: number; next: number } {
  const significant = needle.filter((w) => w.length > 2);
  const base = significant.length >= 3 ? significant : needle;
  const probe = base.slice(0, 6);
  if (probe.length === 0) return { at: -1, next: from };

  const MAX_SKIPS = 6;
  const needed = Math.max(2, probe.length - 2);

  let bestAt = -1;
  let bestScore = 0;
  let bestNext = from;

  for (let i = Math.max(0, from); i < haystack.length; i++) {
    if (!tokenEq(haystack[i], probe[0])) continue;
    let p = 1;
    let h = i + 1;
    let skips = 0;
    while (p < probe.length && h < haystack.length && skips <= MAX_SKIPS) {
      if (tokenEq(haystack[h], probe[p])) {
        p++;
        h++;
      } else {
        skips++;
        h++;
      }
    }
    if (p > bestScore) {
      bestScore = p;
      bestAt = i;
      bestNext = h;
    }
    if (bestScore === probe.length) break; // perfect, earliest wins
  }

  if (bestAt >= 0 && bestScore >= needed) return { at: bestAt, next: bestNext };
  return { at: -1, next: from };
}

/**
 * Interpolates timestamps for verses the transcriber could not anchor.
 *
 * A dramatised chapter is read continuously, so the gap between two known
 * anchors is distributed across the missing verses in proportion to their
 * length. Rows are tagged `method: "interpolated"` so the reader can tell a
 * measured time from an estimated one (and a later re-run can replace them).
 * Without this, a single mis-heard word left a verse with no highlight at all.
 */
async function fillMissingVerses(
  // deno-lint-ignore no-explicit-any
  admin: any,
  opts: {
    translation: string;
    bookName: string;
    chapter: number;
    audioUrl: string;
    verses: Array<{ verse: number; text: string }>;
    durationMs: number;
  },
): Promise<number> {
  const { translation, bookName, chapter, audioUrl, verses, durationMs } = opts;
  const { data: rows } = await admin
    .from("verse_timestamps")
    .select("verse,start_ms,method")
    .eq("translation_code", translation)
    .eq("book_name", bookName)
    .eq("chapter", chapter);
  const known = new Map<number, number>();
  for (const r of rows ?? []) {
    // An earlier estimate is NOT an anchor: recompute every gap from measured
    // (whisper) rows only, so a previous bad interpolation can never stick.
    if (String(r.method ?? "whisper") === "interpolated") continue;
    known.set(Number(r.verse), Number(r.start_ms));
  }
  if (known.size === 0 || durationMs <= 0) return 0;

  const textByVerse = new Map(verses.map((v) => [v.verse, v.text ?? ""]));
  const ordered = verses.map((v) => v.verse).sort((a, b) => a - b);
  if (ordered.length === 0) return 0;

  // Anchors, plus a virtual one at 0 when the chapter does not start aligned.
  const anchors: Array<[number, number]> = [];
  if (!known.has(ordered[0])) anchors.push([ordered[0] - 1, 0]);
  for (const v of [...known.keys()].sort((a, b) => a - b)) {
    anchors.push([v, known.get(v)!]);
  }

  const weight = (v: number) => Math.max(12, (textByVerse.get(v) ?? "").length);
  const inserts: Array<Record<string, unknown>> = [];
  let lastMs = -1;

  for (let a = 0; a < anchors.length; a++) {
    const [startVerse, fromMs] = anchors[a];
    const endAnchor = a + 1 < anchors.length ? anchors[a + 1] : null;
    const endVerse = endAnchor ? endAnchor[0] : null;
    const gap = ordered.filter((v) =>
      v > startVerse && (endVerse === null || v < endVerse)
    );
    if (gap.length === 0) {
      if (fromMs > lastMs) lastMs = fromMs;
      continue;
    }

    const toMs = endAnchor ? endAnchor[1] : durationMs;
    const span = Math.max(0, toMs - fromMs);
    // The anchor verse's OWN recitation occupies the start of the span; the
    // gap begins after it. Without this the first missing verse landed exactly
    // on the anchor's start and produced a zero-length verse after finalize.
    const anchorWeight = known.has(startVerse) ? weight(startVerse) : 0;
    const totalWeight = gap.reduce((n, v) => n + weight(v), anchorWeight) || 1;
    let acc = anchorWeight;
    for (const v of gap) {
      let at = fromMs + Math.round((span * acc) / totalWeight);
      // Every verse must own a non-empty, strictly ordered window.
      if (at <= lastMs) at = lastMs + 1;
      if (endAnchor && at >= toMs) at = Math.max(lastMs + 1, toMs - 1);
      at = Math.max(0, at);
      lastMs = at;
      inserts.push({
        translation_code: translation,
        book_name: bookName,
        chapter,
        verse: v,
        start_ms: at,
        end_ms: at + 1000,
        method: "interpolated",
        audio_url: audioUrl,
      });
      acc += weight(v);
    }
  }

  if (inserts.length === 0) return 0;
  const { error } = await admin
    .from("verse_timestamps")
    .upsert(inserts, { onConflict: "translation_code,book_name,chapter,verse" });
  if (error) throw new Error(`interpolate_failed: ${error.message}`);
  return inserts.length;
}

async function transcribe(
  gateway: string,
  aiToken: string,
  audio: Uint8Array,
): Promise<{ segments: Segment[]; duration: number; text: string }> {
  const res = await fetch(`${gateway}/${encodeURIComponent(AI_MODEL)}`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${aiToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      audio: toBase64(audio),
      // VAD would delete silence and shift every timestamp — never enable it
      // for alignment. condition_on_previous_text off avoids hallucination
      // loops on music intros.
      vad_filter: false,
      condition_on_previous_text: false,
    }),
  });
  if (!res.ok) {
    const detail = (await res.text()).slice(0, 300);
    throw new Error(`ai_${res.status}: ${detail}`);
  }
  const payload = await res.json();
  const result = payload.result ?? payload;
  const rawSegments = (result.segments ?? []) as Array<Record<string, unknown>>;
  const segments: Segment[] = rawSegments
    .map((s) => ({
      start: Number(s.start ?? 0),
      end: Number(s.end ?? s.start ?? 0),
      text: String(s.text ?? ""),
      words: Array.isArray(s.words)
        ? (s.words as Array<Record<string, unknown>>).map((w) => ({
            word: String(w.word ?? w.text ?? ""),
            text: String(w.word ?? w.text ?? ""),
            start: Number(w.start ?? s.start ?? 0),
            end: Number(w.end ?? w.start ?? s.end ?? 0),
          }))
        : undefined,
    }))
    .filter((s) => s.text.trim().length > 0);
  const duration =
    Number(result.transcription_info?.duration ?? 0) ||
    (segments.length ? segments[segments.length - 1].end : 0);
  return { segments, duration, text: String(result.text ?? "") };
}

Deno.serve(async (req: Request) => {
  const cors = getCorsHeaders(req.headers.get("Origin") ?? "");
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });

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
          SUPABASE_SERVICE_ROLE_KEY: Boolean(Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")),
          ALIGN_ADMIN_KEY: Boolean(Deno.env.get("ALIGN_ADMIN_KEY")),
        },
      },
      200,
      cors,
    );
  }
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405, cors);

  const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const admin = createClient(supabaseUrl, serviceKey, {
    auth: { persistSession: false },
  });

  // ---- authorization ------------------------------------------------------
  const cronSecret = Deno.env.get("CRON_SECRET") ?? "";
  const providedCron = req.headers.get("x-cron-secret") ?? "";
  const authHeader = req.headers.get("Authorization") ?? "";
  const bearer = authHeader.startsWith("Bearer ") ? authHeader.slice(7) : "";

  // Dedicated ops key. WHY: `SUPABASE_SERVICE_ROLE_KEY` inside the Edge runtime
  // is injected by the platform and does NOT necessarily equal the legacy
  // `service_role` JWT or the new `sb_secret_...` key that the CLI hands out,
  // so comparing against it made every ops call 403. A purpose-built header
  // keeps the check verifiable from the outside without weakening it.
  const alignKey = Deno.env.get("ALIGN_ADMIN_KEY") ?? "";
  const providedAlign = req.headers.get("x-align-key") ?? "";

  let authorized = Boolean(cronSecret) && providedCron === cronSecret;
  if (!authorized && alignKey) authorized = providedAlign === alignKey;
  // Server-to-server (cron/ops) may present the service role key itself.
  if (!authorized && bearer && bearer === serviceKey) authorized = true;
  if (!authorized && bearer) {
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
    const asUser = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: authHeader } },
      auth: { persistSession: false },
    });
    const { data: isStaff } = await asUser.rpc("is_platform_staff");
    authorized = isStaff === true;
  }
  if (!authorized) return json({ error: "forbidden" }, 403, cors);

  // ---- inputs -------------------------------------------------------------
  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400, cors);
  }

  const bookName = String(body.book_name ?? "").trim();
  const chapter = Number(body.chapter ?? 0);
  const translation = (String(body.translation_code ?? "kjv").trim() || "kjv").toLowerCase();
  const audioUrl = String(body.audio_url ?? "").trim();
  const reset = body.reset === true;
  const debug = body.debug === true;
  const maxChunks = Math.max(1, Math.min(20, Number(body.max_chunks ?? 8)));

  const verses = (Array.isArray(body.verses) ? body.verses : [])
    .map((v) => ({ verse: Number(v.verse ?? 0), text: String(v.text ?? "") }))
    .filter((v) => v.verse > 0 && v.text.trim().length > 0)
    .sort((a, b) => a.verse - b.verse);

  if (!bookName || !Number.isInteger(chapter) || chapter < 1) {
    return json({ error: "book_and_chapter_required" }, 400, cors);
  }
  if (verses.length === 0 || verses.length > 200) {
    return json({ error: "verses_required" }, 400, cors);
  }

  // Only our own recording bucket may be fetched — never an open fetch proxy.
  // Accept the media fast-lane host in addition to whatever `R2_PUBLIC_DOMAIN`
  // is set to on the platform: the secret can lag behind (it may still name
  // the retired `media.churchonapp.com`), and the public r2.dev fallback is
  // also ours. The path is still locked to `/bible-audio/….mp3`.
  const envDomain = (Deno.env.get("R2_PUBLIC_DOMAIN") ?? "").replace(/^https?:\/\//, "").replace(/\/+$/, "");
  const allowedHosts = new Set(
    [
      "media.carpsosolutions.store",
      "media.churchonapp.com",
      "pub-f3c14b5846eb4de487b036d5a6d6a760.r2.dev",
      envDomain,
    ].filter(Boolean),
  );
  try {
    const parsed = new URL(audioUrl);
    if (
      !allowedHosts.has(parsed.host) ||
      !parsed.pathname.startsWith("/bible-audio/") ||
      !parsed.pathname.endsWith(".mp3")
    ) {
      return json({ error: "audio_url_not_allowed" }, 400, cors);
    }
  } catch {
    return json({ error: "audio_url_invalid" }, 400, cors);
  }

  const gateway = (Deno.env.get("CF_AI_GATEWAY_URL") ?? "").replace(/\/+$/, "");
  const aiToken = Deno.env.get("CLOUDFLARE_AI_TOKEN") ?? "";
  if (!gateway || !aiToken) return json({ error: "ai_not_configured" }, 503, cors);

  // ---- resume state -------------------------------------------------------
  if (reset) {
    await admin
      .from("verse_align_jobs")
      .delete()
      .eq("translation_code", translation)
      .eq("book_name", bookName)
      .eq("chapter", chapter)
      .eq("audio_url", audioUrl);
    // Wipe any half-written timestamps too: a previous run that stopped at a
    // different `last_verse` leaves rows this run will never revisit, which is
    // how out-of-order / stale verse times survive into a "done" chapter.
    await admin
      .from("verse_timestamps")
      .delete()
      .eq("translation_code", translation)
      .eq("book_name", bookName)
      .eq("chapter", chapter);
  }

  let { data: job } = await admin
    .from("verse_align_jobs")
    .select("*")
    .eq("translation_code", translation)
    .eq("book_name", bookName)
    .eq("chapter", chapter)
    .eq("audio_url", audioUrl)
    .maybeSingle();

  if (!job) {
    const { data: created, error: createError } = await admin
      .from("verse_align_jobs")
      .insert({
        translation_code: translation,
        book_name: bookName,
        chapter,
        audio_url: audioUrl,
      })
      .select("*")
      .single();
    if (createError) {
      return json({ error: "job_create_failed", detail: createError.message }, 500, cors);
    }
    job = created;
  }

  // ---- total size ---------------------------------------------------------
  let totalBytes = Number(job.total_bytes ?? 0);
  if (!totalBytes) {
    try {
      const head = await fetch(audioUrl, { headers: { Range: "bytes=0-0" } });
      const contentRange = head.headers.get("content-range") ?? "";
      const total = Number(contentRange.split("/")[1] ?? 0) ||
        Number(head.headers.get("content-length") ?? 0);
      await head.arrayBuffer().catch(() => {});
      if (!total) return json({ error: "audio_size_unknown" }, 502, cors);
      totalBytes = total;
      await admin.from("verse_align_jobs").update({ total_bytes: totalBytes }).eq("id", job.id);
    } catch (e) {
      return json({ error: "audio_unreachable", detail: String(e) }, 502, cors);
    }
  }

  if (job.status === "done" && Number(job.byte_offset) >= totalBytes) {
    return json(
      {
        ok: true,
        done: true,
        already_aligned: true,
        book_name: bookName,
        chapter,
        total_bytes: totalBytes,
        seconds_offset: Number(job.seconds_offset),
      },
      200,
      cors,
    );
  }

  // ---- chunk loop ---------------------------------------------------------
  const startedAt = Date.now();
  let byteOffset = Number(job.byte_offset ?? 0);
  let secondsOffset = Number(job.seconds_offset ?? 0);
  let lastVerse = Number(job.last_verse ?? 0);
  // MUST be an integer: `byte_offset` is a bigint column and a fractional
  // value makes the whole progress UPDATE fail (silently, unless we check).
  const seededBps = Number(job.bytes_per_second ?? 0);
  let chunkBytes = seededBps > 0
    ? Math.min(
      MAX_CHUNK_BYTES,
      Math.max(MIN_CHUNK_BYTES, Math.round(seededBps * TARGET_CHUNK_SECONDS)),
    )
    : FIRST_CHUNK_BYTES;
  byteOffset = Math.floor(byteOffset);

  let matchedTotal = 0;
  let chunks = 0;
  let failure: string | null = null;
  const debugChunks: Array<Record<string, unknown>> = [];

  const matched = new Map<number, number>(); // verse -> start_ms

  // Seed what previous runs already aligned, so a resumed job never re-searches
  // (and can never re-anchor) a verse it already got right.
  const { data: existing } = await admin
    .from("verse_timestamps")
    .select("verse,start_ms")
    .eq("translation_code", translation)
    .eq("book_name", bookName)
    .eq("chapter", chapter);
  for (const row of existing ?? []) {
    matched.set(Number(row.verse), Number(row.start_ms));
  }
  // `last_verse` is the CONTIGUOUS matched prefix, not the highest verse seen:
  // a verse missed in one chunk must be retried in the next, and letting a
  // later verse advance the cursor is what permanently skipped verses 10-17.
  const contiguous = (from: number): number => {
    let v = from;
    while (matched.has(v + 1)) v++;
    return v;
  };
  lastVerse = Math.max(lastVerse, contiguous(0));

  while (
    byteOffset < totalBytes &&
    chunks < maxChunks &&
    Date.now() - startedAt < BUDGET_MS
  ) {
    const end = Math.min(byteOffset + chunkBytes - 1, totalBytes - 1);
    let audio: Uint8Array;
    try {
      const res = await fetch(audioUrl, {
        headers: { Range: `bytes=${byteOffset}-${end}` },
      });
      if (!res.ok && res.status !== 206) {
        throw new Error(`audio_fetch_${res.status}`);
      }
      audio = new Uint8Array(await res.arrayBuffer());
    } catch (e) {
      failure = String(e);
      break;
    }
    if (audio.length === 0) {
      failure = "audio_chunk_empty";
      break;
    }

    let transcript;
    try {
      transcript = await transcribe(gateway, aiToken, audio);
    } catch (e) {
      failure = String(e);
      break;
    }

    // Learn the real bitrate, and detect a truncated decode (the model only
    // consumed part of the chunk) so offsets never drift.
    const decoded = transcript.duration;
    const impliedBps = decoded > 0 ? audio.length / decoded : 0;
    if (impliedBps > BPS_MAX && audio.length > MIN_CHUNK_BYTES) {
      // Duration far too short for these many bytes: halve and retry this
      // same range rather than recording a wrong offset.
      chunkBytes = Math.max(MIN_CHUNK_BYTES, Math.floor(audio.length / 2));
      continue;
    }
    const bps = impliedBps >= BPS_MIN && impliedBps <= BPS_MAX ? impliedBps : 0;
    if (bps > 0) {
      await admin
        .from("verse_align_jobs")
        .update({ bytes_per_second: bps })
        .eq("id", job.id);
      chunkBytes = Math.min(
        MAX_CHUNK_BYTES,
        Math.max(MIN_CHUNK_BYTES, Math.round(bps * TARGET_CHUNK_SECONDS)),
      );
    }

    const { tokens, starts } = buildTokenTimeline(transcript.segments, secondsOffset);
    if (debug) {
      debugChunks.push({
        bytes: [byteOffset, end],
        seconds: Math.round(secondsOffset),
        duration: Math.round(decoded),
        text: transcript.text.slice(0, 1500),
      });
    }
    let cursor = 0;
    for (const v of verses) {
      if (v.verse <= lastVerse) continue;
      if (matched.has(v.verse)) continue;
      const needle = normalize(v.text).split(" ").filter(Boolean);
      const hit = findVerseStart(tokens, needle, cursor);
      if (hit.at >= 0) {
        matched.set(v.verse, Math.round(starts[hit.at] * 1000));
        cursor = hit.next;
      }
    }
    // Only the unbroken run of matched verses counts as progress.
    lastVerse = contiguous(lastVerse);

    // Advance by the DECODED duration (self-correcting), falling back to the
    // byte-derived estimate if the model reported nothing usable.
    const chunkSeconds = decoded > 0 ? decoded : (bps > 0 ? audio.length / bps : 0);
    const cursorBps = bps > 0 ? bps : (chunkSeconds > 0 ? audio.length / chunkSeconds : 0);
    const endByte = end + 1;
    const endSeconds = secondsOffset + chunkSeconds;
    chunks++;

    if (endByte >= totalBytes) {
      // Finished the file — never step back here or we would re-read forever.
      byteOffset = endByte;
      secondsOffset = endSeconds;
    } else if (cursorBps > 0) {
      // Step back into the tail of this chunk so a verse that started near the
      // boundary is transcribed whole at the top of the next one. Both
      // `byte_offset` and `seconds_offset` describe the SAME boundary, so the
      // absolute timeline stays exact.
      const stepBackBytes = Math.min(
        Math.floor(audio.length * 0.4),
        Math.max(1, Math.round(cursorBps * OVERLAP_SECONDS)),
      );
      byteOffset = endByte - stepBackBytes;
      secondsOffset = endSeconds - stepBackBytes / cursorBps;
    } else {
      byteOffset = endByte;
      secondsOffset = endSeconds;
    }

    // Persist progress after every chunk so a timeout never loses work.
    const { error: progressError } = await admin
      .from("verse_align_jobs")
      .update({
        byte_offset: byteOffset,
        seconds_offset: secondsOffset,
        last_verse: lastVerse,
        updated_at: new Date().toISOString(),
      })
      .eq("id", job.id);
    if (progressError) {
      failure = `progress_save_failed: ${progressError.message}`;
      break;
    }
  }

  if (matched.size > 0) {
    const rows = [...matched.entries()].map(([verse, startMs]) => ({
      translation_code: translation,
      book_name: bookName,
      chapter,
      verse,
      start_ms: startMs,
      // Provisional; finalized once the whole file is walked.
      end_ms: startMs + 1000,
      method: "whisper",
      audio_url: audioUrl,
    }));
    const { error: upsertError } = await admin
      .from("verse_timestamps")
      .upsert(rows, { onConflict: "translation_code,book_name,chapter,verse" });
    if (upsertError) {
      failure = `store_failed: ${upsertError.message}`;
    } else {
      matchedTotal = rows.length;
    }
  }

  const done = byteOffset >= totalBytes && !failure;
  let interpolated = 0;
  if (done) {
    // Fill verses the transcriber could not anchor, then recompute end_ms for
    // every row from the next verse's start (measured or interpolated).
    try {
      interpolated = await fillMissingVerses(admin, {
        translation,
        bookName,
        chapter,
        audioUrl,
        verses,
        durationMs: Math.round(secondsOffset * 1000),
      });
    } catch (e) {
      failure = String(e);
    }
    if (!failure) {
      const { error: finalizeError } = await admin.rpc("finalize_verse_timestamps", {
        p_translation_code: translation,
        p_book_name: bookName,
        p_chapter: chapter,
      });
      if (finalizeError) failure = `finalize_failed: ${finalizeError.message}`;
    }
  }

  await admin
    .from("verse_align_jobs")
    .update({
      status: failure ? "failed" : (done ? "done" : "running"),
      last_error: failure,
      updated_at: new Date().toISOString(),
    })
    .eq("id", job.id);

  return json(
    {
      ok: !failure,
      done,
      book_name: bookName,
      chapter,
      translation_code: translation,
      chunks_processed: chunks,
      matched_now: matchedTotal,
      interpolated: interpolated,
      verses_known: matched.size,
      last_verse: lastVerse,
      byte_offset: byteOffset,
      total_bytes: totalBytes,
      percent: totalBytes ? Math.round((byteOffset / totalBytes) * 100) : 0,
      seconds_offset: Math.round(secondsOffset),
      elapsed_ms: Date.now() - startedAt,
      error: failure,
      ...(debug ? { debug_chunks: debugChunks } : {}),
    },
    failure ? 502 : 200,
    cors,
  );
});
