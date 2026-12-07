#!/usr/bin/env python3
"""Decode lastStreakUpdatedDateTime (time + zoneOffset) from a pending-updates WAL.

The queue parameters are a Java-serialized object graph, so `strings`/`grep` only
surfaces the `time` ISO strings and the *label* `zoneOffset` -- not its value, which
is a tagged string (TC_STRING = 0x74, u2 big-endian length, then bytes). This reads
the TC_STRING that immediately follows each `time` / `zoneOffset` key and prints the
decoded values (one frame per scenario run accumulates in the WAL).

Usage: decode-streak-dt.py <pending-updates-wal>
Run with `python3 -I` so a stray module on the path can't shadow the stdlib.
"""
import re
import sys


def tcstring_at(buf, i):
    """If buf[i] starts a Java TC_STRING, return its text, else None."""
    if i < len(buf) and buf[i] == 0x74:  # TC_STRING
        n = int.from_bytes(buf[i + 1:i + 3], "big")
        return buf[i + 3:i + 3 + n].decode("latin1")
    return None


def values_for(buf, key):
    out = []
    for m in re.finditer(re.escape(key), buf):
        s = tcstring_at(buf, m.end())
        if s is not None and s not in out:
            out.append(s)
    return out


def main():
    if len(sys.argv) < 2:
        print("  (no WAL path given)")
        return 0
    try:
        with open(sys.argv[1], "rb") as fh:
            buf = fh.read()
    except OSError:
        print("  (no pending-updates-wal in this dump)")
        return 0
    for key in (b"time", b"zoneOffset"):
        print(f"  {key.decode():>10}: {values_for(buf, key)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
