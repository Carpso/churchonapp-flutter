-- ============================================================================
-- 20261277_notification_pref_channel_ids.sql
--
-- The notification preference toggles stored legacy ids (`coa_klips`,
-- `coa_chat`, …) while the Android channels (and the push sender) use the
-- `_v2` ids (`coa_klips_v2`, `coa_chat_v2`, …). Nothing could ever match a
-- toggle to a delivered push, which is one of the two reasons the toggles did
-- nothing. This moves existing rows onto the real channel ids.
--
-- `weather` is kept as-is: weather warnings are not an Android channel, they
-- are a separate alert type keyed by that preference.
-- ============================================================================

WITH mapping(old_id, new_id) AS (VALUES
  ('coa_announcements', 'coa_announcements_v2'),
  ('coa_chat',          'coa_chat_v2'),
  ('coa_posts',         'coa_posts_v2'),
  ('coa_payments',      'coa_payments_v2'),
  ('coa_events',        'coa_events_v2'),
  ('coa_prayers',       'coa_prayers_v2'),
  ('coa_testimonies',   'coa_testimonies_v2'),
  ('coa_klips',         'coa_klips_v2'),
  ('coa_fasting',       'coa_fasting_v2'),
  ('coa_live_stream',   'coa_live_stream_v2')
)
INSERT INTO public.notification_preferences (user_id, channel_id, enabled)
SELECT p.user_id, m.new_id, p.enabled
  FROM public.notification_preferences p
  JOIN mapping m ON m.old_id = p.channel_id
ON CONFLICT (user_id, channel_id) DO NOTHING;

DELETE FROM public.notification_preferences
 WHERE channel_id IN (
   'coa_announcements', 'coa_chat', 'coa_posts', 'coa_payments', 'coa_events',
   'coa_prayers', 'coa_testimonies', 'coa_klips', 'coa_fasting', 'coa_live_stream'
 );
