#!/usr/bin/env python3
"""Poll the public Duolingo users endpoint and store every response.

Examples:
  python duopoll.py ccf_test1 ccf_test2 --interval 5m --duration 24h
  python duopoll.py -f targets.txt --interval 10m --jitter 30s --only-changes
  python duopoll.py ccf_test1 --db postgresql://duo:duo@localhost/duo

Written by Nadim Abuhaltam (@MidanLP) - https://github.com/MidanLP
"""

import argparse
import hashlib
import json
import logging
import random
import re
import signal
import sqlite3
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime

DEFAULT_ENDPOINT = "https://www.duolingo.com/2017-06-30/users?username={}"
DEFAULT_UA = "ccf-uva-duolingo-poller/1.0 (research on own test accounts)"
COLS = ["target", "sent_utc", "received_utc", "server_date_utc", "latency_ms",
        "http_status", "changed", "streak", "total_xp", "streak_start", "streak_end",
        "recent_activity_15", "body_sha256", "body_raw", "headers", "error"]

log = logging.getLogger("duopoll")
stop = False


def utcnow():
    return datetime.now(timezone.utc)


def parse_duration(text):
    m = re.fullmatch(r"\s*(\d+(?:\.\d+)?)\s*([smhd]?)\s*", str(text))
    if not m:
        raise argparse.ArgumentTypeError(f"bad duration {text!r}, use e.g. 30s, 5m, 2h, 1d")
    return float(m.group(1)) * {"": 1, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]


class Store:
    def __init__(self, url):
        if url.startswith(("postgres://", "postgresql://")):
            import psycopg  # pip install "psycopg[binary]"
            self.conn = psycopg.connect(url, autocommit=True)
            self.pg, ph, pk, ts = True, "%s", "BIGSERIAL PRIMARY KEY", "TIMESTAMPTZ"
        else:
            self.conn = sqlite3.connect(url.removeprefix("sqlite:///"))
            self.pg, ph, pk, ts = False, "?", "INTEGER PRIMARY KEY AUTOINCREMENT", "TEXT"
        self.conn.execute(f"""CREATE TABLE IF NOT EXISTS polls (
            id {pk},
            target TEXT NOT NULL,
            sent_utc {ts} NOT NULL,
            received_utc {ts},
            server_date_utc {ts},
            latency_ms DOUBLE PRECISION,
            http_status INTEGER,
            changed BOOLEAN,
            streak INTEGER,
            total_xp INTEGER,
            streak_start TEXT,
            streak_end TEXT,
            recent_activity_15 BOOLEAN,
            body_sha256 TEXT,
            body_raw TEXT,
            headers TEXT,
            error TEXT)""")
        self.conn.execute("CREATE INDEX IF NOT EXISTS polls_target_sent ON polls (target, sent_utc)")
        self.commit()
        have = {d[0] for d in self.conn.execute("SELECT * FROM polls LIMIT 0").description}
        if missing := set(COLS) - have:
            raise SystemExit(f"{url} has an older table layout (missing {', '.join(sorted(missing))}), use a new --db")
        self.insert_sql = f"INSERT INTO polls ({', '.join(COLS)}) VALUES ({', '.join([ph] * len(COLS))})"
        self.last_sql = (f"SELECT streak, total_xp, streak_end, recent_activity_15 FROM polls "
                         f"WHERE target = {ph} AND error IS NULL ORDER BY id DESC LIMIT 1")

    def commit(self):
        if not self.pg:
            self.conn.commit()

    def save(self, row):
        values = []
        for c in COLS:
            v = row.get(c)
            if isinstance(v, datetime) and not self.pg:
                v = v.isoformat()
            values.append(v)
        self.conn.execute(self.insert_sql, values)
        self.commit()

    def last_state(self, target):
        r = self.conn.execute(self.last_sql, (target,)).fetchone()
        return tuple(r) if r else None

    def close(self):
        self.conn.close()


def poll(endpoint, target, user_agent, timeout):
    row = {"target": target, "sent_utc": utcnow()}
    url = endpoint.format(urllib.parse.quote(target))
    req = urllib.request.Request(url, headers={"User-Agent": user_agent, "Accept": "application/json"})
    t0 = time.monotonic()
    try:
        try:
            resp = urllib.request.urlopen(req, timeout=timeout)
        except urllib.error.HTTPError as e:
            resp = e
        with resp:
            raw = resp.read()
            status, headers = resp.getcode(), dict(resp.headers)
    except (urllib.error.URLError, OSError) as e:
        row["error"] = f"{type(e).__name__}: {e}"
        return row

    row["received_utc"] = utcnow()
    row["latency_ms"] = round((time.monotonic() - t0) * 1000, 1)
    row["http_status"] = status
    row["headers"] = json.dumps(headers, sort_keys=True)
    row["body_sha256"] = hashlib.sha256(raw).hexdigest()
    row["body_raw"] = raw.decode("utf-8", errors="replace")
    try:
        row["server_date_utc"] = parsedate_to_datetime(headers["Date"]).astimezone(timezone.utc)
    except (KeyError, TypeError, ValueError):
        pass

    if status != 200:
        row["error"] = f"HTTP {status}"
        if headers.get("Retry-After", "").isdigit():
            row["retry_after"] = int(headers["Retry-After"])
        return row
    try:
        users = json.loads(raw).get("users") or []
    except (ValueError, AttributeError) as e:
        row["error"] = f"bad JSON: {e}"
        return row
    if not users:
        row["error"] = "user not found"
        return row

    user = users[0]
    row["streak"] = user.get("streak")
    row["total_xp"] = user.get("totalXp")
    current = (user.get("streakData") or {}).get("currentStreak") or {}
    row["streak_start"] = current.get("startDate")
    row["streak_end"] = current.get("endDate")
    row["recent_activity_15"] = user.get("hasRecentActivity15")
    return row


def sleep(seconds):
    end = time.monotonic() + seconds
    while not stop and (left := end - time.monotonic()) > 0:
        time.sleep(min(left, 1.0))


def handle_signal(signum, frame):
    global stop
    stop = True
    log.info("stopping after the current request")


def read_targets(args):
    targets = list(args.usernames)
    if args.targets_file:
        with open(args.targets_file, encoding="utf-8") as f:
            targets += [line.split("#")[0].strip() for line in f]
    return list(dict.fromkeys(t for t in targets if t))


def main():
    ap = argparse.ArgumentParser(description="Poll Duolingo profiles and log each response.",
                                 formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    ap.add_argument("usernames", nargs="*", help="usernames to poll")
    ap.add_argument("-f", "--targets-file", help="file with one username per line, # starts a comment")
    ap.add_argument("-i", "--interval", type=parse_duration, default="5m", help="time between rounds: 30s, 5m, 1h")
    ap.add_argument("-j", "--jitter", type=parse_duration, default="0", help="random extra wait per round, up to this")
    ap.add_argument("-n", "--count", type=int, default=0, help="stop after this many rounds, 0 = no limit")
    ap.add_argument("--once", action="store_const", const=1, dest="count", help="one round, same as -n 1")
    ap.add_argument("-d", "--duration", type=parse_duration, help="stop after this long, e.g. 24h")
    ap.add_argument("--db", default="sqlite:///duolingo_polls.db",
                    help="sqlite:///file.db or postgresql://user:pass@host/db")
    ap.add_argument("--only-changes", action="store_true",
                    help="store a successful poll only if streak, XP, streak end date or recent activity changed (errors are always stored)")
    ap.add_argument("--timeout", type=float, default=15, help="HTTP timeout in seconds")
    ap.add_argument("--user-agent", default=DEFAULT_UA)
    ap.add_argument("--endpoint", default=DEFAULT_ENDPOINT, help="URL template, {} becomes the username")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO,
                        format="%(asctime)s %(levelname)s %(message)s")
    targets = read_targets(args)
    if not targets:
        ap.error("give at least one username or --targets-file")
    if args.interval < 60 and args.endpoint == DEFAULT_ENDPOINT:
        log.warning("interval under 60 s against the real API; keep requests low")

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)

    store = Store(args.db)
    last = {t: store.last_state(t) for t in targets}
    log.info("polling %s every %ss into %s", ", ".join(targets), args.interval, args.db)

    start = time.monotonic()
    deadline = start + args.duration if args.duration else None
    rounds = saved = 0
    try:
        while not stop:
            extra_wait = 0
            for target in targets:
                if stop:
                    break
                row = poll(args.endpoint, target, args.user_agent, args.timeout)
                ok = row.get("error") is None
                state = (row.get("streak"), row.get("total_xp"), row.get("streak_end"),
                         row.get("recent_activity_15"))
                row["changed"] = ok and state != last.get(target)
                if ok:
                    last[target] = state
                if not ok or row["changed"] or not args.only_changes:
                    store.save(row)
                    saved += 1
                if ok:
                    log.info("%s streak=%s xp=%s streak_end=%s active15=%s changed=%s %sms",
                             target, *state, row["changed"], row["latency_ms"])
                else:
                    log.warning("%s %s", target, row["error"])
                extra_wait = max(extra_wait, row.get("retry_after", 0))

            rounds += 1
            if args.count and rounds >= args.count:
                break
            next_at = start + rounds * args.interval
            delay = max(next_at - time.monotonic(), extra_wait) + random.uniform(0, args.jitter)
            if deadline and time.monotonic() + delay > deadline:
                break
            sleep(delay)
    finally:
        store.close()
        log.info("done: %d rounds, %d rows stored", rounds, saved)


if __name__ == "__main__":
    main()
