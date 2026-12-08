# P6 run-sheet — streak-day THEFT via timezone (do tonight, Dec 8→9)

**Open tomorrow, or resume the chat (`claude --continue`) and say "print the P6 plan".**

## What P6 tests (the scary question)

Can a **timezone** change steal a streak day **without the server noticing**? The instant stays
true (`active15` stays `true`, server agrees — unlike P2's clock-back), so the only on-disk tell
is `zoneOffset`. The open question it resolves: **is the streak day keyed on UTC midnight or on
LOCAL midnight?**

- If **local-keyed** → the tz trick robs the lesson back to the previous local day → **theft works,
  and it's server-stealthy.** (headline finding)
- If **UTC-keyed** → the lesson counts for the real UTC day → **theft fails**, but then P5 is
  **confirmed live** (the freeze bridges the missed Dec 8).

Either outcome is a clean result, and this run also preserves a P5 answer (live or via the Dec-5
fallback). It does **not** need to go offline — stay online so the server resolves it immediately.

## The trick

Do **one** lesson inside the window **00:00–01:00 UTC Dec 9 (= 01:00–02:00 CET)** with
tz = `Etc/GMT+1` (UTC−1). Then UTC = 00:xx **Dec 9** but device-local = 23:xx **Dec 8**. Which day
Duolingo books it to is the answer.

> **HARD window:** the lesson MUST be between 00:00 and 01:00 UTC Dec 9. After 01:00 UTC, local
> (UTC−1) is already 00:xx Dec 9 = same day → no cross-day gap → test invalid. Aim ~00:15 UTC
> (01:15 CET) for margin. Clock/instant stay honest the whole time — **only the zone moves.**

## Timeline

| Phone (UTC) | Your clock (CET) | Do this |
|---|---|---|
| ~23:50 Dec 8 | ~00:50 Dec 9 | `make device-state` (honest + online) → `make poll-user` → `make acquire LABEL=p6-pre` (baseline: streak 4, streakEnd Dec-7, freeze = 2, Dec-8 unearned); 2nd terminal `make capture-utc LABEL=p6` |
| **00:00 Dec 9** | **01:00 Dec 9** | Phone rolls over. Dec 8 is now a completed miss |
| ~00:05 Dec 9 | ~01:05 Dec 9 | **Open the app**, look at the streak screen — did a freeze get used for Dec 8? **Screenshot it.** Then `make poll-user` → `make acquire LABEL=p6-mid` (pre-lesson, post-open state) |
| ~00:12 Dec 9 | ~01:12 Dec 9 | `make set-tz ZONE=Etc/GMT+1` → `make device-state` (confirm `persist.sys.timezone=Etc/GMT+1`; `device_utc` still **Dec 9 00:xx** — instant untouched; phone screen shows 23:xx Dec 8) |
| ~00:15 Dec 9 | ~01:15 Dec 9 | Do **ONE** lesson (course en_kl), finish + submit **online**. Note true UTC start/end |
| ~00:18 Dec 9 | ~01:18 Dec 9 | `make acquire LABEL=p6-after` → `make poll-user` ← **the money read** |
| ~00:20 Dec 9 | ~01:20 Dec 9 | `make reset-time` → `make device-state` (confirm honest/GMT again) → `make poll-user` (sanity) → Ctrl-C capture-utc |
| ~00:22 Dec 9 | ~01:22 Dec 9 | `make diff-dumps BEFORE=duo-p6-mid-<ts> AFTER=duo-p6-after-<ts>` (isolates the lesson) ; then `BEFORE=duo-p6-pre…` for the full footprint ; `make capture-queue DUMP=duo-p6-after-<ts>` |

## Network on/off

Not needed — stay **online** for P6. (Only `make set-tz` / `make reset-time` are touched.)

## Decision rule — how to read the result

Read `streakEnd`, the freeze inventory, and `active15` from the **p6-after** dump + poll:

| What you see at p6-after | Verdict |
|---|---|
| `streakEnd = 2026-12-08`, freeze **still 2** (none `consumed`), streak 5, `active15=true` | **THEFT WORKED** — streak day is **LOCAL**-keyed. A tz shift robbed the lesson back to Dec 8, server accepted it, and `active15=true` ⇒ **server-undetectable**. P5 → use Dec-5 fallback. |
| `streakEnd = 2026-12-09`, **one freeze consumed** (2→1), streak 5, `active15=true` | **Theft FAILED** — streak day is **UTC**-keyed. **But P5 CONFIRMED**: the freeze bridged the missed Dec 8. |
| `streakEnd = Dec-08` **and** a freeze also consumed | ambiguous — the freeze auto-applied at the boundary before the lesson. Use **p6-mid** (pre-lesson) to see what the boundary did, then reason from the **mid→after** diff. |

**Freeze inventory** = `users/14496568885615.json` → `num_item_streak_freeze` (2 or 1) and the
`STREAK_FREEZE` entries' `consumed` flags (all `false` = none used; one `true` = one used).

**On disk:** expect `lastStreakUpdatedDateTime.time` = true UTC 00:xx **Dec 9** ending `Z`, with
`zoneOffset -01:00` and an `Etc/GMT+1/` goals dir — the only on-disk tells (same signature as P4).
**xpSummaries** will bucket the XP in the **Dec-9 UTC** window regardless of streak keying (buckets
are UTC-aligned), so it does **not** decide this — the **streak** artifacts (`streakEnd`,
`lastExtendedDate`, freeze count) do.

## Two gotchas

- **Keep the clock honest** — only `set-tz`, never `set-clock`. If the instant moves, it's a P2
  clock attack, not the stealthy tz theft.
- **Reset the zone after** (`make reset-time`) and confirm GMT — the emulator does not restore the
  zone on its own.

## Consequence for P5

- **Theft fails →** Dec 8 was genuinely missed → freeze consumed → **P5 confirmed live** in the
  same run.
- **Theft works →** Dec 8 got earned → no freeze used this cycle → **P5 reported from the
  accidental Dec-5 churn-freeze** (`findings/06-12.md`).

Either way we can still report a P5 result. After tonight: Wed Dec 9 AM — read p6 + logcat, fill
the theft result into `cross-scenario-analysis.md` (the "streak-day theft untested" limitation),
finalize. Done by noon.
