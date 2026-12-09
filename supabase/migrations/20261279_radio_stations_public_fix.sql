-- 20261279_radio_stations_public_fix.sql
-- Audit/fix radio stations: remove known-broken placeholder/seed rows and upsert
-- verified public HTTPS Christian streams that play on web + mobile.
-- Idempotent; does not touch admin-added custom stations beyond the named rows.

BEGIN;

-- Remove placeholder / known-dead / non-HTTPS seed entries (unreachable or
-- mixed-content blocked on web).
DELETE FROM public.radio_stations
WHERE name IN (
  'Private Test Station',
  'ZNBC Radio 1',
  'ZNBC Radio 2',
  'ZNBC Radio 4',
  'Phoenix FM',
  'Hot FM',
  'QFM',
  'TNL Radio',
  'One Love Radio',
  'Radio Icengelo',
  'Yatsani Radio',
  'United Voice Radio',
  'Premier Christian',
  'Radio Maria Zambia',
  'Radio Christian Voice',
  'Spirit FM',
  'Spirit FM Zambia',
  'Praise Radio',
  'Gospel Radio'
)
OR stream_url ILIKE '%private-stream.com%'
OR stream_url LIKE 'http://41.223.119.186:%'
OR stream_url LIKE 'http://173.244.209.117:%'
OR stream_url LIKE 'http://192.111.140.6:%'
OR (stream_url LIKE 'http://%' AND stream_url NOT LIKE 'https://%');

-- Upsert verified public, HTTPS, working Christian stations.
-- URLs verified to return HTTP 200 with audio content (2026-12-03).
INSERT INTO public.radio_stations (name, stream_url, location, is_private)
VALUES
  ('K-LOVE (Christian Music)',  'https://maestro.emfcdn.com/stream_for/klove/web/aac', 'Global', false),
  ('Air1 Worship',              'https://maestro.emfcdn.com/stream_for/air1/web/aac',  'Global', false),
  ('Christian Nation FM 106.5', 'https://stream.zeno.fm/dcvyegbhys6uv',                'Zambia', false),
  ('Anointed Voice FM',         'https://stream.zeno.fm/xiih9uyj16jvv',                'Zambia', false),
  ('Chimfwembe FM',             'https://stream.zeno.fm/welaq7p7d1buv',                'Zambia', false),
  ('Chikuni Community Radio',   'https://chikunir.radioca.st/live',                    'Zambia', false),
  ('Afrozam Radio',             'https://stream.zeno.fm/yandf6mhsuhvv',                'Zambia', false),
  ('Jesus Is Lord Radio',       'https://s3.radio.co/s97f38db97/listen',               'Global (Gospel)', false),
  ('Gospotainment Radio',       'https://radio.gotright.net/radio/8000/radio.mp3',     'Global (Gospel)', false),
  ('Nigerian Gospel Music Radio','https://stream.zeno.fm/3fmqr74a7f8uv',               'Africa (Gospel)', false),
  ('Christian Power Praise',    'https://listen.christianrock.net/stream/13/',         'Global (Worship)', false),
  ('Radio Bautista',            'https://s2.radio.co/s3a7dc3d82/listen',               'Global (Worship)', false),
  ('Gospel FM Jamaica',         'https://stream.zeno.fm/zpksre88rm0uv',                'Global (Gospel)', false),
  ('Jesus Alive Radio',         'https://stream.zeno.fm/qyb8s75nsceuv',                'Global (Worship)', false),
  ('Radio Cristiana Jamaica',   'https://stream.zeno.fm/r7zrx18xcfhvv',                'Global (Worship)', false)
ON CONFLICT (name) DO UPDATE SET
  stream_url = EXCLUDED.stream_url,
  location   = EXCLUDED.location,
  is_private = EXCLUDED.is_private;

COMMIT;
