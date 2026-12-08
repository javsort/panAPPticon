# Cross-scenario analysis — time-manipulation forensics on Duolingo

Consolidated compare/contrast across the five scenarios. This is the argument the paper's
**Evaluation** section draws from; per-scenario detail lives in `p1.md`, `p2.md`, `p3.md`,
`p4.md` (and the baseline in `06-12.md`), with the live cell-by-cell grid in `scenarios.md`.

## Method recap (one paragraph)

Differential acquisition on a rooted API-33 x86_64 emulator: for each scenario we take a
`before` dump of `/data/data/com.duolingo`, perform **exactly one lesson** with a single
variable manipulated, take an `after` dump, and diff. Each run is read against **three
independent vantage points**: (1) the **on-device artifacts** (the Duolingo `/data` image),
(2) the **system logcat** (live `capture-utc`), and (3) an **external server anchor** (the
public profile endpoint, sampled by the duopoll Postgres poller and by manual `poll-user`).
The device clock is itself the object under test, so no on-device timestamp can self-validate —
the external anchor is what makes manipulation falsifiable.

The key on-device field is **`lastStreakUpdatedDateTime`**, a Java-serialized object in the
`pending-updates` queue that splits the timestamp into two parts: **`time`** (an ISO-8601 UTC
*instant*, always tagged `Z`) and **`zoneOffset`** (the *local offset*, separately). That split
is what lets a clock attack and a zone attack leave **different** fingerprints.

## The core result — *what* is corrupted × *where* it shows

| Scenario | `time` (instant) | `zoneOffset` | Day bucket | On disk alone? | Server/public alone? | System logcat? |
|---|---|---|---|---|---|---|
| **P1** control | true | true (`Z`) | correct (Dec-7) | — honest | — honest | — honest |
| **P2** clock −1 h | **FALSE** (−1 h) | true (`Z`) | **wrong** (Dec-6) | **No** * | **Yes** | **Yes** |
| **P3** offline | true | true (`Z`) | **correct** (Dec-7) | — honest | looks like P2 † | — honest |
| **P4** tz −1 h | true | **FALSE** (`-01:00`) | correct | **Yes** | No (agrees) | **Yes** |
| **P5** freeze | n/a (no session) | n/a | frozen day | yes ‡ | pending | pending |

\* P2 leaves no tell in Duolingo's own artifacts except WAL **frame non-monotonicity** (the
backdated frame sits out of physical write order).
† P3 produces the same *shape* as P2 (client time < server receive time) but is honest — see the
false-positive trap below.
‡ P5 expected signature = streak-freeze inventory decrement; run Dec 8, observed Dec 9.

## Field-level signatures (what betrays each manipulation)

- **P2 (clock back):** `lastStreakUpdatedDateTime.time` is ~1 h behind true UTC **but still
  tagged `Z`** — the instant is corrupted, the zone tag stays honest. XP is booked to the prior
  epoch-day bucket (`xpSummaries`). Nothing in the artifact declares the lie; it only shows
  against an external clock, or as a backwards WAL frame.
- **P4 (time zone):** `lastStreakUpdatedDateTime.time` is **correct UTC** (ends `Z`), but
  `zoneOffset` flips `Z → -01:00`, and a new on-disk directory appears named after the fake zone:
  `files/res/goals/progress/<id>/Etc/GMT+1/en.json`. The instant agrees with the server; the lie
  is entirely in the zone, visible on disk with no external reference.
- **P3 (offline):** everything honest — `time 2026-12-07T23:55:31Z`, `zoneOffset Z`, `GMT/` dir.
  The only cross-source artefact is a client-vs-receive gap (completed 23:55 Dec 7, synced 00:05
  Dec 8).
- **P5 (freeze):** no session at all; expected signature is a `STREAK_FREEZE` inventory entry
  flipping `consumed:true` (`num_item_streak_freeze` 2→1) with the streak length held and a
  zero-XP day inside an unbroken range.

## Three contrasts that carry the paper

**1. P2 vs P4 — the clean opposite pair.** They corrupt *different halves* of the split
timestamp, so they are caught by *disjoint* sources:

- P2 corrupts the **instant**, keeps the **zone** tag honest → invisible on disk, visible only
  against an external clock / the public endpoint.
- P4 corrupts the **zone**, keeps the **instant** honest → visible on disk alone, invisible to
  the server (it agrees).

No single evidence source catches both. This is the structural argument for multi-source
acquisition.

**2. P2 vs P3 — the false-positive trap.** Both yield "client timestamp earlier than server
receipt." An examiner treating that alone as proof of backdating would **wrongly flag honest
offline use**. The discriminators:

| | gap client→receive | `hasRecentActivity15` at sync | why |
|---|---|---|---|
| **P2** clock-back | clean ~1 h00 m | **false** immediately | fake time born stale |
| **P3** offline | ~offline duration (~10 m) | **true**, then expires at +15 m | real activity, fresh then ages out |

Takeaway: *"client time < server time" is not, by itself, evidence of clock tampering.* You need
the recency-window behaviour (below) or the gap magnitude to separate them.

**3. Day attribution is governed by the client-carried stamp.** P3 proved the server **trusts
the client's completion timestamp** over its own receive time: an offline lesson done 23:55 Dec 7
and synced 00:05 Dec 8 counted for **Dec 7** (XP booked to the Dec-7 bucket, `streakEnd` stayed
Dec-7). That same trust is exactly what P2 exploits to shift a lesson into the previous day. P3 is
the honest control that explains the P2 attack.

## The `hasRecentActivity15` mechanism, quantified (duopoll DB)

Two poller rows straddling the window pinned it exactly (lesson stamped 23:55:31Z):

| `server_date_utc` | total_xp | `recent_activity_15` |
|---|---|---|
| 2026-12-08 00:05:30 | 516 | **true**  (≈10 m after activity) |
| 2026-12-08 00:10:34 | 516 | **false** (≈15 m after → window edge 23:55:31+15m=00:10:31) |

So `hasRecentActivity15` = *"the client-stamped activity time is within the last 15 minutes of
server-now."* Honest activity reads **true-then-expires**; a backdated clock (P2) reads
**false-immediately** because the fake timestamp is already outside the window. This is the
sharpest single public-endpoint discriminator, and it needs **no device access**.

## Detection coverage — no source is both complete and persistent

| Source | Catches P2 (clock) | Catches P4 (zone) | Persistent? |
|---|---|---|---|
| Duolingo `/data` image | ✗ (WAL ordering only) | ✓ | ✓ |
| Server / public endpoint | ✓ | ✗ | ✓ (independent) |
| System logcat | ✓ | ✓ | ✗ **volatile** |

- **Disk** is persistent but partial — it catches the **zone** attack (P4) and not the clock
  attack (P2).
- **Server** is independent and persistent but partial — it catches the **clock** attack (P2)
  and not the zone attack (P4, which agrees with the server).
- **Logcat** catches **both**, because both manipulations go through Android system calls that
  get broadcast and logged:
  - P2: `PermissionStorageTimeChangeReceiver: Time changed by -3600 seconds` + `AlarmManagerService:
    Setting time of day to sec=…` (and the `+3600` restore). Session_end logged at the **backdated**
    23:31:30 — matching the on-disk `time`, same device clock.
  - P4: `AlarmManagerService: Kernel timezone updated to 60 minutes west of GMT` + the app's own
    `fast-joda: Updated default timezone to Etc/GMT+1`. Session_end at the **true** UTC 00:46:20
    (clock intact).
  - But logcat is a **ring buffer** — live-capture only, lost on reboot, **not part of the `/data`
    image**. It is the most complete source *and* the most ephemeral.

**Conclusion:** only the **union** of the three sources detects every manipulation persistently.
A dead acquisition of app data alone would miss P2 entirely; a purely external monitor would miss
P4; logcat sees all but must be captured live. (NB: `capture-utc` dumps the whole ring buffer, so
each per-scenario log also contains earlier runs' sessions — select the scenario's own `session_end`
by its timestamp.)

## Two on-device time anchors + queue behaviour (SQL dig)

- Besides the serialized `lastStreakUpdatedDateTime.time`, the queue DBs carry a **per-row
  `time INTEGER`** (device-clock epoch-ms when the row was queued) — a *second* on-device anchor.
  In P3 both agree: `pendingUpdateEntry.time = 1796687731104 = 2026-12-07 23:55:31Z`. Under a
  clock-back both would move together (both device-sourced) — a built-in cross-check.
- The streak datetime rides **`xpSummariesPendingUpdate`** rows in store
  `pending-updates-xp-summaries`, **not** `queuedRequestSuspend` (which was 0 in every run).
- **Committed queue rows only persist while offline.** P1/P2/P4 after-dumps have *empty*
  committed queue tables (flushed instantly on sync); only P3's offline dump retained live rows.
  This is why the offline capture (P3) was the only one that could catch the payload
  committed-but-unsent.

## Limitations (state these in the paper)

- **Streak-day theft untested.** P2/P3/P4 all ran on a Dec-7 that P1 had **already earned**, so
  `user_streak_states.json` moved only in P1. These runs prove the **timestamp-field** behaviour,
  not whether a manipulated clock can actually **rob or shift a streak day**. Re-run P2/P4 as the
  **sole lesson of a fresh, unearned day** (and to test whether the streak boundary is keyed on
  UTC or local midnight).
- **Sequential, cumulative device.** One persistent emulator + account, not clean-room trials
  (deliberate — see `scenarios.md` state-management). Mitigated by per-run before/after diffs and
  the ground-truth log.
- **Logcat volatility** (above) — a live-forensics signal, not recoverable from a dead `/data`
  image.
- **One acquisition race** fixed operationally: a vanishing `files/datastore/*.tmp` failed a
  P4 acquire once; harden `make acquire` to tolerate it.

## What P5 will add

The freeze scenario completes the fifth row: whether an equipped streak freeze preserves the
streak across a **zero-activity** day, and the field that distinguishes a **frozen** day
(inventory `consumed:true`, streak held, no XP bucket) from an **earned** day (XP bucket +
`lastExtendedDate` advances) from a **break** (streak resets). That three-way distinction is the
P5 contribution. Run per `p5-plan.md`; freeze already confirmed equipped (2, free) on disk.
