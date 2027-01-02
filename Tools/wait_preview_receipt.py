#!/usr/bin/env python3
"""Observe the launched simulator process. Never create or modify app receipts."""
import argparse
import os
from pathlib import Path
import sys
import time


def read(path):
    try:
        return path.read_text(encoding="utf-8")[:4096]
    except FileNotFoundError:
        return ""


def observation(directory, nonce, pid, scene, mode):
    lines = read(directory / "preview-audit.log").splitlines()
    if not lines or lines[0] != f"{nonce}|{pid}|{scene}":
        return False, "awaiting-current-launch"
    phase = ",".join(lines[1:])
    if "foreground-window" not in lines[1:]:
        return False, phase or "waiting-for-window"
    if mode == "window":
        return True, phase
    if read(directory / "depth.error") or "gpu-error" in lines:
        raise RuntimeError("current-session Metal error: " + phase)
    ready = read(directory / "depth.ready").strip()
    count = read(directory / "depth.memory").strip()
    ok = ("gpu-history-complete" in lines[1:] and ready == "ready" and
          count.isascii() and count.isdecimal() and 0 < int(count) <= 12000)
    return ok, phase


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("nonce")
    parser.add_argument("pid", type=int)
    parser.add_argument("scene")
    parser.add_argument("mode", choices=("window","depth"))
    parser.add_argument("--timeout", type=int, default=40)
    a = parser.parse_args()
    if a.pid <= 1 or not 1 <= a.timeout <= 60:
        raise ValueError("invalid wait bounds")
    deadline = time.monotonic() + a.timeout
    while True:
        os.kill(a.pid, 0)
        ok, stage = observation(a.directory, a.nonce, a.pid, a.scene, a.mode)
        if ok:
            print(f"PASS current {a.scene} {a.mode}: {stage}")
            return
        if time.monotonic() >= deadline:
            raise TimeoutError(f"{a.scene}/{a.mode}: {stage}")
        time.sleep(.25)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        print(f"Preview evidence failed: {error}",file=sys.stderr)
        sys.exit(1)
