#!/usr/bin/env python3
"""Protect time for evidence collection when a hosted Xcode UI run exceeds budget."""
from __future__ import annotations

import json
import os
import re
import signal
import subprocess
import sys
from pathlib import Path

# Only terminal XCTest case messages count as observed results. This diagnostic
# never satisfies the separate XCResult acceptance/packaging gate.
CASE = re.compile(r"Test Case '-\[SliderUITests\.SliderUITests (test\w+)\]' (started|passed|failed|skipped)\b")


def observations(path: Path, declared: list[str]) -> dict:
    started: set[str] = set()
    endings: dict[str, set[str]] = {}
    with path.open(encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = CASE.search(line)
            if not match:
                continue
            name, event = match.groups()
            if event == "started":
                started.add(name)
            else:
                endings.setdefault(name, set()).add(event)
    return {
        "diagnosticOnly": True,
        "declared": len(declared),
        "observedResults": {name: sorted(values) for name, values in sorted(endings.items())},
        "startedWithoutResult": sorted(started - endings.keys()),
        "withoutObservedResult": sorted(set(declared) - endings.keys()),
        "unexpectedNames": sorted((started | endings.keys()) - set(declared)),
    }


def send_group(process: subprocess.Popen, signum: int) -> None:
    try:
        os.killpg(process.pid, signum)
    except ProcessLookupError:
        pass


def run_bounded(command: list[str], seconds: float, grace: float = 35.0) -> int:
    # Independent process group so termination only reaches this invocation.
    process = subprocess.Popen(command, start_new_session=True)
    try:
        return process.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        print("UI execution budget exhausted; interrupting Xcode to preserve result evidence.", file=sys.stderr, flush=True)
        send_group(process, signal.SIGINT)
        try:
            process.wait(timeout=grace)
        except subprocess.TimeoutExpired:
            send_group(process, signal.SIGTERM)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                send_group(process, signal.SIGKILL)
                process.wait()
        return 124
    except BaseException:
        send_group(process, signal.SIGTERM)
        raise


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) == 3 and args[0] == "observe":
        from verify_phone_ui_run import ROOT, declared_cases
        report = observations(Path(args[1]), declared_cases(ROOT))
        Path(args[2]).write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    elif args[:1] == ["run"] and len(args) > 1:
        # Total CI UI step is 55 min. Keep 7 min to finalize an interrupted
        # bundle, enumerate original attachments and upload bounded evidence.
        rc = run_bounded(args[1:], 48 * 60)
        raise SystemExit(rc if rc >= 0 else 128 - rc)
    else:
        raise SystemExit("usage: native_ui_deadline.py run command ... | observe log json")
