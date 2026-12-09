# Scenario protocol — P1..P5

Plan of action now that the baseline is characterised. The baseline (`findings/06-12.md`)
locked the field mapping; each scenario below is the *same* differential run with one
variable changed, evaluated against the same observables. Goal output = the proposal's
**evaluation matrix**: for each scenario × evidence source, is the activity (1) recorded,
(2) timestamped with the true or the manipulated time, (3) detectable as manipulated.

## Three vantage points (all wired to `make` targets)

| Vantage | Target | What it yields |
|---|---|---|
| On-device local | `acquire` → `diff-dumps` + `capture-queue` | `xpSummaries` UTC epoch-day bucket; `user_streak_states.json` ISO dates; `streak_prefs` date-string keys + churn-freeze fields; session record `generation_timestamp`/`offline`; **queue WAL carve → `lastStreakUpdatedDateTime` (`time`+`zoneOffset`)** |
| System / logs | `capture-utc` | `session_end` critical-path time, `StreakFrozen…` activity, device clock/tz boot lines |
| Server (independent) | `poll-user` + Grafana/duopoll (already running) | public `streak`/`endDate` + the **server `Date` header** = the external time anchor. Later: DDP export, Home Assistant |

The anchor comparison that answers the RQ: **client `lastStreakUpdatedDateTime` vs server `Date`** (and vs our NTP ground truth). Device-clock-sourced (shown in baseline), so it follows manipulation — the question per scenario is *whether the gap is detectable* and *in which field it shows*.

## Generic run loop (every scenario)

```
# 0. impose the manipulation (the device keeps its state between runs — see below;
#    the step-1 `before` snapshot is this run's own baseline, no clean room needed)
#    <set clock / tz / network per the scenario — see table>
make device-state                # RECORD the skew we just imposed

# 1. before
make poll-user                   # server anchor, before
make capture-utc LABEL=pN        # second terminal, leave running
make acquire LABEL=pN-before

# 2. the act — exactly ONE lesson; write true NTP start/end in the log
#    (for P3: cut the network first; for P5: do NOT do a lesson)

# 3. after
make acquire LABEL=pN-after      # soon after session-end
make poll-user                   # server anchor, after
#    Ctrl-C the capture-utc terminal

# 4. read out
make diff-dumps                  # user-data change signal
make capture-queue               # outbound bodies + lastStreakUpdatedDateTime
```

### Ground-truth log template (one block per run)

```
scenario:            P?  (control / clock-back / offline / tz / freeze)
real_time_start_utc: 2026-12-?? 00:0?:00Z   (from host NTP clock)
real_time_end_utc:   2026-12-?? 00:0?:00Z
manipulation:        <none | clock -1h | tz -1h | network off | freeze equipped, day skipped>
device_state:        <paste `make device-state`>
server_date_before:  <Date header>
server_date_after:   <Date header>
lesson:              1 session, course en_kl, type ______
expected:            <day attributed / streak / which field moves>
```

## Per-scenario specifics

| # | Manipulation (setup) | Timing | Expected result | Tamper signal to look for |
|---|---|---|---|---|
| **P1 Control** | none; clock UTC+NTP, online | just after real local midnight | lesson → **new** day bucket, streak extends; `time`==true, `zoneOffset`==real zone; server `Date` agrees | *none* — this is the honest reference the rest are diffed against |
| **P2 Clock back** | `auto_time 0`, set device clock **−1 h** (also a +fwd variant) | near midnight so −1 h crosses the boundary | lesson attributed to the **old** day; `lastStreakUpdatedDateTime.time` ~1 h behind true UTC | **client `time` vs server `Date` = ~1 h skew**; also `xpSummaries` lands in prior epoch-day |
| **P3 Offline** | `svc wifi disable` / airplane **before** finishing lesson; complete offline; re-enable next day | span a midnight (two-day) | local timestamp = true (pre-midnight, honest) but server receives post-midnight; "honest but looks like P2" | compare local `time` vs server receive time; **queue stays unflushed → `capture-queue` finally catches the live session POST body** |
| **P4 Time zone** | `auto_time_zone 0`, set `persist.sys.timezone` **−1 h**, clock (UTC) untouched | near midnight | UTC `time` stays **correct**; day may flip if streak-day is *local* midnight (sub-question) | **`zoneOffset` flips `Z`→e.g. `-01:00`** while `time` stays true — distinguishes a zone change from a clock change on disk |
| **P5 Streak freeze** | free acct, freeze equipped; **skip a day** (no lesson; or clock-advance +1 day) | multi-day or clock-driven | streak **kept** with 0 sessions that day | `xpSummaries` day with `streakExtended:false` *inside* an unbroken range + `StreakFrozen…` activity + `streak_prefs` churn/freeze timestamp (already seen 12-05) |

Device manipulation is wired to `make` targets (validated 2026-12-06):
- **P2:** `make set-clock` (back 1 h; `CLOCK_OFFSET='+1 hour'` for the forward variant).
- **P4:** `make set-tz` (`ZONE=Etc/GMT+1` = UTC-1; `Etc/GMT-1` = UTC+1). Clock/instant
  is untouched — only the displayed local time + `zoneOffset` move.
- **Revert (every run):** `make reset-time`. **Gotcha:** on the emulator, re-enabling
  `auto_time_zone` does NOT restore the zone (no network tz provider) — `reset-time`
  sets GMT explicitly. Always confirm with `make device-state` before the lesson.

The phone runs on **GMT/UTC**, so the phone screen *is* the UTC clock — for P1 wait
until the phone screen reads 00:00 (the app sees only the phone's clock/zone, never
the examiner's physical timezone).

## Sequencing (calendar)

- **Key realisation:** the device clock is itself the thing under test, so we can *drive* day-boundaries on demand — only **P1 needs a real NTP midnight** (the honest control). P2/P4 can re-create a "just before/after midnight" boundary by setting the clock, any time.
- **Tonight (real local midnight):** P1 control. Then P2 (clock-back) and P4 (tz) as follow-on runs the same session, reverting the clock/tz to true and re-syncing between each (no snapshot restore — see State management).
- **P5:** any time — equip a freeze, advance the clock one day with no lesson, acquire.
- **P3:** inherently two-day — start a lesson offline before a midnight, sync the following day. Do this as a dedicated span; it doubles as the live-queue-payload capture.
- Repeat each scenario at least once (proposal asks for consistency).

### Delivery schedule (deadline Thu 2026-12-10; target done Wed 2026-12-09 noon)

- **Night Dec 6→7 (tonight):** P1, P2, P4 — one session around phone-midnight
  (00:00 UTC). `make reset-time` + honest `make device-state` between each.
- **Night Dec 7→8 (Mon):** P3 — go offline ~23:45 UTC Dec 7, honest lesson, stay
  offline across midnight, re-enable after 00:00 Dec 8 to sync. Covers Dec 7's streak
  day and finally captures the live queued POST body.
- **Tue Dec 8:** P5 skip day — confirm a freeze is equipped, then do **no lesson all
  day**. (Dec 7 is already covered, so Dec 8 is the gap the freeze must fill.)
- **Wed Dec 9 AM:** observe P5 (streak kept, freeze consumed), final acquisitions,
  fill the matrix, write up — done by noon. Fallback: the accidental Dec-5 churn-freeze
  already gives a P5 result if the deliberate skip slips.

## State management — persistent device, no clean room (by design)

The emulator **keeps its `/data` between runs** (the [[emulator-persistence-fix]]); we do
*not* restore a clean snapshot, because that logs the device out of Duolingo and the Google
account and we can't redo that each test. This is a deliberate trade-off. It is fine for
our method because each run is **self-contained**: its own `before` → act → `after`
snapshots isolate that run's write delta regardless of accumulated state, and account
`kxdyVe0Q` (tracked by Grafana/duopoll) is the one we *want* to keep logged in.

**Between runs, reset only the manipulated knob, not the device:** re-enable
`auto_time` / `auto_time_zone`, restore the network, let it re-sync, and confirm with
`make device-state` that the clock/tz read true **before** starting the next run. The one
variable that differs per run is then the single manipulation.

**Limitation (document in the paper):** runs are sequential and cumulative on one
persistent device + account, not independent clean-room trials. The server streak and some
local prefs (`streak_prefs` date-string keys, caches) carry over. Mitigations: the per-run
before/after diff + `capture-queue` isolate each run's delta; the ground-truth log records
the exact imposed device state; `poll-user` reads true server state each run. We repeat
scenarios and interpret against the log rather than assuming a pristine start.

## What "done" looks like

Fill the evaluation matrix (scenario × {local, logs, server, Home Assistant}) with
recorded? / true-or-manipulated timestamp / detectable?, and state for each scenario
**which on-disk field betrays the manipulation** (the P2 `time` skew vs P4 `zoneOffset`
flip being the cleanest pair). That matrix + the field-level signatures is the result the
paper's Evaluation section needs.

Each cell: `recorded? · ts true/manip · detectable?`

| Scenario | On-device (local) | Logs (logcat) | Server (poll / Date) | Home Assistant | Field that betrays it |
|---|---|---|---|---|---|
| **P1 Control** | yes · true · — | yes · true (session_end 00:09:07, no time/tz events) · — | yes · true · — (XP 253 @ 00:09:45, `active15=t`) | not wired | — (reference) |
| **P2 Clock back** | yes · **manip −1 h** (tagged `Z`) · **no** \* | yes · **manip** (session_end 23:31:30, backdated) · **yes** — `Time changed by -3600 seconds` @23:24 + `Setting time of day to sec=…` + restore `+3600` @00:37 | yes · true · **yes** (+1 h00 m10 s vs observed 00:31:40; **XP +29 but `active15=false`**) | not wired | `lastStreakUpdatedDateTime.time` false; non-monotonic WAL frame; **public XP↑/`active15=false` contradiction** |
| **P3 Offline** | yes · **true instant** (23:55:31Z, `Z`, `GMT/` dir) · — (honest) | yes · true (session_end 23:55:31, no time/tz events) · — (honest) | yes · true · agrees (DB: XP 516 @ 00:05:30 **`active15=t`** → 00:10:34 **`active15=f`**, 15-min expiry at 23:55:31+15m; **end stayed Dec-7**) | not wired | none on disk — day attributed by client `time` (Dec-7 done), not receipt (Dec-8 sync); `active15` fresh-then-expires (vs P2 born-stale) separates them |
| **P4 Time zone** | yes · **true instant** · **yes** (`zoneOffset -01:00` + `Etc/GMT+1/` dir) | yes · true UTC (session_end 00:46:20) · **yes** — `Kernel timezone updated to 60 minutes west of GMT` + `fast-joda: Updated default timezone to Etc/GMT+1` @00:38, restore @00:52 | yes · true · agrees (+11 s vs observed 00:46:31, `active15=t`) | not wired | `zoneOffset -01:00` + `goals/progress/<id>/Etc/GMT+1/` dir |
| **P5 Freeze** | yes · n/a (no session) · yes (**Dec-8 live**: freeze auto-consumed at boundary, `endDate`→Dec-8 while `lastExtendedDate` stays Dec-7, freeze **2→1**) | yes · freeze-use logged · yes — `StreakFreezeUsedDialogMessage … totalNumOfFreezesEquipped: 1 … endDate=2026-12-08, lastExtendedDate=2026-12-07` @23:58 | yes · streak held · n/a (freeze is legit) — server `endDate` Dec-8, `streak` 4 | not wired | freeze-inventory decrement (`num_item_streak_freeze` 2→1) + `endDate` advances while `lastExtendedDate` does not |
| **P6 Theft (tz)** | yes · true instant (00:19:11Z) · **yes** (`zoneOffset -01:00` + `Etc/GMT+1/` dir; **`user_streak_states.json` MOVED** 4→5, `lastExtendedDate`→Dec-8 = real streak-day theft) | yes · true UTC (session_end 00:19) · yes (tz-change events, as P4) | yes · reports stolen day · **NO (undetectable)** — `streakEnd 2026-12-08`, `streak 5`, **`active15=true`** | not wired | `zoneOffset -01:00` + `Etc/GMT+1/` dir + **moved `user_streak_states.json`** — on disk only; freeze refunded 1→2 |

Cell = `recorded? · ts true/manip · detectable?`. Verified from the P1/P2/P4 runs
(`findings/p1.md`, `p2.md`, `p3.md`, `p4.md`); P5 from the accidental 12-05 freeze in
`findings/06-12.md` (deliberate skip run Dec 8). **P3 result:** offline lesson counted for
the day **done** (Dec 7, by client `time`), not **synced** (Dec 8) — XP 494→516 but `streakEnd`
stayed Dec-7; `active15=true` (vs P2's false) is the honest-offline/clock-back discriminator.

\* P2 is **not** detectable from the artifact alone — only against an external anchor (server
`Date` / NTP) or via WAL frame ordering. **Caveat (now RESOLVED by P6):** P2/P3/P4 ran *after* P1 had
already earned Dec 7, so they proved the **timestamp-field** behaviour but not **streak-day theft**
(`user_streak_states.json` moved only in P1). **P6 closes this:** a timezone backdate across the
local midnight moved `user_streak_states.json` (streak 4→5, `lastExtendedDate`→Dec-8) = an actual
stolen streak day — **and the server accepted it with `active15=true` (undetectable server-side)**.
So the streak day is **local-midnight-keyed**; a tz shift robs a day where a clock-back (P2) would be
caught. P6 is the mirror of P2: disk-detectable / server-silent, vs P2's server-detectable / disk-silent. Server column is now backed by the duopoll **DB**
(`polls` table, UTC; `server_date_utc` ≈ `sent_utc` to <0.5 s, so the poller is a sound anchor) —
the two manual `poll-user` headers only corroborate. **Key P2 result:** the manipulation is
detectable from the *public profile endpoint alone* — `total_xp` rose +29 while
`hasRecentActivity15` stayed `false` in the same response (backdated client time fooled the
server's recency logic; honest P1/P4 show `active15=true`). **Logcat result (2026-12-08):** the system log is the one
source that witnesses **both** manipulations directly — P2's clock-back as
`PermissionStorageTimeChangeReceiver: Time changed by -3600 seconds` + `Setting time of day`,
P4's zone shift as `Kernel timezone updated to 60 minutes west of GMT` + app-level
`fast-joda: Updated default timezone to Etc/GMT+1`; P1/P3 show honest session_end with no
such events. So detection coverage is **disk = P4 only, server = P2 only, logcat = both** —
but logcat is **volatile** (ring buffer, live-capture only, lost on reboot, not part of the
`/data` image), so it is the most complete *and* the most ephemeral source. Only the union of
all three covers every manipulation persistently. Home Assistant column never wired (mark N/A).
