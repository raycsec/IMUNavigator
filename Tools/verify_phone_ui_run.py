#!/usr/bin/env python3
"""Fail packaging if today's declared simulator suite was skipped or only partly run."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

CASE = re.compile(r"^\s*-only-testing:SliderUITests/SliderUITests/(test\w+)\s*\\?\s*$", re.M)
METHOD = re.compile(r"\bfunc\s+(test\w+)\s*\(\s*\)")
ROOT = Path(__file__).resolve().parents[1]


def declared_cases(root: Path) -> list[str]:
    selected = CASE.findall((root / "Tools/ui_test.sh").read_text(encoding="utf-8"))
    methods = [
        name for path in (root / "Tools/SliderUITests").glob("*.swift")
        for name in METHOD.findall(path.read_text(encoding="utf-8"))
    ]
    if not selected or len(set(selected)) != len(selected):
        raise ValueError("empty or duplicate native UI selectors")
    if len(set(methods)) != len(methods) or set(selected) != set(methods):
        raise ValueError(f"native UI registration mismatch: {sorted(set(selected) ^ set(methods))}")
    return selected


def check_summary(summary: dict, expected: int) -> None:
    for key, value in {"totalTestCount": expected, "passedTests": expected, "failedTests": 0,
                       "skippedTests": 0, "expectedFailures": 0}.items():
        if type(summary.get(key)) is not int or summary[key] != value:
            raise ValueError(f"native gate: {key}={summary.get(key)!r}, expected {value}")
    devices = summary.get("devicesAndConfigurations")
    if not isinstance(devices, list) or len(devices) != 1:
        raise ValueError("native gate requires one simulator configuration")
    run = devices[0]
    if not isinstance(run, dict) or not isinstance(run.get("device"), dict):
        raise ValueError("native gate is missing destination metadata")
    if (run["device"].get("platform") != "iOS Simulator"
            or not run["device"].get("osVersion")
            or run.get("passedTests") != expected
            or any(run.get(k) != 0 for k in ("failedTests", "skippedTests", "expectedFailures"))):
        raise ValueError("native gate did not observe the full suite on the iOS simulator")
    if summary.get("result") != "Passed" or summary.get("testFailures") != []:
        raise ValueError("native gate requires a passed result and no failure records")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("summary", nargs="?", type=Path)
    parser.add_argument("--require-count", type=int, help="also pin the declared suite size for a release")
    args = parser.parse_args()
    names = declared_cases(ROOT)
    if args.require_count is not None and len(names) != args.require_count:
        raise ValueError(f"native gate: {len(names)} declared, expected {args.require_count}")
    if args.summary:
        check_summary(json.loads(args.summary.read_text(encoding="utf-8")), len(names))
        print(f"PASS native UI evidence: {len(names)} passed, zero failed/skipped/expected failures")
    else:
        print(f"Registered {len(names)} native UI tests (registration only)")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError) as exc:
        print(exc, file=sys.stderr)
        raise SystemExit(1)
