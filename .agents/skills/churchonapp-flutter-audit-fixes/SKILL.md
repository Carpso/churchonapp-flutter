---
name: churchonapp-flutter-audit-fixes
description: "Use when auditing and fixing Church On App Flutter flows end-to-end. Triggers: audit/fix Bible, finance/giving, marketplace checkout, notifications, Kael chat, ride/map, profile/member card, Klips, web auth/PKCE, UI/UX polish, post-payment safety, and Cloudflare web deploy after build."
metadata:
  author: churchonapp
  version: "1.0.0"
---

# Church On App Flutter Audit/Fix Playbook

## Non-negotiables (from AGENTS.md)
- Do not build APK/AAB unless the user explicitly asks to build the release.
- After every web build, deploy to Cloudflare Pages (`web/functions` must be copied into `build/web/functions`; deploy with `--cwd build/web`).
- Do not delete features. Fix only the reported/audited scope.
- `ErrorWidget.builder` must return a small bounded widget (never Scaffold/MaterialApp).
- Riverpod family keys must have value equality (no raw Map/List/Set keys).
- Client never decides who gets paid/how much; money movement stays server-anchored.

## Audit workflow
1. Reproduce from code path (screen -> provider/service -> RPC/Edge Function/table).
2. Fix root cause, not symptom. Keep changes scoped.
3. Run `flutter analyze --no-fatal-infos --no-fatal-warnings` on touched files.
4. For web: `flutter build web --release --dart-define=FLUTTER_WEB_CANVASKIT_URL=` then deploy.
5. Record what was fixed, what was verified, and what still needs real-device/E2E.

## Real fixes applied (this audit wave)
- **Web/auth**: public web routes bypass splash/tenant hang; web initial route preserves browser URL; Supabase web `detectSessionInUri: false` with manual `getSessionFromUrl()` and stale PKCE code-verifier errors downgraded as non-fatal.
- **Church Social/profile**: real names via safe `get_public_profile_cards` RPC (id/full_name/avatar_url/role) with fallback; Friends feed uses real `user_follows`; canonical post deep links; create-post image flow bytes-based.
- **Bible**: reader settings persisted (font/translation/dark/red letters), KJV offline download-all progress UI, resilient per-book download, polished reader UI, parallel/deep-study/devotions/memory/verse-of-day dark-mode/UX/garbled-text fixes.
- **Finance/Give**: group giving uses resolved collection recipient RPC/fallback chain, post-payment logging/recording wrapped safely with refs, QR/ref-code fixes, wallet top-up validation/feedback/refresh, buy-coins/pledge post-payment safety, giving history completed-only totals.
- **Marketplace**: atomic/idempotent `create_marketplace_order` RPC (validates active items/prices/stock, inserts order/items/purchases, decrements stock; idempotent by payment_reference), RPC-first client with narrow missing-RPC fallback, checkout preflight/double-submit/polling/retry fixes, cart persistence.
- **Notifications**: no mass-read on init, OS permission status/action in preferences, FCM type->channel mapping aligned, startup pre-prompt only when needed.
- **Kael**: stop-generating, preserve partial streamed answer on stop/error, regenerate deletes old assistant only after success, assistant save retry with clear error.
- **Ride/map**: geocode race/duplicate tracking guards, resume active ride/delivery, `/track/:id` deep route, tracking keeps running when profile temporarily null.
- **Profile/Klips**: member card uses canonical `membership_id` (self-heals), QR encodes member code, profile sections reorganized; Klips create/mute/share UX fixes.
- **Pastor dashboard**: premium command-center layout, responsive KPI/charts/actions, care queue priority, section hierarchy, garbled-text cleanup.

## Verification standard
- Passed: `dart analyze --no-fatal-infos --no-fatal-warnings` for touched files (and targeted presentation batches).
- Passed: web builds + Cloudflare Pages deploys.
- Not run: real-device/E2E (payments, camera/QR, background audio, offline downloads, push delivery on device, live ride tracking). Report this honestly.
