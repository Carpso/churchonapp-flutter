// Supabase Edge Function: cloudflare-stream
// Handles all Cloudflare Stream API calls
// Deploy: supabase functions deploy cloudflare-stream

import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { getCorsHeaders } from "../_shared/cors.ts";

const CLOUDFLARE_ACCOUNT_ID = Deno.env.get("CLOUDFLARE_ACCOUNT_ID");
const CLOUDFLARE_API_TOKEN = Deno.env.get("CLOUDFLARE_API_TOKEN");

// Builds the JSON error response for a failed Cloudflare API call.
// CF error code 10011 = prepaid Stream storage capacity exhausted. That is an
// ACCOUNT-level condition (no tenant action/upgrade can fix it), so it is
// surfaced as the stable `storage_capacity` code with HTTP 503 and the client
// tells the operator to use RECORD ONLY instead of blaming their plan.
function cfFailure(
  data: any,
  httpStatus: number,
  fallbackMessage: string,
  label: string,
  corsHeaders: Record<string, string>,
): Response {
  const errors = Array.isArray(data?.errors) ? data.errors : [];
  const msg = errors[0]?.message || fallbackMessage;
  console.error(`[cloudflare-stream] ${label} CF API error ${httpStatus}: ${msg}`);
  if (errors.some((e: any) => Number(e?.code) === 10011)) {
    return new Response(
      JSON.stringify({
        success: false,
        error: "storage_capacity",
        message:
          "Cloudflare Stream video storage capacity is exhausted at platform level.",
        code: 10011,
        errors,
      }),
      { status: 503, headers: { ...corsHeaders, "Content-Type": "application/json" } },
    );
  }
  return new Response(
    JSON.stringify({ success: false, error: msg, errors }),
    { status: httpStatus, headers: { ...corsHeaders, "Content-Type": "application/json" } },
  );
}

serve(async (req) => {
  const corsHeaders = getCorsHeaders(req.headers.get("Origin"));
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  // ── Secret-free health probe ────────────────────────────────────────────
  // GET ?health=stream → reports whether the Cloudflare credentials exist and
  // whether the Stream API accepts them. Never returns a token value and never
  // returns raw API results (live-input results contain stream keys), only
  // booleans + HTTP status codes. Mirrors `?health=` on push-notifications.
  //
  // A 403 here means the token lacks `Stream:Edit` OR the account has no
  // Stream subscription — Cloudflare does not distinguish the two.
  if (req.method === "GET" && new URL(req.url).searchParams.get("health") === "stream") {
    const jsonHeaders = { ...corsHeaders, "Content-Type": "application/json" };
    if (!CLOUDFLARE_ACCOUNT_ID || !CLOUDFLARE_API_TOKEN) {
      return new Response(JSON.stringify({
        status: "unconfigured",
        account_id_set: !!CLOUDFLARE_ACCOUNT_ID,
        api_token_set: !!CLOUDFLARE_API_TOKEN,
      }), { headers: jsonHeaders });
    }

    const probe = async (path: string) => {
      try {
        const res = await fetch(`https://api.cloudflare.com/client/v4${path}`, {
          headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` },
        });
        const payload = await res.json().catch(() => null);
        const errors = Array.isArray(payload?.errors)
          ? payload.errors.slice(0, 3).map((e: any) =>
            `${e?.code ?? ""}: ${e?.message ?? ""}`.trim())
          : [];
        return { http: res.status, ok: res.ok && payload?.success !== false, errors };
      } catch (e) {
        return { http: 0, ok: false, errors: [`network_error: ${String(e)}`] };
      }
    };

    const verify = await probe("/user/tokens/verify");
    const liveInputs = await probe(`/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs`);
    const videos = await probe(`/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream?limit=1`);
    const ready = verify.ok && liveInputs.ok && videos.ok;

    return new Response(JSON.stringify({
      status: ready ? "ok" : "degraded",
      account_id_set: true,
      api_token_set: true,
      token_verify: verify,
      stream_live_inputs: liveInputs,
      stream_videos: videos,
      hint: ready
        ? "Cloudflare Stream is authorized."
        : "Check the per-probe errors. A token that verifies but 403s on /stream means it lacks Stream:Edit, or the account has no Stream subscription.",
    }), { headers: jsonHeaders });
  }

  const authHeader = req.headers.get("Authorization");

  // ── Service mode (pg_cron) ──────────────────────────────────────────────
  // The nightly archive sweep has no user session; it authenticates with the
  // shared CRON_SECRET and may ONLY archive recordings.
  const cronSecret = Deno.env.get("CRON_SECRET");
  const providedSecret = req.headers.get("x-cron-secret");
  const isService = !!cronSecret && !!providedSecret && providedSecret === cronSecret;

  if (!isService && !authHeader) {
    return new Response(JSON.stringify({ error: "Missing authorization header" }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
      status: 401,
    });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
  const supabaseServiceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const supabaseAuth = createClient(supabaseUrl, supabaseServiceKey);

  // Parse the body early: the leadership gate below must be able to allow the
  // viewer-safe `refresh_live_input` action (which every authenticated member
  // may call to reconcile a stale live_streams row with Cloudflare's real
  // input status/playback URLs). All other actions stay leadership-only.
  let bodyJson: any = null;
  try {
    bodyJson = await req.json();
  } catch (_) {
    bodyJson = null;
  }
  const earlyAction = bodyJson?.action;
  const VIEWER_SAFE_ACTIONS = ["refresh_live_input", "sign_playback"];

  // SECURITY: only church leadership may manage stream infrastructure
  // (create/delete live inputs, WHIP ingest, video deletion, analytics).
  // Viewers consume HLS directly and never invoke this function.
  let profile: { role: string; tenant_id: string | null; organization_id: string | null } | null = null;
  // The verified caller id, kept in scope for actions that need it after the
  // auth block (signed playback checks access for THIS user).
  let callerId: string | null = null;

  if (!isService) {
    const token = (authHeader ?? "").replace("Bearer ", "");
    const { data: { user }, error: authError } = await supabaseAuth.auth.getUser(token);
    if (authError || !user) {
      return new Response(JSON.stringify({ error: "Unauthorized" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
        status: 401,
      });
    }

    const { data: prof, error: profileError } = await supabaseAuth
      .from("profiles")
      .select("role, tenant_id, organization_id")
      .eq("id", user.id)
      .maybeSingle();

    if (profileError || !prof) {
      return new Response(JSON.stringify({ error: "User profile not found" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
        status: 403,
      });
    }
    profile = prof;
    callerId = user.id;

    // Kept in step with `get_my_stream_credentials` (migration 20261246).
    //
    // `worship_leader` / `praise_team_leader` are included so the media team can
    // actually run its own service. Without this they could read ingest
    // credentials via the RPC but be refused here, leaving them able only to
    // take over someone else's broadcast - a worse outcome than either extreme.
    //
    // `praise_team_member` is deliberately excluded: rank-and-file team members
    // are not given live-infrastructure control.
    const leadershipRoles = ["superadmin", "coa_employee", "bishop", "apostle", "prophet", "general_secretary", "pastor", "admin", "leader", "department_leader", "worship_leader", "praise_team_leader"];
    const viewerSafe = VIEWER_SAFE_ACTIONS.includes(earlyAction);
    if (!leadershipRoles.includes(profile.role) && !viewerSafe) {
      return new Response(JSON.stringify({ error: "Insufficient role", role: profile.role }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
        status: 403,
      });
    }
  }

  try {
    const { action, ...params } = bodyJson ?? {};

    // Service (cron) may only resolve/archive recordings and run broadcast
    // detection. `detect_broadcast` is a cron action too: without it here the
    // cron request authenticated correctly and was then rejected with
    // "Service key may only archive recordings" (403).
    if (
      isService &&
      action !== "archive_recording" &&
      action !== "resolve_recording" &&
      action !== "detect_broadcast" &&
      action !== "archive_hls" &&
      action !== "process_clips"
    ) {
      return new Response(JSON.stringify({ error: "Service key may only archive recordings" }), {
        status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    switch (action) {
      case "create_live_input": {
        const churchId = params?.meta?.church_id;
        if (!churchId) {
          return new Response(
            JSON.stringify({ error: "meta.church_id is required for create_live_input" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        // Ownership: leaders may only create streams for their own church
        // unless they are a superadmin / COA employee (network oversight).
        const isSuper = ["superadmin", "coa_employee"].includes(profile.role);
        if (!isSuper && churchId !== profile.tenant_id) {
          return new Response(
            JSON.stringify({ error: "Cannot create streams for another church" }),
            { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        return await createLiveInput(params, corsHeaders);
      }
      case "delete_live_input": {
        const inputId = params?.input_id;
        if (!inputId) {
          return new Response(
            JSON.stringify({ error: "input_id is required for delete_live_input" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        const ok = await ownsStream(supabaseAuth, inputId, profile);
        if (!ok) {
          return new Response(
            JSON.stringify({ error: "Not authorized to delete this stream" }),
            { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        return await deleteLiveInput(params, corsHeaders);
      }
      case "disable_live_input": {
        // Preferred over deleting: stopping ingest by DISABLING the live input
        // keeps the input (and therefore its recording list) intact, so the
        // R2 archive can still resolve the recording. Deleting the input first
        // is what made every archive attempt fail once the input was gone.
        const inputId = params?.input_id;
        if (!inputId) {
          return new Response(
            JSON.stringify({ error: "input_id is required for disable_live_input" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        const ok = await ownsStream(supabaseAuth, inputId, profile);
        if (!ok) {
          return new Response(
            JSON.stringify({ error: "Not authorized to disable this stream" }),
            { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        return await disableLiveInput(params, corsHeaders);
      }
      case "get_live_input": {
        const inputId = params?.input_id as string | undefined;
        const streamId = params?.stream_id as string | undefined;
        // Leadership-only: a leader may inspect their own input (or any input as
        // superadmin/COA). When a stream_id is supplied we reconcile + persist
        // the authoritative playback surface on the row.
        if (inputId && !(await ownsStream(supabaseAuth, inputId, profile))) {
          return new Response(JSON.stringify({ error: "Not authorized to view this input" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        if (streamId) {
          return await refreshLiveInput(supabaseAuth, { stream_id: streamId }, corsHeaders);
        }
        if (!inputId) {
          return new Response(JSON.stringify({ error: "input_id or stream_id is required" }), {
            status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await getLiveInput(params, corsHeaders);
      }
      case "refresh_live_input": {
        // Viewer-safe: reconciles a stale live_streams row with Cloudflare's
        // real live-input status/playback URLs. Any authenticated member may
        // call it (viewers must be able to repair a stream that is genuinely
        // live but whose stored hls_url is empty/temporarily unavailable).
        return await refreshLiveInput(supabaseAuth, params, corsHeaders);
      }
      case "detect_broadcast": {
        // SERVER-SIDE broadcast detection.
        //
        // WHY THIS EXISTS: `broadcast_started_at` was only ever stamped by the
        // Flutter studio, from a timer. With RTMPS as the default ingest the
        // leader is by definition NOT in the app while broadcasting - they are
        // in OBS/Wirecast, so the app is backgrounded and its timers stop. The
        // result, measured across the whole history of the feature: 0 of 42
        // streams ever got a stamp, so `church_live_status.is_live` never
        // flipped, no "Service is live now" push was ever sent, and the
        // congregation was never told. The feature's entire notification design
        // was inert.
        //
        // This action asks CLOUDFLARE whether the input is actually receiving
        // media and stamps the row server-side, so it works no matter what the
        // leader's phone is doing. It is called by the pg_cron
        // `stream-broadcast-detect` job every minute (migration 20261259) and is
        // safe to call for any live row: it is a no-op when the input is not
        // connected or the row is already stamped.
        //
        // Auth: cron only (x-cron-secret). A member must never be able to force
        // another church's row into the "broadcasting" state.
        const secret = Deno.env.get("CRON_SECRET");
        const provided = req.headers.get("x-cron-secret");
        if (!secret || provided !== secret) {
          return new Response(JSON.stringify({ error: "cron only" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await detectBroadcast(supabaseAuth, corsHeaders);
      }
      case "get_analytics": {
        if (params?.input_id && !(await ownsStream(supabaseAuth, params.input_id, profile))) {
          return new Response(JSON.stringify({ error: "Not authorized to view analytics" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await getAnalytics(params, corsHeaders);
      }
      case "list_videos": {
        // Tenant-scoped: return only streams belonging to the caller's church
        // (or all if superadmin/employee). Avoids the unbounded account-wide list.
        const isSuper = ["superadmin", "coa_employee"].includes(profile.role);
        // NEVER `select("*")` here: the ingest credentials (stream_key,
        // rtmp_url, whip_url, srt_*) are deliberately not SELECT-granted to
        // clients (migration 20261240). Running this as the service role would
        // hand them to any leader and bypass that allowlist.
        const safeColumns =
          "id,church_id,title,description,status,streaming_backend,scheduled_at,started_at,ended_at,hls_url,recording_hls_url,dash_url,preview_url,viewer_count,created_at,cloudflare_video_id,thumbnail_url,is_audio_only,archive_url,archive_status,archived_at,ingest_mode,broadcast_started_at,last_heartbeat,cloudflare_stream_id,created_by";
        let query = supabaseAuth.from("live_streams").select(safeColumns).order("started_at", { ascending: false });
        if (!isSuper) query = query.eq("church_id", profile.tenant_id);
        const { data: churchStreams, error: listErr } = await query;
        if (listErr) {
          return new Response(JSON.stringify({ error: listErr.message }), {
            status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return new Response(JSON.stringify(churchStreams ?? []), {
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        });
      }
      case "sign_playback": {
        // Viewer-safe: any signed-in member may ask for a playback URL of a
        // stream they are allowed to watch. The access rule is the DB's
        // (stream_watch_access_as), never this function's guess.
        const streamId = params?.stream_id;
        if (!streamId) {
          return new Response(JSON.stringify({ error: "stream_id is required" }), {
            status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await signPlayback(supabaseAuth, callerId, params, corsHeaders);
      }
      case "create_signed_url": {
        const key = Deno.env.get("CLOUDFLARE_STREAM_SIGNING_KEY");
        if (!key) {
          return new Response(JSON.stringify({ error: "CLOUDFLARE_STREAM_SIGNING_KEY not configured" }), {
            status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        const videoId = params?.video_id;
        if (!videoId) {
          return new Response(JSON.stringify({ error: "video_id is required" }), {
            status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        if (params?.stream_id && !(await ownsLocalStream(supabaseAuth, params.stream_id, videoId, profile))) {
          return new Response(JSON.stringify({ error: "Not authorized to sign this video" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await createSignedUrl(params, key, corsHeaders);
      }
      case "create_clip":
        return await createClip(supabaseAuth, params, profile, corsHeaders);
      case "process_clips": {
        // Cron/service only: finishes clips whose request timed out while
        // Cloudflare was still transcoding.
        const isStaff = isService ||
          ["superadmin", "coa_employee"].includes(profile?.role ?? "");
        if (!isStaff) {
          return new Response(JSON.stringify({ error: "Staff only" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await processPendingClips(supabaseAuth, corsHeaders);
      }
      case "archive_hls": {
        // Resumable HLS archive: copies a bounded batch of the recording's
        // segments to R2 so clips no longer depend on Cloudflare storage.
        const streamId = params?.stream_id;
        if (!streamId) {
          return new Response(JSON.stringify({ error: "stream_id is required" }), {
            status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        const { data: row } = await supabaseAuth
          .from("live_streams")
          .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, recording_hls_url, hls_url, preview_url, dash_url, archive_url")
          .eq("id", streamId)
          .maybeSingle();
        if (!row) {
          return new Response(JSON.stringify({ error: "stream_not_found" }), {
            status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        if (!isService) {
          const isSuper = ["superadmin", "coa_employee"].includes(profile?.role ?? "");
          if (!isSuper && row.church_id !== profile?.tenant_id) {
            return new Response(JSON.stringify({ error: "Not authorized to archive this stream" }), {
              status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
            });
          }
        }
        return await archiveHls(supabaseAuth, row, corsHeaders);
      }
      case "whip_offer": {
        // WHIP ingestion must reference a live input the caller owns.
        const inputId = params?.input_id;
        if (!inputId) {
          return new Response(
            JSON.stringify({ error: "input_id is required for whip_offer" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        const ok = await ownsStream(supabaseAuth, inputId, profile);
        if (!ok) {
          return new Response(
            JSON.stringify({ error: "Not authorized to ingest to this stream" }),
            { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        return await whipOffer(params, corsHeaders);
      }
      case "delete_video":
        if (!(await ownsLocalStream(supabaseAuth, params?.stream_id, params?.video_id, profile))) {
          return new Response(JSON.stringify({ error: "Not authorized to delete this video" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await deleteVideo(params, corsHeaders);
      case "storage_inventory": {
        // Staff-only storage inventory (2026-12-09): the account hit its
        // prepaid storage quota (CF 10011) from undeleted test/orphan
        // videos, silently breaking VOD uploads + live recordings.
        const isStaff = isService ||
          ["superadmin", "coa_employee"].includes(profile?.role ?? "");
        if (!isStaff) {
          return new Response(JSON.stringify({ error: "Staff only" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        const videos = await listAllVideos();
        return new Response(
          JSON.stringify({
            success: true,
            count: videos.length,
            total_duration_seconds: videos.reduce((s: number, v: any) => s + (v.duration ?? 0), 0),
            videos: videos.map((v: any) => ({
              uid: v.uid,
              name: v.meta?.name ?? v.name ?? null,
              created: v.created ?? null,
              duration: v.duration ?? 0,
              ready: v.readyToStream === true,
              church_id: v.meta?.church_id ?? null,
            })),
          }),
          { headers: { ...corsHeaders, "Content-Type": "application/json" } },
        );
      }
      case "prune_storage": {
        // Staff/cron storage hygiene: delete (a) archived sermon copies whose
        // R2 master exists and are older than the cutoff (playback falls
        // back to R2 automatically), and (b) orphan videos (no sermon, no
        // live_streams link) older than 7 days. dry_run=true reports only.
        const isStaff = isService ||
          ["superadmin", "coa_employee"].includes(profile?.role ?? "");
        if (!isStaff) {
          return new Response(JSON.stringify({ error: "Staff only" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await pruneStorage(supabaseAuth, params ?? {}, corsHeaders);
      }
      case "create_upload_url": {
        // VOD (sermon) upload via Cloudflare Stream Direct Creator Upload. The
        // client PUTs the file straight to Cloudflare, which transcodes it into
        // an adaptive-bitrate HLS ladder (up to the source resolution) + auto
        // thumbnail. Leadership-only (enforced above); church ownership is
        // enforced here when meta.church_id is supplied.
        const churchId = params?.meta?.church_id;
        if (churchId) {
          const isSuper = ["superadmin", "coa_employee"].includes(profile.role);
          if (!isSuper && churchId !== profile.tenant_id) {
            return new Response(
              JSON.stringify({ error: "Cannot upload video for another church" }),
              { status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" } }
            );
          }
        }
        return await createDirectUpload(params, corsHeaders);
      }
      case "get_video": {
        const videoId = params?.video_id;
        if (!videoId) {
          return new Response(
            JSON.stringify({ error: "video_id is required for get_video" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        return await getVideo(videoId, corsHeaders);
      }
      case "archive_recording": {
        // Copy a finished Cloudflare Stream recording into R2 (the cheap master
        // copy) by STREAMING it — no buffering, no VPS. Optionally pass
        // `video_id` directly; otherwise the recording is resolved from the
        // live input's video list.
        const streamId = params?.stream_id as string | undefined;
        const videoIdParam = params?.video_id as string | undefined;
        if (!streamId && !videoIdParam) {
          return new Response(
            JSON.stringify({ error: "stream_id or video_id is required for archive_recording" }),
            { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
          );
        }
        const isSuper = isService ||
          ["superadmin", "coa_employee"].includes(profile?.role ?? "");

        if (streamId) {
          const { data: row } = await supabaseAuth
            .from("live_streams")
            .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, archive_url, archive_status")
            .eq("id", streamId)
            .maybeSingle();
          if (!row) {
            return new Response(JSON.stringify({ error: "Stream not found" }), {
              status: 404, headers: { ...corsHeaders, "Content-Type": "application/json" },
            });
          }
          if (!isSuper && row.church_id !== profile?.tenant_id) {
            return new Response(JSON.stringify({ error: "Not authorized to archive this stream" }), {
              status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
            });
          }
          return await archiveRecording(supabaseAuth, row, videoIdParam, corsHeaders);
        }

        const { data: byVideo } = await supabaseAuth
          .from("live_streams")
          .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, archive_url, archive_status")
          .eq("cloudflare_video_id", videoIdParam)
          .maybeSingle();
        if (!byVideo || (!isSuper && byVideo.church_id !== profile?.tenant_id)) {
          return new Response(JSON.stringify({ error: "Not authorized to archive this video" }), {
            status: 403, headers: { ...corsHeaders, "Content-Type": "application/json" },
          });
        }
        return await archiveRecording(supabaseAuth, byVideo, videoIdParam, corsHeaders);
      }
      case "resolve_recording": {
        // Resolves the Cloudflare Stream *video* uid + HLS manifest for a live
        // input's finished recording and persists it on the row. This is what
        // makes a recorded service playable: the live-input manifest
        // (`…/<input_uid>/manifest/video.m3u8`) returns 204 once the broadcast
        // ends, while the recording lives under its OWN video uid generated at
        // broadcast start. Never downloads — cheap, safe to call often.
        return await resolveAndPersistRecording(supabaseAuth, params, profile, isService, corsHeaders);
      }
      default:
        return new Response(
          JSON.stringify({ error: "Unknown action" }),
          { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } }
        );
    }
  } catch (error) {
    return new Response(
      JSON.stringify({ error: error.message }),
      { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }
});

// Returns true if the authenticated leader owns the given Cloudflare stream
// input (or is a superadmin / COA employee with network oversight).
async function ownsStream(supabase: any, cloudflareStreamId: string, profile: any): Promise<boolean> {
  const isSuper = ["superadmin", "coa_employee"].includes(profile.role);
  if (isSuper) return true;
  try {
    const { data, error } = await supabase
      .from("live_streams")
      .select("church_id")
      .eq("cloudflare_stream_id", cloudflareStreamId)
      .maybeSingle();
    if (error) return false;
    return data?.church_id === profile.tenant_id;
  } catch {
    return false;
  }
}

async function ownsLocalStream(supabase: any, streamId: string | undefined, videoId: string | undefined, profile: any): Promise<boolean> {
  if (!streamId || !videoId) return false;
  if (["superadmin", "coa_employee"].includes(profile.role)) return true;
  const { data, error } = await supabase
    .from("live_streams")
    .select("church_id, cloudflare_video_id")
    .eq("id", streamId)
    .maybeSingle();
  return !error && data?.church_id === profile.tenant_id && data?.cloudflare_video_id === videoId;
}

async function createLiveInput(params: any, corsHeaders: Record<string, string>) {
  // Cloudflare `meta` accepts STRING values only (max 1024 chars). Sending an
  // int/array (e.g. `max_duration` or `allowed_origins`) makes the whole
  // request invalid → 400 code 10005 "Bad Request". Coerce/clean here so no
  // client can break stream creation, and return a clear error if it still fails.
  const rawMeta =
    params?.meta && typeof params.meta === "object" && !Array.isArray(params.meta)
      ? params.meta as Record<string, unknown>
      : {};
  const meta: Record<string, string> = {};
  for (const [k, v] of Object.entries(rawMeta)) {
    if (v === null || v === undefined) continue;
    const s = Array.isArray(v) ? v.join(",") : String(v);
    if (s.length > 0) meta[k] = s.slice(0, 1024);
  }

  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        enabled: true,
        preferLowLatency: false,
        deleteRecordingAfterDays: 90,
        meta,
        recording: {
          mode: "automatic",
          requireSignedURLs: false,
          timeoutSeconds: 0,
        },
      }),
    }
  );

  const data = await response.json();

  if (!data.success) {
    return cfFailure(data, response.status, "Failed to create live input", "create_live_input", corsHeaders);
  }

  // IMPORTANT — do NOT fabricate an HLS URL here.
  //
  // A Cloudflare live-input create/retrieve response has NO `playback` object;
  // the authoritative HLS/DASH manifests only exist on the input's currently
  // live VIDEO, and they are produced ONLY for RTMPS/SRT ingests. A WHIP
  // (WebRTC) broadcast is neither recorded nor published as HLS/DASH by
  // Cloudflare, so `…/<input_uid>/manifest/video.m3u8` returns HTTP 204 for the
  // entire broadcast. The old code rewrote the WebRTC playback URL into an HLS
  // URL and stored it — a URL that can never play, which is exactly why viewers
  // sat on "Stream is starting…" forever. For a WHIP broadcast the playable URL
  // is the WHEP endpoint (`webRTCPlayback.url`). Surfaced from
  // `normaliseLiveInput` / `refresh_live_input` instead.
  const result = data.result ?? {};
  return new Response(
    JSON.stringify(result),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Cloudflare live-input statuses that mean an ingest is actively connected.
const LIVE_INPUT_CONNECTED_STATUSES = [
  "connected",
  "reconnected",
  "reconnecting",
  "new_configuration_accepted",
];

function liveWhepUrl(result: any): string | undefined {
  const u = result?.webRTCPlayback?.url ?? result?.preview ?? undefined;
  return typeof u === "string" && u.length > 0 ? u : undefined;
}

// Normalises a Cloudflare live-input result into the authoritative playback
// surface. `playback` (if supplied) must come from the input's live VIDEO —
// pass it explicitly when known, otherwise HLS/DASH stay null and the caller
// must use WHEP (`whep`) for a WHIP-ingested broadcast.
function normaliseLiveInput(
  result: any,
  playback?: { hls?: string | null; dash?: string | null },
) {
  const hls = playback?.hls ?? result?.playback?.hls ?? null;
  const dash = playback?.dash ?? result?.playback?.dash ?? null;
  const whep = liveWhepUrl(result) ?? null;
  const inputStatus = (result?.status as string | undefined) ?? null;
  return {
    input_status: inputStatus,
    enabled: result?.enabled ?? null,
    connected: !!inputStatus && LIVE_INPUT_CONNECTED_STATUSES.includes(inputStatus),
    hls,
    dash,
    preview: whep,
    whep,
    // 'hls' when Cloudflare is emitting a real adaptive manifest (RTMPS/SRT
    // broadcast), 'webrtc' when the only playable transport is WHEP.
    mode: hls ? "hls" : "webrtc",
  };
}

// Fetches the live input's currently-live VIDEO. Only RTMPS/SRT broadcasts
// produce one; a WHIP broadcast is never recorded, so this returns null and the
// caller falls back to WHEP.
async function fetchLiveInputVideo(
  inputId: string,
): Promise<{ uid: string | null; hls: string | null; dash: string | null } | null> {
  try {
    const res = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${inputId}/videos`,
      { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
    );
    const j = await res.json().catch(() => null);
    const list: any[] = Array.isArray(j?.result) ? j.result : [];
    if (list.length === 0) return null;
    const live =
      list.find((v) => (v?.status?.state ?? "") === "live-inprogress") ??
      list.find((v) => v?.readyToStream);
    if (!live) return null;
    return {
      uid: live.uid ?? null,
      hls: live.playback?.hls ?? live.hls ?? null,
      dash: live.playback?.dash ?? live.dash ?? null,
    };
  } catch {
    return null;
  }
}

async function deleteLiveInput(params: any, corsHeaders: Record<string, string>) {
  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${params.input_id}`,
    {
      method: "DELETE",
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
      },
    }
  );

  const data = await response.json();

  return new Response(
    JSON.stringify(data),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Stops ingest without deleting the input (and its recordings). Cloudflare has
// no cheap "stop broadcast" call, so we flip `enabled` to false via PUT; the
// input and its recorded videos stay resolvable for archiving.
async function disableLiveInput(params: any, corsHeaders: Record<string, string>) {
  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${params.input_id}`,
    {
      method: "PUT",
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ enabled: false }),
    }
  );

  const data = await response.json();
  if (!data.success) {
    const msg = data.errors?.[0]?.message || "Failed to disable live input";
    console.error(`[cloudflare-stream] disable_live_input CF API error ${response.status}: ${msg}`);
    return new Response(
      JSON.stringify({ success: false, error: msg, errors: data.errors ?? [] }),
      { status: response.status, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }

  return new Response(
    JSON.stringify({ success: true, enabled: data.result?.enabled ?? false }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Leadership read of a live input, normalised to the authoritative playback
// surface (`hls` only when Cloudflare is really emitting HLS/DASH, otherwise
// `whep` for a WHIP broadcast). Does not persist.
async function getLiveInput(params: any, corsHeaders: Record<string, string>) {
  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${params.input_id}`,
    {
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
      },
    }
  );

  const data = await response.json();
  if (!data.success) {
    const msg = data.errors?.[0]?.message || "Failed to fetch live input";
    return new Response(
      JSON.stringify({ success: false, error: msg, errors: data.errors ?? [] }),
      { status: response.status, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }

  const result = data.result ?? {};
  const liveVideo = await fetchLiveInputVideo(params.input_id);
  const base = normaliseLiveInput(result, {
    hls: liveVideo?.hls ?? null,
    dash: liveVideo?.dash ?? null,
  });

  return new Response(
    JSON.stringify({ success: true, uid: result.uid ?? null, ...base }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Reconciles a `live_streams` row with Cloudflare's real live-input state.
// The viewer calls this whenever playback fails so that:
//   - the authoritative playback surface is applied: HLS/DASH when the input's
//     live video emits them (RTMPS/SRT), otherwise the WHEP URL (WHIP) — never a
//     fabricated HLS URL that can only 204, and
//   - the real state is surfaced: connected (genuinely live), not-yet-connected
//     (starting/arming), or no input (scheduled without a Cloudflare input).
// Any authenticated member may call it; it can never mutate anything except the
// playback URLs of the referenced row.
async function refreshLiveInput(supabase: any, params: any, corsHeaders: Record<string, string>) {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  const streamId = params?.stream_id;
  const inputId = params?.input_id;
  if (!streamId && !inputId) return json({ error: "stream_id or input_id is required" }, 400);

  let row: any = null;
  if (streamId) {
    const { data } = await supabase
      .from("live_streams")
      .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, hls_url, preview_url, dash_url, recording_hls_url, archive_url")
      .eq("id", streamId)
      .maybeSingle();
    row = data;
  } else if (inputId) {
    const { data } = await supabase
      .from("live_streams")
      .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, hls_url, preview_url, dash_url, recording_hls_url, archive_url")
      .eq("cloudflare_stream_id", inputId)
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    row = data;
  }

  const cfInputId = row?.cloudflare_stream_id ?? inputId;
  if (!cfInputId) {
    if (streamId && !row) return json({ error: "Stream not found" }, 404);
    return json({
      success: true,
      id: row?.id ?? null,
      status: row?.status ?? null,
      input_status: null,
      connected: false,
      hls: row?.hls_url ?? null,
      dash: null,
      preview: row?.preview_url ?? null,
      whep: row?.preview_url ?? null,
      mode: "idle",
      reason: "no_input",
    });
  }

  let result: any = null;
  try {
    const res = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${cfInputId}`,
      { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
    );
    const payload = await res.json();
    if (!res.ok || !payload?.success) {
      const msg = payload?.errors?.[0]?.message || `Live input lookup failed (HTTP ${res.status})`;
      return json({ success: false, error: msg }, 502);
    }
    result = payload.result ?? {};
  } catch (e) {
    return json({ success: false, error: e instanceof Error ? e.message : String(e) }, 502);
  }

  // The live input object itself carries no playback object. HLS/DASH exist only
  // on the input's currently-live video (RTMPS/SRT); WHIP broadcasts have none.
  const liveVideo = await fetchLiveInputVideo(cfInputId);
  const base = normaliseLiveInput(result, {
    hls: liveVideo?.hls ?? null,
    dash: liveVideo?.dash ?? null,
  });

  // Persist the authoritative surface (service role) so every later viewer gets
  // a valid URL without another round-trip.
  //
  // HLS handling: `base.hls` is only set when Cloudflare is really emitting an
  // adaptive manifest (the input's live VIDEO exists). When the input is
  // CONNECTED but no live video exists, the ingest is WHIP — which Cloudflare
  // never publishes as HLS/DASH — so we CLEAR any previously stored (fabricated)
  // `hls_url`; that dead URL is exactly what made viewers never play. While the
  // input is idle/starting we keep whatever we had (we cannot yet tell the
  // ingest type apart and must not break an in-flight RTMPS stream).
  const patch: Record<string, unknown> = {};
  let finalHls = base.hls;
  if (base.hls) {
    if (row && base.hls !== row.hls_url) patch.hls_url = base.hls;
  } else if (base.connected && !liveVideo) {
    finalHls = null;
    if (row?.hls_url) patch.hls_url = null;
  } else {
    finalHls = row?.hls_url ?? null;
  }
  if (base.dash) patch.dash_url = base.dash;
  if (base.whep && row && base.whep !== row.preview_url) patch.preview_url = base.whep;

  // Ended/archived streams: self-heal the RECORDING. The live-input manifest
  // returns 204 once a broadcast ends, so a viewer opening a recorded service
  // must get the recording's own video manifest. Resolve it once and persist
  // `cloudflare_video_id` + `recording_hls_url`; the sermon sync trigger then
  // repairs the corresponding Recorded Service sermon.
  let recordingHls = row?.recording_hls_url ?? null;
  if (
    row &&
    ["ended", "archived"].includes(String(row.status ?? "")) &&
    !row.archive_url && !recordingHls
  ) {
    try {
      const rec = await resolveRecording(row);
      if (rec?.uid) {
        patch.cloudflare_video_id = rec.uid;
        if (rec.hls) {
          patch.recording_hls_url = rec.hls;
          recordingHls = rec.hls;
        }
      }
    } catch (_) {
      // Non-fatal: fall through with whatever is already stored.
    }
  }

  if (row?.id && Object.keys(patch).length > 0) {
    try {
      await supabase.from("live_streams").update(patch).eq("id", row.id);
    } catch (_) {
      // Non-fatal: playback still proceeds with the freshly fetched URLs.
    }
  }

  return json({
    success: true,
    id: row?.id ?? null,
    status: row?.status ?? null,
    input_status: base.input_status,
    connected: base.connected,
    enabled: base.enabled,
    hls: finalHls,
    dash: base.dash,
    preview: base.whep,
    whep: base.whep,
    mode: base.connected ? (finalHls ? "hls" : "webrtc") : "idle",
    recording_hls: recordingHls,
    cloudflare_video_id: patch.cloudflare_video_id ?? row?.cloudflare_video_id ?? null,
  });

  /**
   * SERVER-SIDE broadcast detection (see the `detect_broadcast` action above
   * for why this exists).
   *
   * Finds every row that claims to be live but has never been confirmed as
   * actually receiving media, asks Cloudflare about each, and stamps the ones
   * that are genuinely connected. Deliberately bounded so one cron tick cannot
   * fan out into an unbounded number of metered partner API calls.
   *
   * Also flips `church_live_status.is_live` here, because that flip previously
   * depended on the same client-side stamp that never happened - which is why
   * members never saw a church go live.
   */
  }

  async function detectBroadcast(supabase: any, corsHeaders: Record<string, string>) {
    const json = (body: unknown, status = 200) =>
      new Response(JSON.stringify(body), {
        status, headers: { ...corsHeaders, "Content-Type": "application/json" },
      });

    if (!CLOUDFLARE_ACCOUNT_ID || !CLOUDFLARE_API_TOKEN) {
      return json({ success: false, reason: "cloudflare_not_configured", checked: 0 });
    }

    const { data: candidates, error } = await supabase
      .from("live_streams")
      .select("id, church_id, cloudflare_stream_id, broadcast_started_at, title")
      .eq("status", "live")
      .is("broadcast_started_at", null)
      .not("cloudflare_stream_id", "is", null)
      .order("created_at", { ascending: true })
      .limit(25);

    if (error) {
      console.error(`[detectBroadcast] candidate query failed: ${error.message}`);
      return json({ success: false, reason: "query_failed", error: error.message }, 500);
    }
    if (!candidates?.length) return json({ success: true, checked: 0, started: 0 });

    let started = 0;
    const results: Array<Record<string, unknown>> = [];
    for (const row of candidates) {
      let connected = false;
      let inputStatus: string | null = null;
      // Playback URL must stay in scope for the live-status upsert below.
      let playbackUrl: string | null = null;
      try {
        const res = await fetch(
          `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${row.cloudflare_stream_id}`,
          { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
        );
        const payload = await res.json();
        if (res.ok && payload?.success) {
          const norm = normaliseLiveInput(payload.result);
          connected = !!norm.connected;
          inputStatus = norm.input_status;
          playbackUrl = norm.hls ?? norm.whep ?? null;
        } else {
          inputStatus = `http_${res.status}`;
        }
      } catch (err) {
        console.error(`[detectBroadcast] ${row.id} provider call failed: ${err}`);
        results.push({ id: row.id, error: String(err) });
        continue;
      }

      if (!connected) {
        results.push({ id: row.id, connected: false, input_status: inputStatus });
        continue;
      }

      const now = new Date().toISOString();
      const { error: updErr } = await supabase
        .from("live_streams")
        .update({ broadcast_started_at: now, updated_at: now })
        .eq("id", row.id)
        .is("broadcast_started_at", null);
      if (updErr) {
        console.error(`[detectBroadcast] ${row.id} stamp failed: ${updErr.message}`);
        results.push({ id: row.id, connected: true, stamped: false, error: updErr.message });
        continue;
      }

      // Flip the member-facing LIVE indicator. `church_live_status.church_id`
      // is keyed by the tenancy id the client reads it with, and `stream_url`
      // must be a PLAYBACK url (HLS, else WHEP) — never the live-input uid,
      // which the viewer cannot open.
      try {
        await supabase.from("church_live_status").upsert(
          {
            church_id: row.church_id,
            is_live: true,
            stream_url: playbackUrl,
            updated_at: now,
          },
          { onConflict: "church_id" },
        );
      } catch (e) {
        console.error(`[detectBroadcast] ${row.id} live-status upsert failed: ${e}`);
      }

      started++;
      results.push({ id: row.id, connected: true, stamped: true });
    }

    console.log(`[detectBroadcast] checked=${candidates.length} started=${started}`);
    return json({ success: true, checked: candidates.length, started, results });
  }

// raw video bytes to `uploadURL`; Cloudflare then transcodes to adaptive HLS.
async function createDirectUpload(params: any, corsHeaders: Record<string, string>) {
  // Cloudflare caps VOD duration per upload. Default 4h, hard-capped at 8h.
  const requested = Number(params?.max_duration_seconds ?? 14400);
  const maxDurationSeconds = Math.min(Math.max(requested || 14400, 60), 28800);

  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/direct_upload`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        maxDurationSeconds,
        requireSignedURLs: false,
        meta: params?.meta ?? {},
      }),
    }
  );

  const data = await response.json();
  if (!data.success) {
    return cfFailure(data, response.status, "Failed to create upload URL", "direct_upload", corsHeaders);
  }

  return new Response(
    JSON.stringify({
      success: true,
      uploadURL: data.result?.uploadURL,
      uid: data.result?.uid,
    }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Fetches a Stream video's processing status + playback URLs.
async function getVideo(videoId: string, corsHeaders: Record<string, string>) {
  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${videoId}`,
    { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } }
  );

  const data = await response.json();
  if (!data.success) {
    const msg = data.errors?.[0]?.message || "Failed to fetch video";
    return new Response(
      JSON.stringify({ success: false, error: msg, errors: data.errors ?? [] }),
      { status: response.status, headers: { ...corsHeaders, "Content-Type": "application/json" } }
    );
  }

  const r = data.result ?? {};
  return new Response(
    JSON.stringify({
      success: true,
      uid: r.uid,
      readyToStream: r.readyToStream === true,
      status: r.status?.state ?? null,
      hls: r.playback?.hls ?? null,
      dash: r.playback?.dash ?? null,
      thumbnail: r.thumbnail ?? null,
      duration: r.duration ?? 0,
    }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// ── Clips ───────────────────────────────────────────────────────────────────
// Cuts a highlight out of a finished service. Cloudflare can only clip a
// VIDEO (never a live input), so the source is chosen in this order:
//   1. the stream's Cloudflare video, if it still exists,
//   2. the permanent R2 master re-ingested with POST /stream/copy,
// then POST /stream/clip, then the temporary copy is deleted.
// Docs: developers.cloudflare.com/stream/edit-videos/video-clipping/
const CF_API = "https://api.cloudflare.com/client/v4";

async function cfApi(path: string, init: RequestInit = {}) {
  const res = await fetch(`${CF_API}/accounts/${CLOUDFLARE_ACCOUNT_ID}${path}`, {
    ...init,
    headers: {
      Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
  const data = await res.json().catch(() => null);
  return { res, data };
}

async function cfVideoState(uid: string): Promise<{ state: string; video?: any }> {
  const { data } = await cfApi(`/stream/${uid}`);
  if (!data?.success) return { state: "error" };
  const r = data.result ?? {};
  if (r.readyToStream === true || r.status?.state === "ready") return { state: "ready", video: r };
  if (r.status?.state === "error") return { state: "error" };
  return { state: "processing" };
}

async function waitForCfVideo(uid: string, timeoutMs: number): Promise<any | null> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const s = await cfVideoState(uid);
    if (s.state === "ready") return s.video;
    if (s.state === "error") return null;
    await new Promise((resolve) => setTimeout(resolve, 5000));
  }
  return null;
}

// Runs the cut for one clip row. Returns the final state of the row.
async function runClipPipeline(
  supabase: any,
  clip: any,
  stream: any,
): Promise<{ status: string; url?: string | null; thumb?: string | null; uid?: string | null; error?: string }> {
  let sourceUid: string | null = clip.source_video_uid || stream.cloudflare_video_id || null;
  let tempCopyUid: string | null = null;

  try {
    // The cut already happened in an earlier (timed-out) run: only poll.
    if (clip.clip_video_uid) {
      const done = await waitForCfVideo(clip.clip_video_uid, 60000);
      if (clip.temp_copy_uid) {
        await cfApi(`/stream/${clip.temp_copy_uid}`, { method: "DELETE" }).catch(() => {});
      }
      if (!done) return { status: "processing", uid: clip.clip_video_uid };
      return {
        status: "ready",
        uid: clip.clip_video_uid,
        url: done.playback?.hls ?? done.playback?.dash ?? null,
        thumb: done.thumbnail ?? null,
      };
    }

    // R2-first: when the HLS archive is ready, a clip is a segment subset -
    // no Cloudflare storage and no transcode. This is tried BEFORE Cloudflare
    // because Stream storage is the account's scarce resource.
    try {
      const hlsUrl = await assembleClipFromHls(supabase, clip);
      if (hlsUrl) return { status: "ready", url: hlsUrl };
    } catch (e) {
      console.warn(`[cloudflare-stream] HLS clip assembly failed, falling back: ${e}`);
    }

    if (!sourceUid) {
      if (!stream?.archive_url) throw new Error("clip_source_unavailable");
      const { data } = await cfApi(`/stream/copy`, {
        method: "POST",
        body: JSON.stringify({
          url: stream.archive_url,
          meta: { name: `clip-source-${clip.id}` },
        }),
      });
      sourceUid = data?.result?.uid ?? null;
      if (!data?.success || !sourceUid) {
        throw new Error(data?.errors?.[0]?.message ?? "copy_failed");
      }
      tempCopyUid = sourceUid;
      const src = await waitForCfVideo(sourceUid, 90000);
      if (!src) throw new Error("source_not_ready");
    }

    const { data: clipData } = await cfApi(`/stream/clip`, {
      method: "POST",
      body: JSON.stringify({
        clippedFromVideoUID: sourceUid,
        startTimeSeconds: clip.start_seconds,
        endTimeSeconds: clip.end_seconds,
        meta: { name: clip.title || `Highlight ${clip.start_seconds}-${clip.end_seconds}s` },
      }),
    });
    const clipUid: string | null = clipData?.result?.uid ?? null;
    if (!clipUid) throw new Error(clipData?.errors?.[0]?.message ?? "clip_failed");

    // Persist the uid immediately so a timeout here is still recoverable by
    // the `process_clips` cron instead of losing the work.
    await supabase
      .from("stream_clips")
      .update({ clip_video_uid: clipUid, temp_copy_uid: tempCopyUid })
      .eq("id", clip.id);

    // Free the re-ingested source as soon as the clip exists: the clip has its
    // own video uid and the R2 master is untouched.
    if (tempCopyUid) {
      await cfApi(`/stream/${tempCopyUid}`, { method: "DELETE" }).catch(() => {});
    }

    const done = await waitForCfVideo(clipUid, 60000);
    if (!done) return { status: "processing", uid: clipUid };
    return {
      status: "ready",
      uid: clipUid,
      url: done.playback?.hls ?? done.playback?.dash ?? null,
      thumb: done.thumbnail ?? null,
    };
  } catch (e) {
    if (tempCopyUid) {
      await cfApi(`/stream/${tempCopyUid}`, { method: "DELETE" }).catch(() => {});
    }
    return { status: "failed", error: String(e).slice(0, 500) };
  }
}

// ── HLS archive: the R2-first clip source ───────────────────────────────────
// Cloudflare can clip a video only while it stores it, and Stream storage is a
// finite prepaid resource. R2 is storage (it cannot run ffmpeg), so the cheap
// no-transcode route is to archive the recording's HLS rendition as segments:
// a clip is then "init + a contiguous run of segments", assembled with plain
// Range-free reads and one PUT. Resumable by design - each call copies a
// bounded batch and the cron picks up where it stopped.
const HLS_SEGMENT_BATCH = 120;

async function r2Client() {
  const R2_ENDPOINT = Deno.env.get("R2_ENDPOINT");
  const R2_ACCESS_KEY_ID = Deno.env.get("R2_ACCESS_KEY_ID");
  const R2_SECRET_ACCESS_KEY = Deno.env.get("R2_SECRET_ACCESS_KEY");
  const R2_BUCKET = Deno.env.get("R2_BUCKET");
  if (!R2_ENDPOINT || !R2_ACCESS_KEY_ID || !R2_SECRET_ACCESS_KEY || !R2_BUCKET) {
    throw new Error("R2 is not configured");
  }
  const { AwsClient } = await import("https://esm.sh/aws4fetch@1.0.20");
  const aws = new AwsClient({
    accessKeyId: R2_ACCESS_KEY_ID,
    secretAccessKey: R2_SECRET_ACCESS_KEY,
    service: "s3",
    region: "auto",
  });
  return { aws, base: `${R2_ENDPOINT.replace(/\/+$/, "")}/${R2_BUCKET}` };
}

async function r2Put(key: string, body: BodyInit, contentType: string) {
  const { aws, base } = await r2Client();
  const res = await aws.fetch(`${base}/${key}`, {
    method: "PUT",
    headers: {
      "content-type": contentType,
      "x-amz-content-sha256": "UNSIGNED-PAYLOAD",
    },
    body,
  });
  if (!res.ok) throw new Error(`R2 PUT ${key} failed (${res.status})`);
}

async function r2Get(key: string): Promise<Uint8Array> {
  const { aws, base } = await r2Client();
  const res = await aws.fetch(`${base}/${key}`);
  if (!res.ok) throw new Error(`R2 GET ${key} failed (${res.status})`);
  return new Uint8Array(await res.arrayBuffer());
}

function r2PublicUrl(key: string): string {
  const domain = Deno.env.get("R2_PUBLIC_DOMAIN");
  return domain ? `https://${domain}/${key}` : key;
}

/// Parses a master playlist into the lowest-bandwidth rendition's init segment
/// and timed segment list (lowest rendition = smallest archive, adequate for
/// highlights and cheapest to assemble).
async function planHls(manifestUrl: string) {
  const masterRes = await fetch(manifestUrl);
  if (!masterRes.ok) throw new Error(`manifest ${masterRes.status}`);
  const master = await masterRes.text();

  let variantUrl = manifestUrl;
  let bestBw = Number.POSITIVE_INFINITY;
  const lines = master.split(/\r?\n/);
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].startsWith("#EXT-X-STREAM-INF")) {
      const bw = Number((lines[i].match(/BANDWIDTH=(\d+)/) ?? [])[1] ?? 0);
      const uri = lines[i + 1]?.trim();
      if (uri && !uri.startsWith("#") && bw < bestBw) {
        bestBw = bw;
        variantUrl = new URL(uri, manifestUrl).toString();
      }
    }
  }

  const mediaRes = await fetch(variantUrl);
  if (!mediaRes.ok) throw new Error(`playlist ${mediaRes.status}`);
  const media = await mediaRes.text();

  let init: string | null = null;
  let pending = 0;
  const segments: { uri: string; duration: number }[] = [];
  for (const raw of media.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    if (line.startsWith("#EXT-X-MAP")) {
      const m = line.match(/URI="([^"]+)"/);
      if (m) init = new URL(m[1], variantUrl).toString();
    } else if (line.startsWith("#EXTINF")) {
      pending = parseFloat(line.slice(8).split(",")[0]) || 0;
    } else if (!line.startsWith("#")) {
      segments.push({ uri: new URL(line, variantUrl).toString(), duration: pending });
      pending = 0;
    }
  }
  return { variantUrl, init, segments };
}

/// Archives one bounded batch of segments to R2 (resumable).
async function archiveHls(supabase: any, row: any, corsHeaders: Record<string, string>) {
  const json = (b: any, s = 200) =>
    new Response(JSON.stringify(b), { status: s, headers: { ...corsHeaders, "Content-Type": "application/json" } });
  if (!row?.id) return json({ error: "stream_id required" }, 400);

  let archive = (await supabase
    .from("stream_hls_archive")
    .select("*")
    .eq("stream_id", row.id)
    .maybeSingle()).data;

  // Give-up guard: a dead segment/manifest must never pin the Cloudflare copy
  // (storage cost) forever. ~40 cron ticks at 10-minute intervals is 6+ hours.
  if (archive) {
    const attempts = (archive.attempts ?? 0) + 1;
    await supabase
      .from("stream_hls_archive")
      .update({ attempts, last_attempt_at: new Date().toISOString() })
      .eq("stream_id", row.id);
    if (attempts > 40 && archive.status !== "ready") {
      await supabase
        .from("stream_hls_archive")
        .update({ status: "failed", error: "too_many_attempts" })
        .eq("stream_id", row.id);
      await supabase.from("live_streams").update({ hls_archive_status: "failed" }).eq("id", row.id);
      if (row.cloudflare_video_id) {
        await cfApi(`/stream/${row.cloudflare_video_id}`, { method: "DELETE" }).catch(() => {});
      }
      return json({ error: "hls_archive_failed", attempts }, 500);
    }
  }

  if (!archive) {
    const rec = await resolveRecording(row, undefined);
    const manifest = rec?.hls ?? row.recording_hls_url ?? null;
    if (!manifest) {
      // Nothing to segment: release the Cloudflare copy so it cannot linger
      // forever waiting for an archive that can never exist.
      await supabase.from("live_streams").update({ hls_archive_status: "failed" }).eq("id", row.id);
      if (row.cloudflare_video_id) {
        await cfApi(`/stream/${row.cloudflare_video_id}`, { method: "DELETE" }).catch(() => {});
      }
      return json({ error: "no_manifest" }, 409);
    }

    const plan = await planHls(manifest);
    if (!plan.segments.length) return json({ error: "empty_manifest" }, 422);

    const { error: insErr } = await supabase.from("stream_hls_archive").insert({
      stream_id: row.id,
      playlist_url: plan.variantUrl,
      init_uri: plan.init,
      status: "archiving",
      total_segments: plan.segments.length,
    });
    if (insErr) return json({ error: insErr.message }, 500);

    let start = 0;
    const rows = plan.segments.map((s, idx) => {
      const r = { stream_id: row.id, idx, uri: s.uri, duration_seconds: s.duration, start_seconds: start };
      start += s.duration;
      return r;
    });
    for (let i = 0; i < rows.length; i += 500) {
      await supabase.from("stream_hls_segments").upsert(rows.slice(i, i + 500), { onConflict: "stream_id,idx" });
    }
    archive = { stream_id: row.id, total_segments: plan.segments.length, init_uri: plan.init };
  }

  // The init segment is needed to decode the first copied segment.
  if (archive.init_uri) {
    const initKey = `hls/${row.id}/init.mp4`;
    if (!(await supabase.from("stream_hls_archive").select("init_r2_key").eq("stream_id", row.id).maybeSingle()).data?.init_r2_key) {
      const res = await fetch(archive.init_uri);
      if (res.ok) {
        await r2Put(initKey, await res.arrayBuffer(), "video/mp4");
        await supabase.from("stream_hls_archive").update({ init_r2_key: initKey }).eq("stream_id", row.id);
      }
    }
  }

  const { data: pending } = await supabase
    .from("stream_hls_segments")
    .select("id, idx, uri")
    .eq("stream_id", row.id)
    .eq("archived", false)
    .order("idx")
    .limit(HLS_SEGMENT_BATCH);

  for (const seg of pending ?? []) {
    const res = await fetch(seg.uri);
    if (!res.ok) continue; // retried on the next tick
    const key = `hls/${row.id}/${seg.idx}.m4s`;
    await r2Put(key, await res.arrayBuffer(), "video/iso.segment");
    await supabase.from("stream_hls_segments").update({ archived: true, r2_key: key }).eq("id", seg.id);
  }

  const doneRes = await supabase
    .from("stream_hls_segments")
    .select("idx", { count: "exact", head: true })
    .eq("stream_id", row.id)
    .eq("archived", true);
  const done = doneRes.count ?? 0;
  const total = archive.total_segments ?? 0;
  const ready = total > 0 && done >= total;

  await supabase
    .from("stream_hls_archive")
    .update({ archived_segments: done, status: ready ? "ready" : "archiving", updated_at: new Date().toISOString() })
    .eq("stream_id", row.id);
  await supabase.from("live_streams").update({ hls_archive_status: ready ? "ready" : "archiving" }).eq("id", row.id);

  // The segments now live in R2: release the Cloudflare copy (this is the
  // storage cost control the archive used to do immediately).
  if (ready && row.cloudflare_video_id) {
    await cfApi(`/stream/${row.cloudflare_video_id}`, { method: "DELETE" }).catch(() => {});
  }

  return json({ success: true, archived: done, total, status: ready ? "ready" : "archiving" });
}

/// Builds a clip from archived HLS segments. Returns the public URL, or null
/// when the archive is not ready for this range.
async function assembleClipFromHls(supabase: any, clip: any): Promise<string | null> {
  const archive = (await supabase
    .from("stream_hls_archive")
    .select("status, init_r2_key")
    .eq("stream_id", clip.stream_id)
    .maybeSingle()).data;
  if (!archive || archive.status !== "ready") return null;

  const { data: segs } = await supabase
    .from("stream_hls_segments")
    .select("idx, r2_key, start_seconds, duration_seconds")
    .eq("stream_id", clip.stream_id)
    .eq("archived", true)
    .lte("start_seconds", clip.end_seconds)
    .order("idx", { ascending: true });

  const chosen = (segs ?? []).filter(
    (s: any) => Number(s.start_seconds) + Number(s.duration_seconds) > clip.start_seconds,
  );
  if (!chosen.length) return null;

  const chunks: Uint8Array[] = [];
  if (archive.init_r2_key) chunks.push(await r2Get(archive.init_r2_key));
  for (const s of chosen) {
    if (s.r2_key) chunks.push(await r2Get(s.r2_key));
  }
  const size = chunks.reduce((n, c) => n + c.length, 0);
  if (size === 0) return null;

  const out = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.length;
  }

  const key = `clips/${clip.id}.mp4`;
  await r2Put(key, out, "video/mp4");
  return r2PublicUrl(key);
}

async function createClip(
  supabase: any,
  params: any,
  profile: any,
  corsHeaders: Record<string, string>,
) {
  const json = (body: any, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  const clipId = params?.clip_id;
  if (!clipId) return json({ success: false, error: "clip_id is required" }, 400);

  const { data: clip } = await supabase.from("stream_clips").select("*").eq("id", clipId).maybeSingle();
  if (!clip) return json({ success: false, error: "clip_not_found" }, 404);

  const { data: stream } = await supabase
    .from("live_streams")
    .select("id, church_id, cloudflare_video_id, archive_url, recording_hls_url, title")
    .eq("id", clip.stream_id)
    .maybeSingle();
  if (!stream) return json({ success: false, error: "stream_not_found" }, 404);

  const isSuper = ["superadmin", "coa_employee"].includes(profile?.role ?? "");
  if (!isSuper && stream.church_id !== profile?.tenant_id) {
    return json({ success: false, error: "Not authorized to clip this stream" }, 403);
  }

  await supabase.from("stream_clips").update({ status: "processing", error: null }).eq("id", clipId);
  const out = await runClipPipeline(supabase, clip, stream);

  await supabase
    .from("stream_clips")
    .update({
      status: out.status,
      clip_url: out.url ?? null,
      thumbnail_url: out.thumb ?? null,
      error: out.error ?? null,
    })
    .eq("id", clipId);

  return json({ success: out.status !== "failed", ...out });
}

async function processPendingClips(supabase: any, corsHeaders: Record<string, string>) {
  const { data: clips } = await supabase
    .from("stream_clips")
    .select("*")
    .in("status", ["pending", "processing"])
    .order("created_at", { ascending: true })
    .limit(5);

  const processed: any[] = [];
  for (const clip of clips ?? []) {
    const { data: stream } = await supabase
      .from("live_streams")
      .select("id, church_id, cloudflare_video_id, archive_url, recording_hls_url, title")
      .eq("id", clip.stream_id)
      .maybeSingle();

    const out = await runClipPipeline(supabase, clip, stream ?? {});
    await supabase
      .from("stream_clips")
      .update({
        status: out.status,
        clip_url: out.url ?? null,
        thumbnail_url: out.thumb ?? null,
        error: out.error ?? null,
      })
      .eq("id", clip.id);
    processed.push({ id: clip.id, status: out.status });
  }

  return new Response(JSON.stringify({ success: true, processed }), {
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

async function getAnalytics(params: any, corsHeaders: Record<string, string>) {
  // Cloudflare Stream analytics via GraphQL
  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream-analytics`,
    {
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
      },
    }
  );

  const data = await response.json();

  return new Response(
    JSON.stringify(data),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// ── Signed playback ────────────────────────────────────────────────────────
// The only BYTE-level gate for members-only / ticketed viewing: with
// `requireSignedURLs` on the Stream asset the manifest needs a short-lived
// RS256 JWT, and the private key never leaves this function.
// Docs: developers.cloudflare.com/stream/viewing-videos/securing-your-stream/
function base64Url(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function base64UrlJson(obj: unknown): string {
  return base64Url(new TextEncoder().encode(JSON.stringify(obj)));
}

async function signStreamJwt(
  payload: Record<string, unknown>,
  kid: string,
  jwkJson: string,
): Promise<string> {
  const unsigned = `${base64UrlJson({ alg: "RS256", kid })}.${base64UrlJson(payload)}`;
  const key = await crypto.subtle.importKey(
    "jwk",
    JSON.parse(jwkJson),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  return `${unsigned}.${base64Url(new Uint8Array(signature))}`;
}

// Returns a playable URL for a stream the caller is ALLOWED to watch, signing
// it when signed playback is enabled. Never returns a URL to a disallowed user.
async function signPlayback(
  supabase: any,
  userId: string | null,
  params: any,
  corsHeaders: Record<string, string>,
) {
  const json = (body: any, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  if (!userId) return json({ error: "Unauthorized" }, 401);

  const streamId = params?.stream_id as string;
  const kind = params?.kind === "recording" ? "recording" : "live";

  const { data: row } = await supabase
    .from("live_streams")
    .select("id, hls_url, preview_url, recording_hls_url, archive_url, cloudflare_video_id, cloudflare_stream_id")
    .eq("id", streamId)
    .maybeSingle();
  if (!row) return json({ error: "stream_not_found" }, 404);

  // ONE access rule, shared with the app (`stream_watch_access`).
  const { data: access } = await supabase.rpc("stream_watch_access_as", {
    p_stream_id: streamId,
    p_user_id: userId,
  });
  if (!access || access?.allowed !== true) {
    return json({ allowed: false, ...(access ?? {}) }, 403);
  }

  const raw: string | null = kind === "recording"
    ? (row.archive_url || row.recording_hls_url)
    : (row.hls_url || row.preview_url);
  if (!raw) return json({ error: "no_playback_url", allowed: true }, 404);

  // The owner turns this on only after enabling requireSignedURLs in Stream.
  const { data: setting } = await supabase
    .from("platform_settings")
    .select("value")
    .eq("key", "stream_require_signed_playback")
    .maybeSingle();
  const requireSigned = String(setting?.value ?? "false") === "true";
  const kid = Deno.env.get("CLOUDFLARE_STREAM_SIGNING_KEY_ID");
  const jwk = Deno.env.get("CLOUDFLARE_STREAM_SIGNING_JWK");

  if (!requireSigned || !kid || !jwk) {
    // Honest degradation: the session + UI gates still apply, the bytes do not.
    return json({ url: raw, allowed: true, signed: false, enforced: false });
  }

  const uidMatch = raw.match(/cloudflarestream\.com\/([^/]+)\//);
  const uid = uidMatch?.[1] ?? row.cloudflare_video_id ?? row.cloudflare_stream_id;
  if (!uid) return json({ url: raw, allowed: true, signed: false, enforced: false });

  const exp = Math.floor(Date.now() / 1000) + 3600;
  const token = await signStreamJwt({ sub: uid, kid, exp }, kid, jwk);
  return json({
    url: raw.replace(`/${uid}/`, `/${token}/`),
    allowed: true,
    signed: true,
    enforced: true,
    expires: exp,
  });
}

// Generate a signed URL for VOD playback. Uses Cloudflare Stream's
// signing key (SHA-256 HMAC). Token is valid for [expiresIn] hours (default 24).
// Requires CLOUDFLARE_STREAM_SIGNING_KEY env var.
async function createSignedUrl(params: any, signingKey: string, corsHeaders: Record<string, string>) {
  const videoId = params?.video_id;
  const expiresIn = params?.expires_in_hours ?? 24;

  const msInHour = 3600000;
  const expires = Math.floor(Date.now() / 1000) + expiresIn * 3600;
  const data = videoId + expires.toString();

  const encoder = new TextEncoder();
  const keyBuf = encoder.encode(signingKey);
  const dataBuf = encoder.encode(data);

  const cryptoKey = await crypto.subtle.importKey(
    "raw", keyBuf, { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", cryptoKey, dataBuf);
  const sigBytes = new Uint8Array(sig);

  // Token = base64url(byte[0..7] + signature)
  const tokenBytes = new Uint8Array(8 + sigBytes.length);
  tokenBytes.set(sigBytes.slice(0, 8), 0);
  tokenBytes.set(sigBytes, 8);

  let token = "";
  for (const b of tokenBytes) {
    token += String.fromCharCode(b);
  }
  token = btoa(token).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");

  const signedUrl = `https://cloudflarestream.com/${videoId}/manifest/video.m3u8?token=${token}&expires=${expires}`;

  return new Response(JSON.stringify({ url: signedUrl, expires }), {
    headers: { ...corsHeaders, "Content-Type": "application/json" },
  });
}

// WebRTC WHIP (WebRTC HTTP Ingestion Protocol) for phone camera streaming.
// Allows phones to push camera feed directly to Cloudflare Stream via WebRTC.
// The WHIP publish URL is the live input's `webRTC.url`
// (https://customer-<CODE>.cloudflarestream.com/<SECRET>/webRTC/publish) —
// NOT the account API. This relay resolves it server-side so the secret
// publish URL never has to live in the app.
async function whipOffer(params: any, corsHeaders: Record<string, string>) {
  const { input_id, sdp } = params;

  if (!input_id || !sdp) {
    throw new Error("input_id and sdp are required");
  }

  // Resolve the WHIP publish URL for the caller-owned live input.
  const inputRes = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${input_id}`,
    { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } }
  );
  const inputData = await inputRes.json();
  if (!inputRes.ok || !inputData?.success) {
    const msg = inputData?.errors?.[0]?.message || `Live input lookup failed`;
    console.error(`[cloudflare-stream] whip_offer CF API error ${inputRes.status}: ${msg}`);
    throw new Error(`${msg} (HTTP ${inputRes.status})`);
  }
  const whipUrl = inputData.result?.webRTC?.url;
  if (!whipUrl) {
    throw new Error("Live input does not expose a WebRTC (WHIP) publish URL");
  }

  // Send SDP offer to the WHIP endpoint. No Authorization header — the
  // publish URL itself is the credential.
  const response = await fetch(whipUrl, {
    method: "POST",
    headers: {
      "Content-Type": "application/sdp",
    },
    body: sdp,
  });

  if (!response.ok) {
    const errorText = await response.text();
    throw new Error(`WHIP offer failed: ${response.status} ${errorText}`);
  }

  // Return the SDP answer
  const answerSdp = await response.text();

  return new Response(
    JSON.stringify({
      success: true,
      sdp: answerSdp,
      type: "answer",
    }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// Delete a recorded video from Cloudflare Stream
async function deleteVideo(params: any, corsHeaders: Record<string, string>) {
  if (!params.video_id) {
    throw new Error("video_id is required");
  }

  const response = await fetch(
    `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${params.video_id}`,
    {
      method: "DELETE",
      headers: {
        Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
      },
    }
  );

  const data = await response.json();

  return new Response(
    JSON.stringify(data),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } }
  );
}

// ── Storage inventory + prune (2026-12-09) ──────────────────────────────────
// The account's prepaid storage minutes are finite; undeleted test/orphan
// videos exhausted them (CF error 10011), which silently broke VOD uploads
// and live-recording storage. Sermon VODs keep their CF copy as the playback
// layer and an R2 master as archive — once archived, the CF copy can be
// pruned and playback falls back to R2 (player candidate chain).
async function listAllVideos(): Promise<any[]> {
  const all: any[] = [];
  for (let page = 1; page <= 20; page++) {
    const response = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream?per_page=100&page=${page}`,
      { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
    );
    const data = await response.json();
    if (!data.success) {
      throw new Error(data.errors?.[0]?.message ?? "Failed to list videos");
    }
    const results = data.result ?? [];
    all.push(...results);
    if (results.length < 100) break;
  }
  return all;
}

async function pruneStorage(supabase: any, params: any, corsHeaders: Record<string, string>) {
  const dryRun = params?.dry_run === true;
  const archivedCutoffDays = Number(params?.older_than_days ?? 90);
  const now = Date.now();
  const archivedCutoff = now - archivedCutoffDays * 86400000;
  const orphanCutoff = now - 7 * 86400000;

  const videos = await listAllVideos();

  const { data: sermonRows } = await supabase
    .from("sermons")
    .select("cloudflare_video_id, archive_url")
    .not("cloudflare_video_id", "is", null)
    .limit(1000);
  const archivedByUid = new Map<string, boolean>();
  for (const r of sermonRows ?? []) {
    if (r.cloudflare_video_id) {
      archivedByUid.set(r.cloudflare_video_id, !!(r.archive_url && String(r.archive_url).trim() !== ""));
    }
  }

  const { data: liveRows } = await supabase
    .from("live_streams")
    .select("cloudflare_video_id, cloudflare_stream_id")
    .not("cloudflare_video_id", "is", null)
    .limit(1000);
  const liveVideoIds = new Set<string>();
  for (const r of liveRows ?? []) {
    if (r.cloudflare_video_id) liveVideoIds.add(r.cloudflare_video_id);
  }

  let prunedArchived = 0;
  let prunedOrphans = 0;
  let kept = 0;
  const errors: string[] = [];

  for (const v of videos) {
    const uid = v.uid as string;
    const createdMs = v.created ? Date.parse(v.created) : NaN;
    const isArchivedSermon = archivedByUid.get(uid) === true;
    const isOrphan = !archivedByUid.has(uid) && !liveVideoIds.has(uid);
    let action: "archived" | "orphan" | null = null;
    if (isArchivedSermon && createdMs < archivedCutoff) action = "archived";
    else if (isOrphan && createdMs < orphanCutoff) action = "orphan";
    if (!action) {
      kept++;
      continue;
    }
    if (dryRun) {
      if (action === "archived") prunedArchived++; else prunedOrphans++;
      continue;
    }
    try {
      const del = await fetch(
        `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${uid}`,
        { method: "DELETE", headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
      );
      if (!del.ok) {
        const ej = await del.json().catch(() => ({}));
        errors.push(`${uid}: ${ej.errors?.[0]?.message ?? del.status}`);
        kept++;
        continue;
      }
      if (action === "archived") prunedArchived++; else prunedOrphans++;
    } catch (e) {
      errors.push(`${uid}: ${(e as Error).message}`);
      kept++;
    }
  }

  return new Response(
    JSON.stringify({
      success: true,
      dry_run: dryRun,
      scanned: videos.length,
      pruned_archived: prunedArchived,
      pruned_orphans: prunedOrphans,
      kept,
      errors: errors.slice(0, 20),
    }),
    { headers: { ...corsHeaders, "Content-Type": "application/json" } },
  );
}

// ── Recording archive (Cloudflare Stream -> R2) ─────────────────────────────
// Streams the recording straight into R2 with a SigV4-signed PUT (aws4fetch),
// so multi-GB recordings never have to be buffered in the Edge runtime. The
// `live_streams` row is updated with the archive URL + status.
async function archiveRecording(
  supabase: any,
  row: any,
  videoIdParam: string | undefined,
  corsHeaders: Record<string, string>,
) {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  const R2_ENDPOINT = Deno.env.get("R2_ENDPOINT");
  const R2_ACCESS_KEY_ID = Deno.env.get("R2_ACCESS_KEY_ID");
  const R2_SECRET_ACCESS_KEY = Deno.env.get("R2_SECRET_ACCESS_KEY");
  const R2_BUCKET = Deno.env.get("R2_BUCKET");
  const R2_PUBLIC_DOMAIN = Deno.env.get("R2_PUBLIC_DOMAIN");

  if (!R2_ENDPOINT || !R2_ACCESS_KEY_ID || !R2_SECRET_ACCESS_KEY || !R2_BUCKET) {
    return json({ error: "R2 archive is not configured (R2_ENDPOINT/keys/bucket)" }, 500);
  }

  // A still-live (or scheduled) stream has no finalised recording yet. This is
  // an expected state — do NOT write `archive_status='failed'` or log a 404,
  // which made every immediate end-of-broadcast attempt look like an error.
  if (["live", "scheduled"].includes(String(row?.status ?? ""))) {
    return json(
      {
        success: false,
        reason: "still_live",
        message: "Recording is only available after the broadcast ends",
      },
      202,
    );
  }

  const rec = await resolveRecording(row, videoIdParam);
  const videoId = rec?.uid;
  if (!videoId) {
    // Cloudflare needs a little time to finalise a recording after a broadcast
    // ends. This is a normal "not ready yet" state, not a failure: mark it
    // `queued` (so the sweep retries) and return 202 instead of a 404 error.
    if (row?.id) {
      await supabase
        .from("live_streams")
        .update({ archive_status: "queued", archive_error: "recording_not_ready" })
        .eq("id", row.id);
    }
    return json({ success: false, reason: "recording_not_ready" }, 202);
  }

  // Idempotency: never re-copy (and therefore never double-charge Stream egress
  // / R2 bandwidth for) a recording that is already the permanent master.
  if (
    row?.id &&
    row.archive_status === "ready" &&
    typeof row.archive_url === "string" &&
    row.archive_url.length > 0 &&
    (row.cloudflare_video_id ?? videoId) === videoId
  ) {
    return json({
      success: true,
      already_archived: true,
      archive_url: row.archive_url,
      video_id: videoId,
    });
  }

  if (row?.id) {
    await supabase
      .from("live_streams")
      .update({
        archive_status: "processing",
        archive_error: null,
        // Persist the resolved video id + its own HLS manifest so every later
        // retry (and the nightly cron) is deterministic and no longer depends
        // on the live input. `recording_hls_url` is what the recorded-service
        // sermon plays when the R2 master is not ready yet.
        cloudflare_video_id: videoId,
        ...(rec?.hls ? { recording_hls_url: rec.hls } : {}),
      })
      .eq("id", row.id);
  }

  try {
    // Ask Cloudflare to prepare a downloadable MP4, then read its URL.
    await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${videoId}/downloads`,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}`,
          "Content-Type": "application/json",
        },
      },
    ).catch(() => {});

    const dlRes = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${videoId}/downloads`,
      { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
    );
    const dlJson = await dlRes.json().catch(() => null);
    const def = dlJson?.result?.default;
    const downloadUrl = def?.url as string | undefined;
    if (!downloadUrl) {
      // The recording is not downloadable yet (Stream still finalising). Mark
      // it queued so the archive sweep retries it instead of leaving a stale
      // `processing` row that nothing would ever pick up.
      if (row?.id) {
        await supabase
          .from("live_streams")
          .update({
            archive_status: "queued",
            archive_error: `recording_not_ready (${def?.status ?? "unknown"})`,
          })
          .eq("id", row.id);
      }
      return json(
        { error: "Recording download is not ready yet", status: def?.status ?? "unknown" },
        409,
      );
    }

    const { AwsClient } = await import("https://esm.sh/aws4fetch@1.0.20");
    const aws = new AwsClient({
      accessKeyId: R2_ACCESS_KEY_ID,
      secretAccessKey: R2_SECRET_ACCESS_KEY,
      service: "s3",
      region: "auto",
    });

    const key = `stream-recordings/${row?.id ?? videoId}.mp4`;
    const putUrl = `${R2_ENDPOINT.replace(/\/+$/, "")}/${R2_BUCKET}/${key}`;

    const source = await fetch(downloadUrl);
    if (!source.ok || !source.body) {
      throw new Error(`Cloudflare download failed (${source.status})`);
    }

    // The body is piped straight from Stream's download URL to R2 — no
    // in-memory buffering, so multi-GB recordings do not blow the Edge heap.
    // NOTE: the Edge *wall clock* is still finite; a very long copy can be
    // killed mid-PUT. That leaves the row `processing`, which the archive sweep
    // retries (overwriting the partial object at the same key).
    const putHeaders: Record<string, string> = {
      "content-type": "video/mp4",
      // Required for a streamed (unhashable) body.
      "x-amz-content-sha256": "UNSIGNED-PAYLOAD",
    };
    const contentLength = Number(source.headers.get("content-length") ?? 0);
    if (contentLength > 0) putHeaders["content-length"] = String(contentLength);

    const put = await aws.fetch(putUrl, {
      method: "PUT",
      headers: putHeaders,
      body: source.body,
    });
    if (!put.ok) {
      const t = await put.text().catch(() => "");
      throw new Error(`R2 PUT failed (${put.status}) ${t.slice(0, 200)}`);
    }

    const archiveUrl = R2_PUBLIC_DOMAIN
      ? `https://${R2_PUBLIC_DOMAIN}/${key}`
      : key;

    if (row?.id) {
      await supabase
        .from("live_streams")
        .update({
          archive_url: archiveUrl,
          archive_status: "ready",
          archived_at: new Date().toISOString(),
          archive_error: null,
          archive_attempts: 0,
        })
        .eq("id", row.id);
    }

    // COST CONTROL, STAGED: the R2 master is the permanent copy, but the
    // Cloudflare copy is kept until its HLS segments are archived too - the
    // segment archive is what makes clips possible without spending Stream
    // storage (R2 cannot run ffmpeg). `archiveHls` deletes the Cloudflare copy
    // as soon as the segment archive is complete, or immediately when there is
    // no manifest to archive.
    try {
      await supabase
        .from("live_streams")
        .update({ hls_archive_status: "pending" })
        .eq("id", row.id);
    } catch (_) {}

    return json({ success: true, archive_url: archiveUrl, video_id: videoId });
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    if (row?.id) {
      await supabase
        .from("live_streams")
        .update({ archive_status: "failed", archive_error: msg.slice(0, 300) })
        .eq("id", row.id);
    }
    return json({ error: msg }, 500);
  }
}

// Builds the playback manifest URL for a *video* uid on the same Stream
// customer host as the row's existing URLs. Falls back to null when no host is
// known (the recording list usually already carries `playback.hls`, so this is
// only a safety net).
function videoManifestUrl(row: any, videoId: string): string | null {
  const candidates = [row?.hls_url, row?.preview_url, row?.dash_url]
    .filter((u: unknown): u is string => typeof u === "string" && u.length > 0);
  for (const u of candidates) {
    const m = u.match(/^https?:\/\/([^/]+)\//);
    if (m) return `https://${m[1]}/${videoId}/manifest/video.m3u8`;
  }
  return null;
}

// Resolves the Cloudflare Stream *video* uid + HLS manifest for a live input's
// latest recording. Prefers the per-input video list, then falls back to the
// ACCOUNT video list filtered by `liveInput` — so resolution still works after
// an input is deleted. Returns null when the input has recorded nothing.
//
// WHY this matters: a live input's manifest (`…/<input_uid>/manifest/video.m3u8`)
// is only served while the input is live; after the broadcast it returns HTTP
// 204, which a player reports as a manifest-parsing/network error. The recording
// is a SEPARATE video uid created when the broadcast starts, and only its own
// manifest keeps working.
async function resolveRecording(
  row: any,
  videoIdParam?: string,
): Promise<{ uid: string; hls: string | null } | null> {
  const hlsOf = (v: any): string | null => v?.playback?.hls ?? v?.hls ?? null;
  const pickLatest = (list: any[]): any | null => {
    if (!Array.isArray(list) || list.length === 0) return null;
    const ready = list
      .filter((v) => v?.readyToStream)
      .sort((a, b) => new Date(b.created).getTime() - new Date(a.created).getTime());
    return ready[0] ?? list[0] ?? null;
  };

  if (videoIdParam) {
    try {
      const res = await fetch(
        `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/${videoIdParam}`,
        { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
      );
      const j = await res.json().catch(() => null);
      const hls = hlsOf(j?.result) ?? videoManifestUrl(row, videoIdParam);
      return { uid: videoIdParam, hls };
    } catch (_) {
      return { uid: videoIdParam, hls: videoManifestUrl(row, videoIdParam) };
    }
  }

  if (row?.cloudflare_video_id) {
    return { uid: row.cloudflare_video_id, hls: videoManifestUrl(row, row.cloudflare_video_id) };
  }
  if (!row?.cloudflare_stream_id) return null;

  let list: any[] = [];
  try {
    const res = await fetch(
      `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream/live_inputs/${row.cloudflare_stream_id}/videos`,
      { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
    );
    const j = await res.json().catch(() => null);
    list = Array.isArray(j?.result) ? j.result : [];
  } catch (_) {
    list = [];
  }
  let chosen = pickLatest(list);

  if (!chosen?.uid) {
    // Fallback: the live input may already be gone, but its recordings survive
    // in the account and carry a `liveInput` back-reference.
    try {
      const res = await fetch(
        `https://api.cloudflare.com/client/v4/accounts/${CLOUDFLARE_ACCOUNT_ID}/stream?limit=100`,
        { headers: { Authorization: `Bearer ${CLOUDFLARE_API_TOKEN}` } },
      );
      const j = await res.json().catch(() => null);
      const all: any[] = Array.isArray(j?.result) ? j.result : [];
      const mine = all.filter(
        (v) =>
          v?.liveInput === row.cloudflare_stream_id ||
          v?.meta?.live_input === row.cloudflare_stream_id ||
          v?.meta?.cloudflare_stream_id === row.cloudflare_stream_id,
      );
      chosen = pickLatest(mine);
    } catch (_) {
      chosen = null;
    }
  }
  if (!chosen?.uid) return null;
  return { uid: chosen.uid, hls: hlsOf(chosen) ?? videoManifestUrl(row, chosen.uid) };
}

// Resolves a recording and persists `cloudflare_video_id` + `recording_hls_url`
// on the live_streams row (without downloading anything). Also invoked
// opportunistically by the viewer-safe `refresh_live_input` so an ended stream
// self-heals into a playable recording.
async function resolveAndPersistRecording(
  supabase: any,
  params: any,
  profile: any,
  isService: boolean,
  corsHeaders: Record<string, string>,
) {
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status, headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  const streamId = params?.stream_id;
  if (!streamId) return json({ error: "stream_id is required" }, 400);

  const { data: row } = await supabase
    .from("live_streams")
    .select("id, church_id, status, cloudflare_stream_id, cloudflare_video_id, hls_url, preview_url, dash_url, recording_hls_url")
    .eq("id", streamId)
    .maybeSingle();
  if (!row) return json({ error: "Stream not found" }, 404);

  const isSuper = isService || ["superadmin", "coa_employee"].includes(profile?.role ?? "");
  if (!isSuper && row.church_id !== profile?.tenant_id) {
    return json({ error: "Not authorized to resolve this recording" }, 403);
  }

  const rec = await resolveRecording(row, params?.video_id);
  if (!rec) return json({ success: false, error: "No recording found for this stream yet" }, 404);

  await supabase
    .from("live_streams")
    .update({ cloudflare_video_id: rec.uid, recording_hls_url: rec.hls })
    .eq("id", streamId);

  return json({ success: true, video_id: rec.uid, hls: rec.hls });
}
