# Changelog

## Unreleased - 2026-12-23 (driver/rider onboarding & approval, bookshop verification, release +408/+409)

- **Rider/driver approval is one server-side decision** (`20261327_driver_rider_verification_admin_controls.sql`, applied live): `review_driver_application(application_id, approve, reason)` is staff-only and writes the application status, the `ride_registrations` row, the role and the applicant's notification **in one transaction**. Before, the screen did four independent client writes - a failure halfway left a role with no registration, or a driver nobody told.
- **`requested_role` added to `driver_applications`**: the approval screen looked for `app['role'] ?? app['requested_role']`, but NEITHER column existed, so it always granted `driver`. The role is now recorded on the application (motorbike/bicycle = `rider`) and honoured on approval.
- **Role is no longer overwritten blindly**: approving only switches `member`/`customer`/none (or an existing driver/rider). A pastor or a vendor who also drives keeps their role.
- **Rejections are real**: a reason is required, stored in `rejection_reason`, and the applicant is notified (in-app + push). Previously a rejected application was silently rejected with no reason and no message.
- **One open application per person** (partial unique index) + a friendly duplicate message and a banner on the onboarding screen when an application is already under review/approved. The payout number is validated before submitting.
- **Approval screen**: shows the payout number/network and the national ID (only the vehicle photo and licence were visible), status filter chips, and per-row busy state.
- **Bookshop verification for COA**: new `/bookshop-verification` console (Superadmin Hub -> Platform Tools) over the staff-only `set_bookshop_verified` RPC, with search and an unverified-only filter. `bookshops.is_verified` is what the seller badge and `verified_seller_ids()` read, but nothing in the app could set it before.
- **The live production-surface guard now actually runs**: it was the single skipped test (no credentials in CI). Ran against the real project with a throwaway user - social names, marketplace, events, news, radio and the quiz bank all resolved real data. Sign-in now retries on GoTrue rate limits (429) / transient 5xx instead of failing the suite, so a rate-limited run no longer looks like a product regression.
- **Release**: web deployed (byte-verified `main.dart.js` 12,156,054 B on `churchonapp.carpsosolutions.store`), APK **v1.0.0+408** (240,763,874 B) and AAB **v1.0.0+409** (136,590,978 B) published to R2 (`builds/latest/` + versioned + `latest.json`), superseded builds pruned, `app_release_config` set to 409 (min supported 345).
- `flutter analyze lib`: 0 issues. Full suite: 607 pass / 1 skipped / 0 fail.


## Unreleased - 2026-12-23 (per-entity payout numbers, seller vs writer badges, seller settlement)

**The rule**: the person who SELLS gets paid, the person who WRITES gets the writer badge - and they are not necessarily the same person.

**What was broken**
- A seller was paid to the shop's `contact` (often the church office) or the owner's personal number; an individual marketplace seller had no payout number at all.
- `settle_bookshop_sale` looked the shop up by `orders.tenant_id`, which is the **buyer's** church, and wrote **one** ledger row per order - so a multi-seller cart paid only one seller, and a sale across churches was attributed to the wrong one.
- `notify_writer_approved()` did `UPDATE profiles SET role='writer'`, so an approved writer **lost** `vendor`/`merchant`/`bookshop_owner` and their seller dashboard. The Dart `approveApplication` did the same.
- Every listing from a verified writer showed a **VERIFIED WRITER** badge, even a non-book item, and sellers had no badge of their own (there was no `verified_seller_ids()`).
- The seller dashboard showed **gross** `order_items.total_price` as revenue (ignoring the platform's cut and the delivery fee) and its "Recent Orders" read tables a seller cannot see.

**What is implemented** (`20261326_entity_payout_momo_and_seller_verification.sql`, applied live)
- `profiles.payout_momo_number/payout_network` (the seller) and `bookshops.payout_momo_number/payout_network` (the shop) - separate entities, separate numbers. Editable from Account Settings / the bookshop dashboard.
- `settle_bookshop_sale` now resolves the seller from `order_items.vendor_id` **per seller**, writes one ledger row + payout task each, prefers the poster's own MoMo (then the shop's, then their phone), and records `no_recipient` instead of a task that can never pay. **No church/COA fallback.**
- `verified_seller_ids()` mirrors `verified_writer_ids()`; the writer approval trigger no longer touches the role.
- Badges: WRITER only on a book listing by a verified writer, VERIFIED SELLER otherwise; the profile shows both independently of `profiles.role`.
- `profiles.is_verified`/`kyc_status` can no longer be written by the member themselves (`profiles_update_own` allowed self-verification).

**Verified live (rolled back)**: a 2-seller order (bookshop seller + individual seller) created 2 ledger rows - bookshop gross 100, commission 10, net 90 to its own MoMo; individual gross 80, commission 0, net 80 to their own MoMo; a second call is idempotent; a seller with no number gets `no_recipient` and no task.
**Not verified**: a real-money disbursement (needs a live payout).


## Unreleased - 2026-12-23 (bookshop sales cut implemented, marketplace seller payout repaired)

**The rule**: bookshops are free forever - no onboarding fee, no subscription, no plan caps. The platform earns only a **sales cut**.

**What was broken**
- The buyer's checkout enqueued `source: 'order'` payout tasks with a *suffixed* payment reference (`<paymentRef>-<vendorId>`). The settlement engine has **no `order` case**, so every seller payout ended `unknown_source`, and the suffixed reference could never match a `coa_payments` row. Net effect: **the bookshop was paid nothing and the platform kept everything**.
- The fallback "seller phone" was the COA treasury number, and no commission was applied anywhere.

**What is implemented** (`20261325_bookshop_sales_cut.sql`, applied live)
- `bookshop_sales` ledger (one row per order): `gross` = order total − delivery fee (the courier's), `commission` = gross × `platform_settings.bookshop_commission_percent` (10%), `net` = the bookshop's share. Readable by the shop and the COA team.
- `settle_bookshop_sale(order_id)` (server-authoritative - the client never states an amount): validates the order is paid, writes the ledger idempotently, and creates ONE payout task anchored to the **real** payment reference with the shop owner as recipient and the shop's/owner's phone normalised to `260…`.
- `private.sync_bookshop_sale_status` keeps the ledger in step with the payout task.
- `_shared/settlement.ts` gained the `order` case: it re-reads the ledger, requires the order to be paid and the payment confirmed, enforces the shop-owner check, and disburses at most the ledger's net. `lenco-settle` + `lenco-webhook` redeployed.
- Checkout now calls the RPC instead of enqueuing an unpayable task.

**Verified live (rolled back)**: an order of 100 with a 10 delivery fee → gross 90, commission 9, net 81, payout task 81 to `260970000000` with the real payment reference; a second call is `already_settled`; an unpaid order returns `order_not_paid`.
**Not verified**: the real-money disbursement itself (needs a live payout).

## Unreleased - 2026-12-23 (plan caps enforced, bookshop tenancy fixed)

- **Plan caps applied** (`20261313_plan_cap_enforcement.sql`, finally live): 6 functions + 3 triggers + 9 settings. Member/event/marketplace caps are now real (`plan_<cap>_reached`), and **bookshops are explicitly exempt** (`plan_cap` returns -1 for a non-church tenant) because they pay no onboarding fee and have no plan - otherwise a shop would inherit Silver's 5-listings-a-month cap.
- **Bookshop tenancy fixes** (`20261324_bookshop_tenant_fixes.sql`):
  - `set_active_tenant` wrote the bookshop tenant id into `profiles.church_id` (FK to `churches`) when the tenant had no church row → the switch FAILED, so an owner could not enter their own shop. It now stores NULL for a non-church tenancy.
  - `sync_profile_tenancy` only ever assigned `church_id`; a member moving to a bookshop kept their old church id. It is now cleared for a non-church tenancy.
  - `log_role_change_trigger` inserted `admin_audit_log.admin_id = auth.uid()`; under the service role (the `create-bookshop` Edge Function) that is NULL and the NOT NULL column aborted the whole role change - which is why a new bookshop owner silently kept their church role. The audit now records a SYSTEM actor and can never block the change.
- **Verified on the live DB (rolled back)**: a simulated bookshop owner can read the shop, update its settings, see its orders, call the sales-summary and customers RPCs, list a marketplace item, and switch into the shop (`role=bookshop_owner`, `church_id=null`).

## Unreleased - 2026-12-23 (ride-to-church preset, ticketing exercised end to end)

- **Ride to church**: a `To my church` chip on the ride request screen sets the destination to the tenant's registered pin (and reverse-geocodes it into the drop-off address), so a member no longer has to find their church on the map to book a ride to it. It says so plainly when the church has no coordinates.
- **Ticketing verified with real data** (`supabase/tests/event_ticketing_test.sql`, rolled back): 12 assertions covering inventory, reserve anchored on a confirmed `coa_payments` row, oversell rejection (`sold_out`), QR validation (checks in, second scan is idempotent), transfer (retires the original and issues a NEW valid ticket to the recipient), refund (ticket refunded + refund row), and the waitlist.
- **Verified**: `flutter analyze lib` clean, 26 transport tests pass.

## Unreleased - 2026-12-23 (map driver aids, tithe card, pastor messaging, dashboards, member IDs)

**Maps**
- Speed limit + overspeed warning: OSRM `maxspeed` annotations are mapped onto the route by cumulative distance; the navigation banner shows a speed-limit sign (red ring when over), the live speed, and a "slow down" strip.
- Alternate routes: `RouteService.fetchRoutes(alternatives: true)` and a chooser before guidance starts.
- Offline map manager (`OfflineMapsScreen`): saved areas, real cache size, and a real clear of the vector tile cache.

**Tithe card**
- `_resolveCountry` used `filter('id::text', …)` (not a PostgREST column), so it always fell back to Zambia.
- `getTitheCard` swallowed every error and returned null ("Tithe Card Not Ready" with no reason) - it now rethrows into the screen's retry state.
- `tithe_cards.tenant_id` is a uuid: a legacy slug tenant id made every query fail with a cast error; the profile's tenant is used instead, with a clear message when there is none.

**Pastor's Corner**
- The message list filtered on `church_id` only, hiding rows stored with just `tenant_id` (the existing row had `tenant_id = NULL`). It now matches either column.

**Dashboards**
- Event host dashboard: `event_registrations.user_id` references `auth.users`, not `profiles`, so the embedded `profiles(...)` select always failed and the attendee list was silently empty. Names are now resolved in a second query.
- Audited all 14 dashboard screens against the live schema: every table, RPC and column they call exists (only that one real bug).

**Member IDs**
- All profiles now have a `membership_id` (was 3 of 18): backfilled in `COA-<ISO>-MEM-######` format from each member's church country, and the id sequence is pushed past the highest id in use.

**Sermons**
- `sermons.user_id` added (the author-notification select referenced a column that did not exist); the Post Sermon and Media Manager inserts now write it.

**Testimonies**
- Each testimony card has a share action (the app-bar "+" only composes a new one).

**Verified**
- Pastor onboarding exercised on the live DB in a rolled-back transaction: `register_church` → tenant + church + approved `pastor` role assignment + profile role.
- `flutter analyze lib` clean; full suite 607 pass / 1 skipped / 0 failed.

## Unreleased - 2026-12-22 (PvP VS screen, invite sync, live score sync, result summary)

**Why the VS screen showed no opponent**: `_fetchPlayerDetail` looked the church up with `filter('id::text', 'eq', tenantId)` - not a real PostgREST column - so the lookup always failed, and any error in the profile fetch left the opponent card on "Loading..." with a blank avatar. The avatar also had no fallback beyond a generic silhouette (8 of 18 profiles have no `avatar_url`).

**Fixed**
- Profile lookup uses `.eq('id', tenantId)` (tenants.id is a uuid), falls back to the `get_public_profile_cards` RPC if the direct read is refused, and the VS card shows a real name instead of "Loading...".
- Avatars fall back to the player's INITIALS (everywhere: VS card, head-to-head results), never an empty circle.
- `_startVsReveal` retries the profile resolution once before the 4-second reveal, so a match accepted a moment earlier still resolves.
- `waitForMatch` polled the database in a tight loop with no delay for the whole 25-second timeout; it now polls once per second.
- Live score sync: `report_pvp_progress` persists each player's running score on every answer (only their own column, clamped), `get_pvp_live_score` reads it back, and the arena reconciles the opponent from that row every 5 s - a missed Realtime broadcast now heals instead of leaving a stale scoreboard (migration `20261322_pvp_live_sync.sql`, applied live).
- Result summary: the settled scores are retried (4 attempts) instead of one read after 500 ms, and fall back to the persisted live score, so the opponent is never blank.

**Verified**: live SQL probe - player 1 writes 40/4, player 2 reads it and writes 25/2, a non-player is refused (`not_a_player`), an outsider read is refused (`not_allowed`). `flutter analyze lib` clean; 187 quiz + core tests pass. Not verified on a device (no hardware in this session).

## Unreleased - 2026-12-22 (quiz spectating without video, COA ops monitoring, one realtime channel per user)

**The question**: how do we host quiz games and let people watch, without Cloudflare Stream?
**The answer**: a Bible quiz is text. Every answer is already persisted (`pvp_answers`: question index, player, correct, response time) and the score lives on `pvp_matches`, so watching needs a read model, not a video pipeline. Spectators poll it - no encoder, no delivered minutes, no per-viewer realtime connection.

**Server (migration `20261316_quiz_spectating_ops.sql`, applied live)**
- `get_quiz_match_live_state(match)`: scoreboard + answer trail + tournament context. Guarded - the players, their churches, COA staff, or anyone when the match belongs to a PUBLIC tournament; another church's private game returns `not_allowed`.
- `get_quiz_ops_overview(days)`: the COA operator picture - live tournaments/matches, stuck fixtures, legs in progress, spectators, matchmaking queue, average match length, inter-church count, most active churches, plus **integrity flags** (stuck matches, a player double-booked in two live matches, live tournament with no bracket, stale invites, stale queue) and the actionable `stuck_list`.
- `void_stuck_quiz_leg(leg)`: staff remediation - cancels the dead PvP match, voids the leg, settles the fixture from the legs that were really played.
- `private.quiz_stuck_matches()`: one definition of "stuck" (playing 30+ min, no answer in 10) shared by the count, the flag and the list.
- Ops indexes on `pvp_matches(status, created_at)`, `pvp_answers(match_id, created_at)` and `quiz_tournament_matches(status, started_at)`.

**Client**
- New `QuizSpectatorScreen` (`/quiz/spectate/:matchId`): live scoreboard, question progress, per-question answer trail with response times, winner banner, tournament link. Polls every 5 s.
- New `QuizOpsMonitorScreen` (`/quiz-monitor`, staff): KPI grid, integrity flags, stuck fixtures with a VOID action per dead leg, most active churches, 30 s auto-refresh.
- `WATCH` on every started bracket match (opens the running leg for team fixtures).
- **Realtime consolidation**: the hub used to open TWO channels per user (`pvp_invites_<uid>` + `pvp_outgoing_<uid>`); now one `pvp_user_<uid>` channel carries both bindings, and `PvPService.dispose()` unsubscribes everything (`ref.onDispose`).

**Spectator game (migrations `20261317_quiz_spectator_gamification.sql`, `20261318_quiz_spectator_chat.sql`, applied live)**
- **Per-match viewers**: `pvp_match_viewers` presence (45 s window) via `watch_quiz_match`.
- **Cheers**: six reactions (fire/pray/clap/wow/love/laugh) through `react_to_quiz_match` - 5 per 10 s flood guard, tallied in the live state.
- **Winner prediction**: `predict_quiz_match_winner` (spectators only - a player cannot predict their own match), settled automatically by a trigger on match completion: +10 XP for a hit, streak/best-streak tracking in `pvp_spectator_stats`, and a platform `get_quiz_spectator_leaderboard`.
- **No money for watching, by design**: rewards are XP and streaks, never Church Coins - a spectator reward would be farmable with multiple accounts and zero play.
- **Questions after they CLOSE**: a question is revealed only when both players have moved past it, both answered it, or the match is over - a spectator can never see the live question and relay it. If the tournament's set is hidden (`study_pack_open = false`), only participants and staff see it, so an early match cannot be used to read the set for a later round (verified: a member gets 0 questions + `questions_hidden: true`; the prompt appears once the pack opens).
- **Spectator chat**: `pvp_match_chat` with read-only-for-watchers RLS, sends through `send_quiz_match_chat` (200-char cap, 3 s slow mode, 200 messages/match), blocked words MASKED from `platform_settings.chat_blocked_words`, reports by any watcher, and hide-by-staff (the moderation policy can only ever hide, and records who did it).
- Spectator screen gained tabs (LIVE BOARD / CHAT), the cheer bar, the prediction card, the XP line and the leaderboard sheet.
- Live probe results: viewer counted, cheer accepted (invalid emoji refused), prediction settled `correct: true`, chat body `hello **** world`, slow mode enforced, staff hide worked, leaderboard returned the spectator.
- **Chat moderation queue (migration `20261319`)**: reports gain a resolution; `get_quiz_chat_reports` lists reported messages (staff only) and `resolve_quiz_chat_report(chat, hide)` dismisses or hides + resolves in one call. The ops monitor now has a CHAT REPORTS section with HIDE MESSAGE / DISMISS.
- **Team management from the hosting flow (migration `20261320`)**: `add_quiz_team_member` (host adds anyone, a player adds themselves; respects `team_size`, locks once a match is played, stamps the member's OWN church/country), `remove_quiz_team_member`, `delete_quiz_team`. The hosting screen has a TEAMS sheet per team tournament (create, add/remove players, delete) - previously teams could only be made from the bracket's standings tab and the host could not add members at all.
- **Realtime chat gate (migration `20261321`)**: `get_quiz_match_chat_mode(match)` decides server-side - realtime ONLY for the final playoff round while the room is under `platform_settings.spectator_realtime_cap` (200), polling everywhere else. The spectator screen subscribes only when told to and unsubscribes on dispose.
- Probed live: report -> queue 1 -> hide -> message hidden -> queue 0; team create/add/remove/delete (member attributed to his own church); chat mode `realtime` for a final and `poll` once over the cap.

**Monitoring audit (COA team)**
- Already existed: tournament CRUD/feature/cancel/duplicate/occurrences/awards (`quiz_tournament_admin_screen`), promo codes, `pvp_match_audit`, product analytics (`app_events`), stream analytics.
- Was missing: any LIVE view of quiz operations, stuck-fixture detection, spectator visibility, integrity checks, and a remediation action. All of that is now on `/quiz-monitor`.

**Scale notes (measured, live DB)**
- Generating brackets for 100 tournaments x 8 players: 167 ms.
- Counting spectators for one tournament with 20,000 viewers: 6 ms - but the count runs per viewer heartbeat, so cost grows with spectators squared; beyond a few thousand concurrent spectators per tournament a cached counter is the next step.
- Realtime connections now: one per user in the hub + one per active match (2 players), instead of two per user.

**Verification**
- Live probes: the ops overview returned real data (it immediately flagged 25 stale PvP invites); a player read their match state; an outsider from another church got `not_allowed`.
- `flutter analyze lib`: no issues; 58 bible-quiz Dart tests pass.

## Unreleased - 2026-12-22 (international tournament engine: Swiss / round robin / groups+playoffs, teams, countries, cross-church matches)

**Server (migration `20261314_international_quiz_tournaments.sql`, applied live)**
- `quiz_tournaments` gained `country_code`, `region`, `division`, `event_kind`, `team_size`, `swiss_rounds`, `group_count`, `advance_per_group`, `stage`, `current_round`; `quiz_tournament_participants` gained `country_code`, `region`, `group_label`, `team_id`, `organization_id`, `played/wins/losses/draws/points_for/points_against/buchholz`, `verified/verified_by/verified_at`; `quiz_tournament_matches` gained `stage`, `group_label`, `home/away_tenant_id`, `home/away_team_id`, `is_cross_tenant`, `table_no`, `judge_user_id`.
- New `quiz_tournament_teams` (team events), with tournament-readable / host-writable RLS.
- `generate_quiz_bracket` now dispatches on format: **knockout** builds the FULL tree up front (byes auto-advance into round 2), **round_robin** pairs every combination, **swiss** seeds round 1, **groups_playoffs** snake-seeds groups (spreading countries) and runs a group round robin.
- `generate_next_quiz_round` (Swiss pairing by record with Buchholz tie-break, no rematches when avoidable, bye to a player without one), `advance_quiz_group_stage` (top N per group seeded into a playoff tree).
- `private.apply_bracket_result` is the ONE result path: it projects scores onto participant/team records, recomputes Buchholz and advances the knockout tree by slot. `record_quiz_match_result` delegates to it and the old row-counting advancement is gone.
- `start_bracket_match` records BOTH churches and flags `cross_tenant` (the PvP row is owned by the host), so an inter-church match is never mislabelled.
- `set_quiz_tournament_config`, `create_quiz_team`, `join_quiz_team`, `get_quiz_tournament_standings`, `get_quiz_team_standings`, `get_quiz_player_record` (cross-organisation verified record), `verify_quiz_participant`.
- `join_quiz_tournament` stamps country/region/organisation on registration.

**Client**
- `QuizTournament` / `QuizTournamentMatch` models carry the international metadata; new `QuizStanding` / `QuizTeamStanding` models and standings/team/tournament providers.
- Creation sheet: knockout / round robin / Swiss / groups+playoffs, division (open/junior/teen/kids), individual or team event, Swiss rounds, groups and advance-per-group.
- Bracket screen: BRACKET / STANDINGS toggle, group- and stage-aware round headers, `INTER-CHURCH` badge, host actions (next Swiss round, advance to playoffs, regenerate), participant verification and team creation/joining.

**Verification**
- `supabase/tests/quiz_tournament_formats_test.sql`: 27 assertions on the live database inside a rolled-back transaction (knockout tree + byes, round robin uniqueness, Swiss no-rematch, groups -> playoffs, cross-tenant flagging, standings, verification, host config) - all green.
- `flutter analyze lib`: no issues; 58 bible-quiz Dart tests pass.

## Unreleased - 2026-12-22 (team vs team: legs, aggregation, rosters)

**Server (migration `20261315_quiz_team_matches.sql`, applied live)**
- Before this, a "team event" was a label: the fixture was one 1v1 between the two CAPTAINS, so a three-player team fielded one player.
- `quiz_tournament_match_legs`: one leg per paired member (`home_user_id` vs `away_user_id`), each backed by a normal PvP match, so the arena/realtime/disconnect handling is reused unchanged.
- `private.apply_leg_result` records a leg and, when the last leg is in, feeds the SUM into `private.apply_bracket_result` (team score = sum; the host can still override by hand).
- `private.sync_bracket_from_pvp` is now leg-aware, so arena results reach the legs automatically.
- `start_bracket_match` builds the legs for a team fixture (any roster member or the host may start), notifies each away player, and records both churches. Rosters of different sizes play `min(size)` legs; an empty roster refuses with `teams_need_players`.
- `create_quiz_team` now attributes a team to the CAPTAIN's church/country (a host creating a team for a visiting church used to stamp its own church).
- `join_quiz_team` applies the same audience rule as `join_quiz_tournament` (a team id cannot be a way into a private tournament).
- `get_quiz_team_rosters` for the team sheet.

**Client**
- `QuizTournamentMatchLeg` model + `quizLegsProvider` / `quizTeamRostersProvider`; team fixtures show team names, the running aggregate and `LEGS n/m`, and PLAY opens the signed-in member's own leg.
- Team sheet (roster + JOIN) from the standings tab; any member can create a team.

**Verification**
- The SQL test now has 39 assertions including a two-church team fixture (2 legs, cross-tenant on every leg, aggregate 17-13, winner advanced, team records updated, roster rows) - all green.
- `flutter analyze lib`: no issues; 61 quiz + router Dart tests pass.

**Team sizes**
- Team rosters default to **6** players (was 3) and are capped at **20** (was 8), so 4-, 6- or larger teams are normal. `team_size` is the maximum roster; a fixture plays `min(roster A, roster B)` legs, so an under-strength team still plays instead of forfeiting.
- The verification fixture is now **4 vs 4** (two churches, four legs, all cross-church, aggregate 32-21).

## Unreleased - 2026-12-22 (communities/groups, ministries and marketplace hardening; quiz leaderboard, invites and Kael review fixes)

**Server (migration `20261308_communities_ministries_marketplace_hardening.sql`, applied live)**
- `anon` lost every grant on the community/ministry/marketplace tables; `authenticated` lost TRUNCATE/REFERENCES/TRIGGER.
- Null-tenant seed rows deleted, tenancy backfilled on members/roster rows, `community_groups.member_count` recomputed.
- `community_group_members` / `ministry_members` stamp `tenant_id` + `church_id` in a BEFORE INSERT trigger.
- `sync_community_group_member_count` + `auto_join_community_group` rewritten; the client-callable `bump_group_member_count` is revoked (the trigger owns the count now).
- Tenant-scoped RLS for communities, groups, memberships, ministries and ministry schedules; marketplace staff-manage plus review policies (`marketplace_reviews`: authenticated read, owner insert/update).

**Communities & groups (client)**
- `joinGroup`/`leaveGroup` no longer call the revoked count RPC; a duplicate join (`23505`) counts as success and a leave that deleted nothing is reported instead of pretending to succeed.
- Create/update/delete verify the affected row (`select('id')`) so a silent RLS denial is surfaced instead of a fake success; communities/groups are written with the caller's tenancy (and `church_id` when the profile has it).
- `createGroup`/`updateGroup` accept `isPublic` (the group form gained an "Open to my church" switch; create used to hardcode `true`), and the community lookup is no longer swallowed by `catch (_) {}`.
- `communitiesStreamProvider`/`communityGroupsProvider` watch the profile's tenant (switching church re-fetches) instead of reading it once.
- `canManageCommunity` no longer treats a null-tenant row as "mine" for any leader.
- Forms validate empty/oversized names and show friendly messages; raw `Could not save: $e` removed.
- Communities header shows the real church member count (the DM list is capped at 30), role labels are humanised for every role, and delete failures are friendly.

**Group details**
- Member list limit 50 -> 500, profile lookup no longer swallows errors (real error state + RETRY), member subtitle shows the member's role instead of a constant "Active in chat", and join/leave now report failure instead of failing silently.

**Ministries**
- One definition of the shared providers (`ministry_providers.dart`) instead of two divergent copies; the admin copy had `.order()` on a realtime stream (refresh loop).
- `treasurer` can manage ministries (matches the RLS role list).
- Per-card N+1 `FutureBuilder`s replaced with providers; details sheet shows the MEMBERSHIP role (it was showing `profiles.role`) and the member count matches the resolved list.
- Join/leave: try/catch with friendly feedback, verified delete, duplicate join tolerated, and membership state is a reactive provider (it was loaded once in `initState` and went stale).
- Ministry management gained delete, name validation, a pre-filled leader name on edit, leader-query error handling, and disposed controllers.

**Ministry schedule**
- A failed month query is rethrown (it returned `[]`, so the error/retry state was unreachable); the family key is a value-equal record instead of a `|`-split string that could throw on `int.parse`.
- Calendar cells of adjacent months keep their width (they were `SizedBox(0, 0)`, shifting every date onto the wrong weekday).
- `update`/`delete` report whether a row changed; `end_time`/`notes` can be cleared; the form gained end time, notes and recurrence; delete and save are guarded with friendly errors; controllers are disposed.

**Marketplace**
- `MarketProduct.fromMap` no longer blind-casts (`category`, `image`, `description`, `vendorName`, `vendorId`, `condition`, `marketType`, `is_curated`, `stock`) - one int where a String was expected crashed the whole list.
- `postProduct` verifies the insert (`select('id')`, throws when nothing was written) and the member push fan-out is contained and batched instead of 200 floating requests inside a `.then`.
- `_loadMore` can no longer leave the footer spinner stuck when a newer request supersedes it; the List Item FAB asks signed-out visitors to sign in.
- Listing form: raw `Error: $e` / red-green snackbars replaced with `showAppSnackBar`; dead `_imageFile`/`_uploadImage`/`Image.file` preview and the `universal_io` import removed; `updateProduct`'s false result is no longer ignored.
- Product details: friendly delete/review errors, sign-in feedback when reviewing signed out, `rating` parsed as a num, `created_at` parsed with `tryParse`, and the reviews section is a refreshable provider with a real error branch.

**Bible quiz**
- Leaderboard: `quizLeaderboardProvider`/`myQuizRankProvider` swallowed every error into `[]`/"N/A", so a broken leaderboard looked exactly like an empty one. Errors now surface with a RETRY, and the rank lookup normalises the user id.
- Invites: `createInvite` sent a DUPLICATE push with flat `type`/`referenceId` fields the router ignores (the hub already sends an enriched `data` payload); the inviter is now told when their challenge is declined or expires.
- Friend picker: a failed member query shows an error with RETRY instead of "No members found".
- Results: option indices are accessed safely (an out-of-range `correctAnswer` threw and killed the review card, taking the Kael explain button with it), and the dead "See all N questions" button now opens a full review sheet.

**AI health monitoring (Kael)**
- `_shared/ai.ts` gained `probeProvider()`: a minimal real-inference probe for ONE provider (no fallback), so a dead fallback is visible even while the primary is healthy.
- New Edge Function `ai-health-check`: `?health=ai` (config snapshot, no inference), `?probe=1` (staff JWT, "Run probe now" in the COA console) and `POST {action:"probe"}` (pg_cron only, `x-cron-secret`).
- New `ai_health_checks` table + staff-only `get_ai_health_latest()` / `get_ai_health_history(days)`; pg_cron `ai-health-probe` runs every 5 minutes. Staff get an in-app notification + push on the first failure and every 6th consecutive failure (the DropOff uptime-monitor cadence). Workers AI is probed every run; the HuggingFace fallback every 12th run (hourly) or immediately when Workers AI fails, to avoid burning free-tier inference.
- COA console: `/ai-health` (`AiHealthScreen`, Superadmin Hub → Platform Tools) shows the latest state per provider, the last on-demand probe result and a 24h/7d/30d status strip.
- Verified live: the cron has recorded `workers-ai:ok` every 5 minutes (181–511 ms), and the anonymous probe endpoint correctly returns 401.

**Member tenancy sync (migration `20261309`, applied live)**
- `profiles.tenant_id` (text → tenants) and `profiles.church_id` (uuid → churches) had drifted in production (3 mismatched rows). A BEFORE INSERT/UPDATE trigger `trg_sync_profile_tenancy` now keeps them consistent (tenant_id is authoritative, church_id derived from it; tenant_id derived when only church_id is set), with a backfill. Verified: 0 mismatches, 0 tenant-without-church.
- Member Directory is now REALTIME: it watches `membersRowsStreamProvider` (a `profiles` stream for the selected tenant) instead of a one-shot query on `initState`, has a real error state with retry, search matches email too, and the role filter chips are derived from the roles actually present.

**Payments: Lenco is the canonical entrypoint**
- New `lenco-settle` (identical engine to `lipila-settle`, which stays deployed for older app builds) and the `lps-settle` cron now calls it. `_shared/settlement.ts` already routes disbursements to Lenco whenever it is configured. All client collection/payout calls were already `lenco-collect`/`lenco-payout`; the remaining Lipila names are legacy-only.

**Klips UI/UX**
- Stable feed order (a score tie used to reshuffle on every page because `List.sort` is not stable), safe `klip_id` parsing, and the action rail is `mainAxisSize.min` with tighter gaps (it overflowed on short screens).
- Audio-only / not-ready video sources no longer lay a zero-size child inside `FittedBox` (layout assertion) — they render the audio stage.
- Share is awaited and guarded; save and comment failures now tell the user instead of failing silently.

**Church registration flow (migration `20261310`, applied live)**
- `register_church(p_name, p_address, p_country, p_lat, p_lng, p_phone, p_role)` is ONE SECURITY DEFINER transaction: tenant + church row (slug, trial), the creator's role (**pastor by default**, bishop when chosen), the **APPROVED `role_assignments` row** that keeps it, and an organisation for a bishop (reused or created and linked).
- Root cause it fixes: the creator's `role_assignments` insert was RLS-gated on already being pastor/bishop, so it silently failed; profile role derivation then demoted the founder to `member`. Verified live inside rolled-back transactions for both the pastor and bishop paths.
- Duplicate names are checked case-insensitively inside the same transaction (`church_name_taken`), instead of a racy client pre-check.
- The sign-in round trip now returns to the form: `/login` (and `/two-factor-verify`) honour `?redirect=` via the new `authRedirectTarget()` helper instead of a hardcoded `/`.
- The registration draft is PERSISTED (SharedPreferences) as well as in memory, so a Google OAuth page reload on web no longer wipes the form.
- A user with no church no longer inherits this device's previously selected church: the local selection is only written into a profile when it was an explicit choice in this session, otherwise it is cleared and they pick their church.

**Per-church role scoping (migration `20261311`, applied live)**
- `set_active_tenant(tenant)` is now the single tenant switch: it re-derives the role from the APPROVED `role_assignments` row for that church (`member` when there is none) and keeps platform staff roles global. `TenantNotifier.setTenant` calls it (legacy non-UUID tenant ids keep the old direct write).
- `check_role_change_permission()` additionally allows a user to adopt exactly their approved assignment's role for the new tenant, or drop to `member` - it cannot escalate.
- Verified live inside rolled-back transactions: the same user is `pastor` at the church where they hold an approved assignment and `member` at any other church.

**Trial + onboarding fee prompt**
- The K500 onboarding prompt now appears DURING the trial as an upgrade card (amber, with days left, pay-early CTA) instead of only after expiry, and it still blocks Home once the trial has ended (owner tier only; bookshops and members never see it).
- How it is paid: in-app mobile money (Lenco) from the card - full amount or 2 installments (50% now) - tagged `onboarding_fee` on the server-created `coa_payments` row. `sync_church_onboarding_fee()` sums the tagged payments, keeps `onboarding_balance_due` up to date and flips `churches.onboarding_fee_paid` automatically once the total covers the (K500-floored) fee; COA can still approve manually.
- The monthly plan is chosen AFTER onboarding (`Choose Your Plan` → Silver free / Gold / Platinum), so the one-time setup fee and the recurring plan stay separate.

**Onboarding fee = one month of GOLD (not Platinum), prompt not mandate (migration `20261312`, applied live)**
- The fee now unlocks **Gold for 30 days** (`onboarding_gold_granted_at`, granted exactly once) instead of the old COA-approval path that set `plan='platinum'` + a Platinum promotion + 1080p streaming. Platinum's 3,000 min/week at 1080p can generate a Cloudflare Stream delivery bill far larger than the one-time K500; the top tier is now only ever granted by a paid plan.
- `expire_church_trials()` also downgrades a lapsed paid plan back to **Silver** after the 7-day grace, and `Tenant.effectivePlan` mirrors that on the client (an expired Gold church no longer keeps Gold limits forever).
- The Home prompt is no longer a block: it renders during the trial AND after it for the owner tier (members, non-owner leaders and bookshops never see it). Copy says "not mandatory" and explains that without it the church stays on free Silver with the trial streaming minutes.

**Branding**
- Public app pages show only "Powered by Carpso Solutions"; the full author/company/location stamp lives in `NOTICE`, the README header, `web/index.html` and `AppConstants`.
- 26 mojibake sequences (`â€”`, `ΓÇö`, `â€¢`, `â€¦`, `â†’`, `â€™`, `Â·`) across 9 files were repaired to their real characters (the deliberate mojibake DETECTION in `bible_service.dart` was left untouched).

**Lists that no longer blank on reload; registration review state; honest plan promises**
- Events: the realtime stream is self-healing (a dropped socket used to end it permanently, so the list stopped updating and appeared to lose events after returning from a details page) - it now emits a fetched snapshot and re-subscribes up to 3 times.
- Marketplace picks and the marketplace grid keep their current items while refreshing (a failed refresh no longer replaces the grid with the error view; it warns and keeps the last items).
- Home: during the trial the onboarding prompt is a card; after the trial it is mandatory and takes over the page again (owner tier only).
- Church registration form: a terms note states that registering makes you the pastor/bishop of record, that the church is created active and IN REVIEW (listed right away) and that verification documents are requested later - a non-genuine church is removed.
- Plan cards now advertise only what is enforced (live streaming minutes, video quality, fair-use viewers, replay retention, support). Member/event/storage/Kael-query caps are not enforced anywhere, so they are no longer promised.

**Verification**
- `flutter analyze lib`: 0 issues.
- No APK/AAB built.
- `ai-health-probe` cron observed writing `workers-ai:ok` rows every 5 minutes; `?health=ai` returns the provider snapshot and an anonymous `?probe=1` returns 401 as designed.
- `register_church` exercised live for both roles inside rolled-back transactions (approved pastor assignment; bishop organisation created + linked), with the DB verified unchanged afterwards.
- No APK/AAB built; web not redeployed (no release requested).

## Unreleased - 2026-12-21 (streaming plans & capabilities, clips, engagement, moderation, product analytics, session resilience)

**Streaming: plans now gate capabilities, not just minutes (migrations `20261295`-`20261307`)**
- `private.stream_capabilities()` resolves per-plan concurrency (1/1/2), clips per month (0/10/100), co-hosts (0/0/3), chat moderation level (basic/standard/full), visibility ceiling, ticketed streams and cross-post guidance; `private.stream_entitlement_core` merges them into the one entitlement JSON, so no client ever resolves a plan itself.
- Enforced, not displayed: concurrency via `private.enforce_stream_concurrency` (per-church advisory lock, replacing the hard-coded one-live-stream unique index), visibility via a trigger, capture quality (360p default, Silver 360 / Gold 720 / Platinum 1080) and clip quota in the RPC.
- Delivered-minute accounting (`get_tenant_delivery_usage`): viewers x minutes from `stream_view_sessions` - the real Cloudflare cost driver - now shown per church in the COA console.
- `/streaming-plan`: tenant-facing plan, usage, capability grid and tier catalog, all server-resolved.

**Clips (R2-first)**
- `stream_clips` + `create_stream_clip` (range, real recording and monthly quota checked before a row exists) and `attach_stream_clip_media`.
- Cutting: HLS segments archived to R2 and reassembled (`archive_hls`, cron `stream-hls-archive`) - no transcode, no Stream storage - or Cloudflare's clip API when the video still exists; the Cloudflare copy is now released only after the segment archive is ready.
- Android on-device trim (`VideoClipper.kt`, MediaExtractor + MediaMuxer, no new dependency), `/stream-clips/:streamId` editor.

**Engagement, moderation and safety**
- Reactions (`stream_reactions`, members only, flood-guarded), chat moderation (delete/pin/mute/ban/slow mode/blocked words masked), member reports with a leader triage queue, pinned messages and a "message removed" state.
- Follow + pre-service reminders (`stream_follows`, `stream_reminders`, cron `stream-reminder-push`).
- Co-hosts, broadcast settings screen (`/stream-settings/:streamId`), lower-thirds queue with lyric import shown on the projector, per-viewer retention curve, DVR seek when the player exposes the live window, saved services library.
- Ticketed streams reuse the existing event ticketing + platform payment gateway; `stream_watch_access` is the single access rule (also used by the Edge function), and the viewer session refuses non-watchers.
- Signed playback (`sign_playback`, RS256 JWT) ready for when a Cloudflare signing key is configured.

**Product analytics (COA)**
- `app_events` extended (session, screen, platform, version, duration) with 400-day retention; a batched `AnalyticsService` and a GoRouter observer record every screen open/close automatically.
- Staff RPCs `get_product_analytics` (DAU/WAU/MAU, top screens/events, platforms) and `get_user_retention_cohorts`, surfaced in `/product-analytics`.

**Auth & 2FA fixes**
- Session loss no longer signs the user out on a rate-limited/failed refresh: recovery is forced (not throttled), retried, can restore the last good session, and only signs out when the token is definitively rejected. The web restore poll can no longer clobber a restored session.
- Router no longer guesses while onboarding state loads (removes a Home <-> Welcome blink), and the welcome overlay shows at most once per run.
- 2FA setup: the QR now encodes a real `otpauth://` URI (GoTrue's `totp.qrCode` is an SVG data URI), the setup key is visible/copyable and the code field is readable on light themes; `/factors` calls require a real session.

**Release**
- Web deployed (`2f0846a7.churchonapp.pages.dev`); APK `+404` and AAB `+405` published to R2 with `latest` pointers and `latest.json`; `app_release_config` published (latest 405, min supported 345).

## Unreleased - 2026-12-19 (streaming access + recorded sermons, plan upgrade ids, tenant-type switching, Google sign-in/MFA)

**Streaming access & recorded sermons (migration `20261290`, applied live)**
- `private.resolve_stream_tenancy_id()` + `private.ensure_stream_config()`: every streaming RPC/trigger now resolves `churches.id` <-> `tenants.id` and provisions a baseline `church_stream_config` when a church has none.
- `grant_streaming_minutes` / `set_streaming_plan`: COA can grant minutes or set a plan for ANY church, even after its trial grant is exhausted, and even when no config row existed. The admin console resolves the tenancy id, searches people (name/email/phone) as well as churches, and no longer hides the grant/plan controls when the row is missing.
- Replay upload gate: honours COA bonus minutes and exempts confirmed broadcasts, so the stream that consumed the LAST trial minute can still publish its recording. The Sermons tab now reloads itself when a recording is archived, when its tab is reopened and on app resume, so a new replay appears without a manual refresh.
- Hardening: tenant clients can no longer forge `live_streams.minutes_consumed` or `church_stream_config.bonus_minutes` / `trial_minutes_used` / `trial_minutes_total`; allowance changes stay COA-only.

**Tenant plan upgrades**
- `TenantService.getTenantById` never selected `churches.plan`, so every church tenant loaded as Silver even after an upgrade; it also looked the church up by `id` only (5 churches have `churches.id != tenant_id`). Both fixed.
- Paywall plan changes (Silver/Gold/Platinum, onboarding fee) wrote `WHERE id = <tenancy id>` and could update ZERO rows; they now match `tenant_id` or `id`, and the selected tenant is reloaded immediately so limits/badges update without a restart.
- Feature toggles (admin + superadmin) wrote church settings by tenancy id - same fix.

**Tenant-type switching (church <-> bookshop)**
- Selecting a tenant of a different entity type now lands on that type's surface (`/bookshop` or `/`) instead of popping back into the previous type's screens; same-type switches still pop seamlessly.

**Google sign-in & MFA**
- The universal MFA gate sent EVERY signed-in user to `/two-factor-setup` (including Google members with no TOTP), which is the "stuck routing to and from" after picking an account. The gate now only applies to protected leadership/staff roles (`kMfaProtectedRoles`, shared with `signIn`).
- Mobile OAuth callback no longer force-navigates to `/` before the SDK exchanges the code (the bounce); the SDK + auth listener own it.
- `signInWithGoogle` no longer clears its loading state mid-redirect (web) and no longer leaves a dead spinner after a dismissed picker; errors reset cleanly.

**Release**
- Web deployed to Cloudflare Pages (`main.dart.js` 11,757,602 bytes, byte-identical on production).

## Unreleased - 2026-12-11 (nav flicker root-caused, 9 failing tests fixed, release +398/+399)

**Router — "tap a tab and it bounces back to Home" (root cause, Android + web)**
- `app_router.dart`: the `redirect` closure in `routerProvider` called `ref.watch(mfaEnrolledProvider)`, which made MFA a **dependency of the router**. Every auth emission (token refresh, session recovery, `listFactors()` completion) rebuilt `routerProvider`, `MaterialApp.router` received a brand-new `GoRouter`, and `StatefulShellRoute.indexedStack` remounted at its `initialLocation` — branch 0 (Home). Now `ref.read(...)`; re-evaluation happens through the existing `_RouterRefresh` (`ref.listen` → `notifyListeners()` → `GoRouter.refresh()`), which re-runs the redirect **without** recreating the router. A widget test reproduced it: one auth emission while on `/sermons` built router #3 and rendered Home again.
- `_RouterRefresh` now listens to **selected slices** (auth loading + user id, profile id/role/tenant/loading, tenant id/type) instead of whole providers, so period refreshes no longer trigger router notifications.
- Guard: `test/core/routes/router_identity_test.dart` (source contract + behaviour test that the shell keeps its branch across provider emissions).

**Robustness**
- `env.dart`: every getter now reads through a private `_get()` that catches `NotInitializedError`. `dotenv.env` throws before `dotenv.load()` runs, so anything touching `Env` early (an error screen, a recovered route, a test) used to crash the widget that touched it — `AppImage.initState` → `R2Service.resolveReadUrl` → `Env.r2PublicDomain` was tearing down entire screens. Getters degrade to their documented fallbacks instead.

**Klips posting gate (real client gap, not a stale test)**
- `profile_provider.dart`: `canPostKlips` denied six roles the `klips` INSERT policy allows (`super_admin`, `employee`, `general_treasurer`, `treasurer`, `worship_leader`, `praise_team_leader`), hiding the composer from legitimate leaders. The gate now mirrors the 16-role RLS list from `20261208_klips_is_audio_and_post_policy.sql`.

**Tests — 582 pass / 9 fail → 591 pass / 1 skipped / 0 fail**
- `home_screen_test` (×2) + `radio_screen_test` (×2): fixed by the `Env` guard above.
- `marketplace_screen_test`: `SharedPreferences.setMockInitialValues({})` so the cart restore cannot raise an unhandled `MissingPluginException` under the parallel run (it was failing with an unrelated stack-demangle assertion).
- `jobs_portal_screen_test`: asserts the real inline search field (`Search jobs, companies, location...`) instead of the removed app-bar snackbar stub.
- `ride_request_screen_test`: uses the documented dummy-`Supabase.initialize` pattern (`TestWidgetsFlutterBinding` → `SharedPreferences` mock → `dotenv.testLoad` → `Supabase.initialize`) and imports `supabase_flutter` with `hide AuthState` (gotrue's `AuthState` clashes with the app's own).

**Release**
- Web deployed to Cloudflare Pages; `main.dart.js` byte-identical on production (11,749,133 bytes).
- APK `1.0.0+398` (238,223,030 bytes) and AAB `1.0.0+399` published to R2 (`builds/latest/` + versioned + `latest.json`); `app_release_config` published via `build_release.ps1`.

## Unreleased - 2026-12-08 (live console noise, profile integrity, anon RPC lockdown, media domain cutover)

**Security / database**
- Migration `20261286_revoke_anon_execute_secdef.sql` (applied live, in `deploy.ps1`): revoked anon EXECUTE on every SECURITY DEFINER function in `public` (over 100 were callable with the public anon key). Only `increment_website_view`, `get_event_ticket_inventory`, `get_marketplace_bookshop_tenants` and `increment_lyric_view` stay anon-callable. Authenticated and service_role access is unchanged.

**Profile integrity (root cause of "profile not syncing")**
- `profile_provider.dart`: a missing profile row without a live session no longer writes placeholder role/wallet/membership IDs. The upsert is insert-only (`ignoreDuplicates`), so an existing row is never overwritten. The minimal fallback column set now includes `membership_id`/`wallet_id`/`coins`, so a degraded read no longer triggers a false membership self-heal.

**Console noise (401/42501 sources)**
- Presence heartbeat and analytics skip when signed out; auth/RLS failures in presence, follower/social profile RPC fallbacks and church payment accounts are logged quietly instead of spamming.
- Public profile deep link skips the RPC when signed out.

**Bookshop / interchurch / communities**
- Bookshop order search no longer uses `ilike` on the `uuid` `orders.id` (every search errored).
- Connected churches, communities and groups now surface errors to the screens' error + RETRY states instead of returning empty lists.
- Search terms are sanitised for PostgREST `or()` filters.
- Pastor's Corner and Network Activity inserts now set `tenant_id` so tenant-scoped RLS reads see them.

**Media domain cutover**
- `media.carpsosolutions.store` attached to R2 bucket `choa-sermons-vault` (SSL and ownership active), CORS verified. `R2_PUBLIC_DOMAIN` and the compiled fallback now use it. Legacy `media.churchonapp.com` (no longer resolves) and `*.r2.dev` URLs are rewritten at read time, and the Pages SEO function and release download URLs use the new host.
- `churchonapp.com` / `www.churchonapp.com` Pages certificates have expired and that zone is not in the Cloudflare account, so they cannot be renewed from here. Production is `churchonapp.carpsosolutions.store`.

**Analysis**
- `flutter analyze lib`: no issues. `key_flows_smoke_test` 5/5.

## Unreleased - 2026-12-08 (Pastor dashboard command-center UI/UX + audit/fix wave)

**Pastor dashboard (real implementation, analyzed)**
- Reworked `lib/features/admin/presentation/pastor_dashboard_screen.dart` into a responsive church command-center layout: premium hero (greeting/scope/follow-ups context), care queue prioritized, section headers, ministry overview KPIs, side-by-side giving/attendance trends on wide screens, people/follow-up split (service report, recent members, top givers, upcoming events), and grouped command actions (Broadcast & Services, People & Care, Finance & Reporting, Governance).
- KPI cards are responsive (4-up on wide desktop, 2-up on smaller widths) with month-to-date labeling; quick-action tiles use consistent icon badges/outcome subtitles and responsive wrapping.
- Cleaned garbled/mojibake dashboard strings (sign-off/sermon-unavailable/comments) and removed duplicate/redundant section labels.

**Audit/fix wave documented (real implementation, tested as noted)**
- Web/auth: public web routes bypass splash/tenant hang; web initial route preserves browser URL; Supabase web `detectSessionInUri: false` with manual `getSessionFromUrl()` and stale PKCE code-verifier errors downgraded as non-fatal.
- Church Social/profile: real names via safe `get_public_profile_cards` RPC (`id, full_name, avatar_url, role`) with fallback; Friends feed uses real `user_follows`; canonical post deep links; create-post image flow bytes-based.
- Bible: reader settings persisted (font/translation/dark/red letters), KJV offline download-all progress UI, resilient per-book download, polished reader UI; parallel/deep-study/devotions/memory/verse-of-day dark-mode/UX/garbled-text fixes.
- Finance/Give: group giving uses resolved collection recipient RPC/fallback chain; post-payment logging/recording wrapped safely with refs; QR/ref-code fixes; wallet top-up validation/feedback/refresh; buy-coins/pledge post-payment safety; giving history completed-only totals.
- Marketplace: atomic/idempotent `create_marketplace_order` RPC (validates active items/prices/stock, inserts order/items/purchases, decrements stock; idempotent by `payment_reference`), RPC-first client with narrow missing-RPC fallback, checkout preflight/double-submit/polling/retry fixes, cart persistence.
- Notifications: no mass-read on init, OS permission status/action in preferences, FCM type->channel mapping aligned, startup pre-prompt only when needed.
- Kael: stop-generating, preserve partial streamed answer on stop/error, regenerate deletes old assistant only after success, assistant save retry with clear error.
- Ride/map: geocode race/duplicate tracking guards, resume active ride/delivery, `/track/:id` deep route, tracking keeps running when profile temporarily null.
- Profile/Klips: member card uses canonical `membership_id` (self-heals), QR encodes member code, profile sections reorganized; Klips create/mute/share UX fixes.

**Verification (honest)**
- `dart analyze --no-fatal-infos --no-fatal-warnings`: passed for touched files/batches (including `pastor_dashboard_screen.dart`, Bible/finance presentation fixes, wallet/receipt/audio fixes).
- Web builds: passed (`flutter build web --release --dart-define=FLUTTER_WEB_CANVASKIT_URL=`).
- Cloudflare Pages deploys: passed (latest https://becfd843.churchonapp.pages.dev, `churchonapp` / `main`, `--commit-dirty=true`, `web/functions` copied into `build/web/functions`).
- Not run: real-device/E2E smoke (payments, camera/QR, background audio, offline downloads, push delivery on device, live ride tracking). No APK/AAB built (explicit confirmation required).

**Internal**
- Added reusable skills: `.agents/skills/churchonapp-pastor-dashboard/SKILL.md`, `.agents/skills/churchonapp-flutter-audit-fixes/SKILL.md`.


## Unreleased - 2026-12-05 (Klips audit: deep links, likes, comments, permissions, wording)

**A shared Klip or a Klip notification always showed "Klip not found"**
- `KlipDetailScreen` selected `url` and `caption` from `klips` — columns that do not exist — so PostgREST rejected the whole query and every `/klips/:id` deep link rendered the not-found state. It now reads the real columns and shows the author, the KLIP badge, the caption and the Amen/comment counts.

**Feed correctness**
- `Amen` state was never loaded: the first tap on an already-liked Klip added another like (and incremented the count) instead of removing it. The player now loads the viewer's like on open.
- Posting a comment updated a list the `FutureBuilder` had already resolved, so the new comment did not appear until reopen. The future is replaced with the fresh list.
- Leaving the Klips feed re-applied immersive mode instead of restoring edge-to-edge, leaving the status bar and bottom navigation hidden across the rest of the app.
- A video that failed to initialize showed the logo forever; it now shows "Video unavailable" with a RETRY.
- Share used a hardcoded `churchonapp.pages.dev/klips/<id>` link; it now uses `DeepLinks.klip(id)` (`https://churchonapp.com/klips/<id>`).

**Permissions now match what the UI says**
- `klips` had two older permissive INSERT policies ("Authenticated users can create klips", "Users can create klips") that were OR'd with "Church leaders can create klips", so any member could post. They are dropped: leadership-only as stated in the app. Verified as real roles: a `member` insert is rejected (42501), a `pastor` insert succeeds.
- The Create Klip screen gated on `isLeadershipTeam`, which excluded `worship_leader`, `praise_team_leader`, `treasurer` and `general_treasurer` even though the policy allows them. New `UserProfile.canPostKlips` mirrors the policy exactly.

**Posting notifications scale**
- The post flow fetched up to 500 member ids on the client and invoked push-notifications with them. That capped the congregation at 500 and hit the per-caller rate limit. It now uses `action: broadcast`, which resolves recipients server-side (cap 2000, sender excluded).

**Wording**
- Standardised on "posted": the success snackbar is now **"Klip posted!"** (was "Klip created!"), the push is **"New Klip from <name>"** (was "by"), the button stays **POST KLIP**, the screen stays **Create Klip**, the badge stays **KLIP** and the feed header stays **Klips**.

**Audit findings left unchanged (documented, not bugs introduced here)**
- Notification preference toggles are saved to `notification_preferences` but nothing reads them when sending pushes, and their ids (`coa_klips`) differ from the real Android channels (`coa_klips_v2`). This affects every notification type, not just Klips.
- Create Klip picks from the gallery only (no in-app camera capture), and the web path cannot measure duration so the 30 s limit is not enforced there.
- The feed loads the latest 50 Klips with no pagination, and there is no edit/delete control in the feed UI (the DB allows the author to delete).
- The word "KLIP" is a UI badge/header, not burned into the video file.

## Unreleased - 2026-12-05 (Streaming audit for every tenant and its members)

**The streaming tables were keyed to a different id than the app uses**
- `profiles.tenant_id` (what the studio, RLS and every query pass around) is a **tenants** id, but `live_streams`, `church_stream_config` and `streaming_usage` had foreign keys to `churches(id)`. For 27 churches those ids happen to be equal; 5 churches have distinct ids, so their leaders' stream inserts would fail with a foreign-key violation and their config row was invisible to `getStreamingConfig()`.
- Migration `20261270` moves the 5 orphaned config rows onto their tenancy id and repoints those FKs to `tenants(id)`. Every streaming row now resolves to a real tenant.

**New churches could never go live**
- Nothing created a `church_stream_config` row when a church registered, and the server-side creation gate rejects a live/scheduled stream with `streaming_not_configured` when the row is missing. An `AFTER INSERT` trigger now provisions the config (trial grant applied, `is_paid=false`, paid-baseline functional limits). Verified in a rolled-back transaction: new church -> config created, `is_paid=false`, `trial_minutes_total=60`.

**Members saw a church "LIVE" forever**
- The deployed `sync_church_live_status()` was the old body that only ever sets `is_live = true`; the end-of-stream fix had never reached the database. The function now clears the indicator when the last live stream for a tenancy ends, and stale rows were healed.
- Verified end to end in a rolled-back transaction: start -> `is_live=true` + one `started` outbox event; end -> `is_live=false` + one `ended` event.

**Server-side broadcast detection never ran**
- The `stream-broadcast-detect` cron read `current_setting('app.cron_secret')`, which is never configured, so it sent an empty secret. It now uses the vault-backed `private.get_cron_secret()`.
- The Edge Function also rejected the cron with **403 "Service key may only archive recordings"** even with a correct secret, because `detect_broadcast` was not in the service allowlist. Fixed and deployed. Verified live through `pg_net`: `200 {"success":true,"checked":0,"started":0}`.

**Every leader's stream start failed at the database**
- `gate_stream_creation`, `gate_recording_upload` and `get_streaming_entitlement` called `private.is_platform_staff()`, but the function only exists as `public.is_platform_staff()`. Every authenticated insert into `live_streams` raised `42883: function does not exist` (cron/migrations never saw it because the service path returns before the call). All three call sites are fixed; verified with an authenticated pastor `INSERT` under RLS (rolled back): the row is accepted.

**A confirmed broadcast could be expired after 4 minutes**
- `expire_stale_live_streams(p_church_id)` ended any live row whose heartbeat was stale - including a real OBS broadcast with the app closed. The heartbeat rule now applies only before `broadcast_started_at`; confirmed broadcasts use the same 6-hour ceiling as the global variant.

**Replays were hidden or unplayable**
- The replay list required a Cloudflare live-input id, so every **record-only** service (no live input) was hidden forever; the hub also only enabled a replay when `archive_status='ready'` even though a Cloudflare recording can be playable. Replay selection is now a single `LiveStreamService.replayUrlFor()` (R2 master -> recording manifest -> last-resort live manifest), the list includes rows with a recording or archive, the per-church share link queries that church directly (`getRecentRecordingsForChurch`) instead of filtering a 12-row platform list, and `Start Now` is only offered on the leader's own church.
- Edge `list_videos` no longer runs `select("*")` as the service role (it handed ingest credentials to any leader, bypassing the column allowlist).

**Security - `church_live_status` writes are leadership-only**
- Any member of a church could upsert its LIVE indicator (the policies checked only `church_id = profiles.tenant_id`, with no role predicate), so a rank-and-file member could mark the church live or clear a real broadcast. New INSERT/UPDATE policies allow platform staff, the tenant's owner tier (pastor/bishop/apostle/prophet/general secretary/treasurer/treasurer, plus active owner delegates) and broadcast-capable leadership roles. Verified as the real roles: a `member` write is rejected with 42501, a `pastor` write succeeds.

**Mobile broadcast - the phone stays awake**
- The studio now holds a wake lock while it is live/recording (and releases it on stop, pop and dispose). Without it the screen sleeps, Android suspends the app, and a phone broadcast silently stops mid-service. `wakelock_plus` is now a declared dependency.

**Test suite - the 4 remaining failures fixed**
- `church_map_test`: the automatic basemap retry was a bare `Future.delayed`, so a timer outlived the widget tree. It is a cancellable `Timer` cancelled in `dispose()`.
- `connect_screen_test`: the screen opened real Supabase realtime sockets in a widget test. The social feed and stories providers are now overridden with empty values, so no socket is opened and teardown is deterministic.
- `event_service_test` (2): the tests still mocked the pre-RPC registration flow. They now stub `register_for_event` and assert the success and already-registered jsonb contracts.

**Verification**
- `flutter analyze`: 0 errors, 0 warnings (3 pre-existing test infos).
- Streaming unit tests + key-flow smoke tests green (new replay-selection tests).
- Target test files: 12/12 green (previously 4 failures).
- Cloudflare Stream authorization verified via the secret-free `?health=stream` probe.


## Unreleased - 2026-12-03 (Lenco-first payments; Lipila kept reversible)

**Church On App money movement now uses the shared Lenco wallet (same as DropOff)**
- Added `supabase/functions/_shared/lenco.ts` (Deno Lenco v2 client: collections, transfers, status, HMAC-SHA512 webhook verification, ZM phone/provider normalization).
- Added `lenco-collect`, `lenco-webhook`, `lenco-payout` Edge Functions. All `PAYMENTS.md` invariants preserved: pending `coa_payments` anchor pre-created before the provider call; client never chooses payer/payee/amount; webhook re-verifies with Lenco before settling; no `coa_payments` from payout webhooks; `audit_logs.details` jsonb; webhook never 502s.
- `_shared/settlement.ts` is gateway-aware: Lenco transfer is used when configured, with Lipila retained as a reversible fallback. In-flight reconciliation and the platform-fee sweep also use Lenco when configured. Tiny-gift `net_zero_fees_exceed_gross` remains a terminal, non-retrying failure so money returns to the church's aggregate balance instead of retry-looping.
- `_shared/collection-reconcile.ts` is gateway-aware (Lenco status first; Lipila legacy/fallback) with the 90-second failure grace period intact.
- Client calls now target `lenco-collect` / `lenco-payout` (6 Dart files). `PAYMENTS.md` and `deploy.ps1` updated.
- **Verification status:** `flutter analyze` clean, Deno parses all new modules (remaining `deno check` diagnostics are the repo's pre-existing untyped Supabase generics), webhook/auth endpoints probed read-only. **Real-money K-test was explicitly skipped by the owner, so live collection/payout behavior is unverified.** Lenco keys were pasted in chat and must be rotated after rollout.

## Unreleased - 2026-12-03 (Per-church live streaming: branding, chat, share links, hub)

**A viewer now sees the BROADCASTING church, not their own church**
- The viewer branded every broadcast with `currentTenantProvider` - i.e. the *viewer's* church. A member of Church B watching Church A's service saw Church B's logo, name and announcements on top of Church A's video. The viewer now resolves `live_streams.church_id` (via the new `streamChurchTenantProvider`) and brands with that church. When it is the viewer's own church there is zero extra query.
- Announcements are read from the broadcasting church's id directly, so they show even while its logo/name is still resolving. (RLS is fail-closed here: a member of another church gets zero announcements rather than a leak.)

**Chat is private per church - and says so**
- Chat was never cross-church-readable (`live_chat_select_stream` / `live_chat_insert_stream` both require the viewer's `profiles.tenant_id` to equal the stream's `church_id`), so a visiting member saw a permanently empty room and a composer whose sends silently failed.
- A cross-church viewer now gets an explicit "Chat is open to <Church> members" state and a **locked** composer, instead of a dead input. No realtime subscription is opened at all for them. Send is also guarded client-side so typed text is never wiped by a rejected write.

**Share links point at the actual service**
- The share sheet used one hardcoded constant, so every QR code, printed link and copied link dropped the recipient on the platform-wide list. It now resolves through `DeepLinks`: the specific broadcast (`/live-player?id=…`) when known, else that church's live page (`/live-streaming?tenant=…`). Resolved once per sheet so QR, text and copy always agree.

**Hub pins the member's own church**
- `LIVE NOW`, `UPCOMING` and `RECENT SERVICES` are platform-wide by RLS with no ordering preference, so a member's own service could sit anywhere in the list. Each section now pins `MY CHURCH · …` above `OTHER CHURCHES · …`, own-church tiles carry a red border, every tile names its church, and own-church replays sort first.

**Data - two verified churches could never broadcast**
- `UnifiedStreamService` treats a missing `church_stream_config` row as no entitlement, so the studio refused to start. Migration `20261269` provisions the missing rows for every verified church that lacked one (LIFE IN HIM, Chamba Valley Centre 2) with `is_paid=false` and the 60-minute trial grant from `platform_settings.streaming_trial_minutes`, plus the standard tier limits. Idempotent; 0 verified churches remain without a config.
- The expected `profiles.tenant_id` backfill turned out to be unnecessary: all 15 profiles already have a tenant and none dangle.

**Cloudflare Stream authorization - verified live**
- The account's **Images Stream Basic** subscription is active, so the `403 Streaming service error` that blocked every broadcast is gone.
- Added a secret-free health probe to the `cloudflare-stream` Edge Function: `GET /functions/v1/cloudflare-stream?health=stream`. It reports whether the credentials exist and whether `/user/tokens/verify`, `/stream/live_inputs` and `/stream` accept them, returning **booleans and HTTP codes only** - never a token value, and never raw API results (live-input results contain stream keys). Live result: `status: ok` on all three probes.
- Use it first when a church reports a streaming error: a `403` there means either the token lacks `Stream:Edit` or the account has no Stream subscription (Cloudflare does not distinguish the two).
- **Kael AI - now running on Workers AI (no API token needed)**
- **Root cause found and fixed.** Kael was silently degrading to HuggingFace, whose inference credits were exhausted (402), so every call failed while a config-only probe said "ok". The real blockers for Workers AI were: (a) an API token has to be created in the Cloudflare dashboard - OAuth/wrangler tokens are explicitly forbidden from minting API tokens (`9109` on `/user/tokens`, `/user/tokens/permission_groups`, `/accounts/{id}/tokens`), and (b) Supabase Edge Functions run on Deno and cannot hold a Cloudflare Workers `[ai]` binding.
- **New `cloudflare/coa-workers-ai/` Worker** (~3 KB, native `[ai]` binding, no token of its own) proxies `POST /<model>` to `env.AI.run()`, preserving both Workers AI response shapes (`{response}` and `{choices[0].message.content}`) and the raw SSE stream. It requires `Authorization: Bearer <AI_SHARED_SECRET>`; unauthenticated POSTs return `{"error":"unauthorized"}`. `GET /health` is a secret-free probe.
- Wired as `CF_AI_GATEWAY_URL=https://coa-workers-ai.godfreymoseskalambo.workers.dev` + `CLOUDFLARE_AI_TOKEN=<AI_SHARED_SECRET>`; redeployed `kael-ai`, `generate-quiz-batch`, `quiz-import`, `data-import`, `hf-keep-warm`.
- **Verified live:** `GET .../kael-ai?health=ai&probe=1` -> `{"status":"ok","active_provider":"workers-ai","inference":{"ok":true,"provider":"workers-ai","ms":873}}`. `&probe=1` runs a real 1-token inference, so it cannot report success on an exhausted account. Streaming verified too.
- **Model gotcha:** `@cf/meta/llama-3.1-8b-instruct` is **deprecated** (`5028` since 2026-05-30); the repo default `@cf/meta/llama-3.3-70b-instruct-fp8-fast` works.
- **Still dead:** the HuggingFace fallback (credits exhausted). The chain now works because Workers AI serves first.
- Full documentation: **`docs/WORKERS_AI.md`**. Nothing in `supabase/functions/_shared/ai.ts` changed functionally - only its explanatory header.

## Unreleased - 2026-11-01 (Kael 402 root-caused, avatars fixed, web map/auth/geolocation)

**Kael AI - "resting right now" root-caused (verified live)**
- A new `?health=ai&probe=1` inference probe on `kael-ai` runs a REAL 1-token call and reports the actual upstream failure. Result: **HuggingFace 402 — the account's free inference credits are exhausted**. Every Kael call has been failing with 402 → 503 while the config-only health probe said "ok".
- The server now returns an honest "Kael's AI service is out of credits right now" message for quota failures, and the client surfaces the server's own error body (`FunctionException.details`) instead of a generic line.
- **Owner action required**: top up HF Inference credits (or PRO) on the account owning `HUGGINGFACE_TOKEN`, or set the dedicated `CLOUDFLARE_AI_TOKEN` (Workers AI) and redeploy the AI functions.

**Broken profile avatars in church social + prayer wall - fixed**
- Root cause completed: the media READ path (`R2Service.resolveReadUrl`) had been reduced to a bare pass-through, so every stored URL on the lapsed `media.churchonapp.com` domain rendered broken — while the same objects serve fine from the bucket's r2.dev domain (verified 200 + CORS). The read path now rewrites the legacy host exactly like the write path.
- Migration `20261268` dynamically rewrites EVERY public text column still holding the dead domain (the earlier targeted backfill missed `prayers.user_photo` and others). Verified 0 rows left.

**Web - map, forgot-password, remember-me, geolocation**
- The vector basemap is native-only again: release web builds still die with `Unsupported operation: ReceivePort.sendPort` in the vector executor, which had left every browser map blank. Web now renders a raster fallback — self-hosted raster tiles when configured, else CARTO Voyager (browser-usable; OSM stays mobile-last-resort because it serves "403 Access blocked" placeholder tiles to browser fetches).
- Forgot password works end-to-end again: the reset email now redirects to the live `churchonapp.pages.dev` domain (web) / the Supabase login-callback deep link (mobile) instead of the lapsed Site URL; a new `/reset-password` screen completes the flow (there was no new-password screen at all before); the redirect URL is allowlisted in the live auth config.
- The "Remember me" checkbox restores the user's actual saved preference instead of always re-checking itself.
- Church selection uses real browser geolocation on web (was skipped wholesale), so nearby sorting works after granting permission; denial still falls back to showing all churches.

## Unreleased - 2026-10-02 (Map place names, stream re-attach, self-prompting updates, media-team streaming)

**Maps - place names now draw on every map**
- The self-hosted PMTiles vector basemap is now the ONLY source. The OpenStreetMap raster fallback was removed deliberately: OSM enforces its usage policy by User-Agent and answers a non-compliant request with HTTP 200 carrying a "403 Access blocked" placeholder tile rather than an error, so the app rendered a name-less map with nothing to indicate a failure. Flutter sends an okhttp-style UA on Android and browsers forbid overriding it on the web, so that fallback could never work.
- A failed archive open now says so and offers a retry instead of quietly showing a broken map.
- Over-zoom past the archive's z15 top, so zoomed-in screens (ride tracking, drop-pin, navigation) keep roads AND labels rather than requesting tiles above the ceiling and getting nothing.
- Verified before touching the renderer: the regional and Lusaka archives both list `places`, `pois` and `roads`, and all 12 Noto fontstack ranges return 200. **Still unverified on physical hardware.**

**Streaming - closing the studio no longer kills the broadcast**
- `dispose()` no longer calls `endStream()`. OBS/RTMPS keeps publishing while the leader is elsewhere; previously backgrounding or reopening the app ended their own service and then started a second one.
- On reopen the studio looks up the church's live stream, asks Cloudflare whether an encoder is actually connected, and restores the title and state.
- OBS credentials are fetched through the `SECURITY DEFINER` RPC `get_my_stream_credentials`. They are deliberately not SELECT-granted since `20261240`, so reading them off the row returned null and left the OBS box empty - the exact complaint this fixes.
- Added the non-secret operational columns the studio needs (`ingest_mode`, `broadcast_started_at`, `last_heartbeat`, `cloudflare_stream_id`, `created_by`). All 26 verified against `information_schema`: one wrong name makes PostgREST reject the whole select and re-attach fail silently.
- A WHIP publisher's peer connection cannot survive the session, so a phone feed re-attaches as paused and must be restarted by hand rather than being handed a dead URL.
- Stream admin gains an on-air panel and a remote STOP.

**Media-team streaming (accepted risk)**
- `worship_leader` and `praise_team_leader` can now read their own church's ingest credentials (`20261246`) and manage live inputs (`cloudflare-stream`).
- **This grants broadcast-hijack capability, not just broadcast-start capability**: holding `stream_key` + `rtmp_url` allows publishing as that church. Granted deliberately so a media team can run its own service. Scoped to the caller's own church, so nothing crosses tenants.
- `praise_team_member` is deliberately excluded - rank-and-file members would otherwise get live-infrastructure control.

**Playback**
- New `MediaPlayerConfig`: `formatHint` for HLS and DASH (without it ExoPlayer treats a `.m3u8` as media and fails `MEDIA_ERR_NETWORK` / 404), `mixWithOthers: false` so a sermon stops competing with the radio stream, `allowBackgroundPlayback`, and shared buffering states.
- Projector lays video out with `Expanded`/`Flexible` so overlays cannot overflow on short or landscape screens.

**Weather**
- Defaults to the user's exact position (profile coordinates, then GPS with a permission prompt, then the existing fallback city). An explicit city is now optional rather than assumed.
- Fixed the chosen city never persisting: `SelectedCityNotifier.attachPrefs` was called by nothing, despite a comment claiming the notification bootstrap did it. Every cold start forgot the choice.

**App updates**
- `app_release_config` singleton plus a `service_role`-only `publish_app_release` RPC. Installs compare their build on Home render and on app resume; optional builds get a dismissible prompt and builds below `min_supported_build` are forced. Metadata publishes only after a successful build, so a failed build cannot point users at a missing artifact.
- Published `1.0.0+362` with APK and AAB sharing one versionCode on purpose: the release row advertises `latest_build` while `apk_url` serves the APK, so auto-incrementing between the two builds would have left sideloaded users in a permanent update loop.

### Known gaps after this release
- Map labels are unconfirmed on hardware.
- Build 362 does NOT contain the re-attach or city-persistence fixes - both landed after it. A 363 build is required.
- Source audio is 128 kbps MP3; player improvements cannot add quality. Needs a transcode or higher-bitrate master.
- Viewer counts freeze while the leader's app is closed (the per-minute rollup skips streams with a heartbeat older than 10 minutes). Cosmetic.
- One pre-existing `connect_screen_test` failure from a live PostgREST retry timer at teardown.

## Unreleased - 2026-10-01 (Push notifications fixed - every push was failing)

### Fixed - push notifications were failing 100% (invalid FCM enum)
- The FCM v1 payload sent `visibility: "VISIBILITY_PUBLIC"`. `AndroidNotification.Visibility` is an enum whose values are **bare** (`PRIVATE` / `PUBLIC` / `SECRET`), not prefixed with the enum name. FCM rejected **every** message:
  `400 INVALID_ARGUMENT — Invalid value at 'message.android.notification.visibility', "VISIBILITY_PUBLIC"`.
  No push of any type had ever been delivered. Corrected to `"PUBLIC"` (`notification_priority` likewise normalised to `PRIORITY_HIGH`).
- **The failure handler then made it permanent.** It treated `INVALID_ARGUMENT` as "this device is gone" and nulled `profiles.fcm_token`. But `INVALID_ARGUMENT` is FCM's generic *"your request was malformed"* status, so one bad field in our own payload **wiped the entire device-token registry** — after which there was nothing to send to and no recovery except each user reopening the app. Token clearing is now limited to responses that genuinely mean the token is dead: `UNREGISTERED` / `NOT_FOUND` / `SENDER_ID_MISMATCH`.
- **Diagnosability.** A failure previously returned only `{"sentCount":0,"invalid_token_cleared":1}` — indistinguishable from "one user uninstalled", which is why this went unnoticed. The response now carries the FCM HTTP status, truncated reason and whether a token was cleared (omitted on success, so clean responses are unchanged).
- **Verified with live sends to real devices:** before `sentCount:0 / invalid_token_cleared:1`; after `success:true / sentCount:1`; multi-target `3/3 delivered, 0 failures`; tokens retained across a send.

### Fixed - weather notifications were invisible on the client
- `weather` was fully wired server-side (type, channel, dispatch) but absent from every client surface: no icon, no colour, no channel label and no tap route. A weather alert would render with a default bell icon and tap to nothing. Added to `fcm_service.dart` (channel + label), `notification_service.dart` (tap -> `/weather-alerts`) and `notifications_screen.dart` (icon, colour, route).
- `dart analyze lib`: clean. Tests: 524 pass / 1 pre-existing failure (unchanged).
- 2 tokens were cleared while isolating the fault; both users re-register automatically because `syncToken()` runs on sign-in **and** on app resume.

## Unreleased - 2026-10-01 (Streaming made production-grade: tenant→members broadcast, start/end notifications, weather alerts, map growth)

### Fixed - SECURITY: broadcast ingest credentials were world-readable
- `20261237` had granted table-level `SELECT ON live_streams` to `authenticated` and `anon`, which **re-granted every column** and undid the deliberate column allowlist from `20261109`/`20261144`. PostgreSQL column grants are additive and are evaluated before RLS, so `stream_key`, `rtmp_url` and `whip_url` became readable by any signed-in user *and* by anon on every row passing `live_streams_public_safe_read` — i.e. anyone could read any church's broadcast ingest credentials.
- `20261240` rebuilds the allowlist dynamically from `information_schema` (so it can never drift, and a column added later is denied until deliberately classified), re-grants safe reads to `authenticated` + `anon`, and keeps `INSERT/UPDATE/DELETE` so a broadcaster can still persist its own row. **Verified: 0 SELECT grants on any credential column for either role.**

### Added - Stream start/end notifications (this feature did not exist at all)
- **Before this change nothing notified members about a service.** No `notifications` row on start or end, no `stream` type in the `push-notifications` Edge Function, no icon, no channel, no notification route. Members could only find a live service by already having the app open.
- `20261240` adds a **notification outbox + cron dispatcher** rather than pushing inline: `stream_notification_outbox` (unique on `stream_id`+`kind`, so re-promotion/retry/reconnect is a no-op), a trigger that appends one cheap row, and `dispatch_stream_notifications()` drained every 30s by pg_cron `stream-notify-dispatch`. A congregation of thousands cannot block the write that starts the broadcast, which is exactly what a synchronous trigger fan-out would do. Fan-out is set-based (one `INSERT ... SELECT`) with device push chunked 500 at a time; cap via `platform_settings.stream_notify_member_cap` (default 2000).
- `push-notifications` gains `stream_started` / `stream_ended` / `stream` → icon `ic_notif_event`, channel **`coa_live_stream_v2`**, registered on the client at `Importance.max` so a leader can silence everything else without ever muting "the service is starting". Both the system-notification tap handler and `notifications_screen.dart` route these to `/live-player?id=<stream_id>`.
- **Verified live:** the first dispatch created **13 real `stream_started` notifications** for Rock Of Ages Chapel (14 members, broadcaster excluded).

### Fixed - "Service is live" was announced before anything was broadcasting
- `createLiveStream()` inserts the row with `status='live'` the moment the Cloudflare live input is *created* — before any encoder has published a frame. Announcing on `status` therefore told the whole congregation a service was live when a leader had armed OBS and walked away.
- `20261241` adds **`broadcast_started_at`**, which means *media is confirmed flowing*, and the announcement keys off that instead: WHIP stamps it when the WebRTC peer connects, RTMPS/OBS stamps it when the studio's heartbeat first sees Cloudflare report the input `connected`. `church_live_status.is_live` flips at the same instant, so the home LIVE pill and the push can never disagree. A guard trigger nulls the stamp on a non-live row.
- The studio's `setLiveStatus(is_live: true)` also moved to **after** the ingest attempt; it used to run *before* the WHIP publish, so `is_live` went true for a feed that never connected.

### Fixed - WHIP broadcasts could never be recorded (and the sweep chased them forever)
- Cloudflare documents that a WHIP/WebRTC broadcast is **not recorded and emits no HLS/DASH**. Confirmed against the vendor docs. Consequences: `playable_recording_url()` returned NULL so `sync_recorded_service` deleted the sermon row, and `auto_archive_stream_recordings()` burned 6 attempts with exponential backoff on every phone broadcast before landing on `failed`.
- `20261240` adds **`ingest_mode`** (`rtmps` | `whip`), set by the studio once the ingest path actually wins, plus a trigger that marks a WHIP row `archive_status='not_applicable'` so the sweep skips it. `StreamAnalytics` now reports `ingestMode` + `hasRecording` so the UI can explain a missing replay instead of looking broken.

### Fixed - viewer count froze when the broadcaster's app was closed
- `live_streams.viewer_count` was only recomputed by the **streamer's** 15s poll or on a viewer's open/close — a viewer heartbeat never republished it, so a closed studio left a stale number on the home hero forever.
- `refresh_live_stream_viewer_counts()` (pg_cron `stream-viewer-rollup`, every minute) recomputes every live stream. It is O(number of live streams), **not** O(number of viewers), so it stays cheap at 1 church or 1000.

### Fixed - deep links that resolved to nothing
- `/live-player` only read `state.extra`, so every shared or notification link (`/live-player?id=<uuid>`) opened an empty viewer and errored — and that is precisely the link the studio QR and the new notifications hand out. It now accepts `?id/?church/?url/?title/?audio/?thumb` as well as `extra`.
- `/live-streaming` ignored `?tenant=`, so a church's own share link dropped members on a platform-wide list where their own service was one row among every other church's. New `/church/:churchId/live` + `LiveStreamingScreen(initialChurchId:)` resolves that church's broadcast, falling back to its most recent recording, then to a clear "not streaming — you'll get a notification" state.
- The studio share link and QR were a hardcoded `churchonapp.com/live-streaming`; they are now stream-specific via `DeepLinks`.
- New `DeepLinks` (`lib/core/services/deep_links.dart`) is the single owner of every shareable link. Added `/bible/verse-of-the-day/:date` (`VerseOfTheDayScreen`, date-stamped so a shared verse still shows tomorrow) and `/quiz/tournament/:tournamentId`.

### Fixed - WHEP viewers behind symmetric NAT could not watch at all
- The broadcaster fetched real TURN credentials; the **viewer** was hardcoded STUN-only. That asymmetry worked in the studio and failed in the pews — most mobile carriers and many office/WiFi networks use symmetric NAT, so the WHEP session simply never connected. `WhepPlayback` now fetches the same `turn-credentials` and degrades to STUN if that fails.

### Fixed - "Projector / Big Screen" showed no video
- The projector view rendered only text overlays and a copy-link button. It now has a real player: HLS via `video_player` (what an RTMPS broadcast produces and what scales to a congregation), falling back to the WHEP renderer for a phone-cam broadcast, with a retry state.

### Fixed - two gates that could never fire
- The weekly-minutes gate was `!config.isPaid && minutesUsed >= max`, and every church is `is_paid=true`, so the condition was permanently false and a tenant that had burned its allowance could still start another broadcast. The cap now applies to everyone.
- `storage_bytes` was only ever reset to 0, so `getStorageUsage()` always returned 0 and the storage gate was dead. `endStream()` now records a duration-based estimate for RTMPS broadcasts (0 for WHIP, which retain nothing).
- `getAnalytics()` selected `viewer_count, started_at, ended_at` but then read `status` and `streaming_backend` — both always NULL, so `isLive` was permanently `false`, `backend` was permanently `'unknown'`, and the Cloudflare-analytics branch never ran. Columns fixed; `peak_viewer_count` is now the primary peak source.

### Added - configurable weather alerts
- New `weather_alert_preferences` (per-user, **opt-in, off by default**): max/min temperature, rain probability, max wind, a service window, and **quiet hours**. A `timezone` column is required because quiet hours and the daily dedupe are meaningless in UTC.
- pg_cron `weather-alert-sweep` (twice hourly) calls the new **`weather-alerts` Edge Function**, which fetches the keyless Open-Meteo forecast, evaluates it against each user's own thresholds, respects quiet hours and the service window, and sends **at most one alert per user per local day**. The HTTP call lives in an Edge Function rather than plpgsql because pg_net only offers fire-and-forget plus a fragile synchronous collector.
- One forecast fetch per distinct coordinate, so a whole congregation sharing one venue costs a single upstream request. A forecast failure never consumes a user's single daily alert, and the day is claimed with a conditional update so two concurrent sweeps cannot both send.
- UI: `WeatherAlertSettingsScreen` (`/weather-alerts`), plus a Weather row in notification preferences.

### Added - map growth from our own usage (consent-scoped)
- `map_growth_samples` records the user's **own** movement inside Church On App: Carpso rides/deliveries, in-app navigation, and explicit place reports / saved pins. `MapGrowthService` thins trails to one point per 40 m and drops implausible coordinates before they reach the database.
- **Explicitly does not and cannot collect Yango/InDrive/Google Maps location history** — no API exposes another app's location data, and doing so without consent would be a privacy and legal violation. Growth here is our own drivers, our own riders, our own navigation and OSM enrichment.
- The table has **no client SELECT policy**: the raw trail is written by the user and readable only server-side. Clients get the aggregate `get_map_growth_heatmap()`. Retention is 180 days (`map-growth-prune`).

### Fixed - service-worker console exception
- `Exception: prepareServiceWorker took more than 4000ms to resolve. Moving on.` was Flutter's default 4s registration budget on a cold cache. New `web/flutter_bootstrap.js` raises it to 20s via `{{flutter_service_worker_version}}`, so PWA/offline behaviour is unchanged and the false alarm is gone.

### Fixed - `profiles?id=eq...` HTTP 400
- `profile_provider` used a star select, which fails with 400 whenever a migration adds a column before PostgREST's schema cache reloads. Now selects an explicit, verified column list. (`date_of_birth` is deliberately excluded — it does not exist on `profiles` and naming a missing column is itself a 400.) PostgREST schema cache reloaded.

### Fixed - test suite regressions
- `524 passing / 1 failing`, down from **12 failing**. Seven stale logistics tests asserted the **fabricated** Lusaka fixtures (`Bus #4`, `bus-1`, canned traffic/parking) that the Logistics Command rewrite deliberately removed — they now assert the real contract (empty on failure, never invented data). `universal_search_screen_test` and one `connect_screen_test` were dying on `_instance._isInitialized` (no Supabase client). `marketplace_service_test`'s fake client had no `auth`, and `radio_service_test` still asserted the **silent** `playStation` no-op that was itself the "tapping a station does nothing" bug.
- The one remaining failure (`connect_screen_test` "renders without error") is a **pre-existing harness limitation**: a real PostgREST retry timer is outstanding at teardown. Properly fixing it means making the feed injectable, i.e. a production refactor of shared code, so it is documented rather than worked around.

### Test evidence
- `supabase/tests/stream_notification_pipeline_test.sql` — 12/12 green against the real production path (triggers + dispatcher) inside a rolled-back transaction: no false announce when merely armed, announce on confirmed media, exactly the tenant's members with the broadcaster excluded, correct push channel, chunked fan-out, idempotent re-dispatch, end-of-service copy, and WHIP marked unrecordable. Writes nothing, sends nothing.
- Weather: `weather-alert-candidates` RPC resolves the user, falls back to church coordinates, and returns the correct **local** hour/date for the user's timezone; Open-Meteo live forecast confirmed for Lusaka.

### Deploy state
- Migrations `20261240`, `20261241`, `20261242`, `20261244` applied live and registered in `deploy.ps1`. Edge Functions `push-notifications` and `weather-alerts` deployed; `?action=health` returns `{"status":"ok","cron_secret_set":true,"service_role_set":true}`.
- **Not built:** APK/AAB require an explicit go-ahead. Last published artifacts are still `+351`/`+352` and predate all of the above, including the manifest-free but native-affecting changes.

## Unreleased - 2026-09-30 (Listed as a map navigation option: geo: intent + in-app /navigate screen, release v1.0.0+352)

### Added - App appears in Android's "Open with" chooser for navigation
- `android/app/src/main/AndroidManifest.xml` registers two VIEW intent filters (`geo` + `google.navigation`, DEFAULT + BROWSABLE categories) so Android's app chooser offers Church On App when a maps/navigation link is opened from a browser, WhatsApp, etc. No `autoVerify` (non-http scheme), and no self-loop (the app issues no outbound `geo:` intents).
- `lib/main.dart` handles the incoming `geo:` / `google.navigation:` deep links in `_handleDeepLink` via new `_openMapNavigation`: parses `geo:<lat>,<lng>(Label)` / `geo:<lat>,<lng>?q=...` / `google.navigation:q=...`, integer-or-decimal coordinates, rejects the null-island `geo:0,0` no-coords path, and resolves free-form addresses through `GeocodingService.forward`. Success routes to `/navigate`.
- **iOS limitation (by design)**: iOS does not allow third-party apps to intercept `geo:` (Apple Maps owns it), so on iOS the entry point remains the existing `churchonapp://navigate?lat&lng&label` scheme. No `geo` scheme was registered in `Info.plist` (hijack risk / App Store rejection) - stated openly.

### Added - Standalone turn-by-turn screen `/navigate`
- New `lib/features/transport/presentation/map_navigation_screen.dart` - a destination-driven navigation screen (NOT a change to any existing ride feature): permission + location-service gating with actionable error card, `getCurrentPosition` -> `RouteService.fetchRoute` -> `navigationProvider.start(...)`, GPS stream (`distanceFilter: 15`) feeding the snap-to-route navigation controller and the map puck, arrival detection at <= 30 m (stops nav, cancels sub, announces via `VoiceDirectionService`), `ChurchMap` with destination flag + blue puck + route path (pin/save-pin controls hidden), `NavigationBanner` (voice toggle + steps sheet) and a bottom card with loading/error/arrived/ETA states (`route.isFallback` shows a straight-line fallback note).
- Route `/navigate` registered in `app_router.dart` (parses `lat`/`lng`/`label` query params; member-level, no `hasAccess` entry needed - the default at line 545 returns true).

### Added - Release v1.0.0+351 (APK) / +352 (AAB) + R2 publish cycle
- Fresh builds after the navigation feature: APK `ChurchOnApp-1.0.0+351.apk` (234,626,961 B) + AAB `ChurchOnApp-1.0.0+352.aab` (134,599,190 B), both copied to `builds/latest/`, `builds/latest.json` manifest updated (`built_at` re-stamped), superseded `+349`/`+350` artifacts pruned (exactly 5 objects remain), all four public URLs HEAD 200 with byte-exact sizes.
- Web redeployed (`882f94af.churchonapp.pages.dev`) and byte-verified against production (`main.dart.js` 10,962,142 = local).

### Note - media.churchonapp.com edge cache of latest.json still serves stale +348
- The plain URL returns `1.0.0+348` (`cf-cache-status: HIT`, `age` > 26h) while origin (and any `?query` cache-buster) returns `+352`. A zone Cache Rule overrides the origin `max-age=14400`; available tokens (`VITE_CLOUDFLARE_API_TOKEN` = 401, `EXPO_PUBLIC_CLOUDFLARE_API_TOKEN` = valid but zero zones / no purge route, wrangler OAuth = no purge scope) cannot purge it. Self-heals at the edge TTL; consumers wanting the current manifest should append a cache-busting query param. Nothing in this repo consumes `latest.json`.

### Closed - Security pending items (TOTP MFA + FCM key rotation)
- **TOTP MFA confirmed already enabled** in the Supabase dashboard (project `daboihiudmglwhdfvsku`: MFA Enabled, TOTP Enabled, max 10 factors) - no dashboard action needed. The app flow was already complete: each signed-in user enrolls an authenticator via `/two-factor-setup` (`mfa.enroll()` → QR + secret) and verifies a code via `challengeAndVerify` at setup and at login. The earlier 422 `mfa_totp_enroll_not_enabled` was observed pre-config; the typed `TotpUnavailableException` stays as a guard for transient states.
- **FCM service-account key rotation waived by owner** ("no need to rotate") - previously flagged as pending in AGENTS.md because the key was shared in plain text during setup.


## Unreleased - 2026-09-25 (City map tiles LIVE: 6 metros z0-15 via protomaps/basemaps jar, manifest published, r2-put hardened)

### Added - City archives shipped (supersedes the z16-19 plan below)
- The plain `planetiler.jar` route failed on capability (caps z<=16) and correctness (emits OpenMapTiles, while our v4 style expects the Protomaps schema). Builds now use the **protomaps/basemaps jar** (`--osm_path --bounds --minzoom=0 --maxzoom=15`) over Geofabrik PBFs.
- 6 archives **live on `maps.churchonapp.com`** (all HEAD 200): `tiles/{lusaka,ndola,kitwe,livingstone,harare,bulawayo}-z0-15.pmtiles` (23.3/6.8/6.3/3.9/14.9/7.4 MB) + dated snapshots `tiles/<city>-z0-15/20260925.pmtiles`. These **include building footprints** (the public Protomaps planet build has none) - the base regional archive stays the fallback below z11 and outside city bboxes.
- `tiles/latest.json` manifest published (6 sources) via `refresh-maps.ps1 -SkipBuild`.
- `MAPS_EXTRA_SOURCES` (6 entries, `minZoom` 11 / `maxZoom` 15, `bbox=[south,west,north,east]`) wired in `.env`; `docs/MAPS.md` S5 rewritten for the shipped pipeline. Because the value is bundled at build time, switching it requires a web rebuild + new APK.

### Fixed - r2-put.mjs upload routing (wrong-bucket + broken flags)
- `parseArgs` returned `{positional, options}` but `main()` read `opts.copy`/`opts.bucket`/`opts.head` flat, so `--copy`/`--head` silently fell into put mode. Options are now flattened.
- Bucket resolution is `opts.bucket || R2_BUCKET || 'church-on-app-maps'` - a sibling project's `VITE_R2_BUCKET_NAME=choa-sermons-vault` had redirected all 6 city uploads to the media bucket (they were live behind `media.churchonapp.com`, 404 on `maps.*`). Re-published to the correct bucket after the fix.

### Fixed - build-city-tiles.ps1 repairs
- File restored from a botched in-place edit (duplicated content, glued `#Requires`), parse-clean. PS 5.1 `ConvertTo-Json` threw `Argument types do not match` on the report array - replaced with a manual JSON serializer. Extras block reordered (`$byId`/`$extra` defined before use - it previously ran against `$null` and silently emitted nothing). `Get-BboxCsv` reorders metro bboxes to planetiler's `west,south,east,north` (metros.json is `[south,west,north,east]`).

## Unreleased - 2026-09-24 (Push notifications fixed, per-stream live chat, single-stream enforcement, building-level map pipeline)

### Fixed - Push notifications never rang (ROOT CAUSE)
- `FCM_PROJECT_ID` + `FCM_SERVICE_ACCOUNT` were never set in the Supabase Edge Function environment, so every push silently failed. Now set and verified by a permanent secret-free probe (`GET .../push-notifications?health=fcm` -> `fcm_project_id_set:true, fcm_service_account_set:true, service_account_parses:true, project_ids_match:true`). Complements the earlier fix converting FCM v1 payloads from camelCase (silently ignored) to snake_case.

### Fixed - Livestream chats were shared between streams (ROOT CAUSE)
- Chat was keyed on `tenant_id` (one chat per **church**) with no `stream_id` column, so **messages from an ended stream kept appearing in every new stream's chat**. Migration `20261233` adds `stream_id` (FK + backfill + index `(stream_id, created_at)`), replaces blanket `USING(true)`/`WITH CHECK(true)` RLS with stream/church-scoped policies, and adds the table to realtime. Client now subscribes filtered by `.eq('stream_id', …)`, clears on stream change, and disables input with "This stream has ended" for ended/archived/replay streams.

### Fixed - Only one live stream per church
- Migration `20261231`: heals existing duplicates, adds a partial unique index `(church_id) WHERE status='live'`, RPCs `start_stream_guard` / `stop_other_streams` / `get_active_stream_for_church`. Starting a stream while another is live prompts **STOP & START / CANCEL**.

### Fixed - Viewers actually see WHIP broadcasts
- Cloudflare emits no HLS/DASH for a WebRTC/WHIP ingest (the live-input manifest returns HTTP 204 after broadcast). Viewers now play via **WHEP** (`WhepPlayback`, flutter_webrtc) with a bounded "waiting for broadcast" poll; `cloudflare-stream` exposes `whep` + authoritative `hls`/`dash`/`preview` per input.

### Added - City map pipeline for rentable map platform (initial z16-19 planetiler plan - superseded by the 2026-09-25 entry above)
- Protomaps public plan is **maxzoom 15 with no buildings**, so building-level detail needs self-hosted **planetiler** builds over OpenStreetMap. New `scripts/map/`: `metros.json` (Zambia/Zimbabwe/Malawi/Mozambique + Lusaka, Ndola, Kitwe, Livingstone, Harare, Bulawayo bboxes), `r2-put.mjs` (S3 SigV4 upload - required because wrangler crashes on large files and the dashboard caps at 300 MB), `build-city-tiles.ps1/.sh` (PBF -> planetiler z13-19 -> R2 `tiles/<name>.pmtiles` -> paste-ready `MAPS_EXTRA_SOURCES=` line), `refresh-maps.ps1/.sh` (dated snapshots + `tiles/latest.json` manifest + scheduled refresh, because OSM changes daily).
- App: new `map_sources.dart` + `church_map.dart` bbox/zoom auto-switching - region PMTiles (z0-15) normally, city z16-19 file when the camera is inside a metro at zoom >= 16; smallest-bbox-wins, silent fallback to base, per-source `maximumZoom`. Driven by **`MAPS_EXTRA_SOURCES`** (JSON in `.env`) so new cities and new apps (Carpso Ride) need no code changes.
- Hosting/rental architecture documented in `docs/MAPS.md`: **R2 = tile data** (cheap, egress-free), **Cloudflare Workers = metered API gateway with per-tenant keys/usage/billing (the rentable product)**, **routing (OSRM/Valhalla) + geocoding (Photon) = Cloudflare Containers or a small VM** (R2 cannot run compute). No free global live-traffic feed exists - paid providers or crowd-sourced driver data.

### Fixed - Ticketing deep-link gaps resolved
- `/ticket/:id`, `/events/:id/tickets` and `/events/:id/manage-tickets` verified registered + gated (leadership-only on manage-tickets), with thin by-id fetch screens (loading / not-found / success) so QR, share and push links resolve without an `extra` payload. Web SPA fallback `/* -> /index.html` confirmed to cover them.
- Push payloads of type `ticket`/`event_ticket` now navigate to `/ticket/:id` (previously dead-ended: no switch case existed).

### Housekeeping
- Full-Africa z15 extract from `build.protomaps.com` failed 5x from this machine (HTTP/2 PROTOCOL_ERROR, TCP timeouts, throttling) and old daily builds 404 - **run multi-GB extracts on a cloud VM next to the data and push straight to R2**. Garbage cleaned (D: 174 GB free).
- Releases: APK **v1.0.0+345** (221.6 MB) / AAB **v1.0.0+346** (127 MB), superseded builds pruned; then a fresh clean build after this session's chat/map/ticketing work: **APK v1.0.0+347 (223.0 MB) / AAB v1.0.0+348 (127.6 MB)** on R2 with `latest.json` updated. Web redeployed (196034fc.churchonapp.pages.dev).


## Unreleased — 2026-09-14 (Home white-screen root cause, broken images, sermon playback, Cloudflare VOD)

### Fixed — Home tab "blank white block under Latest Sermon" (ROOT CAUSE)
- **`ErrorWidget.builder` was returning a full-screen `MaterialApp` + `Scaffold`** (`CustomErrorBoundary`). Because `ErrorWidget.builder` substitutes an *arbitrary* failing widget — usually a small child inside the home `SliverList` — laying a full-screen Scaffold out inside a sliver child **broke the whole viewport** and painted a blank white block under the first section that failed. This is why the sections were only visible while scrolling fast and "vanished" when scrolling stopped.
- Fix: `ErrorWidget.builder` now returns a new **bounded** `InlineErrorTile` (`lib/core/widgets/error_boundary.dart`). `CustomErrorBoundary` is reserved for genuine ROOT-level failures. New PERMANENT RULE recorded in AGENTS.md.

### Fixed — Home "Marketplace Picks" flashing/vanish (ROOT CAUSE)
- `productsProvider` was a `FutureProvider.family` keyed by a **`Map`**, which has no value equality — so every rebuild created a NEW family instance (`loading` → resolve → rebuild → refetch…), an endless reload loop that made the section flash/vanish and destabilised its neighbours.
- Fix: the family key is now a value-equal **Dart record** (`ProductFilter`), call site `productsProvider((category: 'all', marketType: null))`. New PERMANENT RULE recorded in AGENTS.md.

### Fixed — ALL broken images (avatars, social, sermon thumbnails)
- `R2Service.resolveReadUrl` tested `url.startsWith('media.churchonapp.com/')`, but stored URLs are `https://media.churchonapp.com/...`, so the check **always failed** → R2 URLs were never signed → private-bucket **403** → images broke app-wide. Now matches with **and** without the `https://` prefix.

### Fixed — Home feed sections never populated
- **Marketplace Picks**: SELECT policy was tenant-scoped; now global (`status='active'`) and the provider fetches globally.
- **Events**: RLS now global and `HomeEventTimeline` falls back to the 3 most recent **past** events ("Recent Events") when nothing is upcoming.
- **Writers / Kingdom News**: `kingdom_news` was missing from the `supabase_realtime` publication (realtime `.stream()` emitted nothing despite 10 published rows). Added it (+`sermons`) with `REPLICA IDENTITY FULL`.
- **Global News**: rss2json was rate-limited with no cache → `[]`. Now falls back to raw RSS via CORS proxy (regex-parsed) → last-good cache → curated static links.

### Fixed — Pull-to-refresh flicker
- Home `onRefresh` no longer `ref.invalidate(profileProvider)`. Added `ProfileNotifier.refresh()` (re-fetch in place) and `build()` watches only the tenant **id**, so a refreshed `Tenant` instance no longer resets the profile to `loading` and flashes the header.

### Added / Fixed — Sermon playback, upload & VOD quality
- **YouTube playback**: 70/78 sermons were YouTube URLs that `video_player` cannot play. Added `youtube_player_iframe` + `youTubeVideoIdFromUrl()`; YouTube sources now use an embedded player (fullscreen supported).
- **Audio sermons**: new AUDIO media type in Media Manager (`file_picker`, bytes-based) writing `sermons.audio_url`; the player gained a dedicated `just_audio` audio stage (artwork, seek, ±10 s, play/pause).
- **UPCI sample sermons** (`20261118`): replaced fake/dead sample rows (non-existent YouTube ids + rickroll) with 12 real, oEmbed-verified UPCI sermon videos.
- **Viewership**: `viewer_count` was never incremented. Added `sermon_views` + `record_sermon_view(uuid)` RPC (dedup 1/user/6 h) and the player records a view on open.
- **VOD → Cloudflare Stream**: `cloudflare-stream` gained `create_upload_url` (Direct Creator Upload) + `get_video`; new `VodUploadService` uploads and stores adaptive-HLS playback + auto thumbnail.
- **R2 master archive**: sermons are *also* written to R2 (`archive_url`) as the cheap master copy — CF Stream is only the playback layer, so the source media is always owned and re-encodable elsewhere.

### Fixed — HLS on web (Chrome/Firefox)
- Bundled **self-hosted `web/hls.min.js`** (satisfies the `'self'` CSP) + `video_player_web_hls`, so Cloudflare Stream live + VOD HLS now plays in the browser (previously Safari-only).

### Removed — Legacy MediaMTX backend
- No `church_stream_config` row selected it (31/31 `cloudflare`) and no server was ever deployed. Removed the enum value, `_createMediaMTXStream`, `mediamtxHost/Secret`, the admin backend selector, the `stream.churchonapp.com` hardcoded fallbacks, and `Env.liveStreamUrl`. **Cloudflare Stream is the single streaming backend.**

### Fixed — Live stream viewer & Kael contrast
- `LiveStreamScreen` now validates the stream URL (rejects empty/`/null/`/non-http), catches init errors, and shows a "Stream unavailable" + RETRY state instead of crashing. The stale `.../null/index.m3u8` row was closed.
- Kael chat: user bubble is now brand-yellow with `Colors.black87` text; suggestion chips use a dark translucent fill with white text (both were unreadable).

## Unreleased — 2026-09-08 (Cross-References, Parallel Reader, Streaming Consolidation)

### Added — Bible cross-references (finally real)
- **Root cause fixed**: `cross_references` was an empty shell — SELECT-only policy, no unique index, source-direction-only fetch, curated links bookmarked non-canonical book names (`Psalm` vs `Psalms`).
- **Migration `20260908_fix_cross_references_parallel_streaming.sql` (deployed)**: seeds ~68 curated cross-reference pairs (harmony `parallel`, OT→NT `prophecy`, classic `thematic` — incl. the 59 app-side `kLinkedScripture` links), unique index `ux_cross_references_pair`, authenticated INSERT policy, and reverse-row backfill so *either* side of a pair surfaces its counterpart.
- **`BibleVerseService.fetchCrossReferences` is now bidirectional**: selects both `source_book` + `target_book` embeds, `.or()` matches source OR target, reverse rows render the counterpart correctly.
- **Kael-AI fallback generator** (`generateCrossReferences`): when no DB refs exist the verse sheet asks Kael (`cross_ref` action), parses `BibleRef: Book C:V` lines, persists them idempotently via the new unique index + INSERT policy.
- **Related-passages canonical names**: `linked_scripture_data.dart` `_canonicalBookNames` (`Psalm→Psalms`) — the 59 curated RELATED PASSAGES links now surface and navigate on canonical book names.

### Added — Parallel Bible reader
- New `ParallelBibleScreen`: chapter-level comparison across 11 resolvable translations (KJV/WEB/ASV/BBE/YLT/DRA/Noyes/Tyndale/Webster/UKJV/MKJV), KJV base verse list, per-verse per-translation rows, FilterChip translation toggles (min 1 kept), working chapter-picker grid capped at the book's real chapter count.
- Route `/bible/:book/:chapter/parallel` registered; `columns` AppBar entry in the reader + "Open Parallel Reader" button in the verse sheet.
- Verse-sheet PARALLEL TRANSLATIONS widened from hardcoded `['kjv','web']` to `['kjv','web','asv','bbe','ylt']` (canResolve-filtered).

### Fixed — Streaming consolidated on Cloudflare
- `stream_admin_screen.dart` OBS ("Start with OBS") + schedule flows no longer use the legacy MediaMTX hardcoded path (`LiveStreamService.createStream` → `stream.churchonapp.com`). Both now call `UnifiedStreamService.createLiveStream` → real Cloudflare live input, and show a copyable RTMP URL + stream key dialog (OBS credentials). Studio path already used Cloudflare.
- Usage meter reads the unified service (single gate source); removed dead `liveStreamService`/`subscriptionService` usages.
- `live_streams.status` CHECK widened to include `'archived'` (cleanup inserts were failing 23514).

### Builds
- Fresh `flutter clean` + `pub get` → APK **v1.0.0+305** 212.7 MB (`build/app/outputs/flutter-apk/app-release.apk`, assembleRelease 1490 s) → AAB **v1.0.0+306** 123.8 MB (`build/app/outputs/bundle/release/app-release.aab`, bundleRelease 281 s).
- `flutter analyze`: **0 errors, 0 warnings** (2 pre-existing infos in tests). Key-flow smoke 5/5.

## Unreleased — 2026-09-06 (Payments, Dashboards, Profile)

**Full payment system repaired — documented in [PAYMENTS.md](PAYMENTS.md).**

### Fixed — Money movement
- **`lipila-webhook` was returning 502** (crashing before its handler ran), so no
  Lipila delivery was ever processed. Rewritten: dual auth (`?secret=` callback
  param OR Standard Webhooks HMAC), `referenceId`-first reference resolution,
  disbursement confirmations acked without creating a `coa_payments` row, and
  every delivery audited.
- **Audit logging was silently broken** — it wrote `changes`/`user_agent`
  columns that don't exist (`audit_logs` uses `details`), which is why zero
  webhook audit rows ever existed.
- **`profiles` has no `phone` column** (only `phone_number`) — every payout
  recipient lookup errored silently and returned null, breaking giving, ride,
  delivery and order payouts.
- **Treasurer-only recipients** — 21 of 30 churches have no treasurer phone and
  their giving hard-failed. New server-side chain: designated tithe leader →
  elected tithe role → `treasurer_phone` → `contact_phone` → `pastor_phone` →
  any leadership `phone_number` → **wait and retry (never failed, never lost)**.
- `lipila-collect` now writes Lipila-verified `settled` state + runs settlement
  on status polls (a lost webhook can no longer strand a payout), uses
  `check-status?referenceId=` as the primary status endpoint, and ships
  `?secret=` on the callback URL.
- Tithes honour the recipient the giver picks (Pastor / Bishop / Treasurer) via
  `payout_tasks.recipient_role`.
- Church auto-payout RPCs use the same chain (`church_recipient_phone()`).

### Fixed — Admin & config
- **Platform subscription rates now apply on save** — `remoteConfigProvider` +
  `platformSettingsProvider` are invalidated (RemoteConfig caches once per
  launch); blank-key/blank-value wipes prevented; non-numeric input rejected.
- **COA treasury MoMo number** — missions donations used the compiled-in
  `Env.coaTreasuryPhone`; they now use `platform_settings.coa_treasury_phone`
  (normalised to `260…`) with the env value as fallback only.

### Fixed — Dashboards
- **Driver dashboard** was fully broken: selected `profiles.avg_rating` /
  `driver_status` (neither existed), `ride_bookings` (no such table) and
  `deliveries.fee` (no such column). Now uses `get_user_avg_rating`,
  `ride_requests` and `delivery_requests`. Added `profiles.driver_status`.
- **Rider dashboard** queried `ride_bookings` → now `ride_requests`.
- **Writer dashboard** queried `news_articles` and `marketplace_products`
  (neither exists) → now `kingdom_news` (where the writer studio publishes) and
  real sales from `order_items`. `publishArticle` now sets `status='published'`.
- **Bookshop dashboard** queried `order_items.status` (doesn't exist) → units
  sold now filtered by the parent order status on `orders`.
- **Vendor dashboard** — Edit opens `PostProductScreen` in edit mode (was a
  "coming soon" toast), Edit Shop opens account settings, product images use
  `AppImage` instead of `via.placeholder.com`.

### Fixed — Profile tab (audited)
- All 33 navigation targets verified to resolve; no missing DB columns; role
  gating correct; activity/faith cards use real data. Removed unreachable
  `_showComingSoon` helper.

### Fixed — Kael & Connect
- Kael suggestion templates now show whenever the thread is empty (they were
  gated on `!snapshot.hasData`, but the stream emits an empty first frame).
- Klips: For You/Latest actually reorders; Amen/comment counts use atomic RPCs;
  comments sheet loads real `klip_comments`; Save persists to `saved_klips`.
- Feed: likes/comments now sync `social_posts` counters atomically.
- Communities: counts refresh after join/leave.

### Tests
- **Full suite green: 484 / 484** (was 477/7). Fixed stale tests for
  `admin_service` (role `inFilter`), `bible_verse_service` (VOTD from
  `bible_verses`; `postDailyVerse` is an intentional no-op) and
  `live_stream_service` (demo/placeholder streams deliberately removed).

---

## v1.0.0+296 — 2026-08-30 (Dashboards)

### Pastor Dashboard (professionalised)
- **Real "Sermons This Month"** — counts the `sermons` table (was `klips` short-videos); guarded fallback
- **Real average attendance** — total check-ins ÷ distinct service-days (was MTD raw count)
- **Engagement snapshot** — Visitors MTD, Salvations MTD, Follow-ups due (from `service_reports` + `pastoral_followups`)
- **Latest Service Report card** — attendance/offering/visitors/salvations of the newest report, tap → Service Reports

### Bishop / Apostle / Admin dashboards (professionalised)
- **Bishop Dashboard network attendance fixed** — sum of per-branch `attendance_mtd` snapshots (was wrongly `stats['members']`)
- **Presbytery drilldown fixed** — presbytery children now resolve their real branch snapshot (was null → zeroed stats)
- **Apostle Dashboard "Active Missions" fixed** — real `missions` (org RPC / table) instead of cargo `deliveries`
- **Leadership memos (real)** — new `leadership_memos` table (migration `20261004`, RLS org-scoped, bishop-authored), Bishop Hub streams them + **New Memo** composer (replaces hardcoded static row)
- **Link New Branch works** — Bishop Hub reuses the functional `LinkChurchSheet` (was a dead instructions dialog)
- **Admin Hub stat grid de-hardcoded** — removed fake 4,250 members / +12.5% growth / 1,205 live viewers; now real member counts + member-growth % + live-stream count
- **Church Auto-Payout screen role-guarded** — internal superadmin/coa_employee gate (was reachable by direct navigation)

---

## v1.0.0+296 — 2026-08-30

### New
- **Kael AI professional assistant** — conversation memory guidance in the system prompt, 20-message history sent to the model, auto-titled sessions ("New Chat" → first question), suggested prompt chips on first open, and a **New chat** action in the Kael chat screen
- **Kael real matchmaking opponent** — the "Kael AI steps in" PvP opponent now pre-computes its answers in ONE batched `quiz_answers` HF inference call (parsed JSON plan) instead of a random 65% coin-flip; falls back to simulation only if the call fails
- **Kael rate-limit retry UI** — Ask-a-Friend lifeline no longer burns budget on 429s (retry snackbar) and the results "Kael explains" sheet shows a friendly rate-limit message with a Retry button
- **PvP invite cron sweep** — `expire_all_stale_pvp_invites()` global sweep scheduled via pg_cron every 15 min (migration `20261003`); orphaned invites now expire + refund inviters even when neither player opens the app
- **Quick actions rebalanced** — Bible Study removed (already on the church hero card); added **Fasting**, **Life**, **Prayer Requests** (`/prayer-wall`) and **Testimonies** (`/testimonies`)
- **PvP invite watcher** — inviters auto-enter the arena the instant their friend accepts (fix: inviter previously never saw the game start); accepted-challenge push notification + `/quiz/invite/<id>` deep link; live status chips (PENDING/ACCEPTED/WON/LOST + score) and a SENT audit trail
- **Ask-a-Friend lifeline** — renamed from Ask-Pastor (friendly Bible-study-friend persona + icon)

### Fixed
- **Comments appear instantly** — optimistic comment insert (no profile-fetch delay before render), background enrichment, comment-count refresh
- **Prayer wall & testimonies avatars** — profile photo first, then email/Google photo fallback; live enrichment for old rows missing snapshots
- **Verse of the Day double marking** — redundant translation label suppressed when the preferred translation equals the auto KJV text; share copies the displayed text
- **Home top bar** — weather circle 56→48px + 6px gap so the more button never squashes on narrow screens
- **News white audit on home** — section hidden entirely when both feeds are empty; newspaper icon placeholder replaces blank white image boxes
- **Notifications route correctly** — full type→route map (pvp invite/result/match, chat, post, event, sermon, job, ride, order, wallet…), awaited read-marking
- **Head-to-head results UI** — premium YOU vs OPPONENT cards with avatars, church, wager badge, winner crown, verified scores in arena finish screen and results screen

## v1.0.0+277 — 2026-08-18

### New
- **KYC works on web** — `KycService` is now bytes-based (`submitDocumentBytes`/`submitSelfieBytes` + `EncryptionService.encryptBytes`); ID + selfie upload works identically on churchonapp.com and mobile
- **Spiritual Momentum forecast** rewritten with real logic (streaks, verse notes, daily challenges, attendance; 40/40/20 weighting + week-over-week velocity) — no more fake growth
- **Flyer Studio** can render a PNG, share it (share_plus), and POST it straight to Connect
- **Media Manager** routes uploads to real tables (klips, sermons, marketplace → R2 URL)
- **Member Live Heatmap** + **Prophetic Surveillance heatmap** now use real church/user location data

### Fixed
- **Livestream 500** — studio rebuilt on `UnifiedStreamService` with real Cloudflare live input + WHIP ingest; `whip_offer` Edge Function relay now POSTs SDP to the live input's `webRTC.url` (the api.cloudflare.com `/whip` endpoint doesn't exist)
- **Login redirect loop** (go_router pushReplacement + session flag)
- **Bookshop checkout crash** (missing `orders` table fixed)
- **Logistics Command** rewritten on the real `church_buses` table (tenant-scoped, live/offline detection)
- **Financial Stewardship report** de-faked (real month, no fake "VPS blockchain" badge/delay); **Export Data** all 10 types map to real tables
- **Schedule save RLS** (migration 20260916), **SOS manager** tenant name + external `tel:` + coa_employee RLS (20260917)
- **Church logo upload on web** (bytes → uploadBytes)
- **CI test gate** — `key_flows_smoke_test.dart` wrapped in `ProviderScope` (l10n regression)

### Data
- Duplicate Rock Of Ages tenant merged into the verified church (11 child rows repointed, backup kept in `_backup_dup_tenant_merge`); junk "Kabs" tenants deleted

### Infrastructure
- `flutter analyze`: **0 issues**
- Builds: AAB 121.8 MB + APK 210.0 MB (`v1.0.0+277`)

## v1.0.0+224 — 2026-07-29

### New
- AI Personalised Growth Forecast moved from Home to **Profile tab** (Faith Metrics section)
- App icons generated (adaptive icon via flutter_launcher_icons)

### Fixed
- **Social posts**: Users without display name now fall back to "Member" instead of blank
- **Recommendation carousel**: Navigation to events/prayer-wall/marketplace no longer crashes
- **Bible quiz**: Black screen after quiz completion fixed (Navigator.pop root navigator issue)
- **Kael AI chat**: ByteStream parsing fixed for AI responses
- **Email login**: Crash on successful sign-in fixed (UUID 'unknown' → null-safe login_history inserts)
- **Home screen**: Top nav bar overlap between church name and weather/bell icons resolved
- **AI Momentum badge**: Text overflow on momentum label fixed
- **Driver onboarding**: Phone column reference corrected; number plate now uppercase-enforced
- **Phone column**: 6 files updated to use correct column name across admin/service screens

### Changed
- Kingdom-prefixed features renamed (25+ files): KingdomLifeHub→LifeHub, KingdomNews→News, KingdomRadio→Radio, KingdomEvents→EventsList, KingdomMap→Map
- Events quick action on home screen now navigates to EventsScreen

### Performance
- Removed deprecated `SystemUiMode.edgeToEdge` API (Google Play compliance)
- Bitmap downsampling (`memCacheWidth`/`memCacheHeight`) added to 18+ CachedNetworkImage usages
- R8 full mode verified active (minify + shrink resources on)

### Infrastructure
- Full git recovery: 710 files committed (161K insertions), pushed to origin/main
- .gitignore updated with key.properties, temp files, build artifacts
- `flutter analyze`: **0 issues**
- Build: APK + AAB v1.0.0+224 (AAB 116 MB)

## 2026-09-19 — Maps, navigation, dashboards, streaming, stories, Kael, notifications (v1.0.0+331/+332)

**Maps**
- Southern Africa z15 PMTiles (ZM+ZW+MW+MZ) cut from the Protomaps planet and published to `https://maps.churchonapp.com/region-zm-zw-mw-mz.pmtiles` (CORS `*`); old `zambia`/`zimbabwe` tiles deleted.
- POI/business layer (Overpass nearby search + basemap POI symbols) and crowd-sourced traffic (own driver speed heartbeats → ~200 m anonymised segments).
- >300 MB R2 uploads must use the **S3 API** (dashboard caps at 300 MB; wrangler crashes on Windows with large files).

**Navigation**
- Real turn-by-turn: OSRM `steps`+`annotations`, typed `RouteStep`s, snap-to-route controller, next-maneuver banner with live countdown + ETA, off-route auto-reroute, spoken maneuvers at ~400/150 m and at the turn, persistent mute, route-steps sheet.

**Dashboards**
- Bishop = organisation oversight with real RPC rollups and charts; Pastor = single branch. Duplicate tiles removed; duplicate "Secure Leadership Memos" fixed; bishops no longer routed to the basic admin hub.

**Streaming**
- R2 archive before input teardown; in-app replay of `archive_url` with LIVE→REPLAY; provider-neutral tenant config; paid quality 360p→720p; `church_live_status` upsert (fixes 23505); WHIP SDP `v=0` fix.
- "Unavailable/offline/invalid link" regression fixed via automatic `refresh_live_input` repair + auto-retry + state-aware copy. Real viewer count, live verse overlays, speaker details + editable caption, marquee ticker, projector/big-screen, QR share, cast + encoder/drone panels. Live chat contrast fixed.

**Stories** — durations (24 h/1 week/1 month/custom ≤1 year), reactions, archive, highlights, text-overflow fix.
**Kael** — non-dismissing sheet with selectable text, COPY/COPY ALL/REGENERATE; "Draft with Kael" on posts, products, klips, stories, events.
**Bookshop** — 42P17 fixed, close crash fixed, searchable staff picker, searchable lists, seamless tenant switching, marketplace cross-listing, order status machine, low stock, sales summary, CSV export.
**Quiz** — superadmin/COA tournament admin (custom seasons, prizes, publish/feature/cancel), awards ledger, trackable promo codes awardable to any user.
**Verse of the Day** — 458 curated KJV verses, deterministic 458-day rotation, 201-verse offline fallback; branded in-Flutter stream posters + logo default thumbnail.
**Notifications** — FCM payload converted to snake_case (camelCase was silently ignored → wrong default channel → no lock-screen sound), channels/aliases expanded, auto-push added for previously silent types.
**Edge Functions** — all 31 audited; `export-user-data`, `export-church-data`, `delete-account` now wired into the app; server-only and ops functions left alone.
**Release** — APK +331 / AAB +332 on R2; all superseded builds pruned (11 APKs + 7 AABs); web redeployed.

- **Session 2026-09-22/23 - Payments ported from chisomo, ticketing v2, worship setlists, and a long tail of production bug fixes**:
  - **Payments (ported from `chisomo_flutter`)**: adopted its in-flight payout reconciliation + retry/backoff (`reconcileInFlightPayouts()` in `_shared/settlement.ts`), a **platform-fee sweep ledger** (`sweepPlatformFees()`, wired into `lipila-settle` + `lipila-webhook` payout branch, uses `coa_settlement_phone`), **pledge dunning** (`_shared/dunning.ts` `chargeDuePledges()` - pre-creates pending `coa_payments` + `?secret=`), a leader **Church Earnings** screen (`get_my_church_earnings`) and an admin **Platform Fee Ledger** screen (`get_platform_fee_summary` + `fee_sweeps`). Migrations `20261227` + `20261228` applied; `lipila-settle`/`lipila-webhook` redeployed. churchonapp invariants preserved (client never picks payer/payee/amount; pre-created anchors; no `coa_payments` from payout webhooks; `details` jsonb; `phone_number`; `FeeConfig.payoutNet()`). Skipped: chisomo's PDF receipt builder (we have `receipt_service.dart`) and card collections (we have `lipila-card-collect`).
  - **Pro Business Meeting payments/entitlement (`20261221`)**: the generated migration was rewritten against the REAL schema - `meeting_subscriptions` is **user-scoped** (`user_id, plan_type, start_date, end_date, is_active, payment_ref`), not tenant-scoped, and `coa_payments` has **no `tenant_id`** (tenant lives in `metadata`). Now live: `meeting_entitlement`, `request_meeting_subscription` (server-derived price from `platform_settings`: 150/1500 + 30% COA cut), `activate_meeting_subscription` (requires a confirmed `coa_payments`), `get_meeting_admin_report`. Closes the client-side activation bypass.
  - **Event ticketing v2 - Ticketmaster-grade (`20261229_event_ticketing_v2.sql`, applied)**: `event_ticket_tiers`, `event_ticket_orders`, `event_tickets`, `event_ticket_refunds`, `event_ticket_waitlist`, `event_ticket_audit`; RPCs `get_event_ticket_inventory`, `reserve_event_tickets` (**row-locked atomic decrement, rejects overselling, idempotent by payment_ref, anchored on a confirmed `coa_payments` with amount >= total**), `validate_event_ticket` (used-once, idempotent), `refund_event_ticket`, `transfer_event_ticket`, `cancel_event_tickets`, `join_event_waitlist`, `is_event_host`; trigger auto-confirms pending orders when the anchor settles. UI: tier CRUD, buy screen with live "N left", **QR e-ticket** (`event_eticket_screen.dart`) with share/copy/receipt/transfer/host-refund, `my_tickets_tab` status list, and a **camera QR check-in scanner** (`event_ticket_scanner_screen.dart`) with manual-code fallback. Routes still to add: `/ticket/:id`, `/events/:id/tickets`, `/events/:id/manage-tickets`.
  - **Worship setlists 404 (`20261226`)**: `public.worship_setlists` **never existed** (`to_regclass` -> NULL) so every read 404'd. Created it with the columns the client expects (`id, tenant_id, title, song_ids uuid[], service_date, created_by, created_at, updated_at`), tenant-scoped SELECT via `get_my_tenant_id()`, leadership-only writes via `can_manage_worship_setlists()` (`SET search_path = public`, `REVOKE ... FROM anon`), touch trigger, realtime publication. **Retry-spam root cause**: Riverpod 3's `ProviderContainer.defaultRetry` retries a failed provider **up to 10x with backoff** - that's why one missing table produced ~10 identical GETs. Fixed with `retry: (_, __) => null` on `setlistsStreamProvider` + a manual RETRY.
  - **`verse_notes.is_liked` (42703, `20261224`)**: real columns are `id, user_id, translation_id, book_id, chapter, verse, note, is_bookmark, is_favorite, tags, created_at, updated_at` - `is_liked` was genuinely absent, breaking both fetch and `setVerseFlag`. Added it (`NOT NULL DEFAULT false`) + index.
  - **Web CSP blocked `blob:`**: `connect-src 'self' https: wss:` made picked-file -> bytes -> R2 fail on web (`Could not load Blob from its URL`). Fixed in `web/index.html` **and** `web/_headers`: `connect-src` gained `blob: data:`, added `worker-src 'self' blob:`, `img-src`/`media-src` gained `blob:`. Not loosened to `*`.
  - **`getLostData()` UnimplementedError on web**: the only call site was KYC capture (`kyc_verification_screen.dart`); now `if (kIsWeb) return;` guarded.
  - **MFA TOTP disabled (422 `mfa_totp_enroll_not_enabled`)**: client now throws a typed `TotpUnavailableException` and the setup screen hides the enable action with a clear message. **Superadmin must enable TOTP in Supabase Dashboard -> Authentication -> Multi-Factor Auth (cannot be done from code).** RESOLVED 2026-09-30: TOTP confirmed already enabled in the dashboard (MFA on, TOTP on, max 10 factors) - see the 2026-09-30 entry above.
  - **Other production fixes**: recorded-service sermons (dead Cloudflare **live-input** manifest returns HTTP 204 after a broadcast -> `manifestParsingError`; migration `20261220` adds `recording_hls_url` + `playable_recording_url()`, sync deletes unplayable rows, player falls back stored -> CF video manifest -> R2 archive); `profiles_tenant_id_uuid_fkey` repointed to **`tenants(id)`** (was `churches(id)`, which made **bookshop entity selection** fail with 23503); `orders` **42P17** RLS recursion fixed (`20261223`); live viewer `NaN ~/` crash (`live_stream_screen.dart:363` `value.aspectRatio` = 0/0 before first frame) + null-check spam (`stream_projector_screen.dart:55`) + archive-guard on live streams; dead Unsplash sample posters removed (`20261225`); audio artwork no longer calls `path_provider` on web; `daily_bible_verses` ordered by `created_at`; stale-ride auto-clear; geocoding URI builder; ref-after-dispose in tenant selection.
  - **Releases**: APK **v1.0.0+341** (221.6 MB) / AAB **v1.0.0+342** (127 MB) on R2 (`builds/latest/` + versioned + `latest.json`), superseded builds pruned each time. Web redeployed repeatedly (latest `524c0739.churchonapp.pages.dev`).
  - **Ops note**: `wrangler r2 object put` crashes on Windows for files >~250 MB (libuv assertion) and the Cloudflare dashboard caps uploads at 300 MB - use the **S3 API (SigV4 PUT)** for large objects (this is how the 1.4 GB regional PMTiles was published).
