# Live Streaming — architecture, limits, and how many churches can stream at once

> Last updated: 2026-12-20. Applies to the Cloudflare Stream backend, which is
> the **only** streaming backend in the app (MediaMTX was removed 2026-09-14).
> The commercial model is **plan-based streaming allowances** (migration
> `20261295`, §11): a church's plan sets its live/quality allowance — there is
> no "buy minutes" flow for tenants.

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
| Weekly minutes per church | plan allowance resolved by `private.stream_entitlement_core` | Silver = trial minutes only (60 total); **Gold = 900 min/week**; **Platinum = 3,000 min/week** (remote-configurable in `platform_settings`) |
| Max viewers per church | entitlement (`max_viewers`) | Silver 100 · Gold 1,000 · Platinum 5,000 |
| Max duration | passed to Cloudflare `meta.max_duration` | 14,400s (4h) |
| Retention | entitlement (`retention_days`) | Silver 7d · Gold 90d · Platinum 180d |
| Max quality | entitlement (`max_quality`) | Silver 360p · Gold 720p · Platinum 1080p |
| Notify fan-out per event | `stream_notify_member_cap` | 2000 members |

Every church is one Cloudflare Stream live input on the **single platform
Cloudflare account**. Ingress/encoding is free; delivery is metered per 1,000
minutes watched and storage is prepaid. So the account's CF Stream usage grows
with **total tenant streaming** — more churches on Gold/Platinum means more
minutes streamed and more delivered minutes — and that bill is absorbed at the
**platform level**, never sold to tenants as a minute top-up. The per-tenant
plan allowance bounds each church's share; the archive-to-R2 step (§11) keeps
the prepaid **storage** dimension near zero.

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

## 8. Plans, trial minutes & record-only (migration 20261260; plan allowances 20261295 — see §11)

**The commercial model (owner decision; allowance is plan-driven since 20261295):**

| Capability | Silver (trial minutes left) | Silver (trial exhausted) | Gold | Platinum |
|---|---|---|---|---|
| Record a service locally (no live) | ✅ free | ✅ free | ✅ | ✅ |
| Live stream (WHIP / RTMPS) | ✅ consumes trial minutes | ❌ blocked | ✅ 900 min/week (default) | ✅ 3,000 min/week (default) |
| Upload the replay (R2) | ✅ | ❌ blocked (queued on phone) | ✅ | ✅ |
| HD (720p) capture | ❌ (360p only) | ❌ | ✅ 720p | ✅ 1080p |
| Max viewers / retention | 100 / 7d | 100 / 7d | 1,000 / 90d | 5,000 / 180d |

All numbers are seeded in `platform_settings` (`streaming_{silver,gold,platinum}_{minutes_per_week,max_viewers,retention_days,max_quality}`) and editable in the admin Subscription Pricing screen. A church simply upgrades its plan to stream more — **there is no tenant minute-purchase flow**. The plan-driven resolver and COA override are in §11.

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

**To flip a church to a paid plan after its subscription is confirmed**
(preferred: set the church's `churches.plan` to `gold`/`platinum` — the
entitlement follows the plan automatically while `plan_managed = true`; the
direct SQL below is the legacy pinned-override route, which sets
`plan_managed = false`):

```sql
UPDATE churches
   SET plan = 'gold',
       subscription_status = 'active',
       subscription_ends_at = now() + interval '1 year'
 WHERE tenant_id = '<tenancy-uuid>';
-- Or pin an explicit allowance (COA only; sets plan_managed = false):
SELECT set_streaming_plan('<church-uuid>', true, 900, 1000, 90, 720);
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
| Paid weekly cap (`max_minutes_per_week`) | Plan-driven (`plan_managed = true`, default — Gold 900 / Platinum 3,000), or COA override via `set_streaming_plan()` RPC (`plan_managed = false`) | **Enforced at stream start**: weekly usage ≥ cap → `weekly_minutes_exhausted` |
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
1,200 delivered min ≈ $1.20 per church. Paid caps (plan allowance: Gold
900 min/week, Platinum 3,000 min/week by default) bound the tail; COA top-ups
are explicit, ledgered decisions.

> **Storage quota (account-level, CF error 10011):** Cloudflare Stream can
> answer `10011 Storage capacity exceeded` on `create_upload_url`/live-input
> creation when the account's prepaid storage balance is depleted — an
> **account-level condition**, never a tenant plan problem. Since 2026-12-20
> the `cloudflare-stream` Edge Function maps it to a stable error:
> `{success:false, error:"storage_capacity", code:10011}` with HTTP 503, and
> the client explains "Cloudflare video storage is exhausted at platform
> level — use RECORD ONLY". **R2-FIRST POLICY (owner directive 2026-12-09 —
> all files go to R2, never other storage):** sermon uploads land in R2 and
> play from R2; Cloudflare VOD transcoding is an opt-in enhancement behind
> remote config `cf_vod_enabled` (default OFF). Phone local-recording → R2
> replay is unaffected and proven. Recordings archived from RTMPS are deleted
> from Cloudflare after the R2 archive, so storage stays near zero.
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

---

## 11. Plan-based streaming allowances & the multi-tenant Cloudflare Stream model (migration 20261295, 2026-12-20)

**Decision (owner):** a church's streaming allowance follows its **subscription plan** — not a per-church "buy minutes" pool. Tenants never purchase streaming minutes; upgrading the plan raises the allowance.

### Plan allowance (defaults in `platform_settings`, editable in Subscription Pricing)

| Plan | Live weekly minutes | Max viewers | Retention | Max quality | HD |
|---|---|---|---|---|---|
| `silver` | **0** — trial grant only (60 min total + COA bonus) | 100 | 7 days | 360p | ❌ |
| `gold` | **900** min/week | 1,000 | 90 days | 720p | ✅ |
| `platinum` | **3,000** min/week | 5,000 | 180 days | 1080p | ✅ |

Keys: `streaming_{silver,gold,platinum}_minutes_per_week`,
`..._max_viewers`, `..._retention_days`, `..._max_quality` (plus
`streaming_trial_minutes` for the trial grant).

### How the allowance is resolved

- `church_stream_config.plan_managed boolean NOT NULL DEFAULT true` is the
  source switch.
  - **`plan_managed = true` (default):** allowance comes from
    `private.stream_plan_allowance(tenancy)` reading `churches.plan`
    (`silver|gold|platinum`). A billed Gold/Platinum plan counts as active
    while `subscription_ends_at IS NULL` or `>= now() - interval '7 days'`;
    after that it lapses back to Silver trial rules.
  - **`plan_managed = false` (pinned override):** the explicit values saved by
    `set_streaming_plan(p_church_id, p_is_paid, p_weekly_minutes, p_max_viewers,
    p_retention_days, p_max_quality)` apply (`allowance_source = 'config'`).
    `set_streaming_plan` now always sets `plan_managed = false`.
- **Central resolver** `private.stream_entitlement_core(p_church_id)` is the
  single source of truth read by `get_streaming_entitlement`,
  `private.gate_stream_creation()`, `private.gate_recording_upload()` and
  `get_streaming_usage`. It returns: `plan`, `billed_plan`, `plan_active`,
  `plan_managed`, `allowance_source`, `is_paid`, `trial_total`,
  `bonus_minutes`, `trial_total_effective`, `trial_used`, `trial_remaining`,
  `can_stream`, `can_upload`, `can_hd`, `weekly_used`, `weekly_max`,
  `weekly_remaining`, `unlimited_weekly`, `max_viewers`, `retention_days`,
  `max_quality`.
  - `can_stream`: paid → `weekly_max = 0` (unlimited) or `weekly_used < weekly_max`; unpaid → `trial_used < trial_total + bonus`.
  - `can_upload`: paid OR `trial_used < trial_total + bonus` (broadcast-exempt rows always pass — see §10).
- **Trial top-ups** (`grant_streaming_minutes`, ledgered in
  `streaming_minute_grants`) still work for Silver trial churches as COA
  bonus minutes.
- **No change needed on upgrade**: flipping `churches.plan` to `gold`/`platinum`
  raises the allowance automatically at the next entitlement read.

### COA console (`/streaming-admin`, staff only)

- **Platform usage card** — `get_streaming_platform_usage(p_days)` (staff
  only): churches total / paid / trial, `plan_counts`, weekly capacity
  (sum of plan allowances) vs `weekly_used_minutes`, `window_used_minutes`,
  `window_streams`, `window_recordings` (archived to R2), estimated delivery
  cost in USD and ZMW (`cf_stream_delivery_usd_per_1000_min`,
  `cf_stream_usd_to_zmw`), top churches by minutes.
- **Per-church detail** now shows `planLabel`, allowance source (plan vs
  pinned override), `planActive` (lapsed billed plan → silver),
  viewers/retention/quality/HD pills, trial + bonus + this-week stats, server
  `can_stream` verdict.
- **Override controls**: "PIN CUSTOM ALLOWANCE" (`set_streaming_plan`, pins
  `plan_managed = false`); "FOLLOW CHURCH PLAN AGAIN" / "PIN OVERRIDE
  (CURRENTLY PLAN-MANAGED)" (`set_streaming_plan_managed(p_church_id,
  p_managed)`). Granting minutes is still allowed in either mode.

### Client (`lib/core/services/unified_stream_service.dart`)

- `checkStreamGate` treats server `can_stream` as authoritative; the legacy
  local `maxMinutesPerWeek` comparison only applies to pinned overrides
  (`!config.planManaged`). The stale client storage-byte gate was removed.
- `StreamingEntitlement` parses all plan fields (`plan`, `billedPlan`,
  `planActive`, `planManaged`, `allowanceSource`, `maxViewers`,
  `retentionDays`, `maxQuality`, `unlimitedWeekly`, server `canHd`,
  `canUpload`); `StreamingConfig` gained `planManaged`; `StreamingUsage`
  carries `serverCanStream`.
- `createLiveStream` maps server errors to friendly copy:
  `trial_minutes_exhausted`, `weekly_minutes_exhausted`,
  `upload_requires_plan`, `storage_capacity` (account-level CF 10011 — never
  blamed on the tenant plan), `403` (leadership only).

### Multi-tenant Cloudflare Stream usage & the R2 archive

- **One Cloudflare account serves every church.** Each church is an
  independent live input keyed by tenancy id. There is no per-tenant
  Cloudflare billing; the platform absorbs the single account bill.
- **Ingress/encoding is free.** Delivery is **$1 per 1,000 minutes watched**
  (post-paid). Storage is prepaid — the only dimension that can "run out" at
  account level (CF error `10011`, mapped by `cloudflare-stream` to
  `storage_capacity` / HTTP 503).
- **Total CF usage grows with total tenant streaming** (more Gold/Platinum
  churches → more delivered minutes → larger platform bill). The plan
  allowances (weekly minutes, viewer caps) are what bound each church's
  contribution to that shared bill.
- **R2 archive keeps Stream storage ~zero**: when a stream ends, the recording
  is archived to `choa-sermons-vault` on R2 and the Cloudflare copy is deleted
  (`archiveRecording`; playback falls back to the R2 master via
  `playable_recording_url`). WHIP phone broadcasts cannot be recorded by
  Cloudflare — the studio records locally and uploads to R2 instead
  (`ServiceRecordingUpload`). STREAM is therefore live delivery only; R2 is
  the permanent media store.
- **Never frame streaming as "buy storage minutes"**: tenants choose a plan;
  the platform-size economics are handled internally.

### Tenant-facing wording (hard rule)

A church (pastor, leader, member) is only ever told about **their own plan's
rationed streaming minutes** and what the plan includes (viewers, retention,
quality), plus the RECORD ONLY fallback. Never expose the provider, the shared
account, storage capacity or platform billing to a tenant:

| Situation | Tenant copy (client) | COA copy (staff console only) |
|---|---|---|
| Account-level Stream storage exhausted (CF 10011) | "Live streaming is unavailable right now. Check your plan's streaming minutes in Streaming, or use RECORD ONLY to capture the service — the replay still uploads." | "Cloudflare video storage is exhausted at platform level (not this church's plan). Use RECORD ONLY to capture services." |
| Platform video subscription inactive (403) | "Live streaming is temporarily unavailable. Use RECORD ONLY to capture the service — replays still upload." | Full provider detail |
| Plan weekly cap reached | "Weekly streaming limit reached for your plan. It resets next week — or use RECORD ONLY to capture this service." | Same + weekly used/max |

The `storage_capacity` code still comes back from the Edge Function (so COA can
diagnose it), but the tenant string in `unified_stream_service.dart` never
mentions Cloudflare, storage or the platform.

### Are these monthly subscriptions?

The Silver/Gold/Platinum numbers above are **the church's tenant subscription
plan**, not a user subscription and not a monthly streaming quota:
- Plan fees are configured in `platform_settings` (`gold_monthly_fee`,
  `platinum_monthly_fee`, `onboarding_fee`) and are collected by COA for the
  tenancy (§ AGENTS.md subscription flow); `subscription_renewal_days`
  (default 365) governs the renewal window, so a plan is typically billed for a
  year even though the fee keys are named "monthly".
- The streaming numbers (900 / 3,000 minutes) are **per-week allowances**
  that reset each Monday (`date_trunc('week', now())`), not a pool for the month.
- Members never pay a subscription; they only ever pay for quiz store kits and
  Church Coins.
- A paid plan counts as active while `subscription_ends_at` is NULL or within
  7 days past; after that the stream allowance falls back to Silver trial
  rules until COA renews it.
- **Tenant-facing view**: `/streaming-plan` (`StreamingPlanScreen`, crown icon on
  the Live Streaming hub) shows the church's real plan, weekly/trial usage,
  delivered minutes and every capability resolved server-side
  (`get_streaming_entitlement`), the tier catalog (`get_streaming_plan_catalog`),
  and a link to `/subscription` to manage the plan.

### Verification snapshot (2026-12-20)

- Migration applied live; 12 `streaming_*` settings present; resolver returns
  Silver trial entitlement for seeded churches; gold rollback test yielded
  weekly_max = 900, max_viewers = 1,000, retention = 90, max_quality = 720,
  can_hd = true.
- `flutter analyze lib` → 0 issues.
- Edge Function `cloudflare-stream` redeploy required for the `storage_capacity`
  mapping (`cfFailure` helper on `create_live_input` + `direct_upload`).

---

## 12. Plan capabilities & clips (migration 20261296 / 20261297, 2026-12-20)

**Principle (owner decision):** plans gate **production + capacity**, never
watching or chat. Viewing is **members of the broadcasting tenant** (or of the
tenant that owns a multi-tenant event).

### Capability matrix (defaults; all editable in `platform_settings`)

| Capability | Key | Silver | Gold | Platinum |
|---|---|---|---|---|
| Concurrent live streams | `streaming_<plan>_concurrent_streams` | 1 | 1 | 2 |
| Clips per month | `..._clips_per_month` | 0 | 10 | 100 |
| Co-hosts | `..._cohosts` | 0 | 0 | 3 |
| Chat moderation | `..._moderation_level` | basic | standard | full |
| Visibility ceiling | `..._visibility` | members | members_public | all |
| Ticketed streams | `..._ticketed` | false | true | true |
| Cross-post guidance | `..._crosspost` | false | true | true |

`private.stream_capabilities(tenancy)` resolves them from the **effective**
plan (the same lapse rule as the minutes allowance), and
`private.stream_entitlement_core` merges them into the one entitlement JSON
(`concurrent_streams`, `clips_per_month`, `cohosts_max`, `moderation_level`,
`visibility_max`, `can_ticketed`, `can_crosspost`). Nothing else may resolve a
plan directly.

### What is now ENFORCED (not just displayed)

| Limit | Enforcement |
|---|---|
| Concurrent streams | `private.enforce_stream_concurrency` trigger + per-church advisory lock (replaced the hard-coded one-live-stream unique index, which blocked multi-campus use) |
| Visibility | `private.validate_stream_visibility` on insert/update (`visibility_requires_plan`) |
| Quality | Capture is plan-ceilinged in the studio: **360p default**, Silver 360, Gold 720, Platinum 1080. OBS can still push more (Cloudflare cannot downscale on ingest) — this is a client gate, documented honestly |
| Max viewers | **Fair use only** — not technically enforceable for HLS. Shown as a number, plus real delivered minutes |
| Clips | `create_stream_clip()` checks the monthly quota before a row exists |
| Delivered minutes | `get_tenant_delivery_usage(church, days)` from `stream_view_sessions` (the real cost driver: viewers × minutes) |

### Clips

`stream_clips` (RLS: members read, creator/broadcast leader delete; writes are
RPC + service only). Flow:

1. `create_stream_clip(stream, start, end, title, caption)` → validates range
   (5–120 s), requires a real recording (`archive_url` / Cloudflare video /
   recording manifest), checks the monthly quota, inserts `pending`.
2. Edge `cloudflare-stream` action `create_clip` cuts it:
   source = the stream's Cloudflare video if it still exists, else the R2 master
   is re-ingested (`POST /stream/copy`), clipped (`POST /stream/clip`), and the
   temporary copy deleted. The clip uid is persisted **before** polling, so a
   timeout is recoverable.
3. Cron `stream-clip-process` (every 5 min) finishes `pending`/`processing`
   rows through the `process_clips` action.

UI: `/stream-clips/:streamId` (`StreamClipsScreen`) from the replay tile's
scissors button (leaders) — preview, range slider, quota chip, live clip list.

**Not yet built:** clips → Klips publishing, per-plan co-host requests,
ticketed-stream checkout, lower-thirds queue, lyric import, DVR, and the
signed-playback gate (the Edge `create_signed_url` action exists; a Cloudflare
signing key must be created in the dashboard and stored as
`CLOUDFLARE_STREAM_SIGNING_KEY` before playback can actually require it).

---

## 13. Clips without Stream storage (R2-first) + engagement & moderation

**Why:** Stream storage is a finite prepaid resource and R2 is the permanent
store. R2 is **storage only** - it cannot run ffmpeg - so a clip cut must happen
either on Cloudflare (needs storage) or on a device/server with a muxer.

### Clip sources, in the order the pipeline tries them

| # | Source | Needs | Where |
|---|---|---|---|
| 1 | **HLS segment archive in R2** | nothing (no transcode) | `assembleClipFromHls` |
| 2 | **Cloudflare clip API** | Stream storage (may be exhausted) | `runClipPipeline` CF branch |
| 3 | **On-device trim** (Android) | a phone | `VideoClipper.kt` + `DeviceClipService` |

### 1. HLS archive (`20261299`, Edge `archive_hls`)

`stream_hls_archive` + `stream_hls_segments` (service-only, RLS with **zero
client policies** = deny-all). The recording's **lowest-bandwidth** rendition's
playlist is planned once, then each segment is copied to R2 in bounded batches
(120 per call) by the cron **`stream-hls-archive`** (every 10 min,
`queue_hls_archives`). A clip is then `init + the segments covering the range`,
concatenated and PUT to `clips/<clip_id>.mp4` - fast, tiny, no transcode.

**Storage lifecycle changed deliberately:** `archiveRecording` no longer deletes
the Cloudflare copy immediately. It marks `hls_archive_status='pending'`, the
cron copies the segments, and **`archiveHls` deletes the Cloudflare copy when the
archive is ready** (or immediately when no manifest exists). Stream storage is
still released - a few hours later, in exchange for a permanent, clippable
archive.

### 2. On-device trim (`VideoClipper.kt`)

Android's own `MediaExtractor` + `MediaMuxer` copy encoded samples between two
timestamps into a new MP4: **no re-encode, no ffmpeg, no new dependency, no
server**. It starts at the keyframe before the requested start (a clip that
begins on a non-keyframe decodes to garbage) and rebases every timestamp on that
first sample so audio/video stay in sync. `DeviceClipService` downloads the R2
master to a temp file, trims, uploads only the highlight to R2
(`klips/stream-clip_<id>.mp4`) and the row is published via
`attach_stream_clip_media(clip_id, url)`. Other platforms report
`isSupported = false` and keep the server path.

### Engagement & moderation (`20261298`)

| Piece | Enforcement |
|---|---|
| `stream_reactions` (6 fixed emoji) | members-only insert via `send_stream_reaction`; 10 taps / 10 s flood guard; realtime-aggregated in the UI |
| `stream_chat_moderation` | mute/ban state per (stream, user); readable by the target, broadcast leaders and staff only |
| `stream_chat_blocklist` | leaders manage; words are **masked** (`private.regexp_escape`, case-insensitive) by the chat trigger, never silently dropped |
| `moderate_stream_chat` | delete (basic) · pin/slow (standard+) · mute (standard+) · ban (full) - plan tool level from `stream_capabilities` |
| Slow mode | `live_streams.chat_slow_seconds`, enforced by `private.enforce_chat_moderation` on every insert |
| UI | reaction bar in the viewer, long-press moderation sheet for leaders, removed messages rendered as "Message removed", pinned banner, composer locked with the reason when muted/banned |

### Verification status (honest)

- **Code/deploy verified:** Edge deployed, `0` analyzer issues, all tables,
  functions and crons present in the live DB.
- **Not media-verified:** no test recording and no Stream storage on this
  account, and no device here - so HLS assembly playback, the device trim and
  the clip upload were not exercised with real media. They fail loudly (clip row
  `failed` with the error) rather than silently.

---

## 14. Visibility, co-hosting and follow/reminders (`20261300`, `20261301`)

### Viewing rule

**Members of the broadcasting tenant** may watch (owner decision). `live_streams.visibility` is `members` (default) / `public` / `unlisted`, and the plan's `visibility_max` decides what a church may choose - enforced by the `private.validate_stream_visibility` trigger, changed only through `set_stream_visibility(stream_id, visibility)`.

`private.is_stream_member(church_id, user_id)` is the single membership predicate (it resolves tenancy vs church id), used by the clip RLS, the reaction RPC and the follow RPCs.

### Co-hosts (`stream_cohosts`)

**Reality check:** one Cloudflare live input has **one ingest**, so a co-host is **co-control** (start/stop, overlays, moderation, camera handoff), not a second video feed mixed in - Cloudflare offers no SFU/mixer. `add_stream_cohost` is plan-gated (`cohosts_max`: Silver 0, Gold 0, Platinum 3) and requires the target to be a member of the tenancy. `remove_stream_cohost` also lets a co-host remove themselves.

### Broadcast settings screen

`/stream-settings/:streamId` (`StreamSettingsScreen`, reached from the live tile's gear for leaders): visibility chips (limited by the plan), slow mode (Off/15/30/60 s, `standard+`), co-host roster with a member picker, and the blocked-word list.

### Follow + reminders

`stream_follows`, `stream_reminders`, `stream_reminder_sent`. `toggle_stream_follow` and `set_stream_reminder` are member-scoped; `dispatch_stream_reminders` (cron `stream-reminder-push`, every 5 min) pushes to the members who asked ~15 minutes before `scheduled_at` and writes a `stream_scheduled_soon` notification. It deliberately has its own cron instead of a third outbox kind: the outbox is unique per (stream, kind), has no title/body columns, and a reminder is per-user by nature.

---

## 15. Ticketed streams (`20261302`)

A stream can be sold through the **existing event ticketing engine** (`event_ticket_tiers` / `event_ticket_orders` / `event_tickets`) instead of a second checkout. The ticket purchase screen already pays through the platform gateway (`LipilaPaymentGateway` -> Lenco), so money movement is unchanged and still server-anchored on `coa_payments`.

| Piece | Rule |
|---|---|
| `live_streams.event_id` / `is_ticketed` | Set only via `set_stream_event(stream, event, ticketed)`; event must belong to the same tenancy; ticketing requires the plan's `can_ticketed` (Gold+). |
| `stream_watch_access(stream_id)` | One answer for every surface: staff/leader always · ticketed -> valid/used `event_tickets` row OR a member of the broadcasting church · otherwise members-only (or public/unlisted when the plan allows). |
| `stream_start_session` | Refuses with `watch_not_allowed:<reason>` when access is denied, so viewer counts and analytics cannot be inflated by non-watchers. |
| Viewer UI | The hub checks access before opening the player and shows "Ticket required" with **GET A TICKET** -> `/events/:id/tickets`. It fails open on a network error only; the session RPC still refuses. |

**Honest limit:** the HLS manifest URL is still playable if copied out. True playback gating needs signed playback (`create_signed_url` + `CLOUDFLARE_STREAM_SIGNING_KEY` + `requireSignedURLs`), which is the next step; today the gate is the session + UI, not the bytes.

---

## 16. Signed playback (`20261303`, Edge `sign_playback`)

The byte-level gate that makes "members only" and "ticket required" real instead of cosmetic.

| Piece | Detail |
|---|---|
| Access rule | `stream_watch_access_as(stream_id, user_id)` - the SAME rule the app uses (`stream_watch_access` is now a one-line delegate to it). It exists separately because the Edge function runs as service role, where `auth.uid()` is null. Service-role only (revoked from anon/authenticated). |
| Token | RS256 JWT `{sub: asset uid, kid, exp}` signed in the Edge with `CLOUDFLARE_STREAM_SIGNING_JWK` (Web Crypto, key never leaves the function), per Cloudflare's documented scheme. The uid path segment is replaced by the token. |
| Caller | `sign_playback` is **viewer-safe** (any signed-in member), but it re-checks access first and returns `403` with the reason when denied - it never signs for a disallowed user. |
| Degradation | If `stream_require_signed_playback` is not `true`, or the key id/JWK secrets are absent, it returns the raw URL with `signed:false, enforced:false` instead of pretending. |
| Client | The hub resolves the URL through `sign_playback` before opening the viewer, so the player receives an already-authorized URL. |

**Owner action to actually enforce it** (cannot be done from code):

1. Cloudflare dashboard -> Stream -> **Signed URLs** -> create a key (key id + JWK/PEM).
2. `supabase secrets set CLOUDFLARE_STREAM_SIGNING_KEY_ID=<kid> CLOUDFLARE_STREAM_SIGNING_JWK='<jwk json>'`
3. Enable `requireSignedURLs` on the assets (live inputs and videos).
4. `UPDATE platform_settings SET value='true' WHERE key='stream_require_signed_playback';`

Until all four are done, the app keeps working with the raw URLs and the gate stays at session + UI level.

---

## 17. Lower-thirds queue & lyric import (`20261304`)

What the congregation sees on the projector while the service runs.

| Piece | Detail |
|---|---|
| `stream_lower_thirds` | One queue per stream: `kind` (`text`/`lyric`), `title`/`subtitle`/`body`, `style` (`lower_third`/`full_screen`), `duration_seconds` (3–300), `sort_order`, `status` (`queued`/`live`/`done`). Members read (RLS via `private.is_stream_member`), broadcast leaders manage. In the realtime publication. |
| `enqueue_lower_third` | Leader-only, appends to the queue (auto sort order). |
| `enqueue_lyric_slides` | Bulk import: one slide per parsed block. |
| `set_lower_third_status` | Only ONE slide is `live` - promoting one demotes the previous to `done` in the same statement. |
| `clear_lower_thirds` | Removes everything except the live slide. |
| Display | `LowerThirdOverlay` reads the live slide in realtime and is rendered by the **projector / big screen** (the surface the congregation actually watches). |
| Lyric parsing | Client-side (`LowerThirdService.parseSlides`): blank line = new slide, blocks over 140 chars split on their own line breaks. |

**Management UI:** broadcast settings (`/stream-settings/:streamId`) → LOWER THIRDS & LYRICS: queue list with PUT ON AIR / TAKE OFF AIR per slide, add-text dialog, import-lyrics dialog, clear queue.

### Reporting a chat message (`20261306`)

Moderation without a member-facing report button is incomplete.

- `stream_chat_reports` (message, stream, reporter, reason, details, status, reviewed_by), unique per `(message, reporter)` so one member cannot spam a report, RLS: reporter inserts/reads their own; the broadcasting church's leaders and staff read and triage.
- `report_stream_chat_message(message, reason, details)` - members only, cannot report your own message, deduped.
- UI: long-press a chat message - **leaders** get the moderation sheet, **everyone else** gets a report sheet (reason chips + optional details). The broadcast settings screen lists open reports with DELETE MESSAGE (which also resolves the report as actioned) and DISMISS.
- Nothing is auto-deleted: a human decides.

### Saved services (`20261307`)

Members can keep a service: `stream_saves` (owner-only RLS, unique per user+stream) with `toggle_stream_save(stream_id)`, which first requires `stream_watch_access` to allow it - a bookmark can never become a way to peek at another church's private broadcast. The hub shows a bookmark on every replay and a SAVED section, so the archive is a library rather than a scroll.



---

## 18. Per-viewer retention curve & DVR (`20261305`)

### Retention

`stream_view_samples` records **one row per viewer per minute** (`at_seconds` = seconds since `broadcast_started_at`, unique index on `(session_id, minute)` so a 45 s heartbeat cannot inflate it). The sample is written by `stream_viewer_heartbeat` itself - a viewer cannot forge it, and it costs one cheap insert per minute per viewer.

`get_stream_retention(stream_id)` returns `[{minute, viewers, pct}]`, `pct` relative to the busiest minute, for leaders, staff and members of the church. The analytics screen shows it as a per-minute bar curve (tap the graph icon on any service card), so **drop-off** is visible - not just totals.

RLS on the samples is leaders/staff only; there is no client INSERT policy at all.

### DVR / seek

`Chewie` is built with `isLive` only when the player exposes no seekable window (`duration == 0`). When a live HLS playlist does expose its sliding window, the normal scrubber is enabled and a **Go live** option jumps back to the edge. Nothing is faked: with no window the UI is exactly the old live view.

**Not verifiable here:** no live media or encoder in this environment, so the DVR window behaviour is code-verified only.

---

## 19. OBS end-to-end checklist (the one thing not verifiable in this environment)

This machine has no encoder and its network breaks RTMPS TLS, so the OBS→HLS→replay hop has never been observed end to end. Run this on a normal machine/network; each step names what to check.

| # | Do | Prove it |
|---|---|---|
| 0 | `curl "https://<ref>.supabase.co/functions/v1/cloudflare-stream?health=stream"` | `status: ok`, `token_verify.http: 200`, `stream_live_inputs.http: 200` |
| 1 | In the app, open the studio as a leader and start an **OBS/RTMPS** stream | A `live_streams` row exists (`status='live'`, `cloudflare_stream_id` set) |
| 2 | OBS → Settings → Stream → Service **Custom**: server `rtmps://live.cloudflare.com:443/live/`, paste the stream key | OBS shows "Stream started" with no TLS error |
| 3 | OBS → Output: 1920×1080 (or 720p), CBR 6000 Kbps (3500 for 720p), keyframe interval 2 s, x264 (or hardware encoder) | Output tab reports no dropped-frame storm |
| 4 | Start streaming in OBS, wait ~20 s | `live_streams.broadcast_started_at` is stamped, `ingest_mode='rtmps'`, `church_live_status.is_live = true` - the studio heartbeat reads Cloudflare's `connected` |
| 5 | Watch from another account | HLS plays in the web viewer and on Android; the viewer count rises; chat works |
| 6 | Check the congregation got told | `stream_notification_outbox` row dispatched, `notifications` rows created, push received |
| 7 | Stop OBS, then end the stream in the app | `status='ended'`, `archive_status` → `ready`, `archive_url` set, `hls_archive_status` → `ready` after the cron |
| 8 | Open Sermons / the replay | The "Recorded Service" sermon exists and plays from the R2 master |
| 9 | On the ended service, create a clip (server) and, on Android, a device-trim clip | Each `stream_clips` row reaches `ready` with a playable `clip_url` |
| 10 | Check the allowance | `church_stream_config.trial_minutes_used` (or `streaming_usage` for a paid plan) grew by the broadcast length |

**Expected gotchas:** use port 443 with RTMPS (some networks block 1935); a `403` at step 0 is a Stream subscription/permission problem, not the app; HLS `204` / WHEP `409` mean "no encoder is publishing", not a bug.









