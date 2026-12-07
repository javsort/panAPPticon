# P3 run-sheet — offline straddle (do tonight, Dec 7→8)

**Open this file tomorrow, or resume the chat (`claude --continue`) and say "print the P3 plan".**

## The two clocks

The phone runs **UTC**, so its midnight is the boundary that matters:
**00:00 UTC Dec 8 = 01:00 CET Dec 8** (you are UTC+1). Do this at **your ~1 AM**.

**Trick:** finish + submit the lesson **offline, before the phone hits 00:00 UTC**, then
re-enable the network **after** 00:00. The result sits in the queue across midnight — honest
local timestamp (Dec 7) but the server receives it on Dec 8. This also catches the **live queued
POST body** (the queue can't flush while offline).

## Timeline

| Phone (UTC) | Your clock (CET) | Do this |
|---|---|---|
| 23:38 Dec 7 | 00:38 Dec 8 | `make reset-time` → `make device-state` (confirm `GMT`, `auto_time 1`, **online**) → `make poll-user` |
| 23:40 Dec 7 | 00:40 Dec 8 | `make acquire LABEL=p3-before`; 2nd terminal `make capture-utc LABEL=p3` |
| 23:45 Dec 7 | 00:45 Dec 8 | Start a lesson **online**, do a few screens |
| 23:50 Dec 7 | 00:50 Dec 8 | **Go offline** (airplane on — below); keep playing. Note true UTC |
| ~23:55 Dec 7 | ~00:55 Dec 8 | **Finish + submit the lesson while offline** (still Dec 7). Note true UTC complete |
| ~23:56 Dec 7 | ~00:56 Dec 8 | **`make acquire LABEL=p3-offline`** ← the prize (queue populated, can't flush); then `make capture-queue DUMP=duo-p3-offline-<ts>` |
| **00:00 Dec 8** | **01:00 Dec 8** | Phone rolls over. **Stay offline, do nothing** |
| 00:05 Dec 8 | 01:05 Dec 8 | **Back online** (airplane off); let it sync |
| 00:08 Dec 8 | 01:08 Dec 8 | `make acquire LABEL=p3-after` → `make poll-user` → Ctrl-C capture-utc → `make diff-dumps` → `make capture-queue` |

**Hard constraint:** submit **before** phone 00:00 (your 01:00), re-enable **after**. Everything
else has slack.

## Network on/off (toolbox adb — no make target yet)

```
# OFFLINE (airplane on)
docker compose exec -T toolbox adb -s emulator:5555 shell cmd connectivity airplane-mode enable
docker compose exec -T toolbox adb -s emulator:5555 shell settings get global airplane_mode_on   # expect 1

# BACK ONLINE
docker compose exec -T toolbox adb -s emulator:5555 shell cmd connectivity airplane-mode disable
docker compose exec -T toolbox adb -s emulator:5555 shell settings get global airplane_mode_on   # expect 0
```
Fallback if airplane-mode misbehaves: `svc wifi disable; svc data disable` (and `enable`) via the
same `… adb -s emulator:5555 shell …` wrapper.

## Two gotchas

- Go offline **mid-lesson**, don't try to *start* one offline (a free account may not launch
  offline lessons — cutting the network during submission is the robust path).
- Keep the device **honest** — no `set-clock`/`set-tz` for P3. Only the network toggles.

## What each capture is for

- **`diff-dumps` p3-before → p3-after** — net on-disk footprint of an offline-then-synced lesson.
- **`capture-queue` on `p3-offline`** — the **live committed queue rows** (`queuedRequestSuspend`
  should be **>0** this time: the real session-result POST body + its client `time`), not WAL residue.
- **`capture-queue` on `p3-after`** — decoded `time`/`zoneOffset` (expect honest `time` ≈ true
  pre-midnight UTC, `zoneOffset Z`).
- **`poll-user` before/after + the duopoll DB** — compare client `time` (Dec 7, pre-midnight)
  vs the **server receive time** (Dec 8, post-midnight).

## The RQ P3 answers

Does an offline lesson count for the day it was **done** (Dec 7, honest local time) or the day it
was **synced** (Dec 8, server time)? Watch whether `streak_end` and the `xpSummaries` epoch-day
bucket land on **Dec 7 or Dec 8**.

---
_After P3: Tue Dec 8 = P5 skip day (no lesson, confirm a freeze is equipped). Wed Dec 9 AM =
observe P5, read the P1–P4 `capture-utc` logcats, fill the matrix, write up — done by noon.
Full context: `findings/scenarios.md`, `findings/p1.md`/`p2.md`/`p4.md`._
