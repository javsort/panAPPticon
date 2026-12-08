# P5 run-sheet — streak freeze across a skipped day (do Dec 9 AM)

**Open this file tomorrow, or resume the chat (`claude --continue`) and say "print the P5 plan".**

## What P5 tests

Does an equipped **streak freeze** preserve the streak across a **zero-activity day**, and
**which artifacts record a "frozen" day** differently from (a) a genuine practice day and
(b) a real break? The cleanest result is the field that distinguishes *frozen* from *earned*.

**The skip day is Dec 8 (today).** No lesson all day — already committed ("won't touch the
emulator"). The freeze must auto-fill Dec 8 at/after the Dec-8→9 boundary.

## Precondition — ALREADY SATISFIED (no action needed today)

Confirmed from the on-disk dump `duo-p3-after-20261208-000802` (= our pre-skip baseline):
- `has_item_streak_freeze: true`, **2 freezes equipped** (`num_item_streak_freeze: 2.0`,
  `streak_freeze` quantity 2, `purchasePrice 0` — free/gifted), several `STREAK_FREEZE`
  inventory entries all `consumed: false`.
- streak 4, `streakEnd 2026-12-07`, `lastExtendedDate 2026-12-07` — Dec 8 unearned.

So **no buying/equipping needed.** `duo-p3-after-20261208-000802` serves as **p5-before**
(freeze stocked, Dec-8 not yet missed). Optional 5-sec visual confirm: tap the streak flame →
should show 2 freezes.

## Timing

**Not tightly time-gated like P3.** The only constraint: the freeze is applied once Dec 8
fully lapses, i.e. **after 00:00 UTC Dec 9 = 01:00 CET Dec 9**. Do the run any time **Dec 9
morning** (CET). Opening the app is likely what triggers the client to apply/sync the freeze,
so the sequence below captures the **pre-open → open → post-open** transition on purpose.

## Steps (Dec 9 AM)

| # | Command | Why |
|---|---|---|
| 1 | `make device-state` | confirm clock still honest (`host==device`, `auto_time 1`, `GMT`) |
| 2 | `make poll-user` | **server truth BEFORE opening the app** — did the freeze apply server-side already? |
| 3 | 2nd terminal: `make capture-utc LABEL=p5` | catch any `StreakFrozen…` / freeze-applied log line when the app opens |
| 4 | `make acquire LABEL=p5-after` | **pre-open** client state (adb pull does NOT launch the app) |
| 5 | **Open the Duolingo app on the phone**, let it foreground + sync (do a few seconds, **no lesson**) | likely triggers client-side freeze application |
| 6 | `make poll-user` | server truth after open |
| 7 | `make acquire LABEL=p5-after2` | **post-open** client state (the freeze-applied snapshot) |
| 8 | Ctrl-C the capture-utc | stop the log tail |
| 9 | `make diff-dumps BEFORE=duo-p3-after-20261208-000802 AFTER=duo-p5-after2-<ts>` | net footprint of a frozen day (fall back to default BEFORE/AFTER if the vars aren't wired) |
| 10 | `make capture-queue DUMP=duo-p5-after2-<ts>` | any queued freeze-consume update + its `pendingUpdateEntry.time` |

**Hard rule:** do **NOT** complete a lesson at any point — that converts the skip into a
normal day and destroys the test.

## What each source should show if the freeze works

- **Server (`poll-user`):** streak **still 4** (held, not reset); watch whether `streakEnd`
  stays `2026-12-07` or advances to `2026-12-08` (frozen-forward). A reset to 0/1 = freeze did
  not apply.
- **`user_streak_states.json`:** `currentStreak.length` **stays 4**; `lastExtendedDate` stays
  `2026-12-07` (a freeze is **not** an extension); endDate behaviour is the open question.
- **Inventory (`users/14496568885615.json`):** one `STREAK_FREEZE` entry flips
  **`consumed: true`**; `num_item_streak_freeze` **2 → 1**. **This decrement is the cleanest
  "frozen day" signature.**
- **xpSummaries:** a **Dec-8 bucket with 0 XP** sitting *inside* an unbroken streak range
  (vs a real break, where the range would end at Dec-7).
- **logcat (`capture-utc`):** `StreakFrozen…` / streak-freeze-used activity; `pushStreakFreezeUsed`.
- **streak_prefs / churn:** freeze/churn timestamp (we saw this on the accidental 12-05 freeze).

## RQ P5 answers

Which field marks a day as **streak-preserved-without-activity**? Expected: the
**freeze-inventory decrement + `consumed:true`** on-device and **streak held with no XP bucket
growth** — i.e. a frozen day is distinguishable from an earned day (earned = XP bucket +
`lastExtendedDate` advances) and from a break (break = streak resets). That three-way
distinction is the P5 contribution to the matrix.

## If it misbehaves

- **Streak broke despite the freeze:** re-open the app, poll again (freeze may apply lazily);
  document the delay. Either outcome is a valid finding.
- **Fallback data point:** the **accidental Dec-5 churn-freeze** already recorded in
  `findings/06-12.md` gives a P5 signature if the deliberate run slips the deadline.

---
_After P5: Wed Dec 9 — fill the P5 matrix row + the logcat column (read P1–P4 `capture-utc`
logs), final write-up, done by noon. Context: `findings/scenarios.md`, `findings/p1.md`…`p4.md`._
