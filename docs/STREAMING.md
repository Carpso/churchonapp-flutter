# Live Streaming — architecture, limits, and how many churches can stream at once

> Last updated: 2026-10-01. Applies to the Cloudflare Stream backend, which is
> the **only** streaming backend in the app (MediaMTX was removed 2026-09-14).

---

## 1. The one fact that determines everything

**A phone-camera broadcast and an OBS broadcast are not two ways of doing the
same thing. They are two different products.**

Cloudflare's own WebRTC documentation states that WHIP and WHEP must be used
together and that:

> Recording and live HLS playback are not yet supported. Simulcasting is not
> supported. Live viewer counts are not supported.

That is verified against the vendor docs, not inferred. So:

| | **RTMPS / OBS / encoder** (`ingest_mode='rtmps'`) | **WHIP / phone camera** (`ingest_mode='whip'`) |
|---|---|---|
| What viewers get | Adaptive **HLS** (CDN-scalable) | **WHEP** WebRTC only |
| Audience size | Congregation-sized (thousands) | A handful |
| Auto-recording | Yes | **Never** |
| Replay / sermon | Yes | **No** |
| Archive to R2 | Yes | **No** |
| Live viewer count | Yes | Cloudflare does not support it |

**Consequence for the product:** RTMPS is the production path for a real
service. WHIP is a phone-camera convenience for impromptu/short broadcasts, and
the app now says so explicitly rather than pretending a phone stream is
equivalent — the studio records `ingest_mode`, the archive sweep stops chasing a
recording that cannot exist, and the UI can explain a missing replay.

The earlier HLS-URL-on-a-WHIP-input behaviour is the source of the `204` /
`409` errors in the logs: Cloudflare's live-input manifest answers **HTTP 204**
for the whole duration of a WebRTC broadcast, and WHEP against an input with no
active session answers **409**. Both are correct HTTP for "there is no media
here", and the viewer now treats them that way instead of looping.

---

## 2. End-to-end flow (what actually happens)

### Starting (studio → congregation)

1. Leader taps **Start** → `UnifiedStreamService.createLiveStream(tenantId, title)`.
2. `checkStreamGate` — expiry of abandoned rows, weekly minutes, one active
   stream per church (partial unique index), storage.
3. `cloudflare-stream` Edge Function `create_live_input` → Cloudflare returns
   **both** `rtmps` credentials **and** `webRTC`/`webRTCPlayback`, so either
   ingest path is available from the same input.
4. Row inserted into `live_streams` with `status='live'`. **This does not
   announce anything yet** — see §3.
5. Studio tries WHIP first. If the WebRTC peer connects → `ingest_mode='whip'`
   and `broadcast_started_at = now()`.
6. If WHIP does not connect, the leader gets the OBS/RTMPS credentials. The
   15s heartbeat polls Cloudflare's live-input status; the **first time it
   reports `connected`**, `ingest_mode='rtmps'` and `broadcast_started_at` are
   stamped and `church_live_status.is_live` is flipped.
7. The DB trigger queues a `started` event; the 30s cron dispatches it.

### Watching

- Member's own church: home LIVE pill, the `/live-streaming` hub, or a shared
  `/church/<id>/live` link — all resolve through `getActiveStreamForChurch`,
  scoped by `church_id`.
- Viewer opens `/live-player?id=<stream_id>` → `stream_start_session` →
  `stream_viewer_heartbeat` every 45s → `stream_end_session` on close.
- Playback ladder: `recording_hls_url` (ended) → `hls_url` → WHEP
  (`preview_url`) → `recording_hls_url` → R2 `archive_url`. On failure it
  escalates to WHEP **once** per cycle (`_whepAttempted`), which is what
  prevents the old unbounded HLS→WHEP→HLS loop.

### Ending

`endStream` → record minutes → `status='ended'` → best-effort archive →
disable the live input (archived *before* disabling, or the recording is lost)
→ `stream_ended` notification queued and dispatched with copy that mentions the
recording when one exists.

---

## 3. Why announcements key off "media is flowing"

`createLiveStream` inserts the row with `status='live'` the instant the input is
**created** — before any encoder has published a frame. Announcing on `status`
meant a leader could arm OBS, walk away, and the entire congregation would still
be told the service was live.

`broadcast_started_at` is the honest signal:

- **WHIP** — the WebRTC peer connected, so media is demonstrably flowing.
- **RTMPS** — Cloudflare reported the live input `connected`.

The congregation is told "service is live now" only after that. The home LIVE
pill flips at the same instant, so the push and the UI cannot disagree.

---

## 4. Notification pipeline (why an outbox)

`stream_notification_outbox` is unique on `(stream_id, kind)`. A trigger appends
one cheap row; a 30-second cron drains **all** pending events for **all**
churches, set-based:

- one `INSERT ... SELECT` for the in-app rows (never a per-user loop),
- device push chunked 500 recipients per call,
- cap via `platform_settings.stream_notify_member_cap` (default 2000),
- broadcaster excluded,
- re-dispatch is idempotent, so a cron tick can overlap safely.

A synchronous trigger fan-out would block the very write that starts the
broadcast and would time out on a large congregation. The outbox decouples
"the service started" from "tell 5000 people", which is also what makes many
simultaneous churches safe.

**Verified:** 12/12 assertions in
`supabase/tests/stream_notification_pipeline_test.sql` (runs the real triggers +
dispatcher inside a rolled-back transaction — writes nothing, sends nothing).
The first real dispatch created 13 `stream_started` notifications.

---

## 5. How many churches can stream at once?

### The short answer

**Cloudflare publishes no hard cap on concurrent live inputs.** There is no
"max N simultaneous streams" limit in the Stream documentation. The binding
constraints are **billing (minutes delivered)**, **storage (minutes stored)**,
and your own operational gates — not a concurrency ceiling.

So the honest answer is: **all of them, if you have the budget.** 1000 churches
streaming simultaneously is not blocked by Cloudflare.

### What actually limits each church

| Limit | Where | Value |
|---|---|---|
| Concurrent streams **per church** | partial unique index + `stop_other_streams` | **1** (by design — a church broadcasts one service) |
| Weekly minutes per church | `checkStreamGate` | `church_stream_config.max_minutes_per_week` (480) |
| Max viewers per church | model, **not yet enforced at start** | 1000 |
| Max duration | passed to Cloudflare `meta.max_duration` | 14,400s (4h) |
| Retention | `deleteRecordingAfterDays` | 90 days |
| Notify fan-out per event | `stream_notify_member_cap` | 2000 members |

**1000 churches × 1 concurrent stream each = 1000 concurrent inputs.** Each is
an independent Cloudflare live input with its own credentials, and our database
scales to it because every operation is keyed by `church_id` and bounded:

- one outbox row per event (not per recipient),
- the dispatcher processes 100 pending events per 30s tick,
- the viewer rollup is O(live streams) per minute, not O(viewers),
- the archive sweep is `LIMIT 5` rows per 10-minute run with backoff.

### The number that will actually bite you first: money, not concurrency

Cloudflare Stream bills **$1 per 1,000 minutes of video delivered** and
**$5 per 1,000 minutes stored**. A Sunday where all 1000 churches broadcast for
60 minutes to an average of 200 viewers:

```
1000 churches x 60 min x 200 viewers = 12,000,000 minutes delivered
                               = 12,000 x $1        = $12,000
storage: 1000 x 60 min = 60,000 min stored = 60 x $5 = $300
```

~**$12,300 per all-churches Sunday** (60 min × 200 viewers each). Two such
Sundays a month is ~$25k/month. A typical Sunday where 30 churches broadcast
instead is ~**$369**.

Practical guidance:

| Scenario | Concurrent inputs | Delivered minutes | Delivered | Stored | Total |
|---|---|---|---|---|---|
| 30 churches, 60 min, 200 viewers | 30 | 360,000 | $360 | $9 | **~$369** |
| 100 churches, 60 min, 200 viewers | 100 | 1,200,000 | $1,200 | $30 | **~$1,230** |
| 1000 churches, 60 min, 200 viewers | 1000 | 12,000,000 | $12,000 | $300 | **~$12,300** |

(Arithmetic verified: `delivered_min / 1000 * $1` + `stored_min / 1000 * $5`.)

**Recommendation:** keep 1 concurrent stream per church (already enforced), and
introduce a platform-level concurrent-input budget plus per-church weekly-minute
caps as the levers — both of which you control in `platform_settings`. The
`stream_notify_member_cap` and `max_minutes_per_week` keys already exist for
exactly this.

### Viewing 1000 concurrent HLS streams is the easy part

HLS output is CDN-served segments, so a congregation-sized audience costs
nothing extra in engineering — only in delivered minutes. This is the whole
reason RTMPS is the production path and WHIP is not: a WHEP stream needs a
live WebRTC session per viewer, which is simultaneously more expensive and
cannot be recorded.

---

## 6. Verification status — be honest about what is and isn't proven

| Verified | How |
|---|---|
| Notification pipeline end-to-end | 12/12 SQL assertions on the real code path, rolled back |
| Real notifications delivered | 13 `stream_started` rows created live |
| `weather-alerts` Edge Function | `?action=health` OK; `preview` dry run OK; live Open-Meteo forecast |
| Column allowlist | 0 SELECT grants on credential columns for `anon` + `authenticated` |
| Cron wiring | 5 stream crons active, incl. `stream-notify-dispatch` (30s), `stream-viewer-rollup` (1m) |
| `dart analyze lib` | 0 errors, 0 warnings |
| Test suite | 524 pass / 1 pre-existing harness failure |
| Cloudflare Stream API authorization | `GET .../cloudflare-stream?health=stream` → `status: ok`, `token_verify` 200, `stream/live_inputs` 200, `stream` 200 (2026-12-03) |

**Not yet proven — needs a real encoder, which this environment cannot drive:**

- That an OBS encoder publishing to a real live input flips
  `broadcast_started_at` and fires the congregation push. The code path is
  wired and the signal source is Cloudflare's `connected` field, but it has not
  been observed with a live RTMPS encoder in this session.
- End-to-end HLS playback in a browser/mobile player for a real broadcast.
- WHIP phone→WHEP viewer playback with a real congregation-size audience.

**The blocker that is not ours:** the logs in the previous session show HLS
`204` and WHEP `409` for the same input. That is Cloudflare reporting that **no
encoder was publishing** — the input was armed but nothing was connected. No
amount of app code can make media appear; an encoder (OBS, or a phone actually
running the studio's WHIP publish) must connect to the input first. That is the
single thing to verify with a real OBS session.

### Checking the Cloudflare credentials without a user session

```bash
curl "https://<ref>.supabase.co/functions/v1/cloudflare-stream?health=stream"
```

Returns `account_id_set`, `api_token_set`, and one probe each for
`/user/tokens/verify`, `/stream/live_inputs` and `/stream` — **booleans and HTTP
codes only**, never a token value and never raw API results (live-input results
contain stream keys). Use it before blaming the app for a "Streaming service
error (403)": a `403` here means the token lacks `Stream:Edit` **or** the account
has no active Stream subscription. Cloudflare does not distinguish the two.

---

## 7. Quick reference

| Concern | Where |
|---|---|
| Broadcast limits | `church_stream_config`, `checkStreamGate` (`unified_stream_service.dart`) |
| Notifications | `stream_notification_outbox`, `dispatch_stream_notifications()` |
| Ingest reality | `live_streams.ingest_mode`, `markIngestMode()` |
| "Media is flowing" | `live_streams.broadcast_started_at`, `markBroadcastStarted()` |
| Push channel | `coa_live_stream_v2` (push-notifications + client) |
| Share links | `lib/core/services/deep_links.dart` |
| Per-church link | `/church/:churchId/live`, `/live-streaming?tenant=` |
| Archive/replay | `auto_archive_stream_recordings()` cron, `sync_recorded_service` |
| Pipeline test | `supabase/tests/stream_notification_pipeline_test.sql` |

---

## 8. Plans, trial minutes & record-only (migration 20261260)

**The commercial model (owner decision, 2026-10-31):**

| Capability | Free (trial minutes left) | Free (trial exhausted) | Paid plan (`is_paid=true`) |
|---|---|---|---|
| Record a service locally (no live) | ✅ free, forever | ✅ free, forever | ✅ |
| Live stream (WHIP / RTMPS) | ✅ consumes trial minutes | ❌ blocked | ✅ |
| Upload the replay (R2) | ✅ | ❌ blocked (queued on phone) | ✅ |
| HD (720p) capture | ❌ (360p only) | ❌ | ✅ opt-in |

**Mechanics:**

- Every `church_stream_config` row gets `trial_minutes_total` (default from
  `platform_settings.streaming_trial_minutes`, currently **60** (cost control, 20261031 migration)) and
  `trial_minutes_used`. Minutes-based, NOT time-based — the grant is consumed
  by broadcasting, never by calendar days.
- Consumption is **server-side**: the `trg_live_streams_consume_minutes`
  trigger fires when a row transitions to `ended`/`archived`, computes minutes
  from `broadcast_started_at` (confirmed media only — armed rows that never
  broadcast are free), records weekly usage, and draws down the trial for
  unpaid churches. This replaces the client's self-reported minutes.
- Hard gates (the client checks are UX only):
  - `trg_live_streams_gate_creation` — rejects `live`/`scheduled` inserts with
    `trial_minutes_exhausted` when the grant is spent.
  - `trg_live_streams_gate_upload` — rejects first-time `archive_url` writes
    with `upload_requires_plan`.
  - Both allow service/cron writes (`auth.uid() IS NULL`) and platform staff.
- **Record-only sessions** (`ingest_mode='local'`) are born as `ended` rows,
  never go on air, consume nothing, and work even while the Cloudflare Stream
  subscription is lapsed. The replay uploads when the plan allows.
- The studio fetches entitlement via `get_streaming_entitlement(p_church_id)`
  (member-of-church or platform staff only). Client fetches fail OPEN; the
  triggers are the real gate.

**To flip a church to a paid plan after its subscription is confirmed:**

```sql
UPDATE church_stream_config SET is_paid = true WHERE church_id = '<church-uuid>';
```

**Storage cost control:** after a successful R2 archive the Edge function
DELETES the Cloudflare copy (`archiveRecording`), so RTMPS recordings stop
consuming the $5/1,000-minute storage bucket — the $5/month subscription
suffices for ~100 trial churches. Delivery (viewers × minutes) is the only
real trial cost: a 60-minute grant with a handful of viewers costs cents.

**To change the trial grant for FUTURE churches**: edit `platform_settings`
key `streaming_trial_minutes` (also editable in the admin Subscription
Pricing screen). Existing unused grants were backfilled to 60.

### §8a. Per-tenant allowances & COA governance (migration 20261288, 2026-12-09)

**Why:** the weekly paid cap (`max_minutes_per_week`) previously existed as a
display number only — nothing enforced it, so one tenant could burn the
platform's Cloudflare budget unbounded. And there was no way to grant a
church more minutes without flipping it to a full paid plan.

**The model (billion-dollar-app shape: plan allowance + metered headroom +
staff overrides, all server-enforced):**

| Lever | Who controls it | Enforcement |
|---|---|---|
| Trial grant (`trial_minutes_total`, default 60) | `platform_settings.streaming_trial_minutes` | `trg_live_streams_gate_creation` + consume trigger drawdown |
| COA bonus minutes (`bonus_minutes`) | **COA team only**, via `grant_streaming_minutes()` RPC (ledgered in `streaming_minute_grants`, staff-read policy) | Gate: `used < total + bonus`; drawdown clamps at `total + bonus` |
| Paid weekly cap (`max_minutes_per_week`) | COA team, via `set_streaming_plan()` RPC | **Enforced at stream start**: weekly usage ≥ cap → `weekly_minutes_exhausted` |
| Plan shape (`is_paid`, viewers, retention, quality) | COA team, via `set_streaming_plan()` RPC | Quality also gates the studio HD chip; retention drives archive cleanup |

**COA console:** Admin Hub → **Streaming Allowances** (`/streaming-admin`,
COA employees only; RPCs re-check `is_platform_staff()` server-side): search
a church → live allowance (trial used/effective, bonus, this-week used/cap,
can-stream verdict) → grant +60/+240/+1000 or a custom amount (negative =
revoke) with a ledgered reason, or set the full plan.

**Client truth:** `get_streaming_entitlement` now returns `bonus_minutes`,
`trial_total_effective`, `trial_remaining`, `weekly_remaining`, and a
server-computed `can_stream` (paid → weekly cap; unpaid → trial+bonus). The
Dart `StreamingEntitlement` mirrors it; client gates still fail open, the
triggers remain the hard stop.

**Honest limits:** (1) the weekly gate is evaluated at stream START — a
stream begun under the cap can overrun it, bounded by
`max_stream_duration_sec`; (2) viewer-delivered minutes cannot be hard-capped
for HLS (viewers just play the manifest) — the enforceable levers are the
start gate + grant sizes above; (3) RTMPS recordings are deleted from
Cloudflare after R2 archive, so storage stays ~$0 as before.

**Cost math (why this is safe):** ingress is free; delivery is $1/1,000
delivered minutes. Worst realistic trial abuse: 60 min × ~20 viewers =
1,200 delivered min ≈ $1.20 per church. Paid caps (default 480 min/week)
bound the tail; COA top-ups are explicit, ledgered decisions.

> **⚠️ STORAGE QUOTA EXHAUSTED (found 2026-12-09, owner action required):**
> Cloudflare Stream answers `10011 Storage capacity exceeded` on
> `create_upload_url` even with ZERO videos on the account — the prepaid
> storage-minutes balance itself is depleted (verified twice; the 6 orphaned
> September test uploads were pruned, balance still blocks). Recording IS
> enabled on live inputs (`recording.mode=automatic`), so recordings would
> flow the moment minutes exist. **R2-FIRST POLICY (owner directive
> 2026-12-09 — all files go to R2, never other storage):** sermon uploads
> land in R2 and play from R2; Cloudflare VOD transcoding is now an opt-in
> enhancement behind remote config `cf_vod_enabled` (default OFF — flip on
> only after purchasing storage minutes). Phone local-recording → R2 replay
> is unaffected and proven. To restore CF VOD/recordings: purchase storage
> minutes (dashboard → Stream), then set `cf_vod_enabled=true`.
> **Storage hygiene (built 2026-12-09):** Edge actions `storage_inventory`
> (staff) and `prune_storage` (staff/cron secret; `dry_run` supported) —
> deletes archived sermon CF copies older than 90d (playback falls back to
> the R2 master) and orphan videos older than 7d. Run monthly.

---

## 9. Tenant identity, provisioning and detection (20261270)

**Everything streaming is keyed by the TENANCY id** (`tenants.id`, the same
value as `profiles.tenant_id`). `live_streams`, `church_stream_config` and
`streaming_usage` reference `tenants(id)` — not `churches(id)`. If you add a
streaming table, do the same: for 27 of the seeded churches the two ids are
equal, which hides the bug until a church has distinct ids.

| Concern | How it works now |
|---|---|
| New church | `trg_provision_church_stream_config` (AFTER INSERT on `churches`) creates the config for `NEW.tenant_id`; the existing BEFORE INSERT trigger applies the trial grant. `is_paid=false`, paid-baseline functional limits. |
| Platform column guard | `guard_church_stream_config_platform_cols()` still blocks leaders from self-granting capacity, but lets the provisioning write through via the transaction-local `coa.stream_provisioning` flag. |
| "Is the service on air?" | `broadcast_started_at` (WHIP peer connected / Cloudflare reports the input connected). |
| Home LIVE pill | `church_live_status`, set TRUE by the trigger on `broadcast_started_at` and cleared when the last live stream ends. |
| Detection cron | `stream-broadcast-detect` every minute calls `cloudflare-stream` `detect_broadcast` with `private.get_cron_secret()`. The Edge Function's service allowlist must include the action, otherwise it answers 403 "Service key may only archive recordings". |
| Stale rows | `expire_stale_live_streams` applies the 4-minute heartbeat rule ONLY before `broadcast_started_at`. A confirmed broadcast is never ended because the leader's app is closed; the 6-hour ceiling still applies. |
| Replay URL | `LiveStreamService.replayUrlFor()`: R2 master → Cloudflare recording manifest → last-resort live manifest. A record-only service has no live input and is still replayable. |
| LIVE indicator writes | Leadership + owner tier only (`church_live_status_leadership_insert/update`): platform staff, owner-tier role or delegate, or a broadcast-capable leader of that tenancy. Members can read it, not write it. |
| Phone broadcasting | The studio holds a wake lock while live/recording (`wakelock_plus`) so Android does not suspend the capture when the screen sleeps. |

**Quick verification (safe, read-only):**

```sql
-- every church has a config under its tenancy id
SELECT count(*) FROM churches c
 WHERE NOT EXISTS (SELECT 1 FROM church_stream_config s WHERE s.church_id = c.tenant_id);
-- the detection cron is authenticated (must contain get_cron_secret)
SELECT command FROM cron.job WHERE jobname = 'stream-broadcast-detect';
```


---

## 10. Streaming access, id resolution & replay publishing (20261290, 2026-12-19)

**Why:** three production complaints - a recorded service never reached the Sermons tab, COA could not grant access once trial minutes were spent, and the plan console acted on the wrong id.

| Concern | How it works now |
|---|---|
| Canonical id | `private.resolve_stream_tenancy_id(p_id)`: `tenants.id` match first, then `churches.tenant_id` where `churches.id = p_id`, then a direct `tenant_id` match. Every streaming RPC and trigger resolves through it, so passing `churches.id` or the tenancy id both work. |
| Missing config | `private.ensure_stream_config(p_church_id)` resolves, then inserts a baseline row (`is_paid=false`, 480 min/week, 1000 viewers, 90 days, 10 GB, 4 h, 1080p) with `ON CONFLICT (church_id) DO NOTHING`, provisioning-flag scoped. Called by the creation gate, the entitlement and the COA RPCs. |
| COA grant / plan | `grant_streaming_minutes` and `set_streaming_plan` accept ANY church id, create the row when absent, return the resolved `church_id`, and keep the ledger (`streaming_minute_grants`). Only `is_platform_staff()` may call them. |
| Replay publishing | `private.gate_recording_upload()` honours `bonus_minutes` (`used >= total + bonus`) and EXEMPTS confirmed broadcasts (`minutes_consumed` or `broadcast_started_at` set): the stream that spent the last minute can always publish its replay. Record-only rows still need a plan once the grant is gone (docs table above). The trigger is now `BEFORE INSERT OR UPDATE OF archive_url`. |
| Entitlement | `get_streaming_entitlement(p_church_id)` returns the resolved `church_id` plus `can_upload` (separate from `can_stream`: a paid church at its weekly cap may still publish a replay). Callers may pass either id; members are still scoped to their own tenancy. |
| Forge guards | `trg_live_streams_consume_guard` reverts client-supplied `live_streams.minutes_consumed`; `guard_church_stream_config_platform_cols()` now also preserves `trial_minutes_total`, `trial_minutes_used` and `bonus_minutes` for non-staff writers (nested trigger writes pass via `pg_trigger_depth() > 1`). |

**Rule of thumb:** allowance columns are COA-owned. Tenants consume minutes by broadcasting; they never write the grant, the plan or the consumption flag.

