---
name: churchonapp-pastor-dashboard
description: "Use when auditing, redesigning, or fixing the Church On App pastor/admin dashboard UI/UX in Flutter. Triggers: pastor dashboard, church command center, ministry overview, care queue, giving/attendance dashboard cards, quick actions layout, responsive admin dashboard polish."
metadata:
  author: churchonapp
  version: "1.0.0"
---

# Church On App Pastor Dashboard

## Goal
Make the pastor dashboard feel like a premium church management command center: clear hierarchy, calm but authoritative visual design, actionable metrics, and responsive layouts for mobile/tablet/web.

## Rules
- Do not delete ministry features or routes; reorganize and clarify them.
- Keep data real. Never fake metrics; when a source is unavailable show an explicit unavailable note.
- Preserve existing Riverpod/Supabase patterns and tenant scoping.
- Keep `ErrorWidget.builder` bounded (see AGENTS.md) and avoid full-screen widgets inside slivers/lists.
- Use `AppImage` for remote images and existing theme/color tokens where possible.

## UI/UX Pattern
1. **Hero/command header**: greeting + scope + key context (members/sermons/follow-ups), premium gradient, no clutter.
2. **Care queue first**: people-to-see-today before charts when pastoral follow-up exists.
3. **Section headers**: title + short subtitle + icon for each major block.
4. **Responsive layout**:
   - Wide (`>=980`): two-column content (charts side-by-side, people/actions split).
   - Narrow: single column with clear spacing.
   - KPI grid adapts (4 columns on wide desktop, 2 on smaller widths).
5. **Action groups**: group quick actions by ministry workflow (Broadcast & Services, People & Care, Finance & Reporting, Governance). Use card tiles with icon badge, title, outcome-oriented subtitle, chevron.
6. **Trust/clarity**: month-to-date labels, explicit empty states, retry/refresh, sign-off/verification messaging.
7. **Polish**: consistent radii/shadows/borders, no garbled characters, no dead buttons, no duplicate headings.

## Files
- Main screen: `lib/features/admin/presentation/pastor_dashboard_screen.dart`
- Route: `lib/core/routes/app_router.dart` (`/pastor-dashboard`)
- Related real-data providers/services: `lib/features/admin/data/care_service.dart`, `lib/features/admin/data/organization_service.dart`, `lib/features/finance/data/finance_service.dart`.

## Verification
- `dart analyze lib/features/admin/presentation/pastor_dashboard_screen.dart`
- Then run project analyze/build relevant to touched scope.
- For web changes, build and deploy web per AGENTS.md.
