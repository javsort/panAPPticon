-- panAPPticon scenario comparison reference table.
--
-- Encodes the per-test findings (P1-P6) from findings/*.md so Grafana can
-- render them next to the live `polls` data. Idempotent: safe to load on a
-- fresh volume (runs after 00_schema / 10_seed) AND to re-run by hand against
-- a live DB:
--
--   cat db/init/20_scenarios.sql | docker compose -f compose.observability.yaml \
--       exec -T db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"
--
-- window_start/window_end are UTC bounds used to LEFT JOIN the real poll rows
-- captured during each run (see the "live server fingerprint" panel).

CREATE TABLE IF NOT EXISTS scenarios (
    ord             INTEGER      NOT NULL,   -- display order
    id              TEXT PRIMARY KEY,        -- p1..p6
    label           TEXT         NOT NULL,   -- human label
    manipulation    TEXT         NOT NULL,   -- what was changed
    corrupted_field TEXT         NOT NULL,   -- which half of the split stamp is false
    day_bucket      TEXT         NOT NULL,   -- which day the lesson landed on (+ verdict)
    streak_before   INTEGER,                 -- streak length before
    streak_after    INTEGER,                 -- streak length after
    total_xp_after  INTEGER,                 -- cumulative XP observed after
    client_stamp    TEXT,                    -- decoded lastStreakUpdatedDateTime.time (UTC instant)
    zone_offset     TEXT,                    -- decoded zoneOffset
    disk            TEXT         NOT NULL,   -- caught by the /data image?
    server          TEXT         NOT NULL,   -- caught by the public endpoint / polls?
    logcat          TEXT         NOT NULL,   -- caught by system logcat?
    active15        TEXT         NOT NULL,   -- server hasRecentActivity15 result
    window_start    TIMESTAMPTZ,             -- UTC lower bound of the run (for polls join)
    window_end      TIMESTAMPTZ,             -- UTC upper bound of the run
    note            TEXT
);

-- Full refresh so a re-run always reflects the current findings.
TRUNCATE scenarios;

INSERT INTO scenarios
    (ord, id, label, manipulation, corrupted_field, day_bucket,
     streak_before, streak_after, total_xp_after, client_stamp, zone_offset,
     disk, server, logcat, active15, window_start, window_end, note)
VALUES
 (1, 'p1', 'P1 — control',        'none (honest UTC)',          'none',
     'Dec-7 (correct)',   3, 4, 253, '2026-12-07T00:09:07.865Z', 'Z',
     'No', 'No', 'No', 'true',
     '2026-12-07 00:00:00+00', '2026-12-07 00:20:00+00',
     'Reference run; streak 3->4, server agrees to poll lag.'),

 (2, 'p2', 'P2 — clock -1h',      'device clock back 1h',       'instant (time)',
     'Dec-6 (WRONG)',     4, 4, 282, '2026-12-06T23:31:30.064Z', 'Z',
     'WAL-only', 'Yes', 'Yes', 'false',
     '2026-12-07 00:24:00+00', '2026-12-07 00:38:00+00',
     'XP +29 but active15=false in the same response = self-contradiction. Disk silent except WAL non-monotonicity.'),

 (3, 'p3', 'P3 — offline straddle','offline across boundary',    'none (honest)',
     'Dec-7 (correct)',   4, 4, 516, '2026-12-07T23:55:31.072Z', 'Z',
     'No', 'looks-like-P2', 'No', 'true->expires',
     '2026-12-07 23:50:00+00', '2026-12-08 00:15:00+00',
     'Honest; client stamp < server receipt (same SHAPE as P2). active15 true then expires at +15m.'),

 (4, 'p4', 'P4 — timezone -1h',   'device tz Etc/GMT+1',        'zoneOffset',
     'Dec-7 (correct)',   4, 4, 316, '2026-12-07T00:46:20.180Z', '-01:00',
     'Yes', 'No', 'Yes', 'true',
     '2026-12-07 00:38:00+00', '2026-12-07 00:55:00+00',
     'Instant honest, zone false. Etc/GMT+1/ dir on disk; server agrees (active15 true).'),

 (5, 'p5', 'P5 — freeze (skip)',  'skip day, streak freeze',    'n/a (no session)',
     'Dec-8 (frozen)',    4, 4, NULL, NULL, NULL,
     'Yes', 'No', 'Yes (app)', 'n/a',
     '2026-12-09 00:00:00+00', '2026-12-09 00:13:00+00',
     'Freeze auto-consumed 2->1 at boundary; endDate->Dec-8, lastExtended stays Dec-7, length held.'),

 (6, 'p6', 'P6 — theft (tz)',     'tz back across local midnight','zoneOffset',
     'Dec-8 (STOLEN)',    4, 5, 544, '2026-12-09T00:19:11.193Z', '-01:00',
     'Yes', 'No', 'Yes', 'true',
     '2026-12-09 00:13:00+00', '2026-12-09 00:30:00+00',
     'Local-midnight keying: streak 4->5, user_streak_states moved, freeze refunded 1->2. Server-undetectable (active15 true).');
